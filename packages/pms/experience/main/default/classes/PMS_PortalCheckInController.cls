/**
 * Online check-in for signed-in customers (LWC pmsMyCheckIn). Runs without sharing; the booking is resolved with
 * PMS_CheckInService.resolveForAccount (Booking.Account__c = the user's Contact.AccountId), the portal twin of the
 * emailed-link path (PMS_GuestCheckInController, booking id + key). Both end in PMS_CheckInService.describe/submit.
 */
public without sharing class PMS_PortalCheckInController {
  /** Stays and appointments of the account that offer online check-in now (done ones marked done). */
  @AuraEnabled
  public static List<PMS_CheckInService.Eligible> getCheckIns() {
    try {
      return PMS_CheckInService.forAccount(PMS_PortalContext.accountId());
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal check-in');
    }
  }

  /** formJson: see PMS_CheckInService.Form. Includes the optional signature and the ID image (base64). */
  @AuraEnabled
  public static List<PMS_CheckInService.Eligible> submitCheckIn(
    Id bookingId,
    String formJson
  ) {
    try {
      Id acct = PMS_PortalContext.accountId();
      PMS_Booking__c b = PMS_CheckInService.resolveForAccount(bookingId, acct);
      PMS_CheckInService.submit(b, formJson, 'Customer Portal');
      return PMS_CheckInService.forAccount(acct);
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal check-in');
    }
  }
}
