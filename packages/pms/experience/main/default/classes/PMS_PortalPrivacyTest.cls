@isTest
private class PMS_PortalPrivacyTest {
  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.hotel(2);
  }

  private static Contact me() {
    return [SELECT Id, AccountId FROM Contact WHERE LastName = 'Guest' LIMIT 1];
  }

  private static PMS_Booking__c bookingFor(
    Contact c,
    Account a,
    Integer daysAhead
  ) {
    PMS_ExperienceTestFactory.Hotel h = new PMS_ExperienceTestFactory.Hotel();
    h.site = [SELECT Id FROM PMS_Site__c LIMIT 1];
    h.doubleRoom = [SELECT Id FROM PMS_Space_Type__c LIMIT 1];
    h.plan = [SELECT Id FROM PMS_Rate_Plan__c LIMIT 1];
    h.guestAccount = a;
    h.guest = c;
    return PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(
        h,
        Date.today().addDays(daysAhead),
        2
      )
    );
  }

  @isTest
  static void exportReturnsOnlyTheUsersOwnData() {
    Contact mine = me();
    Account otherAcct = PMS_ExperienceTestFactory.account('Other Co');
    Contact other = PMS_ExperienceTestFactory.contact(otherAcct.Id, 'Stranger');
    PMS_Booking__c b1 = bookingFor(
      mine,
      [SELECT Id FROM Account WHERE Id = :mine.AccountId],
      10
    );
    PMS_Booking__c b2 = bookingFor(other, otherAcct, 20);
    PMS_PortalPrivacyController.testContactId = mine.Id;
    PMS_PortalPrivacyController.MyData d = PMS_PortalPrivacyController.getMyData();
    Assert.areEqual('Guest', d.contact.get('lastName'));
    Assert.areEqual(1, d.bookings.size());
    Assert.areEqual(
      [SELECT Name FROM PMS_Booking__c WHERE Id = :b1.Id].Name,
      d.bookings[0].get('number')
    );
    Assert.isFalse(JSON.serialize(d).contains('Stranger'));
    Assert.isFalse(d.truncated);
    Assert.isNull(d.openRequest);
  }

  @isTest
  static void requestOnlyCreatesARequestAndDeletesNothing() {
    Contact mine = me();
    bookingFor(mine, [SELECT Id FROM Account WHERE Id = :mine.AccountId], 10);
    PMS_PortalPrivacyController.testContactId = mine.Id;
    Integer bookings = [SELECT COUNT() FROM PMS_Booking__c];
    PMS_PortalPrivacyController.RequestInfo r = PMS_PortalPrivacyController.requestErasure(
      'Please erase'
    );
    Assert.areEqual('Requested', r.status);
    PMS_Erasure_Request__c saved = [
      SELECT Contact__c, Reason__c, Requested_At__c
      FROM PMS_Erasure_Request__c
    ];
    Assert.areEqual(mine.Id, saved.Contact__c);
    Assert.isNotNull(saved.Requested_At__c);
    Assert.areEqual(bookings, [SELECT COUNT() FROM PMS_Booking__c]);
    Contact after = [
      SELECT LastName, PMS_Anonymised__c
      FROM Contact
      WHERE Id = :mine.Id
    ];
    Assert.areEqual(
      'Guest',
      after.LastName,
      'nothing anonymised before approval'
    );
    Assert.areNotEqual(true, after.PMS_Anonymised__c);
    Assert.areEqual(
      'Requested',
      PMS_PortalPrivacyController.getMyData().openRequest.status
    );
  }

  @isTest
  static void aSecondOpenRequestIsRefused() {
    PMS_PortalPrivacyController.testContactId = me().Id;
    PMS_PortalPrivacyController.requestErasure(null);
    try {
      PMS_PortalPrivacyController.requestErasure(null);
      Assert.fail('duplicate');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('open request'));
    }
    Assert.areEqual(1, [SELECT COUNT() FROM PMS_Erasure_Request__c]);
  }

  @isTest
  static void nonPortalUsersAreRefused() {
    try {
      PMS_PortalPrivacyController.getMyData();
      Assert.fail('internal user has no contact');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('customer accounts'));
    }
  }
}
