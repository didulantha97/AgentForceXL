/**
 * Booking page panel "Record manual refund" (LWC pmsRecordRefund). Staff who hold the PMS_Record_Manual_Refund
 * custom permission record that the guest was paid back by cash or bank transfer. The permission, the amount
 * (at most Refund Due) and the method are checked again in PMS_RefundService.recordManualRefund.
 */
public with sharing class PMS_RefundController {
  public class Due {
    @AuraEnabled
    public Decimal amount;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public String status;
  }

  @AuraEnabled
  public static Due getDue(Id bookingId) {
    if (!FeatureManagement.checkPermission(PMS_RefundService.PERMISSION)) {
      throw new AuraHandledException(
        'You do not have permission to record a manual refund.'
      );
    }
    List<PMS_Booking__c> bs = [
      SELECT Id, Refund_Due__c, Refund_Status__c, Site__r.Currency_Code__c
      FROM PMS_Booking__c
      WHERE Id = :bookingId
      WITH USER_MODE
      LIMIT 1
    ];
    if (bs.isEmpty()) {
      throw new AuraHandledException('Booking not found.');
    }
    Due d = new Due();
    d.amount = bs[0].Refund_Due__c == null ? 0 : bs[0].Refund_Due__c;
    d.currencyCode = bs[0].Site__r?.Currency_Code__c;
    d.status = bs[0].Refund_Status__c;
    return d;
  }

  @AuraEnabled
  public static void recordRefund(
    Id bookingId,
    Decimal amount,
    String method,
    String reference
  ) {
    try {
      // the user must be able to see (and edit) the booking before anything is written
      List<PMS_Booking__c> visible = [
        SELECT Id
        FROM PMS_Booking__c
        WHERE Id = :bookingId
        WITH USER_MODE
        LIMIT 1
      ];
      if (visible.isEmpty()) {
        throw new PMS_Exception('Booking not found.');
      }
      PMS_RefundService.recordManualRefund(
        bookingId,
        amount,
        method,
        reference
      );
    } catch (PMS_Exception e) {
      throw new AuraHandledException(e.getMessage());
    }
  }
}
