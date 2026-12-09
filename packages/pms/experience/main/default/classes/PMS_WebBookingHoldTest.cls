/**
 * PMS_WebBookingHold.releaseExpired: unpaid holds with an issued invoice are credited and cancelled (never
 * confirmed), paid holds are confirmed, at most MAX_CREDITS are credited per run, and one failing credit does not
 * stop the others.
 *
 * The 12 holds are built once in bulk (no per-booking service calls) and are all fresh; each test ages the ones it
 * needs with Test.setCreatedDate, so the other holds stay out of the run.
 */
@isTest
private class PMS_WebBookingHoldTest {
  private static final String TZ = 'Europe/Stockholm';
  private static final Integer HOLDS = 12;

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.grantPmsAccess(
      new List<String>{ 'PMS_Core_Admin' }
    );
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(HOLDS);
    Date arrive = PMS_ExperienceTestFactory.futureMonday();
    List<PMS_Booking__c> bookings = new List<PMS_Booking__c>();
    for (PMS_Space__c room : h.rooms) {
      bookings.add(
        new PMS_Booking__c(
          RecordTypeId = PMS_ModuleConfig.bookingRecordTypeId('Hotel'),
          Site__c = h.site.Id,
          Space__c = room.Id,
          Account__c = h.guestAccount.Id,
          Primary_Contact__c = h.guest.Id,
          Start__c = PMS_DateUtil.toDatetime(
            arrive,
            Time.newInstance(15, 0, 0, 0),
            TZ
          ),
          End__c = PMS_DateUtil.toDatetime(
            arrive.addDays(1),
            Time.newInstance(11, 0, 0, 0),
            TZ
          ),
          Status__c = 'Tentative',
          Channel__c = PMS_WebBookingHold.CHANNEL
        )
      );
    }
    insert bookings;
    List<PMS_Invoice__c> invoices = new List<PMS_Invoice__c>();
    for (PMS_Booking__c b : bookings) {
      invoices.add(
        new PMS_Invoice__c(
          RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId(
            PMS_ModuleConfig.HOTEL
          ),
          Account__c = h.guestAccount.Id,
          Booking__c = b.Id,
          Issue_Date__c = Date.today(),
          Due_Date__c = Date.today(),
          Currency_Code__c = 'SEK',
          Subtotal__c = 0,
          Tax_Total__c = 0,
          Amount_Paid__c = 0,
          Status__c = 'Issued'
        )
      );
    }
    insert invoices;
    List<PMS_Charge__c> charges = new List<PMS_Charge__c>();
    for (PMS_Invoice__c inv : invoices) {
      charges.add(
        new PMS_Charge__c(
          Booking__c = inv.Booking__c,
          Account__c = h.guestAccount.Id,
          Invoice__c = inv.Id,
          Charge_Type__c = 'Room Night',
          Description__c = 'night (prepaid)',
          Quantity__c = 1,
          Unit_Price__c = 1000,
          Tax_Rate__c = 12,
          Service_Date__c = arrive,
          Status__c = 'Invoiced'
        )
      );
    }
    insert charges; // the charge trigger totals each invoice
  }

  /** The holds in a fixed order. */
  private static List<PMS_Booking__c> holds() {
    return [
      SELECT Id, Status__c, Confirmation_Sent__c, Amount_Paid__c
      FROM PMS_Booking__c
      WHERE Channel__c = :PMS_WebBookingHold.CHANNEL
      ORDER BY Space__r.Name
    ];
  }

  private static void age(PMS_Booking__c b, Integer minutes) {
    Test.setCreatedDate(b.Id, Datetime.now().addMinutes(-minutes));
  }

  private static PMS_Invoice__c invoiceOf(Id bookingId) {
    return [
      SELECT Id, Total__c, Balance__c, Status__c
      FROM PMS_Invoice__c
      WHERE Booking__c = :bookingId AND Credit_Note_For__c = NULL
    ];
  }

  private static Integer creditNotes(Set<Id> bookingIds) {
    return [
      SELECT COUNT()
      FROM PMS_Invoice__c
      WHERE Booking__c IN :bookingIds AND Credit_Note_For__c != NULL
    ];
  }

  private static Integer count(String status) {
    return [
      SELECT COUNT()
      FROM PMS_Booking__c
      WHERE Channel__c = :PMS_WebBookingHold.CHANNEL AND Status__c = :status
    ];
  }

  // (a)
  @isTest
  static void unpaidHoldWithAnIssuedInvoiceIsCreditedAndCancelledNotConfirmed() {
    PMS_Booking__c b = holds()[0];
    age(b, 120);
    Test.startTest();
    Integer released = PMS_WebBookingHold.releaseExpired();
    Test.stopTest();
    Assert.areEqual(1, released);
    PMS_Booking__c after = [
      SELECT Status__c, Confirmation_Sent__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Cancelled', after.Status__c, 'cancelled, not Confirmed');
    Assert.isFalse(after.Confirmation_Sent__c);
    Assert.areEqual(
      0,
      PMS_GuestNotifications.outbox.size(),
      'no confirmation email'
    );
    Assert.areEqual(
      1,
      creditNotes(new Set<Id>{ b.Id }),
      'credited, not voided'
    );
    Assert.areNotEqual('Void', invoiceOf(b.Id).Status__c);
    Assert.isFalse(PMS_WebBookingHold.releasing, 'the flag is reset');
    Assert.areEqual(HOLDS - 1, count('Tentative'), 'fresh holds are untouched');
  }

  // (b)
  @isTest
  static void paidHoldIsConfirmedByTheRelease() {
    PMS_Booking__c b = holds()[0];
    PMS_Invoice__c inv = invoiceOf(b.Id);
    // the payment lands while the confirm hook is off (the webhook was missed), then the hold ages
    PMS_WebBookingHold.releasing = true;
    insert new PMS_Payment__c(
      Account__c = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Account__c,
      Invoice__c = inv.Id,
      Booking__c = b.Id,
      Amount__c = inv.Total__c,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Received_Date__c = Date.today(),
      Status__c = 'Succeeded',
      Gateway_Reference__c = 'pi_hold_paid'
    );
    PMS_WebBookingHold.releasing = false;
    Assert.areEqual(
      'Tentative',
      holds()[0].Status__c,
      'precondition: still a hold'
    );
    Assert.isTrue(holds()[0].Amount_Paid__c > 0, 'precondition: paid');
    age(b, 120);
    Test.startTest();
    Integer released = PMS_WebBookingHold.releaseExpired();
    Test.stopTest();
    Assert.areEqual(0, released, 'nothing was cancelled');
    PMS_Booking__c after = [
      SELECT Status__c, Confirmation_Sent__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.areEqual('Confirmed', after.Status__c);
    Assert.isTrue(after.Confirmation_Sent__c);
    Assert.areEqual(1, PMS_GuestNotifications.outbox.size());
    Assert.areEqual(0, creditNotes(new Set<Id>{ b.Id }));
  }

  // (c)
  @isTest
  static void atMostMaxCreditsPerRunAndTheRestFinishInTheNextRun() {
    List<PMS_Booking__c> all = holds();
    Set<Id> expiredIds = new Set<Id>();
    for (Integer i = 0; i < PMS_WebBookingHold.MAX_CREDITS + 1; i++) {
      age(all[i], 120);
      expiredIds.add(all[i].Id);
    }
    Test.startTest();
    Integer first = PMS_WebBookingHold.releaseExpired();
    System.debug(
      'PERCREDIT SOQL ' +
        Limits.getQueries() +
        ' for ' +
        first +
        ' credits, DML ' +
        Limits.getDmlStatements()
    );
    Assert.isTrue(
      Limits.getQueries() < Limits.getLimitQueries() * 0.6,
      'one run must stay under 60% of the SOQL limit: ' +
        Limits.getQueries() +
        ' of ' +
        Limits.getLimitQueries()
    );
    Assert.isTrue(
      Limits.getDmlStatements() < Limits.getLimitDmlStatements() * 0.6,
      'DML ' + Limits.getDmlStatements()
    );
    Assert.isTrue(Limits.getDmlRows() < Limits.getLimitDmlRows(), 'DML rows');
    Assert.isTrue(Limits.getCpuTime() < Limits.getLimitCpuTime(), 'CPU');
    Test.stopTest();
    Assert.areEqual(
      PMS_WebBookingHold.MAX_CREDITS,
      first,
      'one run credits at most MAX_CREDITS'
    );
    Assert.areEqual(PMS_WebBookingHold.MAX_CREDITS, creditNotes(expiredIds));
    Assert.areEqual(PMS_WebBookingHold.MAX_CREDITS, count('Cancelled'));
    Assert.areEqual(
      HOLDS - PMS_WebBookingHold.MAX_CREDITS,
      count('Tentative'),
      'the rest wait'
    );
    Assert.areEqual(0, PMS_GuestNotifications.outbox.size());

    Integer second = PMS_WebBookingHold.releaseExpired();
    Assert.areEqual(1, second, 'the leftover hold finishes in the second run');
    Assert.areEqual(PMS_WebBookingHold.MAX_CREDITS + 1, count('Cancelled'));
    Assert.areEqual(
      PMS_WebBookingHold.MAX_CREDITS + 1,
      creditNotes(expiredIds)
    );
    Assert.areEqual(
      HOLDS - PMS_WebBookingHold.MAX_CREDITS - 1,
      count('Tentative'),
      'fresh holds untouched'
    );
  }

  // (d) was "a failing credit does not stop the others" with an already fully credited invoice as the failure;
  // such an invoice is now simply done (nothing left to credit), so it no longer blocks its hold.
  @isTest
  static void aFullyCreditedInvoiceIsDoneAndDoesNotBlockItsHold() {
    List<PMS_Booking__c> all = holds();
    PMS_Booking__c done = all[0];
    Boolean was = PMS_CreditNoteService.systemMode;
    PMS_CreditNoteService.systemMode = true;
    PMS_WebBookingHold.releasing = true; // like the release job: the credit settling the invoice must not confirm the hold
    try {
      PMS_CreditNoteService.issue(invoiceOf(done.Id).Id, null, 'pre-credited');
    } finally {
      PMS_CreditNoteService.systemMode = was;
      PMS_WebBookingHold.releasing = false;
    }
    age(done, 180);
    age(all[1], 120);
    age(all[2], 120);
    Test.startTest();
    Integer released = PMS_WebBookingHold.releaseExpired();
    Test.stopTest();
    Assert.areEqual(3, released, 'all three were released');
    Map<Id, PMS_Booking__c> after = new Map<Id, PMS_Booking__c>(holds());
    Assert.areEqual(
      'Cancelled',
      after.get(done.Id).Status__c,
      'not blocked by the already credited invoice'
    );
    Assert.areEqual('Cancelled', after.get(all[1].Id).Status__c);
    Assert.areEqual('Cancelled', after.get(all[2].Id).Status__c);
    Assert.areEqual(
      1,
      creditNotes(new Set<Id>{ done.Id }),
      'no second credit note'
    );
    Assert.areEqual(1, creditNotes(new Set<Id>{ all[1].Id }));
    Assert.areEqual(1, creditNotes(new Set<Id>{ all[2].Id }));
    Assert.isFalse(PMS_WebBookingHold.releasing);
  }

  // (e) four invoices on one hold, MAX_CREDITS = 3: the second run must credit only the fourth
  @isTest
  static void aHoldWithFourInvoicesIsReleasedOverTwoRuns() {
    PMS_Booking__c b = holds()[0];
    PMS_Booking__c full = [
      SELECT Account__c, Start__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    List<PMS_Invoice__c> extra = new List<PMS_Invoice__c>();
    for (Integer i = 0; i < 3; i++) {
      extra.add(
        new PMS_Invoice__c(
          RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId(
            PMS_ModuleConfig.HOTEL
          ),
          Account__c = full.Account__c,
          Booking__c = b.Id,
          Issue_Date__c = Date.today(),
          Due_Date__c = Date.today(),
          Currency_Code__c = 'SEK',
          Subtotal__c = 0,
          Tax_Total__c = 0,
          Amount_Paid__c = 0,
          Status__c = 'Issued'
        )
      );
    }
    insert extra;
    List<PMS_Charge__c> charges = new List<PMS_Charge__c>();
    for (PMS_Invoice__c inv : extra) {
      charges.add(
        new PMS_Charge__c(
          Booking__c = b.Id,
          Account__c = full.Account__c,
          Invoice__c = inv.Id,
          Charge_Type__c = 'Room Night',
          Description__c = 'extra',
          Quantity__c = 1,
          Unit_Price__c = 500,
          Tax_Rate__c = 12,
          Service_Date__c = full.Start__c.date(),
          Status__c = 'Invoiced'
        )
      );
    }
    insert charges;
    age(b, 120);
    Set<Id> one = new Set<Id>{ b.Id };

    Integer first = PMS_WebBookingHold.releaseExpired();
    Assert.areEqual(
      0,
      first,
      'the hold waits: one invoice is still uncredited'
    );
    Assert.areEqual(PMS_WebBookingHold.MAX_CREDITS, creditNotes(one));
    Assert.areEqual('Tentative', holds()[0].Status__c);

    Integer second = PMS_WebBookingHold.releaseExpired();
    Assert.areEqual(
      1,
      second,
      'the second run credits only the fourth invoice and releases the hold'
    );
    Assert.areEqual(
      4,
      creditNotes(one),
      'one credit note per invoice, none repeated'
    );
    Assert.areEqual('Cancelled', holds()[0].Status__c);
  }

  // (f) one invoice fails for a reason other than "nothing to credit": only its own credit is rolled back and its
  // hold stays Tentative (blocked); the other holds in the same run are still released.
  // The failure is forced with data: a second invoice on the first hold with no Account, which the credit
  // note (it copies the account) cannot be issued for.
  @isTest
  static void aFailingCreditRollsBackAndBlocksItsHoldWhileOthersAreStillReleased() {
    List<PMS_Booking__c> all = holds();
    PMS_Booking__c bad = all[0];
    Id acct = [SELECT Account__c FROM PMS_Booking__c WHERE Id = :bad.Id]
    .Account__c;
    PMS_Invoice__c broken = new PMS_Invoice__c(
      RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId(
        PMS_ModuleConfig.HOTEL
      ),
      Account__c = null,
      Booking__c = bad.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today(),
      Currency_Code__c = 'SEK',
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0,
      Status__c = 'Issued'
    );
    insert broken;
    insert new PMS_Charge__c(
      Booking__c = bad.Id,
      Account__c = acct,
      Invoice__c = broken.Id,
      Charge_Type__c = 'Room Night',
      Description__c = 'broken',
      Quantity__c = 1,
      Unit_Price__c = 500,
      Tax_Rate__c = 12,
      Service_Date__c = PMS_ExperienceTestFactory.futureMonday(),
      Status__c = 'Invoiced'
    );
    age(bad, 120);
    age(all[1], 120);
    age(all[2], 120);
    Test.startTest();
    Integer released = PMS_WebBookingHold.releaseExpired();
    Test.stopTest();
    Assert.areEqual(
      2,
      released,
      'the two healthy holds are released, the failing one is not'
    );
    Map<Id, PMS_Booking__c> after = new Map<Id, PMS_Booking__c>(holds());
    Assert.areEqual(
      'Tentative',
      after.get(bad.Id).Status__c,
      'blocked, not cancelled'
    );
    Assert.areEqual('Cancelled', after.get(all[1].Id).Status__c);
    Assert.areEqual('Cancelled', after.get(all[2].Id).Status__c);
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Invoice__c
        WHERE Credit_Note_For__c = :broken.Id
      ],
      'the failed credit was rolled back: no credit note for the broken invoice'
    );
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Invoice__r.Credit_Note_For__c = :broken.Id
      ],
      'no orphan credit lines'
    );
    Assert.areEqual(1, creditNotes(new Set<Id>{ all[1].Id }));
    Assert.areEqual(1, creditNotes(new Set<Id>{ all[2].Id }));
    Assert.isFalse(PMS_WebBookingHold.releasing, 'the flag is reset');
  }
}
