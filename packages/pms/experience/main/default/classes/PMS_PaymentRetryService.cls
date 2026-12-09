/**
 * Lets a booking-site guest retry a payment that failed or whose Checkout page expired, while the booking is
 * still held.
 *
 *  issueRetry(paymentId)  - called by the Stripe webhook (checkout.session.expired, async_payment_failed). Mints a
 *                           one-time token, keeps only its SHA-256 hash on the payment and emails the guest the link
 *                           <booking site>/?retry=<token>. Nothing is issued once the hold has ended.
 *  retry(token)           - the guest opens the link. Locks the payment, checks the hold and the room, creates the
 *                           Stripe Checkout session FIRST (fixed idempotency key retry:<paymentId>), and only then
 *                           writes: the token is marked used and a Pending payment is inserted for the new session.
 *                           A failed callout therefore leaves the link usable, and a repeated call after a lost
 *                           response gets the same session back from Stripe.
 *  outcome(sessionId)     - success | declined | expired | pending, from the recorded payment (never the URL).
 *
 * Without sharing: the guest user has no record access, so this runs for them through PMS_PublicBookingController.
 * Guest-facing errors are deliberately generic, so a probe cannot tell an unknown token from a used or expired one.
 */
public without sharing class PMS_PaymentRetryService {
  /** Stripe's minimum Checkout session lifetime. */
  public static final Integer MIN_SESSION_MINUTES = 30;
  @TestVisible
  private static final String HOLD_TOO_SHORT = 'This booking is about to expire, so we cannot start a new payment. Please make a new booking.';
  public static final String INVALID_LINK = 'This payment link is no longer valid. Please contact us to complete your booking.';
  public static final String SLOT_TAKEN = 'Sorry, that booking could not be held any longer. Please book again.';
  // 32 random bytes, base64url without padding = 43 characters
  private static final Pattern TOKEN_SHAPE = Pattern.compile(
    '^[A-Za-z0-9_-]{43}$'
  );
  private static final Pattern SESSION_SHAPE = Pattern.compile(
    '^cs_[A-Za-z0-9_]{5,200}$'
  );

  // ------------------------------------------------------------------ issue (webhook)

  /**
   * Returns the raw token (also emailed to the guest), or null when no retry is possible: the payment is unknown,
   * already paid or already retried, the booking is no longer a held website booking, or its hold has ended.
   * Issuing again replaces the earlier token. DML only (no callout), so the webhook can call it after its own writes.
   */
  public static String issueRetry(Id paymentId) {
    if (paymentId == null) {
      return null;
    }
    List<PMS_Payment__c> ps = [
      SELECT
        Id,
        Status__c,
        Retry_Used_At__c,
        Booking__c,
        Booking__r.Status__c,
        Booking__r.Channel__c,
        Booking__r.CreatedDate
      FROM PMS_Payment__c
      WHERE Id = :paymentId
      LIMIT 1
      FOR UPDATE
    ];
    if (ps.isEmpty()) {
      return null;
    }
    PMS_Payment__c p = ps[0];
    if (
      p.Status__c == 'Succeeded' ||
      p.Retry_Used_At__c != null ||
      p.Booking__c == null ||
      p.Booking__r.Channel__c != PMS_WebBookingHold.CHANNEL ||
      p.Booking__r.Status__c != 'Tentative'
    ) {
      return null;
    }
    Datetime holdEnd = holdEnd(p.Booking__r.CreatedDate);
    if (holdEnd <= Datetime.now()) {
      return null;
    }
    String token = newToken();
    update new PMS_Payment__c(
      Id = p.Id,
      Retry_Token_Hash__c = hash(token),
      Retry_Expires_At__c = holdEnd
    );
    PMS_GuestNotifications.sendPaymentRetry(p.Booking__c, token, holdEnd);
    return token;
  }

  // ------------------------------------------------------------------ retry (guest)

  /** Returns the Stripe Checkout URL for a valid, unused, unexpired token. */
  public static String retry(String token) {
    if (String.isBlank(token) || !TOKEN_SHAPE.matcher(token).matches()) {
      throw new PMS_Exception(INVALID_LINK);
    }
    String tokenHash = hash(token);
    Datetime now = Datetime.now();
    Datetime holdStart = now.addMinutes(-PMS_WebBookingHold.HOLD_MINUTES);
    // Locks the payment for this transaction: a second tab waits, then sees the link used.
    List<PMS_Payment__c> ps = [
      SELECT Id, Retry_Used_At__c, Retry_Expires_At__c, Account__c, Booking__c
      FROM PMS_Payment__c
      WHERE Retry_Token_Hash__c = :tokenHash
      LIMIT 1
      FOR UPDATE
    ];
    if (
      ps.isEmpty() ||
      ps[0].Retry_Used_At__c != null ||
      ps[0].Retry_Expires_At__c == null ||
      ps[0].Retry_Expires_At__c <= now ||
      ps[0].Booking__c == null
    ) {
      throw new PMS_Exception(INVALID_LINK);
    }
    PMS_Payment__c p = ps[0];

    // Same protection as PMS_PublicBookingController.getPayLink: lock the held booking (not the room row, so no
    // shared inventory stays locked during the callout) and re-check its room with a plain read.
    List<PMS_Booking__c> bs = [
      SELECT
        Id,
        Space__c,
        Start__c,
        End__c,
        CreatedDate,
        Primary_Contact__r.Email
      FROM PMS_Booking__c
      WHERE
        Id = :p.Booking__c
        AND Channel__c = :PMS_WebBookingHold.CHANNEL
        AND Status__c = 'Tentative'
        AND CreatedDate >= :holdStart
      LIMIT 1
      FOR UPDATE
    ];
    if (bs.isEmpty()) {
      throw new PMS_Exception(INVALID_LINK);
    }
    PMS_Booking__c b = bs[0];
    // Stripe needs a session to live at least 30 minutes, and the hold must outlive the session: with less than
    // that left, no new payment can be offered safely (it could be paid after the room was released).
    Integer minutesLeft = ((holdEnd(b.CreatedDate).getTime() - now.getTime()) /
      60000)
      .intValue();
    if (minutesLeft < MIN_SESSION_MINUTES) {
      throw new PMS_Exception(HOLD_TOO_SHORT);
    }
    Integer expiryMinutes = Math.min(
      PMS_WebBookingHold.CHECKOUT_EXPIRY_MINUTES,
      minutesLeft
    ); // never beyond the hold
    if (
      b.Space__c != null &&
      !PMS_AvailabilityService.isSpaceAvailable(
        b.Space__c,
        b.Start__c,
        b.End__c,
        b.Id
      )
    ) {
      throw new PMS_SlotTakenException(SLOT_TAKEN);
    }
    List<PMS_Invoice__c> invs = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE
        Booking__c = :b.Id
        AND Balance__c > 0
        AND Status__c NOT IN ('Void', 'Credited', 'Draft', 'Paid')
      ORDER BY CreatedDate DESC
      LIMIT 1
    ];
    if (invs.isEmpty()) {
      throw new PMS_Exception(INVALID_LINK);
    }

    // 1. Stripe callout (no uncommitted DML before it). Same key for the same payment: a repeat gets the same session.
    PMS_StripeCheckout.Options o = new PMS_StripeCheckout.Options();
    o.idempotencyKey = 'retry:' + p.Id;
    o.receiptEmail = b.Primary_Contact__r?.Email;
    o.bookingSite = true;
    PMS_StripeCheckout.Result r;
    try {
      r = PMS_StripeCheckout.createForVerifiedInvoice(
        invs[0].Id,
        expiryMinutes,
        o
      );
    } catch (PMS_Exception e) {
      // Stripe and licence messages are not for guests; the link stays usable (nothing was written).
      System.debug(LoggingLevel.ERROR, 'Payment retry: ' + e.getMessage());
      throw new PMS_Exception(
        'We could not start the payment. Please try the link again in a moment.'
      );
    }

    // 2. Writes. Upsert on the session id, so a repeat of this step cannot add a second row.
    update new PMS_Payment__c(Id = p.Id, Retry_Used_At__c = now);
    upsert new PMS_Payment__c(
      Gateway_Reference__c = r.sessionId,
      Checkout_Session_Id__c = r.sessionId,
      Amount__c = r.amount,
      Account__c = p.Account__c,
      Invoice__c = invs[0].Id,
      Booking__c = b.Id,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Received_Date__c = Date.today(),
      Status__c = 'Pending'
    )
      Gateway_Reference__c;
    PMS_CheckoutSessions.flush(); // after the last callout
    return r.url;
  }

  // ------------------------------------------------------------------ outcome

  /**
   * success | declined | expired | pending for a Checkout session, from the payment recorded for it. A session that
   * matches none of our payment rows is "pending" without calling Stripe. If the session
   * has no final payment row yet, Stripe is asked for the session's payment intent and that payment is read, so the
   * answer still comes from our own record. Anything unknown is "pending".
   */
  public static String outcome(String sessionId) {
    if (
      String.isBlank(sessionId) || !SESSION_SHAPE.matcher(sessionId).matches()
    ) {
      return 'pending';
    }
    // Only a session that is one of ours (a Payment row recorded it) is ever looked up: no Stripe call, and no
    // answer, for any other cs_ id.
    List<PMS_Payment__c> own = [
      SELECT Id, Status__c
      FROM PMS_Payment__c
      WHERE
        Checkout_Session_Id__c = :sessionId
        OR Gateway_Reference__c = :sessionId
      ORDER BY CreatedDate DESC
      LIMIT 5
    ];
    if (own.isEmpty()) {
      return 'pending';
    }
    String found = 'pending';
    for (PMS_Payment__c p : own) {
      String o = toOutcome(p);
      if (o == 'success') {
        return o;
      }
      if (found == 'pending') {
        found = o;
      }
    }
    if (found != 'pending') {
      return found;
    }
    try {
      Map<String, Object> s = PMS_StripeClient.get(
        '/v1/checkout/sessions/' + sessionId,
        null
      );
      String pi = PMS_StripeClient.str(s, 'payment_intent');
      if (String.isNotBlank(pi)) {
        found = toOutcome(paymentFor(pi));
        if (found != 'pending') {
          return found;
        }
      }
      if (PMS_StripeClient.str(s, 'status') == 'expired') {
        return 'expired';
      }
    } catch (Exception e) {
      System.debug(
        LoggingLevel.WARN,
        'Payment outcome lookup: ' + e.getMessage()
      );
    }
    return 'pending';
  }

  private static PMS_Payment__c paymentFor(String reference) {
    List<PMS_Payment__c> ps = [
      SELECT Id, Status__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = :reference
      LIMIT 1
    ];
    return ps.isEmpty() ? null : ps[0];
  }

  @TestVisible
  private static String toOutcome(PMS_Payment__c p) {
    String s = p?.Status__c;
    if (s == 'Succeeded') {
      return 'success';
    }
    if (s == 'Failed') {
      return 'declined';
    }
    if (s == 'Expired') {
      return 'expired';
    }
    return 'pending';
  }

  // ------------------------------------------------------------------ helpers

  @TestVisible
  private static String newToken() {
    // 256 random bits, base64url without padding (43 characters).
    return EncodingUtil.base64Encode(Crypto.generateAesKey(256))
      .replace('+', '-')
      .replace('/', '_')
      .replace('=', '');
  }

  @TestVisible
  private static String hash(String token) {
    return EncodingUtil.convertToHex(
      Crypto.generateDigest('SHA-256', Blob.valueOf(token))
    );
  }

  private static Datetime holdEnd(Datetime bookingCreated) {
    return bookingCreated.addMinutes(PMS_WebBookingHold.HOLD_MINUTES);
  }
}
