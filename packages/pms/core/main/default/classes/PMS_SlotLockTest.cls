/**
 * Double-booking protection: PMS_AvailabilityService.lockAndCheck / lockAndRequireFree and the
 * PMS_BookingService paths that use them (create, change dates, check-in room swap, move).
 * The booking trigger already rejects overlapping inserts, so a true "lost race" cannot be staged in one
 * transaction; the lock-then-recheck step is therefore proved directly on lockAndCheck and through the
 * explicit-space create path, which has no pre-check and relies on the lock alone.
 */
@isTest
private class PMS_SlotLockTest {
  private static final String TZ = 'Europe/Stockholm';
  private static final String TAKEN_TYPE = 'Nothing of that type is free for those dates.';
  private static final String TAKEN_SPACE = 'That space is already booked for those dates.';

  private static Datetime checkIn(Date d) {
    return PMS_DateUtil.toDatetime(d, Time.newInstance(15, 0, 0, 0), TZ);
  }

  private static Datetime checkOut(Date d) {
    return PMS_DateUtil.toDatetime(d, Time.newInstance(11, 0, 0, 0), TZ);
  }

  /** Explicit-room booking: no type pre-check, only the lock decides. */
  private static PMS_Booking__c book(
    PMS_TestDataFactory.Hotel h,
    PMS_Space__c room,
    Date arrival,
    Integer nights
  ) {
    PMS_BookingService.BookingRequest r = PMS_TestDataFactory.hotelRequest(
      h,
      arrival,
      nights
    );
    r.spaceId = room.Id;
    return PMS_BookingService.createBooking(r);
  }

  private static PMS_Booking__c reload(Id id) {
    return [
      SELECT Id, Status__c, Space__c, Start__c, End__c
      FROM PMS_Booking__c
      WHERE Id = :id
    ];
  }

  // ---------------------------------------------------------------- lockAndCheck

  @isTest
  static void freeSpaceIsReturnedAsFree() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    Test.startTest();
    Set<Id> free = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id, h.rooms[1].Id },
      checkIn(d),
      checkOut(d.addDays(2)),
      null
    );
    Test.stopTest();
    Assert.areEqual(2, free.size());
    Assert.isTrue(free.contains(h.rooms[0].Id));
    Assert.isTrue(free.contains(h.rooms[1].Id));
  }

  @isTest
  static void nullOrEmptyInputLocksNothingAndReturnsEmpty() {
    Test.startTest();
    Integer before = Limits.getQueries();
    Assert.isTrue(
      PMS_AvailabilityService.lockAndCheck(
          null,
          Datetime.now(),
          Datetime.now().addDays(1),
          null
        )
        .isEmpty()
    );
    Assert.isTrue(
      PMS_AvailabilityService.lockAndCheck(
          new Set<Id>(),
          Datetime.now(),
          Datetime.now().addDays(1),
          null
        )
        .isEmpty()
    );
    Assert.areEqual(before, Limits.getQueries(), 'no query for empty input');
    Test.stopTest();
  }

  @isTest
  static void busySpaceIsRemovedAndOthersStayFree() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 3);
    Test.startTest();
    Set<Id> free = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id, h.rooms[1].Id },
      checkIn(d),
      checkOut(d.addDays(3)),
      null
    );
    Test.stopTest();
    Assert.isFalse(free.contains(h.rooms[0].Id), 'booked room is busy');
    Assert.isTrue(free.contains(h.rooms[1].Id), 'other room still free');
  }

  @isTest
  static void excludingTheBookingBeingMovedFreesItsOwnSpace() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 3);
    Set<Id> ids = new Set<Id>{ h.rooms[0].Id };
    Test.startTest();
    Assert.isTrue(
      PMS_AvailabilityService.lockAndCheck(
          ids,
          checkIn(d),
          checkOut(d.addDays(3)),
          null
        )
        .isEmpty(),
      'busy without the exclusion'
    );
    Assert.isTrue(
      PMS_AvailabilityService.lockAndCheck(
          ids,
          checkIn(d),
          checkOut(d.addDays(3)),
          b.Id
        )
        .contains(h.rooms[0].Id),
      'free once the booking itself is excluded'
    );
    Test.stopTest();
  }

  @isTest
  static void backToBackStaysDoNotConflict() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    PMS_Booking__c stored = reload(b.Id);
    Test.startTest();
    // the next stay starts exactly when this one ends
    Set<Id> after = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id },
      stored.End__c,
      stored.End__c.addDays(2),
      null
    );
    // and one that ends exactly when this one starts
    Set<Id> before = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id },
      stored.Start__c.addDays(-2),
      stored.Start__c,
      null
    );
    Test.stopTest();
    Assert.isTrue(after.contains(h.rooms[0].Id), 'starts when the other ends');
    Assert.isTrue(before.contains(h.rooms[0].Id), 'ends when the other starts');
    // and the same through the booking service (departure day = arrival day)
    PMS_Booking__c next = book(h, h.rooms[0], d.addDays(2), 1);
    Assert.areEqual(h.rooms[0].Id, reload(next.Id).Space__c);
  }

  @isTest
  static void oneNightOverlapConflicts() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 2); // Mon 15:00 to Wed 11:00
    Test.startTest();
    // Tue night is shared
    Set<Id> free = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id },
      checkIn(d.addDays(1)),
      checkOut(d.addDays(3)),
      null
    );
    Test.stopTest();
    Assert.isTrue(free.isEmpty());
    try {
      book(h, h.rooms[0], d.addDays(1), 2);
      Assert.fail('one shared night must conflict');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
  }

  @isTest
  static void cancelledInquiryAndNoShowBookingsDoNotBlock() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    List<PMS_Booking__c> nonBlocking = new List<PMS_Booking__c>();
    for (String st : new List<String>{ 'Cancelled', 'Inquiry', 'No Show' }) {
      nonBlocking.add(
        new PMS_Booking__c(
          RecordTypeId = PMS_ModuleConfig.bookingRecordTypeId('Hotel'),
          Site__c = h.site.Id,
          Space__c = h.rooms[0].Id,
          Start__c = checkIn(d),
          End__c = checkOut(d.addDays(2)),
          Status__c = st
        )
      );
    }
    insert nonBlocking;
    Test.startTest();
    Set<Id> free = PMS_AvailabilityService.lockAndCheck(
      new Set<Id>{ h.rooms[0].Id },
      checkIn(d),
      checkOut(d.addDays(2)),
      null
    );
    Test.stopTest();
    Assert.isTrue(free.contains(h.rooms[0].Id));
    PMS_Booking__c real = book(h, h.rooms[0], d, 2);
    Assert.areEqual('Confirmed', reload(real.Id).Status__c);
  }

  // ---------------------------------------------------------------- lockAndRequireFree

  @isTest
  static void lockAndRequireFreeThrowsSlotTakenCatchableAsPmsException() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 2);
    Test.startTest();
    try {
      PMS_AvailabilityService.lockAndRequireFree(
        h.rooms[0].Id,
        checkIn(d),
        checkOut(d.addDays(2)),
        null
      );
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_Exception e) {
      Assert.isTrue(
        e instanceof PMS_SlotTakenException,
        'is the slot-taken type'
      );
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
    Test.stopTest();
    // a free window does not throw
    PMS_AvailabilityService.lockAndRequireFree(
      h.rooms[0].Id,
      checkIn(d.addDays(10)),
      checkOut(d.addDays(11)),
      null
    );
  }

  // ---------------------------------------------------------------- createBooking

  @isTest
  static void sameSpaceAndDatesTwiceThrowsOnTheSecond() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 2);
    Test.startTest();
    try {
      book(h, h.rooms[0], d, 2);
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
    Test.stopTest();
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM PMS_Booking__c WHERE Space__c = :h.rooms[0].Id],
      'the failed attempt left nothing behind'
    );
    // the other room is unaffected
    Assert.isNotNull(book(h, h.rooms[1], d, 2).Id);
  }

  @isTest
  static void typeBasedBookingFallsToTheNextRoomThenRunsOut() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    List<Id> sorted = new List<Id>{ h.rooms[0].Id, h.rooms[1].Id };
    sorted.sort();
    Id first = sorted[0];
    Id second = sorted[1];
    Test.startTest();
    PMS_Booking__c a = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(h, d, 2)
    );
    Assert.areEqual(first, reload(a.Id).Space__c, 'lowest Id is tried first');
    PMS_Booking__c b = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(h, d, 2)
    );
    Assert.areEqual(
      second,
      reload(b.Id).Space__c,
      'first is taken, second is used'
    );
    try {
      PMS_BookingService.createBooking(
        PMS_TestDataFactory.hotelRequest(h, d, 2)
      );
      Assert.fail('Expected nothing free');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_TYPE, e.getMessage());
    }
    Test.stopTest();
    Assert.areEqual(
      2,
      [SELECT COUNT() FROM PMS_Booking__c WHERE Site__c = :h.site.Id]
    );
  }

  @isTest
  static void typeBasedSkipsRoomsThatAreSoldForOverlappingDatesOnly() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 2);
    Test.startTest();
    // back-to-back is fine, a shared night is not
    PMS_Booking__c next = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(h, d.addDays(2), 1)
    );
    Test.stopTest();
    Assert.areEqual(h.rooms[0].Id, reload(next.Id).Space__c);
    try {
      PMS_BookingService.createBooking(
        PMS_TestDataFactory.hotelRequest(h, d.addDays(1), 1)
      );
      Assert.fail('Expected nothing free');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_TYPE, e.getMessage());
    }
  }

  // ---------------------------------------------------------------- changeDates / checkIn / move

  @isTest
  static void changeDatesIntoAnOccupiedSpaceThrowsAndLeavesTheBookingAlone() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    book(h, h.rooms[0], d.addDays(7), 2); // someone else holds the room next week
    PMS_Booking__c before = reload(b.Id);
    Test.startTest();
    try {
      PMS_BookingService.changeDates(b.Id, d.addDays(7), d.addDays(9), null);
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(before.Start__c, after.Start__c);
    Assert.areEqual(before.End__c, after.End__c);
    Assert.areEqual(before.Space__c, after.Space__c);
  }

  @isTest
  static void changeDatesOverlappingItsOwnOldDatesDoesNotConflictWithItself() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    Test.startTest();
    PMS_BookingService.changeDates(b.Id, d.addDays(1), d.addDays(3), null);
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(checkIn(d.addDays(1)), after.Start__c);
    Assert.areEqual(checkOut(d.addDays(3)), after.End__c);
    Assert.areEqual(h.rooms[0].Id, after.Space__c);
  }

  @isTest
  static void changeDatesToAFreeOtherRoomWorksAndOccupiedOtherRoomThrows() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(3);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    book(h, h.rooms[1], d.addDays(5), 2);
    Test.startTest();
    try {
      PMS_BookingService.changeDates(
        b.Id,
        d.addDays(5),
        d.addDays(7),
        h.rooms[1].Id
      );
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(h.rooms[0].Id, reload(b.Id).Space__c);
    }
    PMS_BookingService.changeDates(
      b.Id,
      d.addDays(5),
      d.addDays(7),
      h.rooms[2].Id
    );
    Test.stopTest();
    Assert.areEqual(h.rooms[2].Id, reload(b.Id).Space__c);
  }

  @isTest
  static void checkInRoomSwapIntoAnOccupiedRoomThrowsAndFreeSwapWorks() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(3);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    book(h, h.rooms[1], d, 2);
    Test.startTest();
    try {
      PMS_BookingService.checkIn(b.Id, h.rooms[1].Id);
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
    PMS_Booking__c unchanged = reload(b.Id);
    Assert.areEqual('Confirmed', unchanged.Status__c);
    Assert.areEqual(h.rooms[0].Id, unchanged.Space__c);
    PMS_BookingService.checkIn(b.Id, h.rooms[2].Id);
    Test.stopTest();
    PMS_Booking__c done = reload(b.Id);
    Assert.areEqual('Active', done.Status__c);
    Assert.areEqual(h.rooms[2].Id, done.Space__c);
  }

  @isTest
  static void checkInKeepingTheAssignedRoomNeedsNoRecheck() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    PMS_Booking__c b = book(
      h,
      h.rooms[0],
      PMS_TestDataFactory.futureMonday(),
      2
    );
    Test.startTest();
    PMS_BookingService.checkIn(b.Id, null);
    Test.stopTest();
    Assert.areEqual('Active', reload(b.Id).Status__c);
  }

  @isTest
  static void moveIntoAnOccupiedSpaceThrowsButMovingWithinItsOwnDatesDoesNot() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(2);
    Date d = PMS_TestDataFactory.futureMonday();
    PMS_Booking__c b = book(h, h.rooms[0], d, 2);
    book(h, h.rooms[1], d, 2);
    PMS_Booking__c before = reload(b.Id);
    Test.startTest();
    try {
      PMS_BookingService.move(b.Id, h.rooms[1].Id, null);
      Assert.fail('Expected PMS_SlotTakenException');
    } catch (PMS_SlotTakenException e) {
      Assert.areEqual(TAKEN_SPACE, e.getMessage());
    }
    Assert.areEqual(before.Space__c, reload(b.Id).Space__c, 'unchanged');
    // same room, same dates: must not clash with itself
    PMS_BookingService.move(b.Id, h.rooms[0].Id, d);
    // same room, shifted one day (overlaps its own old dates): still fine
    PMS_BookingService.move(b.Id, null, d.addDays(1));
    Test.stopTest();
    PMS_Booking__c after = reload(b.Id);
    Assert.areEqual(before.Start__c.addDays(1), after.Start__c);
    Assert.areEqual(h.rooms[0].Id, after.Space__c);
  }

  // ---------------------------------------------------------------- bulk

  @isTest
  static void lockAndCheckWith200SpacesStaysWithinLimits() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    List<PMS_Space__c> more = new List<PMS_Space__c>();
    for (Integer i = 2; i <= 200; i++) {
      more.add(
        new PMS_Space__c(
          Name = String.valueOf(100 + i),
          RecordTypeId = PMS_TestDataFactory.rt(
            PMS_Space__c.SObjectType,
            'Room'
          ),
          Site__c = h.site.Id,
          Space_Type__c = h.doubleRoom.Id,
          Max_Occupancy__c = 2,
          Bookable__c = true,
          Operational_Status__c = 'Available'
        )
      );
    }
    insert more;
    Set<Id> all = new Set<Id>{ h.rooms[0].Id };
    for (PMS_Space__c s : more) {
      all.add(s.Id);
    }
    Assert.areEqual(200, all.size());
    Date d = PMS_TestDataFactory.futureMonday();
    book(h, h.rooms[0], d, 2);

    Test.startTest();
    Integer queries = Limits.getQueries();
    Set<Id> free = PMS_AvailabilityService.lockAndCheck(
      all,
      checkIn(d),
      checkOut(d.addDays(2)),
      null
    );
    Integer used = Limits.getQueries() - queries;
    Test.stopTest();
    Assert.areEqual(199, free.size());
    Assert.isFalse(free.contains(h.rooms[0].Id));
    Assert.isTrue(
      used <= 2,
      'one lock query plus one busy query, not one per space: ' + used
    );
  }

  // ---------------------------------------------------------------- practitioner appointments

  private static PMS_BookingService.BookingRequest appointment(
    PMS_TestDataFactory.Practice p,
    Datetime startAt
  ) {
    PMS_BookingService.BookingRequest r = new PMS_BookingService.BookingRequest();
    r.module = 'Practice';
    r.siteId = p.site.Id;
    r.practitionerId = p.practitioner.Id;
    r.serviceId = p.service.Id;
    r.accountId = p.client.Id;
    r.startDatetime = startAt;
    return r;
  }

  @isTest
  static void samePractitionerSameTimeIsBlockedAndLeavesOneBooking() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    Datetime t = Datetime.newInstance(
      Date.today().addDays(3),
      Time.newInstance(10, 0, 0, 0)
    );
    Test.startTest();
    PMS_BookingService.createBooking(appointment(p, t));
    try {
      PMS_BookingService.createBooking(appointment(p, t.addMinutes(15)));
      Assert.fail('Expected the overlapping appointment to be blocked');
    } catch (PMS_SlotTakenException e) {
      Assert.isTrue(e.getMessage().contains('already booked'), e.getMessage());
    }
    Test.stopTest();
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM PMS_Booking__c
        WHERE Practitioner__c = :p.practitioner.Id
      ]
    );
  }

  @isTest
  static void practitionerBackToBackAndCancelledAppointmentsDoNotBlock() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    Datetime t = Datetime.newInstance(
      Date.today().addDays(3),
      Time.newInstance(10, 0, 0, 0)
    );
    PMS_Booking__c first = PMS_BookingService.createBooking(appointment(p, t));
    Datetime firstEnd = [SELECT End__c FROM PMS_Booking__c WHERE Id = :first.Id]
    .End__c;
    PMS_BookingService.createBooking(appointment(p, firstEnd)); // starts as the first ends
    update new PMS_Booking__c(Id = first.Id, Status__c = 'Cancelled');
    PMS_BookingService.createBooking(appointment(p, t)); // the cancelled slot is free again
    Assert.areEqual(
      3,
      [
        SELECT COUNT()
        FROM PMS_Booking__c
        WHERE Practitioner__c = :p.practitioner.Id
      ]
    );
  }

  @isTest
  static void lockPractitionerIgnoresNullInputAndHonoursTheExcludedBooking() {
    PMS_TestDataFactory.Practice p = PMS_TestDataFactory.practice();
    Datetime t = Datetime.newInstance(
      Date.today().addDays(3),
      Time.newInstance(10, 0, 0, 0)
    );
    PMS_AvailabilityService.lockPractitionerAndRequireFree(
      null,
      t,
      t.addHours(1),
      null
    );
    PMS_Booking__c b = PMS_BookingService.createBooking(appointment(p, t));
    PMS_AvailabilityService.lockPractitionerAndRequireFree(
      p.practitioner.Id,
      t,
      t.addHours(1),
      b.Id
    ); // moving the booking onto its own slot is not a clash
    Assert.isTrue(true);
  }

  // A lock timeout cannot be staged in a single transaction, so the type-based "skip a locked candidate and
  // try the next one" path (PMS_SlotTakenException caught per candidate) is covered only through the
  // taken-candidate fall-through in typeBasedBookingFallsToTheNextRoomThenRunsOut.
}
