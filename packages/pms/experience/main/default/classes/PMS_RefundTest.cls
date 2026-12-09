/**
 * PMS_RefundService (held-by per intent, manual refunds, flagManual) and the refund / checkout handling of
 * PMS_StripeWebhook (one row per Stripe refund id, credit note first, newest invoice first, retry hooks).
 * Stripe is mocked; nothing here calls out.
 */
@isTest
private class PMS_RefundTest {
  /** Fails any refund for the intents listed in failIntents with amount_too_large; everything else succeeds. */
  private class StripeMock implements HttpCalloutMock {
    public Set<String> failIntents = new Set<String>();
    public List<HttpRequest> calls = new List<HttpRequest>();
    public HttpResponse respond(HttpRequest req) {
      calls.add(req);
      HttpResponse res = new HttpResponse();
      res.setHeader('Content-Type', 'application/json');
      for (String pi : failIntents) {
        if (req.getBody().contains('payment_intent=' + pi + '&')) {
          res.setStatusCode(400);
          res.setBody(
            '{"error":{"message":"Refund amount too large","code":"amount_too_large"}}'
          );
          return res;
        }
      }
      res.setStatusCode(200);
      res.setBody('{"id":"re_ok","status":"succeeded"}');
      return res;
    }
  }

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.hotel(2);
  }

  private static PMS_Booking__c booking() {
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
    return PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(h, Date.today().addDays(10), 2)
    );
  }

  private static PMS_Payment__c pay(
    Id bookingId,
    Decimal amount,
    String ref,
    Date received,
    Id invoiceId
  ) {
    PMS_Payment__c p = new PMS_Payment__c(
      Booking__c = bookingId,
      Invoice__c = invoiceId,
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :bookingId]
      .Account__c,
      Amount__c = amount,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Status__c = 'Succeeded',
      Received_Date__c = received,
      Gateway_Reference__c = ref,
      Payment_Intent__c = ref.substringBefore(':')
    );
    insert p;
    return p;
  }

  private static PMS_Invoice__c invoice(PMS_Booking__c b) {
    PMS_Invoice__c inv = new PMS_Invoice__c(
      Booking__c = b.Id,
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Account__c,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today().addDays(14),
      Currency_Code__c = 'SEK',
      Status__c = 'Issued',
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0
    );
    insert inv;
    return inv;
  }

  private static Map<String, Object> refundEvent(
    String chargeId,
    String pi,
    List<Map<String, Object>> refunds,
    Decimal total
  ) {
    Map<String, Object> charge = new Map<String, Object>{
      'id' => chargeId,
      'payment_intent' => pi,
      'amount_refunded' => (total * 100).longValue(),
      'currency' => 'sek'
    };
    if (refunds != null) {
      charge.put('refunds', new Map<String, Object>{ 'data' => refunds });
    }
    return new Map<String, Object>{
      'type' => 'charge.refunded',
      'created' => 1893456000,
      'data' => new Map<String, Object>{ 'object' => charge }
    };
  }

  private static Map<String, Object> re(
    String id,
    Decimal amount,
    Id creditNote
  ) {
    Map<String, Object> md = new Map<String, Object>();
    if (creditNote != null) {
      md.put('credit_note_id', String.valueOf(creditNote));
    }
    return new Map<String, Object>{
      'id' => id,
      'amount' => (amount * 100).longValue(),
      'status' => 'succeeded',
      'metadata' => md
    };
  }

  private static PMS_Booking__c reload(Id id) {
    return [
      SELECT
        Refund_Status__c,
        Refund_Due__c,
        Refund_Requested__c,
        Amount_Paid__c
      FROM PMS_Booking__c
      WHERE Id = :id
    ];
  }

  // ---------------------------------------------------------------- held by per intent (L1)

  @isTest
  static void heldByIsCapturedMinusTheRefundsRecordedForThatIntent() {
    PMS_Booking__c b = booking();
    pay(b.Id, 600, 'pi_a', Date.today(), null);
    pay(b.Id, 400, 'pi_b', Date.today(), null);
    insert new PMS_Payment__c(
      Booking__c = b.Id,
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Account__c,
      Amount__c = 150,
      Payment_Type__c = 'Refund',
      Method__c = 'Card',
      Status__c = 'Succeeded',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = 'refund:re_prev',
      Payment_Intent__c = 'pi_a'
    );
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    PMS_ExperienceTestFactory.num(
      450,
      pl.heldBy.get('pi_a'),
      'pi_a holds 600 - 150'
    );
    PMS_ExperienceTestFactory.num(400, pl.heldBy.get('pi_b'), 'pi_b untouched');
    PMS_ExperienceTestFactory.num(850, pl.stripeAvailable, 'available');
  }

  @isTest
  static void amountTooLargeOnOneIntentMovesToTheNextIntent() {
    PMS_Booking__c b = booking();
    pay(b.Id, 600, 'pi_a', Date.today(), null); // newer: tried first
    pay(b.Id, 400, 'pi_b', Date.today().addDays(-1), null);
    StripeMock m = new StripeMock();
    m.failIntents.add('pi_a');
    Test.setMock(HttpCalloutMock.class, m);
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Test.startTest();
    PMS_RefundService.Outcome o = PMS_RefundService.refund(
      full,
      pl,
      300,
      'cancel'
    );
    Test.stopTest();
    Assert.areEqual(2, m.calls.size(), 'pi_a was refused, pi_b took it');
    Assert.isFalse(o.stripeFailed);
    PMS_ExperienceTestFactory.num(300, o.sent, 'sent');
    PMS_ExperienceTestFactory.num(0, o.manual, 'manual');
  }

  @isTest
  static void amountTooLargeEverywhereGoesToStaffWithACheckStripeNote() {
    PMS_Booking__c b = booking();
    pay(b.Id, 600, 'pi_a', Date.today(), null);
    StripeMock m = new StripeMock();
    m.failIntents.add('pi_a');
    Test.setMock(HttpCalloutMock.class, m);
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Test.startTest();
    PMS_RefundService.Outcome o = PMS_RefundService.refund(
      full,
      pl,
      300,
      'cancel'
    );
    Test.stopTest();
    Assert.isTrue(o.stripeFailed);
    Assert.isFalse(o.transient, 'a 4xx is final');
    PMS_ExperienceTestFactory.num(300, o.manual, 'manual');
    Assert.isTrue(PMS_RefundService.noteFor(o).contains('Check Stripe first'));
  }

  @isTest
  static void flagManualAddsToDueAndKeepsOneOpenTask() {
    PMS_Booking__c b = booking();
    PMS_Booking__c full = PMS_PolicyService.loadOne(b.Id);
    PMS_Booking__c upd = PMS_RefundService.flagManual(full, 100, 'first');
    update upd;
    full = PMS_PolicyService.loadOne(b.Id);
    PMS_RefundService.flagManual(full, 50, 'second');
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM Task WHERE WhatId = :b.Id],
      'the open Task is not duplicated'
    );
    PMS_ExperienceTestFactory.num(
      100,
      reload(b.Id).Refund_Due__c,
      'added once'
    );
    PMS_RefundService.saveTasks(
      new List<Task>{
        PMS_RefundService.manualTask(full, 10, 'x'),
        PMS_RefundService.manualTask(full, 10, 'y')
      }
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  // ---------------------------------------------------------------- manual refund by staff (H5)

  @isTest
  static void manualRefundNeedsThePermission() {
    PMS_Booking__c b = booking();
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Due__c = 300,
      Refund_Status__c = 'Manual'
    );
    PMS_RefundService.permissionOverride = false;
    try {
      PMS_RefundService.recordManualRefund(b.Id, 100, 'Cash', 'r1');
      Assert.fail('permission');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains('permission'), e.getMessage());
    } finally {
      PMS_RefundService.permissionOverride = null;
    }
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ]
    );
    PMS_ExperienceTestFactory.num(300, reload(b.Id).Refund_Due__c, 'unchanged');
  }

  @isTest
  static void manualCashRefundReducesDueAndSettlesAtZero() {
    PMS_Booking__c b = booking();
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Due__c = 300,
      Refund_Status__c = 'Manual'
    );
    PMS_RefundService.permissionOverride = true;
    try {
      PMS_RefundService.recordManualRefund(b.Id, 200, 'Cash', 'R-1');
      PMS_Booking__c mid = reload(b.Id);
      PMS_ExperienceTestFactory.num(100, mid.Refund_Due__c, 'due after 200');
      Assert.areEqual('Manual', mid.Refund_Status__c);
      PMS_Payment__c p = [
        SELECT Amount__c, Method__c, Payment_Type__c, Status__c
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ];
      Assert.areEqual('Cash', p.Method__c);
      Assert.areEqual('Succeeded', p.Status__c);
      try {
        PMS_RefundService.recordManualRefund(b.Id, 150, 'Cash', 'R-2');
        Assert.fail('more than due');
      } catch (PMS_Exception e) {
        Assert.isTrue(
          e.getMessage().contains('more than the refund still due'),
          e.getMessage()
        );
      }
      try {
        PMS_RefundService.recordManualRefund(b.Id, 50, 'Swish', null);
        Assert.fail('method');
      } catch (PMS_Exception e) {
        Assert.isTrue(
          e.getMessage().contains('Cash or Bank Transfer'),
          e.getMessage()
        );
      }
      PMS_RefundService.recordManualRefund(b.Id, 100, 'Bank Transfer', 'R-3');
    } finally {
      PMS_RefundService.permissionOverride = null;
    }
    PMS_Booking__c done = reload(b.Id);
    Assert.areEqual('Refunded', done.Refund_Status__c);
    Assert.isNull(done.Refund_Due__c);
    Assert.areEqual(
      2,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ]
    );
  }

  // ---------------------------------------------------------------- webhook: refunds (H4, M4)

  @isTest
  static void splitCaptureRefundIsOneRowAndADuplicateIsANoOp() {
    PMS_Booking__c b = booking();
    pay(b.Id, 600, 'pi_s', Date.today(), null);
    pay(b.Id, 400, 'pi_s:2', Date.today(), null);
    Map<String, Object> ev = refundEvent(
      'ch_s',
      'pi_s',
      new List<Map<String, Object>>{ re('re_s1', 700, null) },
      700
    );
    PMS_StripeWebhook.handle(ev);
    PMS_StripeWebhook.handle(ev);
    List<PMS_Payment__c> rows = [
      SELECT Gateway_Reference__c, Amount__c, Payment_Intent__c
      FROM PMS_Payment__c
      WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
    ];
    Assert.areEqual(1, rows.size());
    Assert.areEqual('refund:re_s1', rows[0].Gateway_Reference__c);
    Assert.areEqual('pi_s', rows[0].Payment_Intent__c);
    PMS_ExperienceTestFactory.num(700, rows[0].Amount__c, 'amount');
    PMS_ExperienceTestFactory.num(
      300,
      PMS_RefundService.plan(b.Id).heldBy.get('pi_s'),
      'left on the intent'
    );
  }

  @isTest
  static void outOfOrderEventsRecordEachRefundOnce() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_o', Date.today(), null);
    // the later event (both refunds) arrives first, the older snapshot (only the first) arrives afterwards
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_o',
        'pi_o',
        new List<Map<String, Object>>{
          re('re_o2', 200, null),
          re('re_o1', 300, null)
        },
        500
      )
    );
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_o',
        'pi_o',
        new List<Map<String, Object>>{ re('re_o1', 300, null) },
        300
      )
    );
    List<PMS_Payment__c> rows = [
      SELECT Gateway_Reference__c, Amount__c
      FROM PMS_Payment__c
      WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ORDER BY Gateway_Reference__c
    ];
    Assert.areEqual(2, rows.size());
    Assert.areEqual('refund:re_o1', rows[0].Gateway_Reference__c);
    Assert.areEqual('refund:re_o2', rows[1].Gateway_Reference__c);
    PMS_ExperienceTestFactory.num(
      500,
      PMS_RefundService.plan(b.Id).recorded,
      'recorded once'
    );
  }

  @isTest
  static void noMetadataRefundsNewestInvoiceFirstCappedAtItsNet() {
    PMS_Booking__c b = booking();
    PMS_Invoice__c older = invoice(b);
    PMS_Invoice__c newer = invoice(b);
    pay(b.Id, 300, 'pi_n1', Date.today(), older.Id);
    pay(b.Id, 200, 'pi_n2', Date.today(), newer.Id);
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_n',
        'pi_n1',
        new List<Map<String, Object>>{ re('re_n1', 350, null) },
        350
      )
    );
    Map<Id, Decimal> byInvoice = new Map<Id, Decimal>();
    for (PMS_Payment__c p : [
      SELECT Invoice__c, Amount__c, Gateway_Reference__c
      FROM PMS_Payment__c
      WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
    ]) {
      byInvoice.put(p.Invoice__c, p.Amount__c);
      Assert.isTrue(
        p.Gateway_Reference__c.startsWith('refund:re_n1'),
        p.Gateway_Reference__c
      );
    }
    PMS_ExperienceTestFactory.num(
      200,
      byInvoice.get(newer.Id),
      'newest invoice first, capped at its 200'
    );
    PMS_ExperienceTestFactory.num(
      150,
      byInvoice.get(older.Id),
      'the rest on the older one'
    );
    // a second delivery adds nothing, including the :2 overflow row
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_n',
        'pi_n1',
        new List<Map<String, Object>>{ re('re_n1', 350, null) },
        350
      )
    );
    Assert.areEqual(
      2,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ]
    );
  }

  @isTest
  static void refundLowersDueOnAManualBookingOnlyByWhatIsNotInFlight() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_d', Date.today(), null);
    // 400 card refund in flight (requested, not recorded) and 500 owed manually
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Manual',
      Refund_Due__c = 500,
      Refund_Requested__c = 400
    );
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_d',
        'pi_d',
        new List<Map<String, Object>>{ re('re_d1', 400, null) },
        400
      )
    );
    PMS_Booking__c mid = reload(b.Id);
    PMS_ExperienceTestFactory.num(
      500,
      mid.Refund_Due__c,
      'the expected card refund is not manual money'
    );
    Assert.areEqual('Manual', mid.Refund_Status__c);
    // staff refund the 500 in the Stripe dashboard
    PMS_StripeWebhook.handle(
      refundEvent(
        'ch_d',
        'pi_d',
        new List<Map<String, Object>>{ re('re_d2', 500, null) },
        900
      )
    );
    PMS_Booking__c done = reload(b.Id);
    Assert.isNull(done.Refund_Due__c);
    Assert.areEqual('Refunded', done.Refund_Status__c);
  }

  /** GET /v1/refunds?charge=... answers with the listed refunds; records every request. */
  private class ListMock implements HttpCalloutMock {
    public String body;
    public List<HttpRequest> calls = new List<HttpRequest>();
    public ListMock(String body) {
      this.body = body;
    }
    public HttpResponse respond(HttpRequest req) {
      calls.add(req);
      HttpResponse res = new HttpResponse();
      res.setStatusCode(200);
      res.setHeader('Content-Type', 'application/json');
      res.setBody(body);
      return res;
    }
  }

  private static Map<String, Object> refundObjEvent(
    String type,
    String reId,
    String pi,
    Decimal amount,
    String status,
    Id creditNote
  ) {
    Map<String, Object> r = re(reId, amount, creditNote);
    r.put('status', status);
    r.put('payment_intent', pi);
    r.put('currency', 'sek');
    return new Map<String, Object>{
      'type' => type,
      'created' => 1893456000,
      'data' => new Map<String, Object>{ 'object' => r }
    };
  }

  @isTest
  static void chargeEventWithoutARefundsListListsTheRefundsFromStripe() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_l', Date.today(), null);
    ListMock m = new ListMock(
      '{"data":[{"id":"re_l1","amount":10000,"status":"succeeded","currency":"sek"},{"id":"re_l2","amount":15000,"status":"succeeded","currency":"sek"}]}'
    );
    Test.setMock(HttpCalloutMock.class, m);
    Test.startTest();
    PMS_StripeWebhook.handle(refundEvent('ch_l', 'pi_l', null, 250));
    Test.stopTest();
    Assert.areEqual('GET', m.calls[0].getMethod());
    Assert.isTrue(m.calls[0].getEndpoint().contains('/v1/refunds'));
    Assert.isTrue(m.calls[0].getEndpoint().contains('charge=ch_l'));
    Assert.areEqual(
      PMS_StripeClient.API_VERSION,
      m.calls[0].getHeader('Stripe-Version')
    );
    List<PMS_Payment__c> rows = [
      SELECT Amount__c, Gateway_Reference__c
      FROM PMS_Payment__c
      WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ORDER BY Gateway_Reference__c
    ];
    Assert.areEqual(2, rows.size());
    Assert.areEqual('refund:re_l1', rows[0].Gateway_Reference__c);
    Assert.areEqual('refund:re_l2', rows[1].Gateway_Reference__c);
    PMS_ExperienceTestFactory.num(
      250,
      rows[0].Amount__c + rows[1].Amount__c,
      'total'
    );
  }

  /** A second webhook call in one transaction hits "uncommitted work pending" after the list callout, so the
   *  duplicate is tested apart: the rows of the first delivery are already recorded. */
  @isTest
  static void duplicateChargeEventWithoutARefundsListRecordsNothingMore() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_l', Date.today(), null);
    Id acct = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
    .Account__c;
    List<PMS_Payment__c> recorded = new List<PMS_Payment__c>();
    for (
      List<Object> r : new List<List<Object>>{
        new List<Object>{ 're_l1', 100 },
        new List<Object>{ 're_l2', 150 }
      }
    ) {
      recorded.add(
        new PMS_Payment__c(
          Booking__c = b.Id,
          Account__c = acct,
          Amount__c = (Decimal) r[1],
          Payment_Type__c = 'Refund',
          Method__c = 'Card',
          Status__c = 'Succeeded',
          Received_Date__c = Date.today(),
          Gateway_Reference__c = 'refund:' + (String) r[0],
          Payment_Intent__c = 'pi_l'
        )
      );
    }
    insert recorded;
    Test.setMock(
      HttpCalloutMock.class,
      new ListMock(
        '{"data":[{"id":"re_l1","amount":10000,"status":"succeeded","currency":"sek"},{"id":"re_l2","amount":15000,"status":"succeeded","currency":"sek"}]}'
      )
    );
    Test.startTest();
    PMS_StripeWebhook.handle(refundEvent('ch_l', 'pi_l', null, 250)); // duplicate delivery
    Test.stopTest();
    Assert.areEqual(
      2,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ],
      'the duplicate records nothing'
    );
    PMS_ExperienceTestFactory.num(
      250,
      PMS_RefundService.plan(b.Id).recorded,
      'recorded once'
    );
  }

  @isTest
  static void refundCreatedPendingIsRecordedPendingAndUpdatedSucceededSettlesIt() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_p', Date.today(), null);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Pending',
      Refund_Requested__c = 400
    );
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.created', 're_p1', 'pi_p', 400, 'pending', null)
    );
    PMS_Payment__c row = [
      SELECT Status__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'refund:re_p1'
    ];
    Assert.areEqual('Pending', row.Status__c);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    PMS_ExperienceTestFactory.num(0, pl.recorded, 'not recorded money yet');
    PMS_ExperienceTestFactory.num(400, pl.pending, 'in flight');
    PMS_ExperienceTestFactory.num(
      600,
      pl.stripeAvailable,
      'a pending refund still holds its money'
    );
    Assert.areEqual('Pending', reload(b.Id).Refund_Status__c);
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.updated', 're_p1', 'pi_p', 400, 'succeeded', null)
    );
    Assert.areEqual(
      'Succeeded',
      [
        SELECT Status__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'refund:re_p1'
      ]
      .Status__c
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Booking__c = :b.Id AND Payment_Type__c = 'Refund'
      ]
    );
  }

  @isTest
  static void refundUpdatedFailedReversesTheRowAndHandsTheMoneyToStaff() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_f', Date.today(), null);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Pending',
      Refund_Requested__c = 400
    );
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.created', 're_f1', 'pi_f', 400, 'pending', null)
    );
    Map<String, Object> failed = refundObjEvent(
      'refund.updated',
      're_f1',
      'pi_f',
      400,
      'failed',
      null
    );
    PMS_StripeWebhook.handle(failed);
    PMS_StripeWebhook.handle(failed); // redelivery: nothing more
    Assert.areEqual(
      'Failed',
      [
        SELECT Status__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'refund:re_f1'
      ]
      .Status__c
    );
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(400, after.Refund_Due__c, 'added back once');
    PMS_ExperienceTestFactory.num(
      0,
      after.Refund_Requested__c,
      'no sweep retries it'
    );
    Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :b.Id]);
  }

  @isTest
  static void refundUpdatedFailedAfterSucceededAlsoReverses() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_g', Date.today(), null);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Pending',
      Refund_Requested__c = 300
    );
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.created', 're_g1', 'pi_g', 300, 'succeeded', null)
    );
    Assert.areEqual('Refunded', reload(b.Id).Refund_Status__c);
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.updated', 're_g1', 'pi_g', 300, 'failed', null)
    );
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(300, after.Refund_Due__c, 'due');
    PMS_ExperienceTestFactory.num(
      0,
      PMS_RefundService.plan(b.Id).recorded,
      'no longer recorded'
    );
  }

  @isTest
  static void refundMetadataCreditNoteBooksTheRefundOnTheCreditNote() {
    PMS_Booking__c b = booking();
    PMS_Invoice__c orig = invoice(b);
    pay(b.Id, 500, 'pi_c', Date.today(), orig.Id);
    PMS_Invoice__c cn = invoice(b);
    update new PMS_Invoice__c(Id = cn.Id, Credit_Note_For__c = orig.Id);
    PMS_StripeWebhook.handle(
      refundObjEvent('refund.created', 're_c1', 'pi_c', 200, 'succeeded', cn.Id)
    );
    Assert.areEqual(
      cn.Id,
      [
        SELECT Invoice__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'refund:re_c1'
      ]
      .Invoice__c
    );
  }

  @isTest
  static void manualRefundWithoutACreditNoteHasNoInvoice() {
    PMS_Booking__c b = booking();
    PMS_Invoice__c inv = invoice(b); // an invoice exists, but no credit note: it must not be picked
    pay(b.Id, 1000, 'pi_m', Date.today(), inv.Id);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Manual',
      Refund_Due__c = 300
    );
    PMS_RefundService.permissionOverride = true;
    PMS_Payment__c pay = PMS_RefundService.recordManualRefund(
      b.Id,
      300,
      'Cash',
      'r1'
    );
    Assert.isNull(
      [SELECT Invoice__c FROM PMS_Payment__c WHERE Id = :pay.Id].Invoice__c
    );
    PMS_Booking__c after = [
      SELECT Refund_Status__c, Amount_Paid__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Refunded', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(
      700,
      after.Amount_Paid__c,
      'the booking recalc counts it without an invoice'
    );
  }

  // ---------------------------------------------------------------- webhook: checkout sessions (retry hooks)

  private static Map<String, Object> sessionEvent(
    String type,
    String sessionId,
    String pi,
    String bookingName
  ) {
    Map<String, Object> obj = new Map<String, Object>{
      'id' => sessionId,
      'mode' => 'payment',
      'payment_status' => 'paid',
      'amount_total' => 50000,
      'currency' => 'sek',
      'metadata' => new Map<String, Object>{ 'bookingNumber' => bookingName }
    };
    if (pi != null) {
      obj.put('payment_intent', pi);
    }
    return new Map<String, Object>{
      'type' => type,
      'created' => 1893456000,
      'data' => new Map<String, Object>{ 'object' => obj }
    };
  }

  private static PMS_Payment__c pendingSession(
    PMS_Booking__c b,
    String sessionId
  ) {
    PMS_Payment__c p = new PMS_Payment__c(
      Booking__c = b.Id,
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Account__c,
      Amount__c = 500,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Status__c = 'Pending',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = sessionId
    );
    insert p;
    return p;
  }

  @isTest
  static void expiredSessionMarksThePendingRowExpiredOnce() {
    PMS_Booking__c b = booking();
    PMS_Payment__c p = pendingSession(b, 'cs_exp1');
    String name = [SELECT Name FROM PMS_Booking__c WHERE Id = :b.Id].Name;
    PMS_StripeWebhook.handle(
      sessionEvent('checkout.session.expired', 'cs_exp1', null, name)
    );
    Assert.areEqual(
      'Expired',
      [SELECT Status__c FROM PMS_Payment__c WHERE Id = :p.Id].Status__c
    );
    PMS_StripeWebhook.handle(
      sessionEvent('checkout.session.expired', 'cs_exp1', null, name)
    ); // redelivered
    Assert.areEqual(
      'Expired',
      [SELECT Status__c FROM PMS_Payment__c WHERE Id = :p.Id].Status__c
    );
    Assert.isNull(
      PMS_StripeWebhook.handle(
        sessionEvent('checkout.session.expired', 'cs_unknown', null, name)
      )
    );
  }

  @isTest
  static void asyncPaymentFailedMarksThePendingRowFailed() {
    PMS_Booking__c b = booking();
    PMS_Payment__c p = pendingSession(b, 'cs_fail1');
    String name = [SELECT Name FROM PMS_Booking__c WHERE Id = :b.Id].Name;
    PMS_StripeWebhook.handle(
      sessionEvent(
        'checkout.session.async_payment_failed',
        'cs_fail1',
        'pi_fail1',
        name
      )
    );
    Assert.areEqual(
      'Failed',
      [SELECT Status__c FROM PMS_Payment__c WHERE Id = :p.Id].Status__c
    );
  }

  @isTest
  static void completedSessionUpgradesThePendingRowInsteadOfInsertingASecondOne() {
    PMS_Booking__c b = booking();
    PMS_Payment__c p = pendingSession(b, 'cs_up1');
    String name = [SELECT Name FROM PMS_Booking__c WHERE Id = :b.Id].Name;
    PMS_StripeWebhook.handle(
      sessionEvent('checkout.session.completed', 'cs_up1', 'pi_up1', name)
    );
    List<PMS_Payment__c> rows = [
      SELECT Id, Status__c, Gateway_Reference__c, Payment_Intent__c
      FROM PMS_Payment__c
      WHERE Booking__c = :b.Id
    ];
    Assert.areEqual(1, rows.size());
    Assert.areEqual(p.Id, rows[0].Id);
    Assert.areEqual('Succeeded', rows[0].Status__c);
    Assert.areEqual('pi_up1', rows[0].Gateway_Reference__c);
    Assert.areEqual('pi_up1', rows[0].Payment_Intent__c);
  }

  // ---------------------------------------------------------------- Manual stays with staff (#11)

  private static PMS_Booking__c current(Id id) {
    return [
      SELECT Id, Name, Refund_Status__c, Refund_Due__c, Refund_Requested__c
      FROM PMS_Booking__c
      WHERE Id = :id
    ];
  }

  @isTest
  static void aCardRefundInFlightDoesNotMoveAManualBookingWithMoneyDueBackToPending() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_m1', Date.today(), null);
    update new PMS_Booking__c(
      Id = b.Id,
      Refund_Status__c = 'Manual',
      Refund_Due__c = 50
    );
    PMS_Booking__c cur = current(b.Id);
    PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    o.sent = 200;
    PMS_RefundService.applyTo(upd, cur, PMS_RefundService.plan(b.Id), o);
    Assert.isNull(upd.Refund_Status__c, 'status left alone');
    Assert.isNull(upd.Refund_Due__c, 'due left alone');
    PMS_ExperienceTestFactory.num(
      200,
      upd.Refund_Requested__c,
      'the card part is still requested'
    );
  }

  @isTest
  static void anOpenCreditNoteTaskAlsoKeepsManualAndBlocksRefunded() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_m2', Date.today(), null);
    update new PMS_Booking__c(Id = b.Id, Refund_Status__c = 'Manual');
    PMS_Booking__c cur = current(b.Id);
    insert new Task(
      Subject = PMS_RefundService.CREDIT_TASK_PREFIX + cur.Name,
      WhatId = b.Id,
      Status = 'Not Started'
    );
    PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    o.sent = 100;
    PMS_RefundService.applyTo(upd, cur, PMS_RefundService.plan(b.Id), o);
    Assert.isNull(upd.Refund_Status__c, 'not set back to Pending');
    // everything requested is recorded and nothing is due, but the Task is still open
    update new PMS_Booking__c(Id = b.Id, Refund_Requested__c = 0);
    PMS_RefundService.confirmRefund(b.Id);
    Assert.areEqual(
      'Manual',
      current(b.Id).Refund_Status__c,
      'the webhook does not settle it'
    );
    // staff close the Task: now it settles
    update new Task(
      Id = [SELECT Id FROM Task WHERE WhatId = :b.Id]
      .Id,
      Status = 'Completed'
    );
    PMS_RefundService.confirmRefund(b.Id);
    Assert.areEqual('Refunded', current(b.Id).Refund_Status__c);
  }

  @isTest
  static void aPendingBookingStillGoesPendingAsBefore() {
    PMS_Booking__c b = booking();
    pay(b.Id, 1000, 'pi_m3', Date.today(), null);
    PMS_Booking__c cur = current(b.Id);
    PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    o.sent = 100;
    PMS_RefundService.applyTo(upd, cur, PMS_RefundService.plan(b.Id), o);
    Assert.areEqual('Pending', upd.Refund_Status__c);
  }
}
