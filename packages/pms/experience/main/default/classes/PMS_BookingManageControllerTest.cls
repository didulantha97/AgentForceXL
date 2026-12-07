/**
 * Aura wrapper for guest booking management: success paths pass through, every failure becomes an
 * AuraHandledException (PMS_Exception text kept, anything else replaced by a generic message).
 */
@isTest
private class PMS_BookingManageControllerTest {
  private static final String KEY = 'k'.repeat(64);

  private class OkMock implements HttpCalloutMock {
    public HttpResponse respond(HttpRequest req) {
      HttpResponse res = new HttpResponse();
      res.setHeader('Content-Type', 'application/json');
      res.setStatusCode(200);
      res.setBody('{"id":"re_1","status":"succeeded"}');
      return res;
    }
  }

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.hotel(2);
  }

  private static PMS_Booking__c booking(Integer daysAhead, Integer nights) {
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
    PMS_Booking__c b = PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(
        h,
        Date.today().addDays(daysAhead),
        nights
      )
    );
    update new PMS_Booking__c(Id = b.Id, Web_Access_Key__c = KEY);
    return b;
  }

  @isTest
  static void getBookingReturnsTheViewForTheKeyHolder() {
    PMS_Booking__c b = booking(10, 2);
    Test.startTest();
    PMS_BookingManageService.BookingView v = PMS_BookingManageController.getBooking(
      b.Id,
      KEY
    );
    Test.stopTest();
    Assert.areEqual(b.Id, v.bookingId);
    Assert.areEqual(2, v.nights);
    Assert.areEqual(Date.today().addDays(10), v.startDate);
  }

  @isTest
  static void wrongKeyOrNullIdIsRefusedOnEveryEntryPoint() {
    PMS_Booking__c b = booking(10, 2);
    Date s = Date.today().addDays(20);
    Date e = Date.today().addDays(22);
    Integer refused = 0;
    for (Integer i = 0; i < 5; i++) {
      Id id = i == 4 ? null : b.Id;
      try {
        if (i == 0) {
          PMS_BookingManageController.getBooking(id, 'wrong');
        } else if (i == 1) {
          PMS_BookingManageController.quoteCancel(id, 'wrong');
        } else if (i == 2) {
          PMS_BookingManageController.cancelBooking(id, 'wrong', 'x');
        } else if (i == 3) {
          PMS_BookingManageController.quoteChange(id, 'wrong', s, e);
        } else {
          PMS_BookingManageController.changeDates(id, KEY, s, e);
        }
        Assert.fail('entry point ' + i + ' must refuse');
      } catch (AuraHandledException ex) {
        refused++;
        Assert.areEqual('Booking not found.', ex.getMessage());
      }
    }
    Assert.areEqual(5, refused);
    Assert.areEqual(
      'Confirmed',
      [SELECT Status__c FROM PMS_Booking__c WHERE Id = :b.Id].Status__c
    );
  }

  @isTest
  static void quoteAndCancelWithoutPaymentsCancelsTheBooking() {
    PMS_Booking__c b = booking(10, 2);
    Test.setMock(HttpCalloutMock.class, new OkMock());
    Test.startTest();
    PMS_BookingManageService.CancelQuote q = PMS_BookingManageController.quoteCancel(
      b.Id,
      KEY
    );
    PMS_BookingManageService.ActionResult r = PMS_BookingManageController.cancelBooking(
      b.Id,
      KEY,
      'Plans changed'
    );
    Test.stopTest();
    Assert.isTrue(q.allowed);
    Assert.isTrue(r.success);
    Assert.areEqual(
      'Cancelled',
      [SELECT Status__c FROM PMS_Booking__c WHERE Id = :b.Id].Status__c
    );
  }

  @isTest
  static void cancelAfterCancelIsRefusedAsAnAuraError() {
    PMS_Booking__c b = booking(10, 2);
    Test.setMock(HttpCalloutMock.class, new OkMock());
    PMS_BookingManageController.cancelBooking(b.Id, KEY, null);
    try {
      PMS_BookingManageController.cancelBooking(b.Id, KEY, null);
      Assert.fail('second cancel must not succeed');
    } catch (AuraHandledException ex) {
      Assert.isTrue(String.isNotBlank(ex.getMessage()));
      Assert.areNotEqual(
        'Something went wrong. Please try again or contact us.',
        ex.getMessage(),
        'business refusals keep their own text'
      );
    }
  }

  @isTest
  static void quoteChangeAndChangeDatesMoveTheStay() {
    PMS_Booking__c b = booking(10, 2);
    PMS_Payment_Policy__c pol = new PMS_Payment_Policy__c(
      Name = 'Test',
      Active__c = true,
      Guarantee_Method__c = 'None',
      Free_Cancellation_Hours__c = 24,
      Late_Cancel_Basis__c = 'Fixed Amount',
      Late_Cancel_Value__c = 500,
      Fee_Tax_Rate__c = 0,
      Non_Refundable__c = false,
      Free_Change_Hours__c = 24
    );
    insert pol;
    update new PMS_Site__c(
      Id = [SELECT Id FROM PMS_Site__c LIMIT 1]
      .Id,
      Payment_Policy__c = pol.Id
    );
    Date s = Date.today().addDays(20);
    Date e = Date.today().addDays(22);
    Test.startTest();
    PMS_BookingManageService.ChangeQuote q = PMS_BookingManageController.quoteChange(
      b.Id,
      KEY,
      s,
      e
    );
    Assert.isTrue(q.allowed, 'blocked: ' + q.blockedReason);
    PMS_BookingManageService.ActionResult r = PMS_BookingManageController.changeDates(
      b.Id,
      KEY,
      s,
      e
    );
    Test.stopTest();
    Assert.isTrue(r.success);
    PMS_Booking__c after = [
      SELECT Start__c, End__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.isTrue(after.Start__c.date() <= s.addDays(1));
    Assert.isTrue(after.End__c > after.Start__c);
  }

  @isTest
  static void changeToInvalidRangeIsRefused() {
    PMS_Booking__c b = booking(10, 2);
    try {
      PMS_BookingManageController.changeDates(
        b.Id,
        KEY,
        Date.today().addDays(22),
        Date.today().addDays(20)
      );
      Assert.fail('end before start');
    } catch (AuraHandledException ex) {
      Assert.isTrue(String.isNotBlank(ex.getMessage()));
    }
    Assert.areEqual(
      Date.today().addDays(10),
      [SELECT Start__c FROM PMS_Booking__c WHERE Id = :b.Id].Start__c.date()
    );
  }
}
