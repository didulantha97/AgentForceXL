/**
 * Guest self-service: cancel (fee tiers, refunds through Stripe), change of dates, and access control.
 * Stripe is mocked; nothing here calls out.
 */
@isTest
private class PMS_BookingManageTest {
  private static final String KEY = 'k'.repeat(64);

  private class StripeMock implements HttpCalloutMock {
    public Boolean fail = false;
    public String failCode = 'refund_failed'; // a hard failure; charge_already_refunded is a no-op for the job
    public List<HttpRequest> calls = new List<HttpRequest>();
    public HttpResponse respond(HttpRequest req) {
      calls.add(req);
      HttpResponse res = new HttpResponse();
      res.setHeader('Content-Type', 'application/json');
      if (fail) {
        res.setStatusCode(402);
        res.setBody(
          '{"error":{"message":"Refund could not be created","code":"' +
            failCode +
            '"}}'
        );
      } else {
        res.setStatusCode(200);
        res.setBody('{"id":"re_1","status":"succeeded"}');
      }
      return res;
    }
  }

  private static PMS_ExperienceTestFactory.Hotel hotel;

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.hotel(2);
  }

  private static PMS_Booking__c booking(Integer daysAhead, Integer nights) {
    hotel = hotel == null ? loadHotel() : hotel;
    PMS_Booking__c b = PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(
        hotel,
        Date.today().addDays(daysAhead),
        nights
      )
    );
    update new PMS_Booking__c(Id = b.Id, Web_Access_Key__c = KEY);
    return b;
  }

  private static PMS_ExperienceTestFactory.Hotel loadHotel() {
    PMS_ExperienceTestFactory.Hotel h = new PMS_ExperienceTestFactory.Hotel();
    h.site = [SELECT Id FROM PMS_Site__c LIMIT 1];
    h.doubleRoom = [SELECT Id FROM PMS_Space_Type__c LIMIT 1];
    h.plan = [SELECT Id FROM PMS_Rate_Plan__c LIMIT 1];
    h.guestAccount = [SELECT Id FROM Account WHERE Name = 'Guest Co' LIMIT 1];
    h.guest = [
      SELECT Id
      FROM Contact
      WHERE AccountId = :h.guestAccount.Id
      LIMIT 1
    ];
    return h;
  }

  private static PMS_Payment_Policy__c policy(
    Decimal freeHours,
    Boolean nonRefundable,
    Decimal changeHours
  ) {
    PMS_Payment_Policy__c p = new PMS_Payment_Policy__c(
      Name = 'Test',
      Active__c = true,
      Guarantee_Method__c = 'None',
      Free_Cancellation_Hours__c = freeHours,
      Late_Cancel_Basis__c = 'Fixed Amount',
      Late_Cancel_Value__c = 500,
      Fee_Tax_Rate__c = 0,
      Non_Refundable__c = nonRefundable,
      Free_Change_Hours__c = changeHours,
      Guest_Terms__c = 'Our terms.'
    );
    insert p;
    return p;
  }

  private static void sitePolicy(Id policyId) {
    update new PMS_Site__c(
      Id = [SELECT Id FROM PMS_Site__c LIMIT 1]
      .Id,
      Payment_Policy__c = policyId
    );
  }

  private static PMS_Payment__c pay(Id bookingId, Decimal amount, String ref) {
    Id acct = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :bookingId]
    .Account__c;
    PMS_Payment__c p = new PMS_Payment__c(
      Booking__c = bookingId,
      Account__c = acct,
      Amount__c = amount,
      Payment_Type__c = 'Deposit',
      Method__c = String.isNotBlank(ref) && ref.startsWith('pi_')
        ? 'Card'
        : 'Bank Transfer',
      Status__c = 'Succeeded',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = ref
    );
    insert p;
    return p;
  }

  private static StripeMock mock() {
    StripeMock m = new StripeMock();
    Test.setMock(HttpCalloutMock.class, m);
    return m;
  }

  private static PMS_Booking__c reload(Id id) {
    return [
      SELECT
        Status__c,
        Refund_Status__c,
        Refund_Due__c,
        Refund_Requested__c,
        Cancelled_At__c,
        Total_Amount__c,
        Start__c,
        End__c
      FROM PMS_Booking__c
      WHERE Id = :id
    ];
  }

  // ---------------------------------------------------------------- cancel

  @isTest
  static void freeCancellationRefundsEverythingThroughStripe() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    pay(b.Id, 1000, 'pi_test1');
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageService.quoteCancel(
      b.Id,
      KEY
    );
    Assert.areEqual(0, q.fee);
    Assert.areEqual(1000, q.refund);
    Assert.isFalse(q.refundManual);
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.cancel(
      b.Id,
      KEY,
      'Plans changed'
    );
    Test.stopTest();
    Assert.isTrue(r.success);
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Cancelled', after.Status__c);
    Assert.areEqual(
      'Pending',
      after.Refund_Status__c,
      'only the webhook marks Refunded'
    );
    Assert.areEqual(1000, after.Refund_Requested__c);
    Assert.isNotNull(after.Cancelled_At__c);
    Assert.areEqual(
      1,
      m.calls.size(),
      'the queued job makes the one refund call'
    );
    assertRefundKey(
      m.calls[0].getHeader('Idempotency-Key'),
      b.Id,
      null,
      null,
      'pi_test1',
      1000
    );
    Assert.isNotNull(
      [SELECT Refund_Pending_Since__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Refund_Pending_Since__c
    );
    Assert.isTrue(m.calls[0].getBody().contains('payment_intent=pi_test1'));
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Booking__c = :b.Id AND Charge_Type__c = 'Cancellation Fee'
      ]
    );
  }

  @isTest
  static void lateCancellationKeepsFeeFromDepositAndRefundsTheRest() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24 * 30, false, 24).Id); // free only up to 30 days before: late now
    pay(b.Id, 1000, 'pi_test1');
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageService.quoteCancel(
      b.Id,
      KEY
    );
    Assert.areEqual(500, q.fee);
    Assert.areEqual(500, q.refund);
    PMS_BookingManageService.cancel(b.Id, KEY, null);
    Test.stopTest();
    Assert.isTrue(m.calls[0].getBody().contains('amount=50000'));
    List<PMS_Charge__c> fee = [
      SELECT Id, Gross_Amount__c, Invoice__c
      FROM PMS_Charge__c
      WHERE Booking__c = :b.Id AND Charge_Type__c = 'Cancellation Fee'
    ];
    Assert.areEqual(1, fee.size());
    Assert.areEqual(500, fee[0].Gross_Amount__c);
    Assert.isNotNull(fee[0].Invoice__c);
  }

  @isTest
  static void nonRefundableChargesTheFullStay() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, true, 24).Id);
    pay(b.Id, 1000, 'pi_test1');
    mock();
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageService.quoteCancel(
      b.Id,
      KEY
    );
    Assert.areEqual(0, q.refund);
    Assert.isTrue(q.fee > 1000, 'full stay');
    Assert.isTrue(
      q.fee <= reload(b.Id).Total_Amount__c,
      'never more than the booking total'
    );
    Assert.areEqual(q.fee - 1000, q.owed);
    PMS_BookingManageService.cancel(b.Id, KEY, null);
    Test.stopTest();
    Assert.areEqual('Cancelled', reload(b.Id).Status__c);
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Booking__c = :b.Id AND Charge_Type__c = 'Cancellation Fee'
      ]
    );
  }

  @isTest
  static void ratePlanPolicyOverridesSitePolicy() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id); // free at the site
    PMS_Payment_Policy__c strict = policy(24 * 30, false, 24);
    strict.Late_Cancel_Value__c = 300;
    update strict;
    update new PMS_Rate_Plan__c(
      Id = [SELECT Rate_Plan__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Rate_Plan__c,
      Payment_Policy__c = strict.Id
    );
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageService.quoteCancel(
      b.Id,
      KEY
    );
    Test.stopTest();
    Assert.areEqual(300, q.fee);
  }

  @isTest
  static void cancelAfterArrivalIsBlocked() {
    PMS_Booking__c b = booking(10, 2);
    update new PMS_Booking__c(
      Id = b.Id,
      Start__c = Datetime.now().addHours(-3),
      End__c = Datetime.now().addDays(2)
    );
    Assert.isFalse(PMS_BookingManageService.quoteCancel(b.Id, KEY).allowed);
    try {
      PMS_BookingManageService.cancel(b.Id, KEY, null);
      Assert.fail('must be blocked');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains('started'));
    }
    Assert.areNotEqual('Cancelled', reload(b.Id).Status__c);
  }

  @isTest
  static void stripeFailureLeavesAManualRefundAndATask() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    pay(b.Id, 1000, 'pi_test1');
    StripeMock m = mock();
    m.fail = true;
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.cancel(
      b.Id,
      KEY,
      null
    );
    Test.stopTest();
    Assert.isTrue(r.success, 'the cancellation itself still happens');
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Cancelled', after.Status__c);
    Assert.areEqual('Manual', after.Refund_Status__c);
    Assert.areEqual(1000, after.Refund_Due__c);
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void paymentsOutsideStripeAreRefundedManually() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    pay(b.Id, 800, 'bank-1');
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageService.quoteCancel(
      b.Id,
      KEY
    );
    Assert.isTrue(q.refundManual);
    PMS_BookingManageService.cancel(b.Id, KEY, null);
    Test.stopTest();
    Assert.areEqual(0, m.calls.size());
    Assert.areEqual('Manual', reload(b.Id).Refund_Status__c);
    Assert.areEqual(800, reload(b.Id).Refund_Due__c);
  }

  @isTest
  static void splitCaptureIsRefundedWithOneStripeCall() {
    PMS_Booking__c b = booking(10, 2);
    pay(b.Id, 600, 'pi_split');
    pay(b.Id, 400, 'pi_split:2');
    StripeMock m = mock();
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Test.startTest();
    PMS_RefundService.Outcome o = PMS_RefundService.refund(
      full,
      pl,
      1000,
      'cancel'
    );
    Test.stopTest();
    Assert.areEqual(1, m.calls.size(), 'one refund per payment intent');
    String body = EncodingUtil.urlDecode(m.calls[0].getBody(), 'UTF-8');
    Assert.isTrue(body.contains('payment_intent=pi_split&'), body);
    Assert.isTrue(body.contains('amount=100000'), body);
    Assert.isTrue(
      m.calls[0].getHeader('Idempotency-Key').contains(':pi_split:')
    );
    Assert.areEqual(1000, o.sent);
    Assert.areEqual(0, o.manual);
  }

  @isTest
  static void refundDueIsPreservedAndNeverRefundedByPlan() {
    PMS_Booking__c b = booking(10, 2);
    PMS_Payment__c due = pay(b.Id, 300, 'pi_due');
    update new PMS_Payment__c(Id = due.Id, Payment_Type__c = 'Refund Due');
    pay(b.Id, 500, 'pay_bank'); // not Stripe
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Assert.areEqual(500, pl.netPaid);
    Assert.areEqual(0, pl.stripePayments.size());
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    full.Refund_Due__c = 300;
    PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    o.manual = 500;
    PMS_RefundService.applyTo(upd, full, pl, o);
    Assert.areEqual(800, upd.Refund_Due__c, 'added to the manual amount');
  }

  @isTest
  static void refundRetryUsesTheSameIdempotencyKey() {
    PMS_Booking__c b = booking(10, 2);
    pay(b.Id, 1000, 'pi_test1');
    StripeMock m = mock();
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Test.startTest();
    PMS_RefundService.refund(full, pl, 1000, 'cancel');
    PMS_RefundService.refund(full, pl, 1000, 'cancel');
    Test.stopTest();
    Assert.areEqual(2, m.calls.size());
    Assert.areEqual(
      m.calls[0].getHeader('Idempotency-Key'),
      m.calls[1].getHeader('Idempotency-Key')
    );
  }

  @isTest
  static void webhookConfirmsOnceAndNeverDoubleRecords() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    pay(b.Id, 1000, 'pi_test1');
    mock();
    Test.startTest();
    PMS_BookingManageService.cancel(b.Id, KEY, null);
    Test.stopTest();
    Assert.areEqual('Pending', reload(b.Id).Refund_Status__c);
    Map<String, Object> event = new Map<String, Object>{
      'type' => 'charge.refunded',
      'created' => 1893456000,
      'data' => new Map<String, Object>{
        'object' => new Map<String, Object>{
          'id' => 'ch_1',
          'payment_intent' => 'pi_test1',
          'amount_refunded' => 100000,
          'currency' => 'sek'
        }
      }
    };
    PMS_StripeWebhook.handle(event);
    PMS_StripeWebhook.handle(event); // Stripe retry
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ]
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
  }

  // ---------------------------------------------------------------- access

  @isTest
  static void forgedIdsAndWrongKeysReturnNothing() {
    PMS_Booking__c b = booking(10, 2);
    for (
      String key : new List<String>{
        null,
        '',
        'wrong',
        'K'.repeat(64),
        KEY.left(63)
      }
    ) {
      try {
        PMS_BookingManageService.view(b.Id, key);
        Assert.fail('key must be refused: ' + key);
      } catch (PMS_Exception e) {
        Assert.areEqual('Booking not found.', e.getMessage());
      }
    }
    try {
      PMS_BookingManageService.view(null, KEY);
      Assert.fail();
    } catch (PMS_Exception e) {
      Assert.areEqual('Booking not found.', e.getMessage());
    }
    try {
      PMS_BookingManageService.cancel(b.Id, 'wrong', null);
      Assert.fail();
    } catch (PMS_Exception e) {
      Assert.areEqual('Booking not found.', e.getMessage());
    }
    Assert.areEqual('Confirmed', reload(b.Id).Status__c);
  }

  @isTest
  static void portalUserMustOwnTheBooking() {
    PMS_Booking__c b = booking(10, 2);
    Account other = PMS_ExperienceTestFactory.account('Other Co');
    PMS_BookingManageService.testAccountId = other.Id;
    try {
      PMS_BookingManageService.view(b.Id, null);
      Assert.fail('another account must not see it');
    } catch (PMS_Exception e) {
      Assert.areEqual('Booking not found.', e.getMessage());
    }
    PMS_BookingManageService.testAccountId = hotelAccount();
    Assert.areEqual(b.Id, PMS_BookingManageService.view(b.Id, null).bookingId);
  }

  private static Id hotelAccount() {
    return [SELECT Id FROM Account WHERE Name = 'Guest Co' LIMIT 1].Id;
  }

  // ---------------------------------------------------------------- change dates

  @isTest
  static void changeIsRefusedWhenNoRoomIsFree() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    booking(30, 2);
    booking(30, 2); // both rooms taken on the new dates
    Test.startTest();
    PMS_BookingManageService.ChangeQuote q = PMS_BookingManageService.quoteChange(
      b.Id,
      KEY,
      Date.today().addDays(30),
      Date.today().addDays(32)
    );
    Test.stopTest();
    Assert.isFalse(q.allowed);
    try {
      PMS_BookingManageService.changeDates(
        b.Id,
        KEY,
        Date.today().addDays(30),
        Date.today().addDays(32)
      );
      Assert.fail('conflict');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().length() > 0);
    }
    Assert.areEqual('Confirmed', reload(b.Id).Status__c);
  }

  @isTest
  static void changeAfterTheFreeChangeWindowIsBlocked() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24 * 30).Id);
    PMS_BookingManageService.ChangeQuote q = PMS_BookingManageService.quoteChange(
      b.Id,
      KEY,
      Date.today().addDays(11),
      Date.today().addDays(13)
    );
    Assert.isFalse(q.allowed);
    Assert.isTrue(q.blockedReason.contains('hours before arrival'));
  }

  @isTest
  static void prepaidIncreaseBecomesAnInvoicedExtraCharge() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id); // nights are Posted: the stay is prepaid
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ChangeQuote q = PMS_BookingManageService.quoteChange(
      b.Id,
      KEY,
      s,
      s.addDays(3)
    );
    Assert.isTrue(q.allowed, 'blocked: ' + q.blockedReason);
    Assert.isTrue(q.additionalDue > 0);
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(3)
    );
    Test.stopTest();
    Assert.areEqual(q.additionalDue, r.additionalDue);
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE
          Booking__c = :b.Id
          AND Charge_Type__c = 'Extra'
          AND Invoice__c != NULL
      ]
    );
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Room_Night__c
        WHERE Reservation__c = :b.Id AND Status__c = 'Reserved'
      ],
      'audit must not charge the nights again'
    );
  }

  /** The scope is cn-<credit note> when the change credited an invoice, else rf-<moment it became Pending>. */
  private static String assertRefundKey(
    String key,
    Id bookingId,
    Date s,
    Date e,
    String pi,
    Decimal amount
  ) {
    Id cn = PMS_RefundService.latestCreditNote(bookingId);
    String prefix =
      'refund:' +
      bookingId +
      ':' +
      (cn != null ? 'cn-' + cn : 'rf-');
    String suffix = ':' + pi + ':' + String.valueOf((amount * 100).longValue());
    Assert.isTrue(key.startsWith(prefix), 'key prefix: ' + key);
    Assert.isTrue(key.endsWith(suffix), 'key suffix: ' + key);
    return key;
  }

  private static Integer refundJobs() {
    return [
      SELECT COUNT()
      FROM AsyncApexJob
      WHERE JobType = 'Queueable' AND ApexClass.Name = 'PMS_RefundJob'
    ];
  }

  /** Any Stripe status the test wants (the shared StripeMock only knows 200 and 402). */
  private class StatusMock implements HttpCalloutMock {
    public Integer status;
    public List<HttpRequest> calls = new List<HttpRequest>();
    public StatusMock(Integer status) {
      this.status = status;
    }
    public HttpResponse respond(HttpRequest req) {
      calls.add(req);
      HttpResponse res = new HttpResponse();
      res.setHeader('Content-Type', 'application/json');
      res.setStatusCode(status);
      res.setBody('{"error":{"message":"Stripe is down","code":"api_error"}}');
      return res;
    }
  }

  private class FillerJob implements Queueable {
    public void execute(QueueableContext ctx) {
    }
  }

  /** A prepaid 3-night stay at day 10 paid by card, ready to be shortened to 2 nights. */
  private static PMS_Booking__c prepaidStay(String ref, Decimal paid) {
    PMS_Booking__c b = booking(10, 3);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    pay(b.Id, paid, ref);
    return b;
  }

  @isTest
  static void prepaidDecreaseIsRefundedThroughStripe() {
    PMS_Booking__c b = prepaidStay('pi_test1', 3000);
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(2)
    );
    Assert.isTrue(r.refund > 0);
    Assert.areEqual('Pending', r.refundStatus);
    Assert.areEqual(
      0,
      m.calls.size(),
      'no callout inside the change transaction'
    );
    PMS_Booking__c mid = reload(b.Id);
    Assert.areEqual('Pending', mid.Refund_Status__c);
    PMS_ExperienceTestFactory.num(
      r.refund,
      mid.Refund_Requested__c,
      'requested'
    );
    Test.stopTest();
    Assert.areEqual(
      1,
      m.calls.size(),
      'the queued job makes the one refund call'
    );
    Assert.areEqual('POST', m.calls[0].getMethod());
    Assert.isTrue(
      m.calls[0].getEndpoint().endsWith('/v1/refunds'),
      m.calls[0].getEndpoint()
    );
    assertRefundKey(
      m.calls[0].getHeader('Idempotency-Key'),
      b.Id,
      s,
      s.addDays(2),
      'pi_test1',
      r.refund
    );
    Assert.areEqual(
      'Pending',
      reload(b.Id).Refund_Status__c,
      'the webhook confirms later'
    );
  }

  @isTest
  static void priceIncreaseQueuesNoRefundJobAndMakesNoCallout() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    pay(b.Id, 3000, 'pi_test1');
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(3)
    );
    Assert.areEqual(0, m.calls.size());
    Test.stopTest();
    Assert.areEqual('None', r.refundStatus);
    Assert.areEqual(0, m.calls.size());
    Assert.areEqual(0, refundJobs());
    Assert.areEqual(
      'None',
      reload(b.Id).Refund_Status__c,
      'picklist default; no refund started'
    );
  }

  @isTest
  static void mixedCardAndBankPaymentsSplitIntoAJobAndAManualPart() {
    PMS_Booking__c b = prepaidStay('pi_card', 1000);
    pay(b.Id, 1000, 'bank-1');
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(2)
    );
    Test.stopTest();
    Assert.isTrue(
      r.refund > 1000,
      'refund is larger than the card part: ' + r.refund
    );
    Assert.areEqual('Manual', r.refundStatus);
    Assert.areEqual(1, m.calls.size(), 'job queued only for the card amount');
    assertRefundKey(
      m.calls[0].getHeader('Idempotency-Key'),
      b.Id,
      s,
      s.addDays(2),
      'pi_card',
      1000
    );
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(
      'Manual',
      after.Refund_Status__c,
      'the manual part keeps the status'
    );
    PMS_ExperienceTestFactory.num(
      r.refund - 1000,
      after.Refund_Due__c,
      'bank part is due'
    );
    PMS_ExperienceTestFactory.num(
      1000,
      after.Refund_Requested__c,
      'card part requested'
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void noStripePaymentsMeansManualRefundAndNoJob() {
    PMS_Booking__c b = prepaidStay('bank-1', 3000);
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(2)
    );
    Test.stopTest();
    Assert.areEqual('Manual', r.refundStatus);
    Assert.areEqual(0, m.calls.size());
    Assert.areEqual(0, refundJobs());
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(r.refund, after.Refund_Due__c, 'due');
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void queueableLimitFallsBackToManualWithATask() {
    PMS_Booking__c b = prepaidStay('pi_test1', 3000);
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    for (Integer i = 0; i < Limits.getLimitQueueableJobs(); i++) {
      System.enqueueJob(new FillerJob()); // use up every queueable slot of this transaction
    }
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(2)
    );
    Test.stopTest();
    Assert.areEqual(
      0,
      m.calls.size(),
      'nothing could be queued, so nothing was sent'
    );
    Assert.areEqual(0, refundJobs());
    Assert.areEqual(
      'Manual',
      r.refundStatus,
      'the guest is not told it is being processed'
    );
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(
      r.refund,
      after.Refund_Due__c,
      'handed to staff'
    );
    PMS_ExperienceTestFactory.num(
      0,
      after.Refund_Requested__c == null ? 0 : after.Refund_Requested__c,
      'nothing in flight'
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  // ---------------------------------------------------------------- the refund job

  private static PMS_Booking__c pendingRefund(Decimal amount) {
    return pendingRefund(amount, 'pi_test1');
  }

  private static PMS_Booking__c pendingRefund(Decimal amount, String ref) {
    PMS_Booking__c b = booking(10, 2);
    pay(b.Id, 1000, ref);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Pending',
      Refund_Requested__c = amount
    );
    return b;
  }

  @isTest
  static void refundJobSuccessLeavesTheBookingPending() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual(1, m.calls.size());
    Assert.areEqual(
      'refund:' + b.Id + ':chg-x:pi_test1:10000',
      m.calls[0].getHeader('Idempotency-Key')
    );
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Pending', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(100, after.Refund_Requested__c, 'requested');
    Assert.isTrue(after.Refund_Due__c == null || after.Refund_Due__c == 0);
    Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void refundJobStripe4xxBecomesManualWithATask() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    m.fail = true; // 402
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual(1, m.calls.size());
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(100, after.Refund_Due__c, 'due');
    PMS_ExperienceTestFactory.num(
      0,
      after.Refund_Requested__c == null ? 0 : after.Refund_Requested__c,
      'reset to recorded'
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void refundJobStripe5xxStaysPendingForTheSweep() {
    PMS_Booking__c b = pendingRefund(100);
    StatusMock m = new StatusMock(500);
    Test.setMock(HttpCalloutMock.class, m);
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.isTrue(m.calls.size() >= 1);
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(
      'Pending',
      after.Refund_Status__c,
      'a transient outage is retried, not handed to staff'
    );
    PMS_ExperienceTestFactory.num(
      100,
      after.Refund_Requested__c,
      'still requested'
    );
    Assert.isTrue(after.Refund_Due__c == null || after.Refund_Due__c == 0);
    Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void refundJobReRunUsesTheSameKeyAndIsANoOpOnceRecorded() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual(
      2,
      m.calls.size(),
      'not yet recorded: both runs ask Stripe'
    );
    Assert.areEqual(
      m.calls[0].getHeader('Idempotency-Key'),
      m.calls[1].getHeader('Idempotency-Key'),
      'Stripe de-duplicates on the key'
    );
    // the charge.refunded webhook records the money
    PMS_StripeWebhook.handle(
      new Map<String, Object>{
        'type' => 'charge.refunded',
        'created' => 1893456000,
        'data' => new Map<String, Object>{
          'object' => new Map<String, Object>{
            'id' => 'ch_job',
            'payment_intent' => 'pi_test1',
            'amount_refunded' => 10000,
            'currency' => 'sek'
          }
        }
      }
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
    // a test may start testing only once: run the third job directly (it must return before any callout)
    new PMS_RefundJob(b.Id, 100, 'chg-x').execute(null);
    Assert.areEqual(
      2,
      m.calls.size(),
      'recorded refund: the third run does nothing'
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
  }

  @isTest
  static void refundJobAlreadyRefundedAtStripeIsANoOp() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    m.fail = true;
    m.failCode = 'charge_already_refunded';
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual(1, m.calls.size());
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(
      'Pending',
      after.Refund_Status__c,
      'left for the webhook to confirm'
    );
    PMS_ExperienceTestFactory.num(
      100,
      after.Refund_Requested__c,
      'still requested'
    );
    Assert.isTrue(after.Refund_Due__c == null || after.Refund_Due__c == 0);
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM Task WHERE WhatId = :b.Id],
      'no staff Task'
    );
  }

  @isTest
  static void refundJobAmountTooLargeGoesToStaff() {
    // Not documented as "already refunded": part of the money may still be owed, so staff check.
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    m.fail = true;
    m.failCode = 'amount_too_large';
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual('Manual', reload(b.Id).Refund_Status__c);
    List<Task> tasks = [SELECT Description FROM Task WHERE WhatId = :b.Id];
    Assert.areEqual(1, tasks.size());
    Assert.isTrue(
      tasks[0].Description.contains('Check Stripe first'),
      'staff are told to check Stripe: ' + tasks[0].Description
    );
  }

  @isTest
  static void refundJobRunsAndCallsStripeWhenQueuedByANonAdminUser() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    User u = new User(
      Alias = 'rjob',
      Email = 'refundjob@example.com',
      EmailEncodingKey = 'UTF-8',
      LastName = 'RefundJob',
      LanguageLocaleKey = 'en_US',
      LocaleSidKey = 'en_US',
      TimeZoneSidKey = 'Europe/Stockholm',
      ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1]
      .Id,
      Username = 'refundjob' + System.currentTimeMillis() + '@example.com.pms'
    );
    insert u;
    System.runAs(u) {
      Test.startTest();
      System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
      Test.stopTest();
    }
    Assert.areEqual(
      1,
      m.calls.size(),
      'the job must see the booking and payments without sharing'
    );
    Assert.areEqual('Pending', reload(b.Id).Refund_Status__c);
  }

  @isTest
  static void refundJobNeverDowngradesARefundedBooking() {
    PMS_Booking__c b = pendingRefund(100);
    StripeMock m = mock();
    // the webhook records the money and confirms before the job gets to write its result
    PMS_StripeWebhook.handle(
      new Map<String, Object>{
        'type' => 'charge.refunded',
        'created' => 1893456000,
        'data' => new Map<String, Object>{
          'object' => new Map<String, Object>{
            'id' => 'ch_job2',
            'payment_intent' => 'pi_test1',
            'amount_refunded' => 10000,
            'currency' => 'sek'
          }
        }
      }
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
    Test.startTest();
    System.enqueueJob(new PMS_RefundJob(b.Id, 100, 'chg-x'));
    Test.stopTest();
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
  }

  @isTest
  static void refundJobFailureHandlerFlagsManualOnceWithOneTask() {
    PMS_Booking__c b = pendingRefund(100);
    Test.startTest();
    PMS_RefundJob.failManual(b.Id, 100, 'chg-x', 'Too many DML rows.');
    PMS_RefundJob.failManual(b.Id, 100, 'chg-x', 'Too many DML rows.'); // finalizer retried: no second Task
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(100, after.Refund_Due__c, 'due');
    PMS_ExperienceTestFactory.num(
      0,
      after.Refund_Requested__c == null ? 0 : after.Refund_Requested__c,
      'reset to recorded'
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void refundJobFailureHandlerDoesNothingOnceRecorded() {
    PMS_Booking__c b = pendingRefund(100);
    update new PMS_Booking__c(Id = b.Id, Refund_Requested__c = 0);
    PMS_RefundJob.failManual(b.Id, 100, 'chg-x', 'boom');
    Assert.areEqual('Pending', reload(b.Id).Refund_Status__c);
    Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void cancelIsBlockedWhileARefundIsPending() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Pending',
      Refund_Requested__c = 100
    );
    StripeMock m = mock();
    try {
      PMS_BookingManageService.cancel(b.Id, KEY, 'change of plans');
      Assert.fail('cancel must wait for the refund');
    } catch (PMS_Exception ex) {
      Assert.isTrue(
        ex.getMessage()
          .contains('refund for this booking is still being processed'),
        ex.getMessage()
      );
    }
    Assert.areEqual(0, m.calls.size());
    Assert.areNotEqual('Cancelled', reload(b.Id).Status__c);
  }

  // ---------------------------------------------------------------- slot taken between quote and apply

  @isTest
  static void roomTakenBetweenQuoteAndApplyLeavesTheBookingAndRefundUntouched() {
    PMS_Booking__c b = prepaidStay('pi_test1', 3000);
    StripeMock m = mock();
    Date s = Date.today().addDays(9); // one night earlier: night 9 is new
    Date e = Date.today().addDays(12);
    PMS_Booking__c before = reload(b.Id);
    PMS_BookingManageService.ChangeQuote q = PMS_BookingManageService.quoteChange(
      b.Id,
      KEY,
      s,
      e
    );
    Assert.isTrue(q.allowed, 'quote is fine: ' + q.blockedReason);
    // someone else books night 9 in both rooms after the quote was shown
    booking(9, 1);
    booking(9, 1);
    // inventory is stale (a lagging channel push / concurrent transaction): only the room lock can catch it
    List<PMS_Inventory_Day__c> inv = [
      SELECT Id
      FROM PMS_Inventory_Day__c
      WHERE Room_Type__c = :hotel.doubleRoom.Id AND Inventory_Date__c = :s
    ];
    Assert.isFalse(inv.isEmpty());
    for (PMS_Inventory_Day__c d : inv) {
      d.Total_Rooms__c = 10;
    }
    update inv;
    Test.startTest();
    try {
      PMS_BookingManageService.changeDates(b.Id, KEY, s, e);
      Assert.fail('the room is gone');
    } catch (PMS_Exception ex) {
      Assert.areEqual(
        'That room is no longer free for your new dates. Your booking is unchanged.',
        ex.getMessage()
      );
    }
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(before.Start__c, after.Start__c);
    Assert.areEqual(before.End__c, after.End__c);
    Assert.areEqual(before.Refund_Status__c, after.Refund_Status__c);
    Assert.areEqual(before.Refund_Requested__c, after.Refund_Requested__c);
    Assert.areEqual(0, m.calls.size());
    Assert.areEqual(
      0,
      refundJobs(),
      'no refund job for a change that did not happen'
    );
  }

  // ---------------------------------------------------------------- credit notes (cancel and cheaper change)

  /** The booking's issued stay invoice. */
  private static PMS_Invoice__c stayInvoice(Id bookingId) {
    return [
      SELECT Id, Subtotal__c, Tax_Total__c, Total__c, Status__c
      FROM PMS_Invoice__c
      WHERE Booking__c = :bookingId AND Credit_Note_For__c = NULL
      ORDER BY CreatedDate
      LIMIT 1
    ];
  }

  /** A card payment of the whole invoice, attached to it, so the invoice is Paid. */
  private static void payInvoice(
    PMS_Booking__c b,
    PMS_Invoice__c inv,
    String ref
  ) {
    insert new PMS_Payment__c(
      Booking__c = b.Id,
      Invoice__c = inv.Id,
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Account__c,
      Amount__c = inv.Total__c,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Status__c = 'Succeeded',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = ref,
      Payment_Intent__c = ref
    );
  }

  private static Map<String, Object> refundEvent(
    String reId,
    String pi,
    Decimal amount,
    Id creditNoteId
  ) {
    Map<String, Object> md = new Map<String, Object>();
    if (creditNoteId != null) {
      md.put('credit_note_id', String.valueOf(creditNoteId));
    }
    return new Map<String, Object>{
      'type' => 'charge.refunded',
      'created' => 1893456000,
      'data' => new Map<String, Object>{
        'object' => new Map<String, Object>{
          'id' => 'ch_' + reId,
          'payment_intent' => pi,
          'amount_refunded' => (amount * 100).longValue(),
          'currency' => 'sek',
          'refunds' => new Map<String, Object>{
            'data' => new List<Object>{
              new Map<String, Object>{
                'id' => reId,
                'amount' => (amount * 100).longValue(),
                'status' => 'succeeded',
                'metadata' => md
              }
            }
          }
        }
      }
    };
  }

  @isTest
  static void cancelCreditsAPaidInvoiceAndRefundsThroughTheJob() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    PMS_Invoice__c inv = stayInvoice(b.Id);
    payInvoice(b, inv, 'pi_cn1');
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.cancel(
      b.Id,
      KEY,
      null
    );
    Assert.areEqual(
      0,
      m.calls.size(),
      'no Stripe call inside the cancel transaction'
    );
    Assert.areEqual('Pending', r.refundStatus);
    Test.stopTest();
    Id cnId = PMS_RefundService.latestCreditNote(b.Id);
    Assert.isNotNull(cnId, 'a credit note, not a zeroed invoice');
    PMS_Invoice__c after = stayInvoice(b.Id);
    PMS_ExperienceTestFactory.num(
      inv.Subtotal__c,
      after.Subtotal__c,
      'original untouched'
    );
    Assert.areNotEqual('Credited', after.Status__c);
    Assert.areEqual(1, m.calls.size());
    Assert.isTrue(
      EncodingUtil.urlDecode(m.calls[0].getBody(), 'UTF-8')
        .contains('metadata[credit_note_id]=' + cnId),
      m.calls[0].getBody()
    );
    Assert.areEqual(
      'refund:' +
        b.Id +
        ':cn-' +
        cnId +
        ':pi_cn1:' +
        (inv.Total__c * 100).longValue(),
      m.calls[0].getHeader('Idempotency-Key')
    );
    Assert.areEqual('Pending', reload(b.Id).Refund_Status__c);
    // the webhook books the refund on the credit note and the booking settles
    PMS_StripeWebhook.handle(
      refundEvent('re_cn1', 'pi_cn1', inv.Total__c, cnId)
    );
    PMS_Booking__c done = reload(b.Id);
    Assert.areEqual('Refunded', done.Refund_Status__c);
    PMS_Payment__c row = [
      SELECT Invoice__c, Amount__c, Payment_Intent__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'refund:re_cn1'
    ];
    Assert.areEqual(cnId, row.Invoice__c);
    Assert.areEqual('pi_cn1', row.Payment_Intent__c);
  }

  @isTest
  static void cancelOfAnUnpaidInvoiceAllocatesTheCreditAndRefundsNothing() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    PMS_Invoice__c inv = stayInvoice(b.Id);
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.cancel(
      b.Id,
      KEY,
      null
    );
    Test.stopTest();
    Assert.areEqual('None', r.refundStatus);
    Assert.areEqual(0, m.calls.size());
    Assert.areEqual(0, refundJobs());
    Assert.isNotNull(PMS_RefundService.latestCreditNote(b.Id));
    List<PMS_Payment__c> alloc = [
      SELECT Amount__c
      FROM PMS_Payment__c
      WHERE Invoice__c = :inv.Id AND Payment_Type__c = 'Credit Allocation'
    ];
    Assert.areEqual(1, alloc.size());
    PMS_ExperienceTestFactory.num(
      inv.Total__c,
      alloc[0].Amount__c,
      'credit settles the open invoice'
    );
    Assert.areEqual('None', reload(b.Id).Refund_Status__c);
  }

  @isTest
  static void lateCancelKeepsTheFeeAsANewChargeAndRefundsTheRest() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24 * 30, false, 24).Id); // late: fixed fee 500
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    PMS_Invoice__c inv = stayInvoice(b.Id);
    payInvoice(b, inv, 'pi_cn2');
    StripeMock m = mock();
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.cancel(
      b.Id,
      KEY,
      null
    );
    Test.stopTest();
    PMS_ExperienceTestFactory.num(
      inv.Total__c - 500,
      r.refund,
      'refund = paid - fee'
    );
    PMS_Charge__c fee = [
      SELECT Invoice__c, Gross_Amount__c
      FROM PMS_Charge__c
      WHERE Booking__c = :b.Id AND Charge_Type__c = 'Cancellation Fee'
    ];
    PMS_ExperienceTestFactory.num(500, fee.Gross_Amount__c, 'fee charge');
    PMS_Invoice__c feeInv = [
      SELECT Balance__c
      FROM PMS_Invoice__c
      WHERE Id = :fee.Invoice__c
    ];
    PMS_ExperienceTestFactory.num(
      0,
      feeInv.Balance__c,
      'the fee is covered by the credit the guest held'
    );
    Assert.areNotEqual('Credited', stayInvoice(b.Id).Status__c);
    Assert.areEqual(1, m.calls.size());
    Assert.isTrue(
      m.calls[0]
        .getBody()
        .contains('amount=' + ((inv.Total__c - 500) * 100).longValue()),
      m.calls[0].getBody()
    );
  }

  @isTest
  static void stripeOutageAfterCancelStaysPending() {
    PMS_Booking__c b = booking(10, 2);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    PMS_Invoice__c inv = stayInvoice(b.Id);
    payInvoice(b, inv, 'pi_cn3');
    StatusMock down = new StatusMock(503);
    Test.setMock(HttpCalloutMock.class, down);
    Test.startTest();
    PMS_BookingManageService.cancel(b.Id, KEY, null);
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Cancelled', after.Status__c);
    Assert.areEqual(
      'Pending',
      after.Refund_Status__c,
      'an outage is not handed to staff'
    );
    PMS_ExperienceTestFactory.num(
      inv.Total__c,
      after.Refund_Requested__c,
      'still requested'
    );
    Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
    Assert.isTrue(down.calls.size() >= 1);
  }

  @isTest
  static void sweepRetriesAPendingRefundWithTheScopeOfTheFirstAttempt() {
    PMS_Booking__c b = pendingRefund(100);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Pending_Since__c = Datetime.now().addMinutes(-45),
      Refund_Attempts__c = 1
    );
    Datetime since = [
      SELECT Refund_Pending_Since__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ]
    .Refund_Pending_Since__c;
    StripeMock m = mock();
    Test.startTest();
    System.enqueueJob(new PMS_RefundSweepJob());
    Test.stopTest();
    Assert.areEqual(1, m.calls.size());
    Assert.areEqual(
      'refund:' +
        b.Id +
        ':' +
        PMS_RefundService.scopeFor(null, since) +
        ':pi_test1:10000',
      m.calls[0].getHeader('Idempotency-Key')
    );
    PMS_Booking__c swept = [
      SELECT Refund_Status__c, Refund_Attempts__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Pending', swept.Refund_Status__c);
    Assert.areEqual(
      2,
      swept.Refund_Attempts__c,
      'the attempt is counted, the request is not reset'
    );
  }

  @isTest
  static void sweepSkipsRecentRefundsAndGoesManualAfterThreeAttempts() {
    PMS_Booking__c recent = pendingRefund(100, 'pi_recent');
    update new PMS_Booking__c(
      Id = recent.Id,
      Refund_Pending_Since__c = Datetime.now().addMinutes(-5)
    );
    PMS_Booking__c stuck = pendingRefund(250, 'pi_stuck');
    update new PMS_Booking__c(
      Id = stuck.Id,
      Refund_Pending_Since__c = Datetime.now().addMinutes(-120),
      Refund_Attempts__c = 3
    );
    StripeMock m = mock();
    Test.startTest();
    System.enqueueJob(new PMS_RefundSweepJob());
    Test.stopTest();
    Assert.areEqual(
      0,
      m.calls.size(),
      'no fourth attempt, and the recent one is left alone'
    );
    PMS_Booking__c r = reload(recent.Id);
    Assert.areEqual('Pending', r.Refund_Status__c);
    PMS_Booking__c s = reload(stuck.Id);
    Assert.areEqual('Manual', s.Refund_Status__c);
    PMS_ExperienceTestFactory.num(250, s.Refund_Due__c, 'due');
    PMS_ExperienceTestFactory.num(
      0,
      s.Refund_Requested__c == null ? 0 : s.Refund_Requested__c,
      'reset to recorded'
    );
    List<Task> tasks = [SELECT Description FROM Task WHERE WhatId = :stuck.Id];
    Assert.areEqual(1, tasks.size());
    Assert.isTrue(tasks[0].Description.contains('Check Stripe first'));
    Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :recent.Id]);
  }

  @isTest
  static void cheaperDateChangeCreditsAndRefundsAndTheBalanceIsZeroAfterTheWebhook() {
    PMS_Booking__c b = booking(10, 3);
    sitePolicy(policy(24, false, 24).Id);
    PMS_WebBookingHold.invoiceHotelStay(b.Id);
    PMS_Invoice__c inv = stayInvoice(b.Id);
    payInvoice(b, inv, 'pi_cn4');
    StripeMock m = mock();
    Date s = Date.today().addDays(10);
    Test.startTest();
    PMS_BookingManageService.ActionResult r = PMS_BookingManageService.changeDates(
      b.Id,
      KEY,
      s,
      s.addDays(2)
    );
    PMS_Booking__c mid = reload(b.Id);
    Assert.areEqual(
      'Pending',
      mid.Refund_Status__c,
      'set in the same transaction'
    );
    Assert.areEqual(0, m.calls.size());
    Test.stopTest();
    Id cnId = PMS_RefundService.latestCreditNote(b.Id);
    Assert.isNotNull(cnId);
    PMS_Invoice__c cn = [SELECT Total__c FROM PMS_Invoice__c WHERE Id = :cnId];
    PMS_ExperienceTestFactory.num(
      -r.refund,
      cn.Total__c,
      'credit = price difference'
    );
    Assert.areEqual(1, m.calls.size());
    Assert.isTrue(
      EncodingUtil.urlDecode(m.calls[0].getBody(), 'UTF-8')
        .contains('metadata[credit_note_id]=' + cnId)
    );
    PMS_StripeWebhook.handle(refundEvent('re_cn4', 'pi_cn4', r.refund, cnId));
    PMS_Booking__c done = [
      SELECT Refund_Status__c, Total_Amount__c, Amount_Paid__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Refunded', done.Refund_Status__c);
    Assert.isTrue(
      (done.Total_Amount__c - done.Amount_Paid__c).abs() <= 0.05,
      'balance ' + done.Total_Amount__c + ' vs paid ' + done.Amount_Paid__c
    );
  }
}
