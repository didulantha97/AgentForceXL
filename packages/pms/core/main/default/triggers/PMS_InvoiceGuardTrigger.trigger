/** Locks issued invoices: totals cannot be edited and the invoice cannot be deleted; credit notes are never edited. */
trigger PMS_InvoiceGuardTrigger on PMS_Invoice__c(
  before update,
  before delete
) {
  if (Trigger.isUpdate) {
    PMS_FinanceTriggerHandler.guardInvoices(Trigger.new, Trigger.oldMap);
  } else {
    PMS_FinanceTriggerHandler.guardInvoices(null, Trigger.oldMap);
  }
}
