/**
 * Thin Aura controller for the guest "manage my booking" component (pmsMyBookingManage). Runs without
 * sharing because Site guest users have no record access; PMS_BookingManageService decides access
 * (portal account match or the booking's access key) before it touches anything.
 */
public without sharing class PMS_BookingManageController {
  @AuraEnabled
  public static PMS_BookingManageService.BookingView getBooking(
    Id bookingId,
    String accessKey
  ) {
    try {
      return PMS_BookingManageService.view(bookingId, accessKey);
    } catch (Exception e) {
      throw handled(e);
    }
  }

  @AuraEnabled
  public static PMS_BookingManageService.CancelQuote quoteCancel(
    Id bookingId,
    String accessKey
  ) {
    try {
      return PMS_BookingManageService.quoteCancel(bookingId, accessKey);
    } catch (Exception e) {
      throw handled(e);
    }
  }

  @AuraEnabled
  public static PMS_BookingManageService.ActionResult cancelBooking(
    Id bookingId,
    String accessKey,
    String reason
  ) {
    try {
      return PMS_BookingManageService.cancel(bookingId, accessKey, reason);
    } catch (Exception e) {
      throw handled(e);
    }
  }

  @AuraEnabled
  public static PMS_BookingManageService.ChangeQuote quoteChange(
    Id bookingId,
    String accessKey,
    Date newStart,
    Date newEnd
  ) {
    try {
      return PMS_BookingManageService.quoteChange(
        bookingId,
        accessKey,
        newStart,
        newEnd
      );
    } catch (Exception e) {
      throw handled(e);
    }
  }

  @AuraEnabled
  public static PMS_BookingManageService.ActionResult changeDates(
    Id bookingId,
    String accessKey,
    Date newStart,
    Date newEnd
  ) {
    try {
      return PMS_BookingManageService.changeDates(
        bookingId,
        accessKey,
        newStart,
        newEnd
      );
    } catch (Exception e) {
      throw handled(e);
    }
  }

  private static AuraHandledException handled(Exception e) {
    String msg = e instanceof PMS_Exception
      ? e.getMessage()
      : 'Something went wrong. Please try again or contact us.';
    if (!(e instanceof PMS_Exception)) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS manage booking: ' + e.getMessage() + '\n' + e.getStackTraceString()
      );
    }
    AuraHandledException ex = new AuraHandledException(msg);
    ex.setMessage(msg);
    return ex;
  }
}
