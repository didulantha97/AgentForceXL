/**
 * Double-booking protection on the public site: getPayLink locks the held booking (not the room row) and re-checks its room
 * with a plain read before the Stripe callout, the slot-taken error is mapped for the booking page, and a payment on a released hold is flagged for refund.
 *
 * The booking trigger rejects overlapping inserts, so the clash is staged by saving the competing booking first,
 * deleting it, taking the room with the hold, and undeleting it (undelete does not run the overlap check). That is
 * the state a lost race leaves behind.
 */
@isTest
private class PMS_SlotTakenTest {
  private static final String TZ = 'Europe/Stockholm';

  private class CountingStripeMock implements HttpCalloutMock {
    public Integer calls = 0;
    public HttpResponse respond(HttpRequest req) {
      calls++;
      HttpResponse res = new HttpResponse();
      res.setStatusCode(200);
      res.setBody(
        '{"id":"cs_test_1","url":"https://checkout.stripe.com/c/pay/cs_test_1","expires_at":' +
          (Datetime.now().addMinutes(35).getTime() / 1000) +
          '}'
      );
      return res;
    }
  }

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.grantPmsAccess(
      new List<String>{ 'PMS_Core_Admin', 'PMS_Stripe_Access' }
    );
    insert new PMS_Settings__c(
      SetupOwnerId = UserInfo.getOrganizationId(),
      Checkout_Return_URL__c = 'https://example.com/pay'
    );
  }

  private static String guestJson(String lastName) {
    return JSON.serialize(
      new Map<String, Object>{
        'firstName' => 'Web',
        'lastName' => lastName,
        'email' => lastName.toLowerCase() + '@example.com',
        'phone' => '+46 70 000 00 00',
        'notes' => '',
        'website' => '',
        'elapsedMs' => 8000
      }
    );
  }

  private static PMS_Booking__c competitor(
    Id siteId,
    Id roomId,
    Datetime s,
    Datetime e
  ) {
    PMS_Booking__c c = new PMS_Booking__c(
      RecordTypeId = PMS_ModuleConfig.bookingRecordTypeId('Hotel'),
      Site__c = siteId,
      Space__c = roomId,
      Start__c = s,
      End__c = e,
      Status__c = 'Confirmed'
    );
    insert c;
    return c;
  }

  private static Id lowestRoom(PMS_ExperienceTestFactory.Hotel h) {
    List<Id> ids = new List<Id>();
    for (PMS_Space__c r : h.rooms) {
      ids.add(r.Id);
    }
    ids.sort();
    return ids[0];
  }

  /** Books a stay hold and leaves a Confirmed competing booking on the same room and nights. */
  private static PMS_PublicBookingController.BookingResult holdWithClash(
    PMS_ExperienceTestFactory.Hotel h,
    Date arrive
  ) {
    Id room = lowestRoom(h);
    PMS_Booking__c c = competitor(
      h.site.Id,
      room,
      PMS_DateUtil.toDatetime(arrive, Time.newInstance(15, 0, 0, 0), TZ),
      PMS_DateUtil.toDatetime(
        arrive.addDays(1),
        Time.newInstance(11, 0, 0, 0),
        TZ
      )
    );
    delete c;
    PMS_PublicBookingController.BookingResult r = PMS_PublicBookingController.bookStay(
      h.site.Id,
      h.doubleRoom.Id,
      String.valueOf(arrive),
      String.valueOf(arrive.addDays(1)),
      1,
      0,
      guestJson('Holder')
    );
    Assert.areEqual(
      room,
      [SELECT Space__c FROM PMS_Booking__c WHERE Id = :r.bookingId].Space__c,
      'the hold took the room the competitor had'
    );
    undelete c;
    return r;
  }

  // ---------------------------------------------------------------- getPayLink

  @isTest
  static void payLinkStillWorksWhenTheRoomIsFree() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
    Date arrive = PMS_ExperienceTestFactory.futureMonday();
    PMS_PublicBookingController.BookingResult r = PMS_PublicBookingController.bookStay(
      h.site.Id,
      h.doubleRoom.Id,
      String.valueOf(arrive),
      String.valueOf(arrive.addDays(2)),
      1,
      0,
      guestJson('Happy')
    );
    CountingStripeMock m = new CountingStripeMock();
    Test.setMock(HttpCalloutMock.class, m);
    Test.startTest();
    PMS_PublicBookingController.PayLink link = PMS_PublicBookingController.getPayLink(
      r.bookingId,
      r.accessKey
    );
    Test.stopTest();
    Assert.isTrue(link.url.startsWith('https://checkout.stripe.com/'));
    Assert.areEqual(1, m.calls);
  }

  @isTest
  static void payLinkRefusesAStayWhoseRoomWasTakenAndNeverCallsStripe() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
    PMS_PublicBookingController.BookingResult r = holdWithClash(
      h,
      PMS_ExperienceTestFactory.futureMonday()
    );
    CountingStripeMock m = new CountingStripeMock();
    Test.setMock(HttpCalloutMock.class, m);
    Test.startTest();
    try {
      PMS_PublicBookingController.getPayLink(r.bookingId, r.accessKey);
      Assert.fail('Expected the slot-taken error');
    } catch (AuraHandledException e) {
      Assert.isTrue(
        e.getMessage().startsWith('PMS_SLOT_TAKEN|'),
        'code prefix: ' + e.getMessage()
      );
      Assert.isTrue(
        e.getMessage().contains('room was just booked'),
        'stay wording: ' + e.getMessage()
      );
    }
    Test.stopTest();
    Assert.areEqual(
      0,
      m.calls,
      'no Stripe request, so no session and no charge'
    );
  }

  @isTest
  static void payLinkUsesAppointmentWordingForAnAppointmentHold() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(1);
    PMS_ExperienceTestFactory.Practice p = PMS_ExperienceTestFactory.practice();
    Date day = PMS_ExperienceTestFactory.futureMonday();
    List<PMS_PublicBookingController.Slot> slots = PMS_PublicBookingController.getAppointmentSlots(
      p.service.Id,
      p.practitioner.Id,
      String.valueOf(day)
    );
    Assert.isFalse(slots.isEmpty());
    PMS_PublicBookingController.BookingResult r = PMS_PublicBookingController.bookAppointment(
      p.service.Id,
      slots[0].practitionerId,
      JSON.serialize(slots[0].startAt).remove('"'),
      guestJson('Patient')
    );
    PMS_Booking__c hold = [
      SELECT Start__c, End__c
      FROM PMS_Booking__c
      WHERE Id = :r.bookingId
    ];
    // Appointments carry no room of their own; give the hold one that a competing booking also holds.
    PMS_Booking__c c = competitor(
      h.site.Id,
      h.rooms[0].Id,
      hold.Start__c,
      hold.End__c
    );
    delete c;
    update new PMS_Booking__c(Id = hold.Id, Space__c = h.rooms[0].Id);
    undelete c;

    CountingStripeMock m = new CountingStripeMock();
    Test.setMock(HttpCalloutMock.class, m);
    Test.startTest();
    try {
      PMS_PublicBookingController.getPayLink(r.bookingId, r.accessKey);
      Assert.fail('Expected the slot-taken error');
    } catch (AuraHandledException e) {
      Assert.isTrue(
        e.getMessage().startsWith('PMS_SLOT_TAKEN|'),
        e.getMessage()
      );
      Assert.isTrue(
        e.getMessage().contains('time slot was just taken'),
        'appointment wording: ' + e.getMessage()
      );
    }
    Test.stopTest();
    Assert.areEqual(0, m.calls);
  }

  // ---------------------------------------------------------------- Stripe webhook

  @isTest
  static void paymentOnAReleasedWebsiteHoldIsFlaggedForRefundOnceOnly() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
    Date arrive = PMS_ExperienceTestFactory.futureMonday();
    PMS_PublicBookingController.BookingResult r = PMS_PublicBookingController.bookStay(
      h.site.Id,
      h.doubleRoom.Id,
      String.valueOf(arrive),
      String.valueOf(arrive.addDays(1)),
      1,
      0,
      guestJson('Latepay')
    );
    // the hold lapses and is released, but its invoice is still open when the guest pays
    update new PMS_Booking__c(Id = r.bookingId, Status__c = 'Cancelled');
    PMS_Invoice__c inv = [
      SELECT Id, Name, Status__c
      FROM PMS_Invoice__c
      WHERE Booking__c = :r.bookingId
      LIMIT 1
    ];
    if (inv.Status__c == 'Void' || inv.Status__c == 'Credited') {
      update new PMS_Invoice__c(Id = inv.Id, Status__c = 'Issued'); // the race this guards against: still open
    }
    Map<String, Object> event = new Map<String, Object>{
      'type' => 'checkout.session.completed',
      'created' => 1893456000,
      'data' => new Map<String, Object>{
        'object' => new Map<String, Object>{
          'id' => 'cs_late',
          'payment_intent' => 'pi_late',
          'amount_total' => (r.amount * 100).longValue(),
          'currency' => 'sek',
          'payment_status' => 'paid',
          'metadata' => new Map<String, Object>{ 'invoiceNumber' => inv.Name }
        }
      }
    };
    Test.startTest();
    PMS_StripeWebhook.handle(event);
    PMS_Booking__c after = [
      SELECT Status__c, Refund_Due__c, Refund_Status__c
      FROM PMS_Booking__c
      WHERE Id = :r.bookingId
    ];
    Assert.areEqual('Cancelled', after.Status__c, 'never confirmed');
    Assert.areEqual('Manual', after.Refund_Status__c);
    PMS_ExperienceTestFactory.num(r.amount, after.Refund_Due__c, 'refund due');

    PMS_StripeWebhook.handle(event); // Stripe retry
    Test.stopTest();
    after = [
      SELECT Status__c, Refund_Due__c, Refund_Status__c
      FROM PMS_Booking__c
      WHERE Id = :r.bookingId
    ];
    PMS_ExperienceTestFactory.num(
      r.amount,
      after.Refund_Due__c,
      'not added twice'
    );
    Assert.areEqual('Cancelled', after.Status__c);
    List<PMS_Payment__c> pays = [
      SELECT Payment_Type__c, Invoice__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = 'pi_late'
    ];
    Assert.areEqual(1, pays.size());
    Assert.areEqual('Refund Due', pays[0].Payment_Type__c);
    Assert.isNull(pays[0].Invoice__c, 'not applied to the dead invoice');
  }
}
