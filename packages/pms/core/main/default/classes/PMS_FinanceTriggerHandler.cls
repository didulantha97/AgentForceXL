/**
 * Keeps invoice and booking totals current whenever charges or payments change, and locks issued
 * money: the amounts of an Issued/Paid/Partially Paid/Overdue invoice and of its Invoiced charges can
 * only change through PMS_CreditNoteService (a credit note), never by direct edit or delete.
 */
@NamespaceAccessible
public without sharing class PMS_FinanceTriggerHandler {
  /** True only while PMS_BillingService.recalcInvoices writes the totals it derives from charges. */
  public static Boolean allowTotals = false;

  @NamespaceAccessible
  public static final Set<String> LOCKED_INVOICE = new Set<String>{
    'Issued',
    'Paid',
    'Partially Paid',
    'Overdue'
  };
  private static final String LOCKED_MSG = 'This amount is locked because the invoice has been issued. Issue a credit note instead.';

  /** Before update/delete on charges: no price, quantity, tax rate, invoice or delete on an Invoiced charge. */
  public static void guardCharges(
    List<PMS_Charge__c> newList,
    Map<Id, PMS_Charge__c> oldMap
  ) {
    if (PMS_CreditNoteService.bypass || oldMap == null) {
      return;
    }
    List<PMS_Charge__c> targets = new List<PMS_Charge__c>();
    Set<Id> invoiceIds = new Set<Id>();
    if (newList == null) {
      targets.addAll(oldMap.values()); // delete
    } else {
      for (PMS_Charge__c c : newList) {
        PMS_Charge__c o = oldMap.get(c.Id);
        if (
          o != null &&
          (c.Quantity__c != o.Quantity__c ||
          c.Unit_Price__c != o.Unit_Price__c ||
          c.Tax_Rate__c != o.Tax_Rate__c ||
          c.Invoice__c != o.Invoice__c)
        ) {
          targets.add(c);
        }
      }
    }
    for (PMS_Charge__c c : targets) {
      PMS_Charge__c o = oldMap.get(c.Id);
      if (o.Status__c == 'Invoiced' && o.Invoice__c != null) {
        invoiceIds.add(o.Invoice__c);
      }
    }
    if (invoiceIds.isEmpty()) {
      return;
    }
    Map<Id, PMS_Invoice__c> invoices = new Map<Id, PMS_Invoice__c>(
      [SELECT Status__c FROM PMS_Invoice__c WHERE Id IN :invoiceIds]
    );
    for (PMS_Charge__c c : targets) {
      PMS_Charge__c o = oldMap.get(c.Id);
      PMS_Invoice__c inv = o.Status__c == 'Invoiced' &&
        o.Invoice__c != null
        ? invoices.get(o.Invoice__c)
        : null;
      if (inv != null && LOCKED_INVOICE.contains(inv.Status__c)) {
        c.addError(LOCKED_MSG);
      }
    }
  }

  /** Before update/delete on invoices: no total changes or delete once issued; credit notes are never edited. */
  public static void guardInvoices(
    List<PMS_Invoice__c> newList,
    Map<Id, PMS_Invoice__c> oldMap
  ) {
    if (PMS_CreditNoteService.bypass || oldMap == null) {
      return;
    }
    if (newList == null) {
      for (PMS_Invoice__c o : oldMap.values()) {
        if (LOCKED_INVOICE.contains(o.Status__c)) {
          o.addError(LOCKED_MSG);
        }
      }
      return;
    }
    for (PMS_Invoice__c n : newList) {
      PMS_Invoice__c o = oldMap.get(n.Id);
      if (o == null || !LOCKED_INVOICE.contains(o.Status__c)) {
        continue;
      }
      if (!allowTotals) {
        // Totals are system-calculated. Keep the issued values rather than failing, so an update that
        // carries a stale copy of the invoice (e.g. only changing Due Date or Status) still saves.
        n.Subtotal__c = o.Subtotal__c;
        n.Tax_Total__c = o.Tax_Total__c;
      }
      if (
        o.Credit_Note_For__c != null &&
        (n.Credit_Note_For__c != o.Credit_Note_For__c ||
        n.Account__c != o.Account__c ||
        n.Booking__c != o.Booking__c ||
        n.Credit_Reason__c != o.Credit_Reason__c)
      ) {
        n.addError('A credit note cannot be edited.');
      }
    }
  }

  public static void onCharges(
    List<PMS_Charge__c> newList,
    List<PMS_Charge__c> oldList
  ) {
    PMS_GuestStatsQueueable.onCharges(newList, oldList); // no-op unless real-time stats are on
    Set<Id> invoiceIds = new Set<Id>();
    Set<Id> bookingIds = new Set<Id>();
    for (
      List<PMS_Charge__c> l : new List<List<PMS_Charge__c>>{ newList, oldList }
    ) {
      if (l == null) {
        continue;
      }
      for (PMS_Charge__c c : l) {
        invoiceIds.add(c.Invoice__c);
        bookingIds.add(c.Booking__c);
      }
    }
    PMS_BillingService.recalcInvoices(invoiceIds);
    PMS_BillingService.recalcBookings(bookingIds);
  }

  public static void onPayments(
    List<PMS_Payment__c> newList,
    List<PMS_Payment__c> oldList
  ) {
    Set<Id> invoiceIds = new Set<Id>();
    Set<Id> bookingIds = new Set<Id>();
    for (
      List<PMS_Payment__c> l : new List<List<PMS_Payment__c>>{
        newList,
        oldList
      }
    ) {
      if (l == null) {
        continue;
      }
      for (PMS_Payment__c p : l) {
        invoiceIds.add(p.Invoice__c);
        bookingIds.add(p.Booking__c);
      }
    }
    invoiceIds.remove(null);
    if (!invoiceIds.isEmpty()) {
      for (PMS_Invoice__c inv : [
        SELECT Booking__c
        FROM PMS_Invoice__c
        WHERE Id IN :invoiceIds
      ]) {
        bookingIds.add(inv.Booking__c);
      }
    }
    PMS_BillingService.recalcInvoices(invoiceIds);
    PMS_BillingService.recalcBookings(bookingIds);
  }
}
