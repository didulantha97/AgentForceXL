@isTest
private class PMS_StripeTest {
  private static final String SECRET = 'whsec_test_secret';

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.grantPmsAccess(
      new List<String>{ 'PMS_Core_Admin', 'PMS_Stripe_Access' }
    );
    insert new PMS_Settings__c(
      SetupOwnerId = UserInfo.getOrganizationId(),
      Webhook_Secret__c = SECRET,
      Checkout_Return_URL__c = 'https://example.com/pay/PMS_PaymentComplete'
    );
    Account a = PMS_ExperienceTestFactory.account('Stripe Customer');
    PMS_Invoice__c inv = new PMS_Invoice__c(
      Account__c = a.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today().addDays(14),
      Currency_Code__c = 'SEK',
      Status__c = 'Issued'
    );
    insert inv;
    insert new PMS_Charge__c(
      Invoice__c = inv.Id,
      Account__c = a.Id,
      Charge_Type__c = 'Other',
      Description__c = 'Test charge',
      Quantity__c = 1,
      Unit_Price__c = 1000,
      Tax_Rate__c = 0,
      Status__c = 'Invoiced'
    );
  }

  private static PMS_Invoice__c invoice() {
    return [
      SELECT Id, Name, Status__c, Amount_Paid__c, Balance__c
      FROM PMS_Invoice__c
      LIMIT 1
    ];
  }

  private static String checkoutEvent(
    String type,
    String pi,
    Integer amountMinor,
    String paymentStatus,
    String invoiceNumber
  ) {
    return JSON.serialize(
      new Map<String, Object>{
        'id' => 'evt_' + type,
        'type' => type,
        'created' => Datetime.now().getTime() / 1000,
        'data' => new Map<String, Object>{
          'object' => new Map<String, Object>{
            'id' => 'cs_test_1',
            'object' => 'checkout.session',
            'payment_intent' => pi,
            'amount_total' => amountMinor,
            'currency' => 'sek',
            'payment_status' => paymentStatus,
            'metadata' => new Map<String, Object>{
              'invoiceNumber' => invoiceNumber
            }
          }
        }
      }
    );
  }

  /** refund.created: the refund object carries its own id, amount, status and payment_intent. */
  private static String refundEvent(
    String reId,
    String pi,
    Integer minor,
    String status
  ) {
    return JSON.serialize(
      new Map<String, Object>{
        'id' => 'evt_' + reId,
        'type' => 'refund.created',
        'created' => Datetime.now().getTime() / 1000,
        'data' => new Map<String, Object>{
          'object' => new Map<String, Object>{
            'id' => reId,
            'object' => 'refund',
            'payment_intent' => pi,
            'amount' => minor,
            'currency' => 'sek',
            'status' => status
          }
        }
      }
    );
  }

  private static String refundEvent(String reId, String pi, Integer minor) {
    return refundEvent(reId, pi, minor, 'succeeded');
  }

  private static String signatureFor(String body) {
    String ts = String.valueOf(Datetime.now().getTime() / 1000);
    return 't=' + ts + ',v1=' + PMS_StripeWebhook.sign(ts + '.' + body, SECRET);
  }

  private static RestResponse post(String body, String signature) {
    RestRequest req = new RestRequest();
    req.requestURI = '/services/apexrest/pms/stripe';
    req.httpMethod = 'POST';
    req.requestBody = Blob.valueOf(body);
    if (signature != null) {
      req.headers.put('Stripe-Signature', signature);
    }
    RestContext.request = req;
    RestContext.response = new RestResponse();
    PMS_StripeWebhook.receive();
    return RestContext.response;
  }

  private static RestResponse postSigned(String body) {
    return post(body, signatureFor(body));
  }

  @isTest
  static void checkoutCompletedPaysInvoice() {
    PMS_Invoice__c inv = invoice();
    Test.startTest();
    RestResponse res = postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_1',
        100000,
        'paid',
        inv.Name
      )
    );
    Test.stopTest();

    Assert.areEqual(200, res.statusCode, res.responseBody.toString());
    PMS_Payment__c p = [
      SELECT Amount__c, Status__c, Invoice__c, Payment_Type__c, Method__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'pi_1'
    ];
    PMS_ExperienceTestFactory.num(1000, p.Amount__c, 'amount');
    Assert.areEqual('Succeeded', p.Status__c);
    Assert.areEqual(inv.Id, p.Invoice__c);
    Assert.areEqual('Payment', p.Payment_Type__c);
    Assert.areEqual('Paid', invoice().Status__c);
  }

  @isTest
  static void retriesDoNotDoubleCount() {
    PMS_Invoice__c inv = invoice();
    String body = checkoutEvent(
      'checkout.session.completed',
      'pi_2',
      50000,
      'paid',
      inv.Name
    );
    Test.startTest();
    postSigned(body);
    postSigned(body);
    Test.stopTest();
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_2']
    );
    PMS_ExperienceTestFactory.num(500, invoice().Amount_Paid__c, 'amount paid');
  }

  @isTest
  static void delayedPaymentPendingThenSucceeded() {
    PMS_Invoice__c inv = invoice();
    Test.startTest();
    postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_3',
        100000,
        'unpaid',
        inv.Name
      )
    );
    Assert.areEqual(
      'Pending',
      [SELECT Status__c FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_3']
      .Status__c
    );
    postSigned(
      checkoutEvent(
        'checkout.session.async_payment_succeeded',
        'pi_3',
        100000,
        'paid',
        inv.Name
      )
    );
    Test.stopTest();
    Assert.areEqual(
      'Succeeded',
      [SELECT Status__c FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_3']
      .Status__c
    );
  }

  @isTest
  static void lateFailureNeverUndoesSuccess() {
    PMS_Invoice__c inv = invoice();
    Test.startTest();
    postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_4',
        100000,
        'paid',
        inv.Name
      )
    );
    RestResponse res = postSigned(
      checkoutEvent(
        'checkout.session.async_payment_failed',
        'pi_4',
        100000,
        'unpaid',
        inv.Name
      )
    );
    Test.stopTest();
    Assert.areEqual(200, res.statusCode);
    Assert.areEqual(
      'Succeeded',
      [SELECT Status__c FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_4']
      .Status__c
    );
  }

  @isTest
  static void asyncFailureRecordsFailedPayment() {
    PMS_Invoice__c inv = invoice();
    Test.startTest();
    postSigned(
      checkoutEvent(
        'checkout.session.async_payment_failed',
        'pi_5',
        100000,
        'unpaid',
        inv.Name
      )
    );
    Test.stopTest();
    Assert.areEqual(
      'Failed',
      [SELECT Status__c FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_5']
      .Status__c
    );
    PMS_ExperienceTestFactory.num(0, invoice().Amount_Paid__c, 'amount paid');
  }

  @isTest
  static void refundsReduceAmountPaid() {
    PMS_Invoice__c inv = invoice();
    Test.startTest();
    postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_6',
        100000,
        'paid',
        inv.Name
      )
    );
    postSigned(refundEvent('re_6a', 'pi_6', 30000));
    postSigned(refundEvent('re_6b', 'pi_6', 10000)); // a second partial refund is its own refund
    postSigned(refundEvent('re_6b', 'pi_6', 10000)); // redelivery: recorded once
    Test.stopTest();
    List<PMS_Payment__c> rs = [
      SELECT Amount__c, Payment_Type__c, Invoice__c
      FROM PMS_Payment__c
      WHERE Payment_Type__c = 'Refund'
    ];
    Assert.areEqual(2, rs.size());
    PMS_ExperienceTestFactory.num(
      400,
      rs[0].Amount__c + rs[1].Amount__c,
      'refund amount'
    );
    Assert.areEqual('Refund', rs[0].Payment_Type__c);
    Assert.areEqual(inv.Id, rs[0].Invoice__c);
    PMS_ExperienceTestFactory.num(
      600,
      invoice().Amount_Paid__c,
      'amount paid after refund'
    );
  }

  @isTest
  static void refundForUnknownPaymentIsRejected() {
    Test.startTest();
    RestResponse res = postSigned(refundEvent('re_x', 'pi_unknown', 1000));
    Test.stopTest();
    Assert.areEqual(400, res.statusCode);
  }

  @isTest
  static void unknownInvoiceIsRejected() {
    Test.startTest();
    RestResponse res = postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_7',
        1000,
        'paid',
        'INV-NOPE'
      )
    );
    Test.stopTest();
    Assert.areEqual(400, res.statusCode);
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Payment__c]);
  }

  @isTest
  static void otherEventsAreIgnored() {
    String body = JSON.serialize(
      new Map<String, Object>{
        'type' => 'customer.created',
        'data' => new Map<String, Object>{
          'object' => new Map<String, Object>{ 'id' => 'cus_1' }
        }
      }
    );
    Test.startTest();
    RestResponse res = postSigned(body);
    Test.stopTest();
    Assert.areEqual(200, res.statusCode);
    Assert.isTrue(res.responseBody.toString().contains('ignored'));
  }

  @isTest
  static void badSignaturesAreRejected() {
    PMS_Invoice__c inv = invoice();
    String body = checkoutEvent(
      'checkout.session.completed',
      'pi_8',
      1000,
      'paid',
      inv.Name
    );
    Test.startTest();
    Assert.areEqual(401, post(body, null).statusCode, 'missing header');
    Assert.areEqual(
      401,
      post(body, 't=123,v1=deadbeef').statusCode,
      'wrong signature'
    );
    Assert.areEqual(
      401,
      post(body + ' ', signatureFor(body)).statusCode,
      'tampered body'
    );
    Assert.areEqual(401, post(body, 'garbage').statusCode, 'malformed header');
    Test.stopTest();
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Payment__c]);
  }

  @isTest
  static void staleTimestampsAreRejected() {
    PMS_Invoice__c inv = invoice();
    String body = checkoutEvent(
      'checkout.session.completed',
      'pi_9',
      1000,
      'paid',
      inv.Name
    );
    String signature = signatureFor(body);
    PMS_StripeWebhook.clockOverride =
      Datetime.now().getTime() / 1000 +
      PMS_StripeWebhook.TOLERANCE_SECONDS +
      60;
    Test.startTest();
    Assert.areEqual(401, post(body, signature).statusCode);
    Test.stopTest();
  }

  @isTest
  static void amountConversion() {
    PMS_ExperienceTestFactory.num(
      12.34,
      PMS_StripeWebhook.toMajor(1234, 'sek'),
      'sek'
    );
    PMS_ExperienceTestFactory.num(
      1234,
      PMS_StripeWebhook.toMajor(1234, 'JPY'),
      'jpy'
    );
    Assert.isNull(PMS_StripeWebhook.toMajor(null, 'sek'));
    Assert.areEqual(1235L, PMS_StripeCheckout.toMinor(12.345, 'sek'));
    Assert.areEqual(500L, PMS_StripeCheckout.toMinor(500, 'jpy'));
  }

  // ---------------------------------------------------------------- refund event order

  private static void creditNoteFor(Id invoiceId) {
    Boolean was = PMS_CreditNoteService.systemMode;
    PMS_CreditNoteService.systemMode = true;
    try {
      PMS_CreditNoteService.issue(invoiceId, null, 'test credit');
    } finally {
      PMS_CreditNoteService.systemMode = was;
    }
  }

  private static void payInvoice(PMS_Invoice__c inv, String pi) {
    postSigned(
      checkoutEvent('checkout.session.completed', pi, 100000, 'paid', inv.Name)
    );
  }

  @isTest
  static void failedRefundArrivingBeforeCreatedIsNeverRecordedAsMoneyPaid() {
    PMS_Invoice__c inv = invoice();
    payInvoice(inv, 'pi_o1');
    Test.startTest();
    postSigned(refundEvent('re_o1', 'pi_o1', 30000, 'failed')); // refund.updated(failed) first
    postSigned(refundEvent('re_o1', 'pi_o1', 30000, 'pending')); // then the stale refund.created
    postSigned(refundEvent('re_o1', 'pi_o1', 30000, 'succeeded')); // and even a stray succeeded one
    Test.stopTest();
    List<PMS_Payment__c> rs = [
      SELECT Status__c, Gateway_Reference__c
      FROM PMS_Payment__c
      WHERE Payment_Type__c = 'Refund'
    ];
    Assert.areEqual(1, rs.size(), 'one row for the refund');
    Assert.areEqual('Failed', rs[0].Status__c);
    Assert.areEqual('refund:re_o1', rs[0].Gateway_Reference__c);
    PMS_ExperienceTestFactory.num(
      0,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Payment_Type__c = 'Refund' AND Status__c != 'Failed'
      ],
      'no live refund'
    );
    PMS_ExperienceTestFactory.num(
      1000,
      invoice().Amount_Paid__c,
      'amount paid is untouched'
    );
  }

  @isTest
  static void failedRefundArrivingAfterCreatedReversesIt() {
    PMS_Invoice__c inv = invoice();
    payInvoice(inv, 'pi_o2');
    Test.startTest();
    postSigned(refundEvent('re_o2', 'pi_o2', 30000, 'pending'));
    postSigned(refundEvent('re_o2', 'pi_o2', 30000, 'failed'));
    Test.stopTest();
    List<PMS_Payment__c> rs = [
      SELECT Status__c
      FROM PMS_Payment__c
      WHERE Payment_Type__c = 'Refund'
    ];
    Assert.areEqual(1, rs.size());
    Assert.areEqual('Failed', rs[0].Status__c);
    PMS_ExperienceTestFactory.num(
      1000,
      invoice().Amount_Paid__c,
      'amount paid is untouched'
    );
  }

  // ---------------------------------------------------------------- dead invoices

  @isTest
  static void paymentOnAFullyCreditedInvoiceIsRefundDueNotAppliedToIt() {
    PMS_Invoice__c inv = invoice();
    creditNoteFor(inv.Id); // settles the invoice to Paid, never Credited
    Test.startTest();
    payInvoice(inv, 'pi_dead1');
    Test.stopTest();
    PMS_Payment__c p = [
      SELECT Payment_Type__c, Invoice__c, Status__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'pi_dead1'
    ];
    Assert.areEqual('Refund Due', p.Payment_Type__c);
    Assert.isNull(p.Invoice__c, 'not applied to the credited invoice');
    Assert.areEqual('Succeeded', p.Status__c);
  }

  @isTest
  static void paymentOnAPartlyCreditedInvoiceIsStillAPayment() {
    PMS_Invoice__c inv = invoice();
    PMS_Invoice__c full = [
      SELECT Total__c
      FROM PMS_Invoice__c
      WHERE Id = :inv.Id
    ];
    Boolean was = PMS_CreditNoteService.systemMode;
    PMS_CreditNoteService.systemMode = true;
    try {
      PMS_CreditNoteService.issueAmount(inv.Id, full.Total__c / 4, 'partial');
    } finally {
      PMS_CreditNoteService.systemMode = was;
    }
    Test.startTest();
    payInvoice(inv, 'pi_part1');
    Test.stopTest();
    Assert.areNotEqual(
      'Refund Due',
      [
        SELECT Payment_Type__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'pi_part1'
      ]
      .Payment_Type__c
    );
  }

  @isTest
  static void paymentOnAnInvoiceOfACancelledBookingOfAnyChannelIsRefundDue() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(1);
    Date arrive = PMS_ExperienceTestFactory.futureMonday();
    PMS_Booking__c b = new PMS_Booking__c(
      RecordTypeId = PMS_ModuleConfig.bookingRecordTypeId('Hotel'),
      Site__c = h.site.Id,
      Space__c = h.rooms[0].Id,
      Account__c = h.guestAccount.Id,
      Primary_Contact__c = h.guest.Id,
      Start__c = PMS_DateUtil.toDatetime(
        arrive,
        Time.newInstance(15, 0, 0, 0),
        'Europe/Stockholm'
      ),
      End__c = PMS_DateUtil.toDatetime(
        arrive.addDays(1),
        Time.newInstance(11, 0, 0, 0),
        'Europe/Stockholm'
      ),
      Status__c = 'Confirmed'
    );
    insert b;
    PMS_Invoice__c inv = invoice();
    update new PMS_Invoice__c(Id = inv.Id, Booking__c = b.Id);
    update new PMS_Booking__c(Id = b.Id, Status__c = 'Cancelled');
    Test.startTest();
    payInvoice(inv, 'pi_dead2');
    Test.stopTest();
    PMS_Payment__c p = [
      SELECT Payment_Type__c, Invoice__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'pi_dead2'
    ];
    Assert.areEqual('Refund Due', p.Payment_Type__c);
    Assert.isNull(p.Invoice__c);
    PMS_Booking__c after = [
      SELECT Status__c, Refund_Status__c, Refund_Due__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Cancelled', after.Status__c);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(1000, after.Refund_Due__c, 'refund due');
  }

  @isTest
  static void creditNoteExpiresTheOpenCheckoutSessionsOfItsInvoice() {
    PMS_Invoice__c inv = invoice();
    update new PMS_Invoice__c(
      Id = inv.Id,
      Checkout_Session_Ids__c = 'cs_x1,cs_x2'
    );
    StripeMock mock = new StripeMock(200, '{"id":"cs_x1","status":"expired"}');
    Test.setMock(HttpCalloutMock.class, mock);
    Test.startTest();
    creditNoteFor(inv.Id);
    Test.stopTest();
    String all = String.join(mock.endpoints, ' ');
    Assert.isTrue(all.contains('/v1/checkout/sessions/cs_x1/expire'), all);
    Assert.isTrue(all.contains('/v1/checkout/sessions/cs_x2/expire'), all);
    Assert.isNull(
      [SELECT Checkout_Session_Ids__c FROM PMS_Invoice__c WHERE Id = :inv.Id]
      .Checkout_Session_Ids__c
    );
  }

  // ---------------------------------------------------------------- checkout links

  private class StripeMock implements HttpCalloutMock {
    Integer status;
    String body;
    HttpRequest last;
    List<String> endpoints = new List<String>();
    StripeMock(Integer status, String body) {
      this.status = status;
      this.body = body;
    }
    public HttpResponse respond(HttpRequest req) {
      last = req;
      endpoints.add(req.getEndpoint());
      HttpResponse res = new HttpResponse();
      res.setStatusCode(status);
      res.setBody(body);
      return res;
    }
  }

  @isTest
  static void createsCheckoutLinkForBalance() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_Invoice__c inv = invoice();
      StripeMock mock = new StripeMock(
        200,
        '{"id":"cs_test_1","url":"https://checkout.stripe.com/c/pay/cs_test_1","expires_at":1893456000}'
      );
      Test.setMock(HttpCalloutMock.class, mock);
      Test.startTest();
      PMS_StripeCheckout.Result r = PMS_StripeCheckout.createInvoiceLink(
        inv.Id
      );
      Test.stopTest();
      Assert.areEqual('https://checkout.stripe.com/c/pay/cs_test_1', r.url);
      Assert.areEqual('SEK', r.currencyCode);
      Assert.isNotNull(r.expiresAt);
      Assert.areEqual(
        'callout:Stripe_API/v1/checkout/sessions',
        mock.last.getEndpoint()
      );
      String sent = EncodingUtil.urlDecode(mock.last.getBody(), 'UTF-8');
      Assert.isTrue(
        sent.contains('line_items[0][price_data][unit_amount]=100000'),
        sent
      );
      Assert.isTrue(sent.contains('metadata[invoiceNumber]=' + inv.Name), sent);
      Assert.isTrue(
        sent.contains(
          'payment_intent_data[metadata][invoiceNumber]=' + inv.Name
        ),
        sent
      );
      Assert.isTrue(sent.contains('status=paid'), sent);
    }
  }

  @isTest
  static void invocableReturnsLinks() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      Test.setMock(
        HttpCalloutMock.class,
        new StripeMock(200, '{"url":"https://checkout.stripe.com/c/pay/cs_2"}')
      );
      Test.startTest();
      List<String> urls = PMS_StripeCheckout.createLinks(
        new List<Id>{ invoice().Id }
      );
      Test.stopTest();
      Assert.areEqual('https://checkout.stripe.com/c/pay/cs_2', urls[0]);
    }
  }

  @isTest
  static void stripeErrorsAreReadable() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      Test.setMock(
        HttpCalloutMock.class,
        new StripeMock(400, '{"error":{"message":"Invalid API Key provided"}}')
      );
      Test.startTest();
      try {
        PMS_StripeCheckout.createInvoiceLink(invoice().Id);
        Assert.fail('expected an error');
      } catch (AuraHandledException e) {
        Assert.isTrue(
          e.getMessage().contains('Invalid API Key'),
          e.getMessage()
        );
      }
      Test.stopTest();
    }
  }

  @isTest
  static void nonJsonResponseIsReadable() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      Test.setMock(
        HttpCalloutMock.class,
        new StripeMock(502, '<html>Bad gateway</html>')
      );
      Test.startTest();
      try {
        PMS_StripeCheckout.createForInvoice(invoice().Id);
        Assert.fail('expected an error');
      } catch (PMS_Exception e) {
        Assert.isTrue(e.getMessage().contains('502'), e.getMessage());
      }
      Test.stopTest();
    }
  }

  @isTest
  static void paidInvoiceCannotGetALink() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_Invoice__c inv = invoice();
      postSigned(
        checkoutEvent(
          'checkout.session.completed',
          'pi_10',
          100000,
          'paid',
          inv.Name
        )
      );
      Test.startTest();
      try {
        PMS_StripeCheckout.createForInvoice(inv.Id);
        Assert.fail('expected an error');
      } catch (PMS_Exception e) {
        Assert.isTrue(
          e.getMessage().contains('nothing left to pay'),
          e.getMessage()
        );
      }
      Test.stopTest();
    }
  }

  @isTest
  static void missingReturnUrlIsExplained() {
    // runAs reloads the PMS permission sets granted in setup, so USER_MODE queries see every field.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_Settings__c s = PMS_Settings__c.getOrgDefaults();
      s.Checkout_Return_URL__c = null;
      update s;
      Test.startTest();
      try {
        PMS_StripeCheckout.createForInvoice(invoice().Id);
        Assert.fail('expected an error');
      } catch (PMS_Exception e) {
        Assert.isTrue(
          e.getMessage().contains('Checkout Return URL'),
          e.getMessage()
        );
      }
      Test.stopTest();
    }
  }

  // ---------------------------------------------------------------- licence suspended

  @isTest
  static void suspendedLicenceStillRecordsConfirmedPaymentAndRefund() {
    PMS_Invoice__c inv = invoice();
    PMS_Entitlements.forceStateForTest(PMS_Entitlements.SUSPENDED);
    Test.startTest();
    RestResponse bad = post(
      checkoutEvent(
        'checkout.session.completed',
        'pi_s0',
        100000,
        'paid',
        inv.Name
      ),
      'bad'
    );
    Assert.areEqual(401, bad.statusCode, 'unsigned calls stay rejected');
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM PMS_Payment__c WHERE Gateway_Reference__c = 'pi_s0']
    );
    RestResponse res = postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_s1',
        100000,
        'paid',
        inv.Name
      )
    );
    Assert.areEqual(200, res.statusCode, res.responseBody.toString());
    PMS_Payment__c p = [
      SELECT Status__c, Invoice__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'pi_s1'
    ];
    Assert.areEqual('Succeeded', p.Status__c);
    Assert.areEqual(inv.Id, p.Invoice__c);
    Assert.areEqual('Paid', invoice().Status__c, 'invoice is settled');
    postSigned(refundEvent('re_s1', 'pi_s1', 30000));
    Test.stopTest();
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'refund:re_s1'
      ],
      'refund recorded'
    );
    // the exemption is scoped: other writes in the same transaction are locked again
    Database.SaveResult blocked = Database.insert(
      new PMS_Payment__c(
        Gateway_Reference__c = 'manual-1',
        Amount__c = 1,
        Account__c = [SELECT Account__c FROM PMS_Invoice__c LIMIT 1]
        .Account__c
      ),
      false
    );
    Assert.isFalse(blocked.isSuccess());
    Assert.isTrue(
      blocked.getErrors()[0].getMessage().contains('licence'),
      blocked.getErrors()[0].getMessage()
    );
  }

  @isTest
  static void suspendedLicenceResetsTheExemptionEvenWhenTheEventFails() {
    PMS_Entitlements.forceStateForTest(PMS_Entitlements.SUSPENDED);
    Test.startTest();
    RestResponse res = postSigned(
      checkoutEvent(
        'checkout.session.completed',
        'pi_s2',
        100000,
        'paid',
        'INV-DOES-NOT-EXIST'
      )
    );
    Test.stopTest();
    Assert.areEqual(400, res.statusCode);
    Database.SaveResult blocked = Database.insert(
      new PMS_Payment__c(
        Gateway_Reference__c = 'manual-2',
        Amount__c = 1,
        Account__c = [SELECT Account__c FROM PMS_Invoice__c LIMIT 1]
        .Account__c
      ),
      false
    );
    Assert.isFalse(blocked.isSuccess(), 'exemption was reset in finally');
  }

  @isTest
  static void suspendedLicenceRefusesNewCheckoutSessions() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_Invoice__c inv = invoice();
      StripeMock mock = new StripeMock(200, '{"url":"https://x"}');
      Test.setMock(HttpCalloutMock.class, mock);
      PMS_Entitlements.forceStateForTest(PMS_Entitlements.SUSPENDED);
      Test.startTest();
      try {
        PMS_StripeCheckout.createInvoiceLink(inv.Id);
        Assert.fail('staff link must be refused');
      } catch (AuraHandledException e) {
        Assert.areEqual(
          'Online payments are temporarily unavailable.',
          e.getMessage()
        );
      }
      try {
        PMS_StripeCheckout.createForVerifiedInvoice(inv.Id); // portal and public booking
        Assert.fail('portal link must be refused');
      } catch (PMS_Exception e) {
        Assert.areEqual(
          'Online payments are temporarily unavailable.',
          e.getMessage()
        );
      }
      try {
        new PMS_StripePayLinkProvider()
          .call(
            'createInvoiceLink',
            new Map<String, Object>{ 'invoiceId' => inv.Id }
          );
        Assert.fail('Core pay link service must be refused');
      } catch (PMS_Exception e) {
        Assert.isTrue(e.getMessage().contains('temporarily unavailable'));
      }
      Test.stopTest();
      Assert.isNull(mock.last, 'no callout reached Stripe');
    }
  }

  @isTest
  static void sendsStableIdempotencyKeyWithinWindow() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_Invoice__c inv = invoice();
      StripeMock mock = new StripeMock(
        200,
        '{"id":"cs_test_1","url":"https://checkout.stripe.com/c/pay/cs_test_1","expires_at":1893456000}'
      );
      Test.setMock(HttpCalloutMock.class, mock);
      Long window = PMS_StripeCheckout.IDEMPOTENCY_WINDOW_MINUTES * 60L * 1000L;
      Long start = (1893456000000L / window) * window;
      Test.startTest();
      PMS_StripeCheckout.testNowMillis = start + 1000;
      PMS_StripeCheckout.createForInvoice(inv.Id);
      String first = mock.last.getHeader('Idempotency-Key');
      String firstBody = mock.last.getBody();
      PMS_StripeCheckout.testNowMillis = start + window - 1000;
      PMS_StripeCheckout.createForInvoice(inv.Id);
      String second = mock.last.getHeader('Idempotency-Key');
      String secondBody = mock.last.getBody();
      PMS_StripeCheckout.testNowMillis = start + window + 1000;
      PMS_StripeCheckout.createForInvoice(inv.Id);
      String third = mock.last.getHeader('Idempotency-Key');
      Test.stopTest();
      Assert.isNotNull(first, 'Idempotency-Key header is set');
      Assert.isTrue(first.contains(String.valueOf(inv.Id)), first);
      Assert.isTrue(
        first.contains('-100000-'),
        'balance in minor units: ' + first
      );
      Assert.areEqual(first, second, 'same inputs in the same window');
      Assert.areNotEqual(first, third, 'a new window gets a new key');
      Assert.areEqual(
        firstBody,
        secondBody,
        'identical request body within the window'
      );
    }
  }

  @isTest
  static void idempotencyKeyChangesWithBalanceAndExpiry() {
    Id fake = '001000000000001AAA';
    String a = PMS_StripeCheckout.idempotencyKey(fake, 1000L, 5L, 0);
    Assert.areEqual(a, PMS_StripeCheckout.idempotencyKey(fake, 1000L, 5L, 0));
    Assert.areNotEqual(a, PMS_StripeCheckout.idempotencyKey(fake, 900L, 5L, 0));
    Assert.areNotEqual(
      a,
      PMS_StripeCheckout.idempotencyKey(fake, 1000L, 5L, 60)
    );
  }
}
