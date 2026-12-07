/**
 * Trigger backstop: PMS_BookingTriggerHandler.preventPractitionerOverlaps blocks overlapping active
 * bookings for one practitioner on insert and update, including rows in the same save.
 */
@isTest
private class PMS_PractitionerOverlapTest {
  private static final Datetime T0 = Datetime.newInstance(
    Date.today().addDays(5),
    Time.newInstance(10, 0, 0, 0)
  );

  private static PMS_Booking__c appt(
    PMS_TestDataFactory.Practice p,
    Datetime startAt,
    Integer minutes
  ) {
    return new PMS_Booking__c(
      RecordTypeId = PMS_TestDataFactory.rt(
        PMS_Booking__c.SObjectType,
        'Appointment'
      ),
      Site__c = p.site.Id,
      Practitioner__c = p.practitioner.Id,
      Account__c = p.client.Id,
      Start__c = startAt,
      End__c = startAt.addMinutes(minutes),
      Status__c = 'Confirmed'
    );
  }

  @isTest
  static void anOverlappingAppointmentIsBlocked() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    insert appt(p, T0, 30);
    Database.SaveResult r = Database.insert(
      appt(p, T0.addMinutes(15), 30),
      false
    );
    Assert.isFalse(r.isSuccess());
    Assert.isTrue(
      r.getErrors()[0].getMessage().contains('already has booking'),
      r.getErrors()[0].getMessage()
    );
  }

  @isTest
  static void movingAnAppointmentOntoAnotherIsBlocked() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    PMS_Booking__c b = appt(p, T0.addMinutes(60), 30);
    insert new List<PMS_Booking__c>{ a, b };
    b.Start__c = T0.addMinutes(10);
    b.End__c = T0.addMinutes(40);
    Database.SaveResult r = Database.update(b, false);
    Assert.isFalse(r.isSuccess());
  }

  @isTest
  static void anAdjacentSlotIsAllowed() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    insert appt(p, T0, 30);
    Database.SaveResult r = Database.insert(
      appt(p, T0.addMinutes(30), 30),
      false
    );
    Assert.isTrue(r.isSuccess());
  }

  @isTest
  static void aCancelledBookingDoesNotBlock() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    a.Status__c = 'Cancelled';
    insert a;
    Database.SaveResult r = Database.insert(appt(p, T0, 30), false);
    Assert.isTrue(r.isSuccess());
  }

  @isTest
  static void bulkInsertChecksRowsAgainstEachOtherWithOneQuery() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    List<PMS_Booking__c> rows = new List<PMS_Booking__c>();
    for (Integer i = 0; i < 20; i++) {
      rows.add(appt(p, T0.addMinutes(i * 30), 30)); // back to back, all free
    }
    rows.add(appt(p, T0.addMinutes(15), 30)); // clashes with rows 0 and 1 in the same save
    Test.startTest();
    List<Database.SaveResult> res = Database.insert(rows, false);
    Test.stopTest();
    for (Integer i = 0; i < 20; i++) {
      Assert.isTrue(res[i].isSuccess(), 'row ' + i);
    }
    Assert.isFalse(res[20].isSuccess());
    Assert.isTrue(
      res[20].getErrors()[0].getMessage().contains('already has booking') ||
      res[20].getErrors()[0].getMessage().contains('same save'),
      res[20].getErrors()[0].getMessage()
    );
  }

  @isTest
  static void twoNewRowsThatOverlapEachOtherAreCaughtInOneSave() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    List<Database.SaveResult> res = Database.insert(
      new List<PMS_Booking__c>{
        appt(p, T0, 30),
        appt(p, T0.addMinutes(10), 30)
      },
      false
    );
    Assert.isTrue(res[0].isSuccess());
    Assert.isFalse(res[1].isSuccess());
    Assert.isTrue(res[1].getErrors()[0].getMessage().contains('same save'));
  }

  @isTest
  static void bulkUpdateCancelsAAndMovesBIntoItsOldSlot() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    PMS_Booking__c b = appt(p, T0.addMinutes(120), 30);
    insert new List<PMS_Booking__c>{ a, b };
    a.Status__c = 'Cancelled';
    b.Start__c = T0;
    b.End__c = T0.addMinutes(30);
    List<Database.SaveResult> res = Database.update(
      new List<PMS_Booking__c>{ b, a }, // B first: A's stale DB row must not block it
      false
    );
    Assert.isTrue(res[0].isSuccess(), 'B moves into the slot A just freed');
    Assert.isTrue(res[1].isSuccess());
  }

  @isTest
  static void bulkUpdateMovingOntoAnUnchangedRowOfTheSameSaveIsBlocked() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    PMS_Booking__c b = appt(p, T0.addMinutes(120), 30);
    insert new List<PMS_Booking__c>{ a, b };
    b.Start__c = T0.addMinutes(10);
    b.End__c = T0.addMinutes(40);
    a.Special_Requests__c = 'touched, not moved';
    List<Database.SaveResult> res = Database.update(
      new List<PMS_Booking__c>{ a, b },
      false
    );
    Assert.isTrue(res[0].isSuccess());
    Assert.isFalse(res[1].isSuccess());
  }

  @isTest
  static void confirmedToCompletedIsNotRecheckedEvenWithAnExistingOverlap() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    PMS_Booking__c b = appt(p, T0.addMinutes(10), 30);
    PMS_BookingTriggerHandler.bypass = true;
    insert new List<PMS_Booking__c>{ a, b };
    PMS_BookingTriggerHandler.bypass = false;
    b.Status__c = 'Completed';
    Database.SaveResult r = Database.update(b, false);
    Assert.isTrue(r.isSuccess(), 'blocking to blocking is not re-checked');
  }

  @isTest
  static void reopeningACancelledOverlapIsBlocked() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    PMS_Booking__c a = appt(p, T0, 30);
    PMS_Booking__c b = appt(p, T0.addMinutes(10), 30);
    b.Status__c = 'Cancelled';
    insert new List<PMS_Booking__c>{ a, b };
    b.Status__c = 'Confirmed';
    Assert.isFalse(Database.update(b, false).isSuccess());
  }

  @isTest
  static void moveTakesThePractitionerLockAndRejectsATakenSlot() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    Datetime day = Datetime.newInstanceGmt(
      Date.today().addDays(10),
      Time.newInstance(10, 0, 0, 0)
    );
    PMS_Booking__c a = appt(p, day, 30);
    PMS_Booking__c b = appt(p, day.addDays(2), 30);
    insert new List<PMS_Booking__c>{ a, b };
    try {
      PMS_BookingService.move(b.Id, null, day.dateGmt());
      Assert.fail('the practitioner slot is taken');
    } catch (PMS_SlotTakenException e) {
      Assert.isTrue(e.getMessage().length() > 0);
    }
    PMS_BookingService.move(b.Id, null, day.dateGmt().addDays(1)); // free day
    Assert.areEqual(
      day.addDays(1),
      [SELECT Start__c FROM PMS_Booking__c WHERE Id = :b.Id].Start__c
    );
  }

  @isTest
  static void changeDatesRejectsATakenPractitionerSlot() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    Date d = Date.today().addDays(10);
    PMS_Booking__c a = appt(
      p,
      Datetime.newInstanceGmt(d, Time.newInstance(0, 0, 0, 0)),
      60 * 47
    ); // covers the whole of day d whatever the check-in time
    PMS_Booking__c b = appt(
      p,
      Datetime.newInstanceGmt(d.addDays(5), Time.newInstance(10, 0, 0, 0)),
      30
    );
    insert new List<PMS_Booking__c>{ a, b };
    try {
      PMS_BookingService.changeDates(b.Id, d, d.addDays(1), null);
      Assert.fail('the practitioner slot is taken');
    } catch (PMS_SlotTakenException e) {
      Assert.isTrue(e.getMessage().length() > 0);
    }
  }
}
