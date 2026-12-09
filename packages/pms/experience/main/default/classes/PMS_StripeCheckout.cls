/**
 * Creates a Stripe Checkout payment page for the open balance of an invoice.
 *
 * Stripe is called through the Stripe_API named credential, so the secret key lives in the
 * external credential and never in code or custom settings. The invoice number travels in the
 * session and PaymentIntent metadata, which is how PMS_StripeWebhook posts the payment back.
 * Checkout links expire after 24 hours unless a shorter expiry is asked for (the public booking
 * site uses a short one so unpaid holds can be released safely).
 *
 * Used by the "Stripe Pay Link" quick action (pmsStripePayLink), by Flow (invocable action) and,
 * through createForVerifiedInvoice, by the customer portal (PMS_PortalController) and the public
 * booking site (PMS_PublicBookingController).
 */
public with sharing class PMS_StripeCheckout {
  /** Currencies Stripe takes in whole units (no öre / cents). */
  public static final Set<String> ZERO_DECIMAL = new Set<String>{
    'bif',
    'clp',
    'djf',
    'gnf',
    'jpy',
    'kmf',
    'krw',
    'mga',
    'pyg',
    'rwf',
    'ugx',
    'vnd',
    'vuv',
    'xaf',
    'xof',
    'xpf'
  };
  /** Stripe accepts an expiry between 30 minutes and 24 hours after creation. */
  public static final Integer MIN_EXPIRY_MINUTES = 30;
  public static final Integer MAX_EXPIRY_MINUTES = 1440;
  // Same invoice + balance + expiry inside one window returns the same Checkout Session (double click, two tabs).
  public static final Integer IDEMPOTENCY_WINDOW_MINUTES = 15;
  @TestVisible
  private static Long testNowMillis;

  public class Result {
    @AuraEnabled
    public String url;
    @AuraEnabled
    public Decimal amount;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public String invoiceNumber;
    @AuraEnabled
    public Datetime expiresAt;
    /** Stripe Checkout Session id (cs_...). Not exposed to the browser. */
    public String sessionId;
  }

  /** Optional settings for one Checkout session. */
  public class Options {
    /** Fixed Idempotency-Key (replaces the generated one), so a retried call returns the same session. */
    public String idempotencyKey;
    /** Sent as payment_intent_data[receipt_email] so Stripe emails the receipt. */
    public String receiptEmail;
    /** Return to the public booking page (success and cancel) instead of the Checkout Return URL. */
    public Boolean bookingSite;
  }

  @AuraEnabled
  public static Result createInvoiceLink(Id invoiceId) {
    try {
      Result r = createForInvoice(invoiceId);
      PMS_CheckoutSessions.flush();
      return r;
    } catch (Exception e) {
      AuraHandledException ex = new AuraHandledException(e.getMessage());
      ex.setMessage(e.getMessage());
      throw ex;
    }
  }

  @InvocableMethod(
    label='PMS: Create Stripe payment link'
    description='Creates a Stripe Checkout link for the open balance of each invoice. Returns the links in the same order.'
    category='PMS'
  )
  public static List<String> createLinks(List<Id> invoiceIds) {
    List<String> urls = new List<String>();
    try {
      for (Id invoiceId : invoiceIds) {
        urls.add(createForInvoice(invoiceId).url);
      }
    } finally {
      PMS_CheckoutSessions.flush(); // after the last callout, one job for all sessions
    }
    return urls;
  }

  public static Result createForInvoice(Id invoiceId) {
    List<PMS_Invoice__c> invs = [
      SELECT Id, Name, Balance__c, Currency_Code__c, Status__c
      FROM PMS_Invoice__c
      WHERE Id = :invoiceId
      WITH USER_MODE
      LIMIT 1
    ];
    return checkAndCreate(invs, null, null);
  }

  /**
   * For callers that have already confirmed the invoice belongs to the current user, such as the
   * customer portal, where external users have no record access of their own. The read skips
   * sharing (WITH SYSTEM_MODE alone would still apply this class's "with sharing").
   */
  public static Result createForVerifiedInvoice(Id invoiceId) {
    return createForVerifiedInvoice(invoiceId, null);
  }

  /** As above, with the Checkout page expiring after the given minutes (30 to 1440). */
  public static Result createForVerifiedInvoice(
    Id invoiceId,
    Integer expiresInMinutes
  ) {
    return createForVerifiedInvoice(invoiceId, expiresInMinutes, null);
  }

  /** As above, with Options (fixed idempotency key, receipt email, booking-site return pages). */
  public static Result createForVerifiedInvoice(
    Id invoiceId,
    Integer expiresInMinutes,
    Options opts
  ) {
    return checkAndCreate(
      new VerifiedReader().invoice(invoiceId),
      expiresInMinutes,
      opts
    );
  }

  /** Reads one invoice ignoring sharing. Only for callers that already checked ownership. */
  private without sharing class VerifiedReader {
    List<PMS_Invoice__c> invoice(Id invoiceId) {
      return [
        SELECT Id, Name, Balance__c, Currency_Code__c, Status__c
        FROM PMS_Invoice__c
        WHERE Id = :invoiceId
        WITH SYSTEM_MODE
        LIMIT 1
      ];
    }
  }

  private static Result checkAndCreate(
    List<PMS_Invoice__c> invs,
    Integer expiresInMinutes,
    Options opts
  ) {
    if (invs.isEmpty()) {
      throw new PMS_Exception('Invoice not found');
    }
    PMS_Invoice__c inv = invs[0];
    if (
      inv.Status__c == 'Void' ||
      inv.Status__c == 'Credited' ||
      inv.Status__c == 'Draft'
    ) {
      throw new PMS_Exception(
        'Invoice ' +
          inv.Name +
          ' can\'t be paid while its status is ' +
          inv.Status__c +
          '.'
      );
    }
    if (inv.Balance__c == null || inv.Balance__c <= 0) {
      throw new PMS_Exception(
        'Invoice ' + inv.Name + ' has nothing left to pay.'
      );
    }
    return createSession(inv, expiresInMinutes, opts);
  }

  private static Result createSession(
    PMS_Invoice__c inv,
    Integer expiresInMinutes,
    Options opts
  ) {
    // Single funnel for every Checkout path (staff pay links, portal, public booking, dunning). New online
    // payments stop while the licence is suspended; payments already made are still recorded by the webhook.
    if (PMS_Entitlements.isLocked()) {
      throw new PMS_Exception('Online payments are temporarily unavailable.');
    }
    String cur = (String.isBlank(inv.Currency_Code__c)
        ? UserInfo.getDefaultCurrency()
        : inv.Currency_Code__c)
      .toLowerCase();
    Boolean onSite = opts != null && opts.bookingSite == true;
    String returnUrl = onSite
      ? PMS_CustomerNotifications.siteUrl(
          PMS_CustomerNotifications.BOOKING_SITE,
          PMS_CustomerNotifications.BOOKING_SITE_PATH
        )
      : returnUrl();
    String sep = returnUrl.contains('?') ? '&' : '?';
    Map<String, String> params = new Map<String, String>{
      'mode' => 'payment',
      'line_items[0][quantity]' => '1',
      'line_items[0][price_data][currency]' => cur,
      'line_items[0][price_data][unit_amount]' => String.valueOf(
        toMinor(inv.Balance__c, cur)
      ),
      'line_items[0][price_data][product_data][name]' => 'Invoice ' + inv.Name,
      'client_reference_id' => inv.Id,
      'metadata[invoiceNumber]' => inv.Name,
      'payment_intent_data[metadata][invoiceNumber]' => inv.Name,
      // {CHECKOUT_SESSION_ID} is filled in by Stripe. The page asks the server for the real outcome
      // (the URL alone proves nothing); cancel and expiry both land on pay=expired.
      'success_url' => returnUrl +
      sep +
      'status=paid&pay=success&s={CHECKOUT_SESSION_ID}',
      'cancel_url' => returnUrl +
      sep +
      'status=cancelled&pay=expired&s={CHECKOUT_SESSION_ID}'
    };
    if (opts != null && String.isNotBlank(opts.receiptEmail)) {
      params.put('payment_intent_data[receipt_email]', opts.receiptEmail);
    }
    Long windowMillis = IDEMPOTENCY_WINDOW_MINUTES * 60L * 1000L;
    Long nowMillis = testNowMillis == null
      ? Datetime.now().getTime()
      : testNowMillis;
    Long bucket = nowMillis / windowMillis;
    Integer minutes = 0;
    if (expiresInMinutes != null) {
      minutes = Math.max(
        MIN_EXPIRY_MINUTES,
        Math.min(MAX_EXPIRY_MINUTES, expiresInMinutes)
      );
      // Anchored to the window start so retries in the same window send identical parameters (Stripe
      // rejects a reused idempotency key with different parameters). The extra window keeps it >= 30 min
      // from now; the cap keeps it within Stripe's 24 hour maximum.
      Integer anchored = Math.min(
        MAX_EXPIRY_MINUTES,
        minutes + IDEMPOTENCY_WINDOW_MINUTES
      );
      params.put(
        'expires_at',
        String.valueOf(bucket * windowMillis / 1000 + anchored * 60)
      );
    }
    HttpRequest req = new HttpRequest();
    req.setEndpoint('callout:Stripe_API/v1/checkout/sessions');
    req.setMethod('POST');
    req.setHeader('Stripe-Version', PMS_StripeClient.API_VERSION);
    req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
    req.setHeader(
      'Idempotency-Key',
      opts != null && String.isNotBlank(opts.idempotencyKey)
        ? opts.idempotencyKey
        : idempotencyKey(inv.Id, toMinor(inv.Balance__c, cur), bucket, minutes)
    );
    req.setTimeout(20000);
    req.setBody(formEncode(params));
    HttpResponse res = new Http().send(req);

    Map<String, Object> body;
    try {
      body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    } catch (Exception e) {
      throw new PMS_Exception(
        'Stripe returned an unexpected response (HTTP ' +
          res.getStatusCode() +
          ').'
      );
    }
    if (res.getStatusCode() >= 300) {
      Map<String, Object> err = (Map<String, Object>) body.get('error');
      throw new PMS_Exception(
        'Stripe: ' +
        (err == null
          ? 'HTTP ' + res.getStatusCode()
          : String.valueOf(err.get('message')))
      );
    }
    PMS_CheckoutSessions.remember(inv.Id, (String) body.get('id'));
    Result r = new Result();
    r.sessionId = (String) body.get('id');
    r.url = (String) body.get('url');
    r.amount = inv.Balance__c;
    r.currencyCode = cur.toUpperCase();
    r.invoiceNumber = inv.Name;
    Object expires = body.get('expires_at');
    r.expiresAt = expires == null
      ? null
      : Datetime.newInstance(Long.valueOf(String.valueOf(expires)) * 1000);
    return r;
  }

  @TestVisible
  private static String idempotencyKey(
    Id invoiceId,
    Long balanceMinor,
    Long bucket,
    Integer expiryMinutes
  ) {
    return 'pms-co-' +
      invoiceId +
      '-' +
      balanceMinor +
      '-' +
      bucket +
      '-' +
      expiryMinutes;
  }

  private static String returnUrl() {
    PMS_Settings__c s = PMS_Settings__c.getOrgDefaults();
    String url = s == null ? null : s.Checkout_Return_URL__c;
    if (String.isBlank(url)) {
      throw new PMS_Exception(
        'Set Checkout Return URL in Setup > Custom Settings > PMS Settings first.'
      );
    }
    return url;
  }

  @TestVisible
  private static Long toMinor(Decimal amount, String currencyCode) {
    Decimal d = ZERO_DECIMAL.contains(currencyCode.toLowerCase())
      ? amount
      : amount * 100;
    return d.setScale(0, RoundingMode.HALF_UP).longValue();
  }

  private static String formEncode(Map<String, String> params) {
    List<String> parts = new List<String>();
    for (String k : params.keySet()) {
      parts.add(
        EncodingUtil.urlEncode(k, 'UTF-8') +
          '=' +
          EncodingUtil.urlEncode(params.get(k), 'UTF-8')
      );
    }
    return String.join(parts, '&');
  }
}
