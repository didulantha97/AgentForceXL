/**
 * Staff quick action on Case: send a maintenance request to a vendor as a work order.
 * Runs with sharing; reads use WITH USER_MODE and PMS_WorkOrderService.createFromCase writes in user mode.
 * Vendors are Accounts whose PMS Party Role includes Vendor (no site-to-vendor link exists, so all vendors are listed).
 */
public with sharing class PMS_CaseWorkOrderController {
  private static final Integer VENDOR_LIMIT = 500;

  public class Option {
    @AuraEnabled
    public String label;
    @AuraEnabled
    public String value;
    Option(String label, String value) {
      this.label = label;
      this.value = value;
    }
  }

  public class Context {
    @AuraEnabled
    public Id caseId;
    @AuraEnabled
    public String caseNumber;
    @AuraEnabled
    public String subject;
    @AuraEnabled
    public String description;
    @AuraEnabled
    public Id siteId;
    @AuraEnabled
    public String siteName;
    @AuraEnabled
    public List<Option> vendors = new List<Option>();
  }

  @AuraEnabled
  public static Context getContext(Id caseId) {
    try {
      List<Case> cases = [
        SELECT
          Id,
          CaseNumber,
          Subject,
          Description,
          PMS_Site__c,
          PMS_Site__r.Name
        FROM Case
        WHERE Id = :caseId
        WITH USER_MODE
      ];
      if (cases.isEmpty()) {
        throw new PMS_Exception(
          'Case not found or you do not have access to it.'
        );
      }
      Context ctx = new Context();
      ctx.caseId = cases[0].Id;
      ctx.caseNumber = cases[0].CaseNumber;
      ctx.subject = cases[0].Subject;
      ctx.description = cases[0].Description;
      ctx.siteId = cases[0].PMS_Site__c;
      ctx.siteName = cases[0].PMS_Site__r == null
        ? null
        : cases[0].PMS_Site__r.Name;
      for (Account a : [
        SELECT Id, Name
        FROM Account
        WHERE
          PMS_Party_Role__c INCLUDES ('Vendor')
          AND PMS_Vendor_Inactive__c = FALSE
        WITH USER_MODE
        ORDER BY Name
        LIMIT :VENDOR_LIMIT
      ]) {
        ctx.vendors.add(new Option(a.Name, a.Id));
      }
      return ctx;
    } catch (Exception ex) {
      throw auraError(ex);
    }
  }

  @AuraEnabled
  public static Id create(Id caseId, Id vendorId, String description) {
    try {
      return PMS_WorkOrderService.createFromCase(caseId, vendorId, description);
    } catch (Exception ex) {
      throw auraError(ex);
    }
  }

  private static AuraHandledException auraError(Exception ex) {
    String msg = ex.getMessage();
    if (ex instanceof DmlException) {
      msg = ((DmlException) ex).getDmlMessage(0);
    }
    AuraHandledException a = new AuraHandledException(msg);
    a.setMessage(msg);
    return a;
  }
}
