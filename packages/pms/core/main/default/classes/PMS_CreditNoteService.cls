/**
 * Credit notes (kreditfaktura). An issued invoice is never edited: a correction is a new Credit_Note
 * invoice, issued immediately, with one negative line per credited original line at that line's own VAT
 * rate. The original is untouched; if it still has an open balance a Credit Allocation payment lowers it.
 *
 *  - issue:       credit chosen lines by fraction (0-1 of the original line)
 *  - issueAmount: credit an amount incl. VAT spread over the lines in proportion (date-change price difference)
 *
 * Only Invoiced lines on an Issued/Paid/Partially Paid/Overdue invoice can be credited. The original
 * invoice is locked FOR UPDATE, so two concurrent or retried calls can never credit a line twice.
 */
@NamespaceAccessible
public inherited sharing class PMS_CreditNoteService {
  /**
   * Lets the caller write what the finance guard otherwise locks (money fields, voiding Invoiced charges,
   * moving an issued invoice to Void/Credited/Draft, deletes). Set only around the call and restore it
   * afterwards (this service, and the demo-data reset).
   */
  @NamespaceAccessible
  public static Boolean bypass = false;

  /**
   * False (default): everything runs in user mode (CRUD, FLS and sharing of the running user), for staff.
   * True: system mode, for guest and portal callers that were already authorised by their own access check
   * (PMS_BookingManageService). Set it only around the call and restore it afterwards.
   */
  @NamespaceAccessible
  public static Boolean systemMode = false;

  /**
   * System mode skips CRUD and FLS but not sharing, so in system mode the queries and DML run in a
   * without-sharing inner class: guest, portal and scheduled callers work whatever the caller's sharing.
   * Staff (user mode) keep the running user's sharing.
   */
  private without sharing class SystemRunner {
    List<SObject> query(String soql, Map<String, Object> binds) {
      return Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE);
    }
    void doInsert(List<SObject> rows) {
      Database.insert(rows, AccessLevel.SYSTEM_MODE);
    }
    void doUpdate(List<SObject> rows) {
      Database.update(rows, AccessLevel.SYSTEM_MODE);
    }
  }

  private static List<SObject> runQuery(
    String soql,
    Map<String, Object> binds
  ) {
    return systemMode
      ? new SystemRunner().query(soql, binds)
      : Database.queryWithBinds(soql, binds, AccessLevel.USER_MODE);
  }

  private static void runInsert(List<SObject> rows) {
    if (systemMode) {
      new SystemRunner().doInsert(rows);
    } else {
      Database.insert(rows, AccessLevel.USER_MODE);
    }
  }

  private static void runUpdate(List<SObject> rows) {
    if (systemMode) {
      new SystemRunner().doUpdate(rows);
    } else {
      Database.update(rows, AccessLevel.USER_MODE);
    }
  }

  @NamespaceAccessible
  public static final String RECORD_TYPE = 'Credit_Note';
  private static final Decimal TOLERANCE = 0.005;

  @NamespaceAccessible
  public class CreditException extends PMS_Exception {
  }

  private class Line {
    PMS_Charge__c charge;
    Decimal sign; // +1 normal line, -1 for a negative original (discount)
    Decimal origAbs; // |net| of the original line
    Decimal remainingAbs; // |net| not yet credited
    Decimal exact; // signed net to credit, unrounded
    Decimal net; // signed net to credit, rounded to oere
  }

  /** Credits the given original charges by fraction (0-1). A null/empty map credits every Invoiced line in full. */
  @NamespaceAccessible
  public static Id issue(
    Id invoiceId,
    Map<Id, Decimal> chargeFractions,
    String reason
  ) {
    return build(invoiceId, chargeFractions, null, reason);
  }

  /** Credits an amount incl. VAT, spread over the invoice's remaining lines in proportion. */
  @NamespaceAccessible
  public static Id issueAmount(
    Id invoiceId,
    Decimal amountInclVat,
    String reason
  ) {
    if (amountInclVat == null || amountInclVat <= 0) {
      throw new CreditException('The credit amount must be greater than zero.');
    }
    return build(invoiceId, null, amountInclVat, reason);
  }

  private static Id build(
    Id invoiceId,
    Map<Id, Decimal> fractions,
    Decimal amount,
    String reason
  ) {
    if (invoiceId == null) {
      throw new CreditException(
        'An invoice is required to issue a credit note.'
      );
    }
    List<PMS_Invoice__c> found = (List<PMS_Invoice__c>) runQuery(
      'SELECT Id, Status__c, Account__c, Booking__c, Project__c, Matter__c, Currency_Code__c, ' +
      'Credit_Note_For__c, Balance__c FROM PMS_Invoice__c WHERE Id = :invoiceId LIMIT 1 FOR UPDATE',
      new Map<String, Object>{ 'invoiceId' => invoiceId }
    );
    if (found.isEmpty()) {
      throw new CreditException('The invoice was not found.');
    }
    PMS_Invoice__c orig = found[0];
    if (orig.Credit_Note_For__c != null) {
      throw new CreditException('A credit note cannot itself be credited.');
    }
    if (!PMS_FinanceTriggerHandler.LOCKED_INVOICE.contains(orig.Status__c)) {
      throw new CreditException(
        'Only an issued invoice can be credited. A ' +
          orig.Status__c +
          ' invoice can still be edited or voided.'
      );
    }
    List<Line> lines = loadLines(orig.Id);
    if (lines.isEmpty()) {
      throw new CreditException('The invoice has no invoiced lines to credit.');
    }
    Decimal targetNet;
    Decimal targetTax;
    if (amount == null) {
      applyFractions(lines, fractions);
      targetNet = 0;
      targetTax = 0;
      for (Line l : lines) {
        targetNet += nz(l.exact);
        targetTax += nz(l.exact) * nz(l.charge.Tax_Rate__c) / 100;
      }
      targetNet = targetNet.setScale(2, RoundingMode.HALF_UP);
      targetTax = targetTax.setScale(2, RoundingMode.HALF_UP);
    } else {
      applyAmount(lines, amount);
      targetNet = 0;
      for (Line l : lines) {
        targetNet += nz(l.exact);
      }
      targetNet = targetNet.setScale(2, RoundingMode.HALF_UP);
      targetTax = amount - targetNet; // gross is exactly the amount asked for
    }
    // round per line; the last credited line absorbs the oere difference
    Decimal rounded = 0;
    Line last;
    for (Line l : lines) {
      if (l.exact == null || l.exact == 0) {
        continue;
      }
      l.net = l.exact.setScale(2, RoundingMode.HALF_UP);
      rounded += l.net;
      last = l;
    }
    if (last == null || targetNet == 0) {
      throw new CreditException('There is nothing to credit.');
    }
    last.net += targetNet - rounded;

    PMS_Invoice__c cn = new PMS_Invoice__c(
      RecordTypeId = PMS_ModuleConfig.recordTypeId(
        PMS_Invoice__c.SObjectType,
        RECORD_TYPE
      ),
      Account__c = orig.Account__c,
      Booking__c = orig.Booking__c,
      Project__c = orig.Project__c,
      Matter__c = orig.Matter__c,
      Currency_Code__c = orig.Currency_Code__c,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today(),
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0,
      Status__c = 'Issued',
      Credit_Note_For__c = orig.Id,
      Credit_Reason__c = cut(reason, 255)
    );
    runInsert(new List<SObject>{ cn });

    List<PMS_Charge__c> credits = new List<PMS_Charge__c>();
    for (Line l : lines) {
      if (l.net == null || l.net == 0) {
        continue;
      }
      PMS_Charge__c o = l.charge;
      credits.add(
        new PMS_Charge__c(
          Invoice__c = cn.Id,
          Booking__c = o.Booking__c,
          Account__c = o.Account__c,
          Project__c = o.Project__c,
          Matter__c = o.Matter__c,
          Charge_Type__c = o.Charge_Type__c,
          Description__c = cut('Credit: ' + nzs(o.Description__c), 255),
          Quantity__c = 1,
          Unit_Price__c = -l.net,
          Tax_Rate__c = o.Tax_Rate__c,
          Service_Date__c = o.Service_Date__c,
          Credit_For_Charge__c = o.Id,
          Source__c = 'Credit Note',
          Status__c = 'Invoiced'
        )
      );
    }
    runInsert(credits); // the charge trigger totals the credit note and the booking

    Decimal gross = (targetNet + targetTax).setScale(2, RoundingMode.HALF_UP);
    Boolean previous = bypass;
    bypass = true;
    try {
      PMS_Invoice__c totals = new PMS_Invoice__c(
        Id = cn.Id,
        Subtotal__c = -targetNet,
        Tax_Total__c = -targetTax
      );
      runUpdate(new List<SObject>{ totals });
    } finally {
      bypass = previous;
    }

    Decimal balance = orig.Balance__c == null ? 0 : orig.Balance__c;
    if (balance > 0 && gross > 0) {
      Decimal allocated = Math.min(gross, balance);
      // The same amount is posted on the invoice and on the credit note, so both net to zero.
      // The credit-note side reads as negative in PMS_BillingService.signedAmount.
      runInsert(
        new List<PMS_Payment__c>{
          allocation(orig.Id, orig, allocated, String.valueOf(cn.Id)),
          allocation(cn.Id, orig, allocated, String.valueOf(cn.Id) + ':cn')
        }
      );
    }
    return cn.Id;
  }

  /** A Credit Allocation payment (always positive) on the given invoice. */
  @NamespaceAccessible
  public static PMS_Payment__c allocation(
    Id invoiceId,
    PMS_Invoice__c orig,
    Decimal amount,
    String reference
  ) {
    return new PMS_Payment__c(
      Invoice__c = invoiceId,
      Account__c = orig.Account__c,
      Booking__c = orig.Booking__c,
      Amount__c = amount.setScale(2, RoundingMode.HALF_UP),
      Payment_Type__c = 'Credit Allocation',
      Status__c = 'Succeeded',
      Method__c = 'Other',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = reference
    );
  }

  private static List<Line> loadLines(Id invoiceId) {
    List<Line> lines = new List<Line>();
    Map<Id, Line> byId = new Map<Id, Line>();
    for (
      PMS_Charge__c c : (List<PMS_Charge__c>) runQuery(
        'SELECT Id, Booking__c, Account__c, Project__c, Matter__c, Charge_Type__c, Description__c, ' +
          'Quantity__c, Unit_Price__c, Tax_Rate__c, Service_Date__c FROM PMS_Charge__c ' +
          'WHERE Invoice__c = :invoiceId AND Status__c = \'Invoiced\' ORDER BY CreatedDate, Id',
        new Map<String, Object>{ 'invoiceId' => invoiceId }
      )
    ) {
      Line l = new Line();
      l.charge = c;
      Decimal n = nz(c.Quantity__c) * nz(c.Unit_Price__c);
      l.sign = n < 0 ? -1 : 1;
      l.origAbs = n.abs();
      l.remainingAbs = l.origAbs;
      lines.add(l);
      byId.put(c.Id, l);
    }
    Set<Id> originalIds = byId.keySet();
    for (
      PMS_Charge__c cr : (List<PMS_Charge__c>) runQuery(
        'SELECT Credit_For_Charge__c, Quantity__c, Unit_Price__c FROM PMS_Charge__c ' +
        'WHERE Credit_For_Charge__c IN :originalIds AND Status__c != \'Void\'',
        new Map<String, Object>{ 'originalIds' => originalIds }
      )
    ) {
      Line l = byId.get(cr.Credit_For_Charge__c);
      l.remainingAbs -= (nz(cr.Quantity__c) * nz(cr.Unit_Price__c)).abs();
    }
    for (Line l : lines) {
      if (l.remainingAbs < 0) {
        l.remainingAbs = 0;
      }
    }
    return lines;
  }

  private static void applyFractions(
    List<Line> lines,
    Map<Id, Decimal> fractions
  ) {
    Boolean all = fractions == null || fractions.isEmpty();
    Set<Id> known = new Set<Id>();
    for (Line l : lines) {
      known.add(l.charge.Id);
      Decimal f = all ? 1 : fractions.get(l.charge.Id);
      if (f == null || f == 0) {
        l.exact = 0;
        continue;
      }
      if (f < 0 || f > 1) {
        throw new CreditException('A credit fraction must be between 0 and 1.');
      }
      Decimal credit = l.origAbs * f;
      if (
        credit.setScale(2, RoundingMode.HALF_UP) > l.remainingAbs + TOLERANCE
      ) {
        throw new CreditException(
          'Cannot credit more than what is left on a line: ' +
            l.remainingAbs.setScale(2) +
            ' remains, ' +
            credit.setScale(2, RoundingMode.HALF_UP) +
            ' requested.'
        );
      }
      l.exact = l.sign * credit;
    }
    if (!all) {
      for (Id k : fractions.keySet()) {
        if (!known.contains(k)) {
          throw new CreditException(
            'A charge to credit is not an invoiced line of this invoice.'
          );
        }
      }
    }
  }

  private static void applyAmount(List<Line> lines, Decimal amount) {
    Decimal remainingGross = 0;
    for (Line l : lines) {
      remainingGross +=
        l.sign *
        l.remainingAbs *
        (1 + nz(l.charge.Tax_Rate__c) / 100);
    }
    if (remainingGross <= 0 || amount > remainingGross + TOLERANCE) {
      throw new CreditException(
        'Cannot credit more than what is left on the invoice (' +
          remainingGross.setScale(2) +
          ' incl. VAT).'
      );
    }
    Decimal k = amount / remainingGross;
    for (Line l : lines) {
      l.exact = l.sign * l.remainingAbs * k;
    }
  }

  private static String cut(String s, Integer max) {
    return s == null || s.length() <= max ? s : s.substring(0, max);
  }

  private static String nzs(String s) {
    return s == null ? '' : s;
  }

  private static Decimal nz(Decimal d) {
    return d == null ? 0 : d;
  }
}
