/**
 * Guest self-service for an upcoming hotel booking: see the cancellation terms, cancel, change dates.
 * Called only from PMS_BookingManageController, which runs without sharing because Site guest users have
 * no record access. Access is decided here, never by the caller:
 *   - a portal user, when Booking.Account = the user's Contact.Account, or
 *   - anyone holding the booking's Web_Access_Key__c (constant-time compare, exact case).
 * Anything else gets the same "Booking not found." as a forged id.
 *
 * Money rules
 *   Cancel   fee = PMS_PolicyService.feeFor(..., 'Cancelled') (non-refundable policies charge the full stay,
 *            never more than the booking total). Refund = paid - fee through PMS_RefundService.
 *   Change   allowed until Free_Change_Hours (fallback Free_Cancellation_Hours). The price difference is only
 *            settled when the stay was prepaid (room nights already Posted): an increase becomes an invoiced
 *            Extra charge, a decrease is refunded. Stays billed at the property need no adjustment.
 * Order inside a cancel: lock the booking, re-check, make Stripe callouts (no DML allowed before them), then DML
 * under a savepoint. Stripe idempotency keys make a retry after a failed DML safe.
 * Order inside a date change: lock the booking, inventory rows and rooms, re-check, then all DML under a
 * savepoint with the refund marked Pending. No callout runs while rows are locked: after the DML the refund is
 * sent by PMS_RefundJob (Queueable). If the change fails nothing is refunded.
 */
public inherited sharing class PMS_BookingManageService {
  public static final Integer MAX_NIGHTS = 30;
  /** Invoices credited by one cancel or date change; the rest go to staff (each credit note costs several queries and DML). */
  public static final Integer MAX_CREDIT_INVOICES = 5;
  private static final String ROOM_TAKEN_MESSAGE = 'That room is no longer free for your new dates. Your booking is unchanged.';
  private static final Set<String> OPEN_STATUSES = new Set<String>{
    'Confirmed',
    'Tentative'
  };

  public class BookingView {
    @AuraEnabled
    public Id bookingId;
    @AuraEnabled
    public String name;
    @AuraEnabled
    public String siteName;
    @AuraEnabled
    public String roomName;
    @AuraEnabled
    public Date startDate;
    @AuraEnabled
    public Date endDate;
    @AuraEnabled
    public Integer nights;
    @AuraEnabled
    public String status;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public Decimal total;
    @AuraEnabled
    public Decimal paid;
    @AuraEnabled
    public Boolean canCancel = false;
    @AuraEnabled
    public String cancelBlockedReason;
    @AuraEnabled
    public Boolean canChange = false;
    @AuraEnabled
    public String changeBlockedReason;
    @AuraEnabled
    public String guestTerms;
    @AuraEnabled
    public Datetime freeCancelUntil;
    @AuraEnabled
    public Datetime freeChangeUntil;
    @AuraEnabled
    public Boolean nonRefundable = false;
    @AuraEnabled
    public String refundStatus;
  }

  public class CancelQuote {
    @AuraEnabled
    public Boolean allowed = false;
    @AuraEnabled
    public String blockedReason;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public Decimal paid = 0;
    @AuraEnabled
    public Decimal fee = 0;
    @AuraEnabled
    public Decimal refund = 0;
    @AuraEnabled
    public Decimal owed = 0; // fee not covered by what was paid
    @AuraEnabled
    public Boolean refundManual = false;
    @AuraEnabled
    public String feeReason;
  }

  public class ChangeQuote {
    @AuraEnabled
    public Boolean allowed = false;
    @AuraEnabled
    public String blockedReason;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public Date newStart;
    @AuraEnabled
    public Date newEnd;
    @AuraEnabled
    public Decimal oldTotal;
    @AuraEnabled
    public Decimal newTotal;
    @AuraEnabled
    public Decimal difference = 0;
    @AuraEnabled
    public Decimal additionalDue = 0;
    @AuraEnabled
    public Decimal refund = 0;
    @AuraEnabled
    public Boolean refundManual = false;
    @AuraEnabled
    public Boolean roomChanged = false;
    public Id newSpaceId;
    public Boolean prepaid = false;
  }

  public class ActionResult {
    @AuraEnabled
    public Boolean success = false;
    @AuraEnabled
    public String message;
    @AuraEnabled
    public Decimal fee = 0;
    @AuraEnabled
    public Decimal refund = 0;
    @AuraEnabled
    public Decimal additionalDue = 0;
    @AuraEnabled
    public String refundStatus;
  }

  // ---------------------------------------------------------------- access

  /** Another user's id, a wrong key and a missing booking are indistinguishable. */
  public static PMS_Booking__c authorised(Id bookingId, String accessKey) {
    PMS_Booking__c b = bookingId == null ? null : fetch(bookingId);
    if (b == null || !hotel(b)) {
      throw notFound();
    }
    Boolean keyOk = keyMatches(accessKey, b.Web_Access_Key__c);
    Boolean ownerOk = false;
    if (!keyOk) {
      Id acct = portalAccountId();
      ownerOk = acct != null && b.Account__c == acct;
    }
    if (!keyOk && !ownerOk) {
      throw notFound();
    }
    return b;
  }

  @TestVisible
  private static Id testAccountId;

  private static Id portalAccountId() {
    if (testAccountId != null) {
      return testAccountId;
    }
    List<User> us = [
      SELECT Contact.AccountId
      FROM User
      WHERE Id = :UserInfo.getUserId() AND ContactId != NULL
    ];
    return us.isEmpty() ? null : us[0].Contact.AccountId;
  }

  @TestVisible
  private static Boolean keyMatches(String given, String stored) {
    if (String.isBlank(given) || String.isBlank(stored)) {
      return false;
    }
    Integer diff = given.length() ^ stored.length();
    Integer n = Math.max(given.length(), stored.length());
    for (Integer i = 0; i < n; i++) {
      Integer x = i < given.length() ? given.charAt(i) : 0;
      Integer y = i < stored.length() ? stored.charAt(i) : 0;
      diff |= x ^ y;
    }
    return diff == 0;
  }

  private static PMS_Exception notFound() {
    return new PMS_Exception('Booking not found.');
  }

  private static Boolean hotel(PMS_Booking__c b) {
    return PMS_ModuleConfig.moduleForBookingRecordType(b.RecordTypeId) ==
      PMS_ModuleConfig.HOTEL;
  }

  private static PMS_Booking__c fetch(Id bookingId) {
    List<PMS_Booking__c> bs = Database.query(
      'SELECT ' +
        PMS_PolicyService.bookingFields() +
        ', Web_Access_Key__c, Refund_Status__c, Refund_Requested__c, Room_Type_Requested__c, Space__c, Space__r.Name, ' +
        'Space__r.Space_Type__c, Adults__c, Children__c, Site__r.Time_Zone__c, Rate_Plan__r.Tax_Rate__c ' +
        'FROM PMS_Booking__c WHERE Id = :bookingId'
    );
    return bs.isEmpty() ? null : bs[0];
  }

  private static PMS_Booking__c lockAndReload(Id bookingId) {
    List<PMS_Booking__c> locked = [
      SELECT Id
      FROM PMS_Booking__c
      WHERE Id = :bookingId
      FOR UPDATE
    ];
    PMS_Booking__c b = locked.isEmpty() ? null : fetch(bookingId);
    if (b == null) {
      throw notFound();
    }
    return b;
  }

  // ---------------------------------------------------------------- view

  public static BookingView view(Id bookingId, String accessKey) {
    PMS_Booking__c b = authorised(bookingId, accessKey);
    PMS_Payment_Policy__c p = PMS_PolicyService.policyFor(b);
    Datetime now = Datetime.now();
    BookingView v = new BookingView();
    v.bookingId = b.Id;
    v.name = b.Name;
    v.siteName = b.Site__r?.Name;
    v.roomName = b.Space__r?.Name;
    String tz = b.Site__r?.Time_Zone__c;
    v.startDate = localDate(b.Start__c, tz);
    v.endDate = localDate(b.End__c, tz);
    v.nights = b.Nights__c == null ? null : b.Nights__c.intValue();
    v.status = b.Status__c;
    v.currencyCode = PMS_PolicyService.currencyOf(b);
    v.total = b.Total_Amount__c;
    v.paid = b.Amount_Paid__c;
    v.guestTerms = p?.Guest_Terms__c;
    v.nonRefundable = p != null && p.Non_Refundable__c == true;
    v.refundStatus = b.Refund_Status__c;
    String cancelBlock = cancelBlock(b, now);
    v.canCancel = cancelBlock == null;
    v.cancelBlockedReason = cancelBlock;
    Decimal free = p?.Free_Cancellation_Hours__c;
    if (free != null && b.Start__c != null) {
      v.freeCancelUntil = b.Start__c.addMinutes(-(free * 60).intValue());
    }
    Decimal changeHours = changeHours(p);
    String changeBlock = changeBlock(b, p, now);
    v.canChange = changeBlock == null;
    v.changeBlockedReason = changeBlock;
    if (changeHours != null && b.Start__c != null) {
      v.freeChangeUntil = b.Start__c.addMinutes(-(changeHours * 60).intValue());
    }
    return v;
  }

  private static Date localDate(Datetime dt, String tz) {
    return dt == null
      ? null
      : (String.isBlank(tz) ? dt.date() : PMS_DateUtil.toLocalDate(dt, tz));
  }

  private static Decimal changeHours(PMS_Payment_Policy__c p) {
    if (p == null) {
      return null;
    }
    return p.Free_Change_Hours__c != null
      ? p.Free_Change_Hours__c
      : p.Free_Cancellation_Hours__c;
  }

  private static final String REFUND_PENDING_MESSAGE = 'A refund for this booking is still being processed. Please try again later.';

  /** Null when the booking can be cancelled now, else the reason shown to the guest. */
  private static String cancelBlock(PMS_Booking__c b, Datetime now) {
    if (b.Status__c == 'Cancelled') {
      return 'This booking is already cancelled.';
    }
    if (!OPEN_STATUSES.contains(b.Status__c)) {
      return 'This booking can no longer be cancelled online. Please contact the property.';
    }
    if (b.Start__c == null || b.Start__c <= now) {
      return 'The stay has started, so it can no longer be cancelled online. Please contact the property.';
    }
    if (b.Refund_Status__c == 'Pending') {
      // A second cancel or change now would plan a refund on top of one Stripe has not yet confirmed.
      return REFUND_PENDING_MESSAGE;
    }
    return null;
  }

  private static String changeBlock(
    PMS_Booking__c b,
    PMS_Payment_Policy__c p,
    Datetime now
  ) {
    String c = cancelBlock(b, now);
    if (c != null) {
      return b.Status__c == 'Cancelled' ? c : c.replace('cancelled', 'changed');
    }
    Decimal hours = changeHours(p);
    if (hours == null) {
      return 'Dates cannot be changed online. Please contact the property.';
    }
    Decimal before =
      Decimal.valueOf(b.Start__c.getTime() - now.getTime()) / 3600000;
    if (before < hours) {
      return 'Dates can only be changed online until ' +
        hours.setScale(0) +
        ' hours before arrival. Please contact the property.';
    }
    return null;
  }

  // ---------------------------------------------------------------- cancel

  private static PMS_PolicyService.FeeDecision cancelFee(
    PMS_Booking__c b,
    PMS_Payment_Policy__c p,
    Datetime now
  ) {
    PMS_PolicyService.FeeDecision d = PMS_PolicyService.feeFor(
      b,
      p,
      'Cancelled',
      now
    );
    Decimal total = b.Total_Amount__c == null ? 0 : b.Total_Amount__c;
    if (total > 0 && d.gross > total) {
      d.gross = total; // the guest never owes more than the stay costs
      d.net = (total / (1 + d.taxRate / 100)).setScale(2, RoundingMode.HALF_UP);
    }
    return d;
  }

  /**
   * What can still be paid back: net paid, less card refunds Stripe has accepted but not yet paid (Pending rows),
   * less the Refund Due staff still owe by hand. Never negative. Without this a second refund would pay the same money twice.
   */
  private static Decimal refundable(
    PMS_Booking__c b,
    PMS_RefundService.Plan pl
  ) {
    Decimal due = b.Refund_Due__c == null ? 0 : b.Refund_Due__c;
    return Math.max(0, pl.netPaid - pl.pending - due);
  }

  private static CancelQuote buildCancelQuote(
    PMS_Booking__c b,
    PMS_Payment_Policy__c p,
    PMS_RefundService.Plan pl,
    Datetime now
  ) {
    CancelQuote q = new CancelQuote();
    q.currencyCode = PMS_PolicyService.currencyOf(b);
    q.blockedReason = cancelBlock(b, now);
    q.allowed = q.blockedReason == null;
    PMS_PolicyService.FeeDecision d = cancelFee(b, p, now);
    q.fee = d.gross;
    q.feeReason = d.reason;
    q.paid = pl.netPaid;
    q.refund = Math.max(0, refundable(b, pl) - d.gross);
    q.owed = Math.max(0, d.gross - pl.netPaid);
    q.refundManual = q.refund > 0 && pl.stripeAvailable < q.refund;
    return q;
  }

  public static CancelQuote quoteCancel(Id bookingId, String accessKey) {
    PMS_Booking__c b = authorised(bookingId, accessKey);
    return buildCancelQuote(
      b,
      PMS_PolicyService.policyFor(b),
      PMS_RefundService.plan(b.Id),
      Datetime.now()
    );
  }

  public static ActionResult cancel(
    Id bookingId,
    String accessKey,
    String reason
  ) {
    authorised(bookingId, accessKey);
    PMS_Booking__c b = lockAndReload(bookingId);
    Datetime now = Datetime.now();
    String block = cancelBlock(b, now);
    if (block != null) {
      throw new PMS_Exception(block);
    }
    PMS_Payment_Policy__c p = PMS_PolicyService.policyFor(b);
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    CancelQuote q = buildCancelQuote(b, p, pl, now);
    PMS_PolicyService.FeeDecision d = cancelFee(b, p, now);

    // No Stripe call here: the card part is refunded by PMS_RefundJob after this transaction commits.
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    o.sent = Math.min(q.refund, pl.stripeAvailable);
    holdIfInFlight(b, pl, o);
    o.manual = q.refund - o.sent;
    Id creditNoteId;
    CreditResult credit = new CreditResult();
    PMS_Booking__c upd;
    Savepoint sp = Database.setSavepoint();
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true; // the guest flow posts the fee itself; no automatic policy job
    try {
      List<PMS_Charge__c> stale = [
        SELECT Id
        FROM PMS_Charge__c
        WHERE Booking__c = :b.Id AND Status__c = 'Pending' AND Invoice__c = NULL
      ];
      for (PMS_Charge__c c : stale) {
        c.Status__c = 'Void';
      }
      if (!stale.isEmpty()) {
        update stale;
      }
      PMS_BookingService.cancel(b.Id, null);
      upd = new PMS_Booking__c(
        Id = b.Id,
        Cancelled_At__c = now,
        Cancel_Reason__c = String.isBlank(reason)
          ? null
          : reason.trim().left(255),
        Policy_Pending__c = false,
        Policy_Fee_Charged__c = true,
        Policy_Fee_Amount__c = d.net,
        Policy_Event_At__c = now
      );
      // Issued invoices are never zeroed: each gets a credit note for its Invoiced lines. An unpaid invoice
      // is settled by the credit note's allocation; a paid one leaves the booking overpaid, which is refunded.
      credit = creditInvoicedLines(b.Id, 'Booking cancelled by the guest');
      List<Id> creditNotes = credit.notes;
      if (!creditNotes.isEmpty()) {
        creditNoteId = creditNotes[creditNotes.size() - 1];
      }
      if (d.gross > 0 && b.Account__c != null) {
        PMS_GuaranteeService.FeePosting fp = new PMS_GuaranteeService.FeePosting(
          b,
          d
        );
        fp.post();
        allocateCreditToFee(creditNotes, fp.invoice);
      }
      if (credit.skipped > 0 && credit.skippedGross > 0.005) {
        // The invoices the 5-invoice cap skipped have no credit note yet, so their gross is owed by hand. It comes
        // out of the card part first, so card + manual never exceeds the refund (which is within refundable()).
        Decimal shift = Math.min(
          Math.max(
            0,
            Math.min(credit.skippedGross, o.sent + o.manual) - o.manual
          ),
          o.sent
        );
        o.sent -= shift;
        o.manual += shift;
      }
      PMS_RefundService.applyTo(upd, b, pl, o);
      if (o.sent > 0) {
        // the one place the scope is chosen: the job and every sweep retry reuse it
        PMS_RefundService.markPending(
          upd,
          PMS_RefundService.newScope(creditNoteId, b.Id)
        );
      }
      if (credit.skipped > 0) {
        upd.Refund_Status__c = 'Manual'; // staff finish the credit notes this transaction could not afford
        // Refund Due and the open Task come from applyTo above (o.manual includes the skipped gross).
        creditTask(b, credit.skipped);
      }
      update upd;
    } catch (Exception e) {
      Database.rollback(sp);
      System.debug(LoggingLevel.ERROR, 'Cancel failed: ' + e.getMessage());
      throw new PMS_Exception(
        'We could not complete the cancellation. Please try again; you will not be refunded twice.'
      );
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
    Boolean queued = true;
    if (o.sent > 0) {
      queued = sendRefund(b, pl, o.sent);
    }
    ActionResult r = new ActionResult();
    r.success = true;
    r.fee = d.gross;
    r.refund = q.refund;
    r.additionalDue = q.owed;
    r.refundStatus = (o.manual > 0 ||
      !queued ||
      credit.skipped > 0)
      ? 'Manual'
      : (o.sent > 0 ? 'Pending' : 'None');
    return r;
  }

  /** What is still left to credit on each invoice (its total less its credit notes), by invoice id. */
  private static Map<Id, Decimal> remainingGross(Set<Id> invoiceIds) {
    Map<Id, Decimal> left = new Map<Id, Decimal>();
    for (PMS_Invoice__c inv : [
      SELECT Id, Total__c
      FROM PMS_Invoice__c
      WHERE Id IN :invoiceIds
    ]) {
      left.put(inv.Id, inv.Total__c == null ? 0 : inv.Total__c);
    }
    for (PMS_Invoice__c cn : [
      SELECT Credit_Note_For__c, Total__c
      FROM PMS_Invoice__c
      WHERE Credit_Note_For__c IN :invoiceIds
    ]) {
      left.put(
        cn.Credit_Note_For__c,
        left.get(cn.Credit_Note_For__c) +
        (cn.Total__c == null ? 0 : cn.Total__c) // negative
      );
    }
    return left;
  }

  /** System mode: the guest or portal user was already authorised by authorised(). */
  private static Id issueCredit(
    Id invoiceId,
    Decimal amountInclVat,
    String reason
  ) {
    Boolean was = PMS_CreditNoteService.systemMode;
    PMS_CreditNoteService.systemMode = true;
    try {
      return amountInclVat == null
        ? PMS_CreditNoteService.issue(invoiceId, null, reason)
        : PMS_CreditNoteService.issueAmount(invoiceId, amountInclVat, reason);
    } finally {
      PMS_CreditNoteService.systemMode = was;
    }
  }

  /** Credit notes issued by one operation, and what it could not do. */
  private class CreditResult {
    List<Id> notes = new List<Id>();
    Decimal credited = 0; // gross credited
    Boolean hasInvoice = false; // an issued invoice with something to credit existed
    Integer skipped = 0; // invoices left for staff (over MAX_CREDIT_INVOICES)
    Decimal skippedGross = 0; // what those invoices still have to be credited
  }

  /**
   * A credit note for every issued invoice of the booking that still has something to credit, oldest first, at
   * most MAX_CREDIT_INVOICES. The rest are counted in skipped: the caller hands them to staff (Manual + Task).
   */
  private static CreditResult creditInvoicedLines(Id bookingId, String reason) {
    CreditResult res = new CreditResult();
    List<PMS_Invoice__c> invoices = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE
        Booking__c = :bookingId
        AND Credit_Note_For__c = NULL
        AND Status__c IN :PMS_FinanceTriggerHandler.LOCKED_INVOICE
        AND Id IN (
          SELECT Invoice__c
          FROM PMS_Charge__c
          WHERE Status__c = 'Invoiced'
        )
      ORDER BY CreatedDate, Id
      LIMIT 200
    ];
    if (invoices.isEmpty()) {
      return res;
    }
    Map<Id, Decimal> left = remainingGross(
      new Map<Id, PMS_Invoice__c>(invoices).keySet()
    );
    for (PMS_Invoice__c inv : invoices) {
      if (left.get(inv.Id) > 0.005) {
        res.hasInvoice = true;
        if (res.notes.size() >= MAX_CREDIT_INVOICES) {
          res.skipped++;
          res.skippedGross += left.get(inv.Id);
          continue;
        }
        res.notes.add(issueCredit(inv.Id, null, reason));
        res.credited += left.get(inv.Id);
      }
    }
    return res;
  }

  /** One open Task for staff: credit notes the guest flow did not issue. */
  private static void creditTask(PMS_Booking__c b, Integer invoices) {
    insert new Task(
      Subject = (PMS_RefundService.CREDIT_TASK_PREFIX + b.Name).left(255),
      WhatId = b.Id,
      Priority = 'High',
      Status = 'Not Started',
      ActivityDate = Date.today().addDays(1),
      Description = invoices +
        ' issued invoice(s) of this cancelled booking were not credited automatically (limit ' +
        MAX_CREDIT_INVOICES +
        ' per cancellation). Issue the credit notes and settle any refund.'
    );
  }

  /** A card refund is already in flight (requested, not recorded or accepted): never start a second one on the same booking. */
  private static void holdIfInFlight(
    PMS_Booking__c b,
    PMS_RefundService.Plan pl,
    PMS_RefundService.Outcome o
  ) {
    Decimal requested = b.Refund_Requested__c == null
      ? 0
      : b.Refund_Requested__c;
    if (o.sent > 0 && requested - pl.committed() > 0.005) {
      o.sent = 0;
      o.note = 'An earlier card refund on this booking is still in flight, so this one was not sent automatically.';
    }
  }

  /**
   * The fee invoice is paid from the credit the guest still holds: what the credit notes credited, less what
   * was already allocated to the credited (open) invoices. The rest of the credit is refunded.
   */
  private static void allocateCreditToFee(
    List<Id> creditNotes,
    PMS_Invoice__c feeInvoice
  ) {
    if (creditNotes.isEmpty() || feeInvoice == null) {
      return;
    }
    // Credit each credit note still holds: what it credited less what was allocated to the credited invoice.
    Map<Id, Decimal> held = new Map<Id, Decimal>();
    for (PMS_Invoice__c cn : [
      SELECT Id, Total__c
      FROM PMS_Invoice__c
      WHERE Id IN :creditNotes
    ]) {
      held.put(cn.Id, cn.Total__c == null ? 0 : -cn.Total__c);
    }
    Map<String, Id> byRef = new Map<String, Id>();
    for (Id id : creditNotes) {
      byRef.put(String.valueOf(id), id);
    }
    for (PMS_Payment__c a : [
      SELECT Amount__c, Gateway_Reference__c
      FROM PMS_Payment__c
      WHERE
        Payment_Type__c = 'Credit Allocation'
        AND Gateway_Reference__c IN :byRef.keySet()
    ]) {
      Id cnId = byRef.get(a.Gateway_Reference__c);
      held.put(cnId, held.get(cnId) - (a.Amount__c == null ? 0 : a.Amount__c));
    }
    PMS_Invoice__c fee = [
      SELECT Id, Account__c, Booking__c, Balance__c
      FROM PMS_Invoice__c
      WHERE Id = :feeInvoice.Id
    ];
    Decimal toAllocate = fee.Balance__c == null ? 0 : fee.Balance__c;
    List<PMS_Payment__c> rows = new List<PMS_Payment__c>();
    Decimal total = 0;
    for (Id cnId : creditNotes) {
      Decimal take = Math.min(toAllocate, Math.max(0, held.get(cnId)));
      if (take <= 0.005) {
        continue;
      }
      // the matching posting on the credit note, so the credit note and the fee invoice net to zero
      rows.add(
        PMS_CreditNoteService.allocation(
          cnId,
          fee,
          take,
          String.valueOf(cnId) + ':fee'
        )
      );
      toAllocate -= take;
      total += take;
    }
    if (total > 0.005) {
      rows.add(
        PMS_CreditNoteService.allocation(
          fee.Id,
          fee,
          total,
          String.valueOf(fee.Id) + ':fee'
        )
      );
      insert rows;
    }
  }

  // ---------------------------------------------------------------- change dates

  /** Read-only preview. With lockRows the inventory rows and room type are locked first (used by the write). */
  private static ChangeQuote buildChangeQuote(
    PMS_Booking__c b,
    Date newStart,
    Date newEnd,
    Boolean lockRows
  ) {
    ChangeQuote q = new ChangeQuote();
    q.currencyCode = PMS_PolicyService.currencyOf(b);
    q.newStart = newStart;
    q.newEnd = newEnd;
    Datetime now = Datetime.now();
    PMS_Payment_Policy__c p = PMS_PolicyService.policyFor(b);
    q.blockedReason = changeBlock(b, p, now);
    if (q.blockedReason != null) {
      return q;
    }
    String tz = b.Site__r?.Time_Zone__c;
    if (
      newStart == null ||
      newEnd == null ||
      newEnd <= newStart ||
      newStart < localDate(now, tz)
    ) {
      q.blockedReason = 'Choose an arrival today or later and a later departure.';
      return q;
    }
    if (PMS_DateUtil.nightsBetween(newStart, newEnd) > MAX_NIGHTS) {
      q.blockedReason =
        'Stays over ' +
        MAX_NIGHTS +
        ' nights cannot be changed online.';
      return q;
    }
    Date oldStart = localDate(b.Start__c, tz);
    Date oldEnd = localDate(b.End__c, tz);
    if (newStart == oldStart && newEnd == oldEnd) {
      q.blockedReason = 'Those are your current dates.';
      return q;
    }
    Id typeId = b.Room_Type_Requested__c != null
      ? b.Room_Type_Requested__c
      : b.Space__r?.Space_Type__c;
    Date lockFrom = newStart < oldStart ? newStart : oldStart;
    Date lockTo = newEnd > oldEnd ? newEnd : oldEnd;
    Set<Date> oldNights = new Set<Date>();
    for (Date d = oldStart; d < oldEnd; d = d.addDays(1)) {
      oldNights.add(d);
    }
    if (typeId != null) {
      if (lockRows) {
        List<PMS_Space_Type__c> lockType = [
          SELECT Id
          FROM PMS_Space_Type__c
          WHERE Id = :typeId
          FOR UPDATE
        ];
      }
      List<PMS_Inventory_Day__c> days = lockRows
        ? [
            SELECT Inventory_Date__c, Stop_Sell__c, Available__c
            FROM PMS_Inventory_Day__c
            WHERE
              Room_Type__c = :typeId
              AND Inventory_Date__c >= :lockFrom
              AND Inventory_Date__c < :lockTo
            FOR UPDATE
          ]
        : [
            SELECT Inventory_Date__c, Stop_Sell__c, Available__c
            FROM PMS_Inventory_Day__c
            WHERE
              Room_Type__c = :typeId
              AND Inventory_Date__c >= :lockFrom
              AND Inventory_Date__c < :lockTo
          ];
      for (PMS_Inventory_Day__c inv : days) {
        Boolean isNew =
          inv.Inventory_Date__c >= newStart &&
          inv.Inventory_Date__c < newEnd &&
          !oldNights.contains(inv.Inventory_Date__c);
        if (
          isNew &&
          (inv.Stop_Sell__c == true ||
          (inv.Available__c != null &&
          inv.Available__c < 1))
        ) {
          q.blockedReason = 'We have no availability for one or more of those nights.';
          return q;
        }
      }
    }
    Datetime s = PMS_DateUtil.toDatetime(
      newStart,
      Time.newInstance(15, 0, 0, 0),
      tz
    );
    Datetime e = PMS_DateUtil.toDatetime(
      newEnd,
      Time.newInstance(11, 0, 0, 0),
      tz
    );
    q.newSpaceId = b.Space__c;
    // On the write path the room and every replacement candidate are locked in ONE call (Id order, no deadlock)
    // and re-checked, so a concurrent booking cannot slip in.
    Integer guests =
      (b.Adults__c == null ? 0 : b.Adults__c.intValue()) +
      (b.Children__c == null ? 0 : b.Children__c.intValue());
    List<PMS_Space__c> candidates = new List<PMS_Space__c>();
    Set<Id> candidateIds = new Set<Id>();
    Boolean ownFree = true;
    Set<Id> stillFree = candidateIds;
    if (b.Space__c != null) {
      if (lockRows) {
        for (
          PMS_Space__c sp : PMS_AvailabilityService.findAvailableSpaces(
            b.Site__c,
            typeId,
            s,
            e,
            guests
          )
        ) {
          if (sp.Id != b.Space__c) {
            candidates.add(sp);
            candidateIds.add(sp.Id);
          }
        }
        Set<Id> toLock = new Set<Id>(candidateIds);
        toLock.add(b.Space__c);
        stillFree = PMS_AvailabilityService.lockAndCheck(toLock, s, e, b.Id);
        ownFree = stillFree.contains(b.Space__c);
      } else {
        ownFree = PMS_AvailabilityService.isSpaceAvailable(
          b.Space__c,
          s,
          e,
          b.Id
        );
      }
    }
    if (!ownFree) {
      q.newSpaceId = null;
      if (!lockRows) {
        for (
          PMS_Space__c sp : PMS_AvailabilityService.findAvailableSpaces(
            b.Site__c,
            typeId,
            s,
            e,
            guests
          )
        ) {
          if (sp.Id != b.Space__c) {
            candidates.add(sp);
            candidateIds.add(sp.Id);
          }
        }
      }
      for (PMS_Space__c sp : candidates) {
        if (stillFree.contains(sp.Id)) {
          q.newSpaceId = sp.Id;
          q.roomChanged = true;
          break;
        }
      }
      if (q.newSpaceId == null) {
        q.blockedReason = lockRows
          ? ROOM_TAKEN_MESSAGE
          : 'Your room is not free for those dates and no similar room is available.';
        return q;
      }
    }
    try {
      q.oldTotal = PMS_BookingService.quoteStay(b, oldStart, oldEnd);
      q.newTotal = PMS_BookingService.quoteStay(b, newStart, newEnd);
    } catch (Exception ex) {
      q.blockedReason = 'Those dates cannot be priced online. Please contact the property.';
      return q;
    }
    q.difference = (q.newTotal - q.oldTotal).setScale(2, RoundingMode.HALF_UP);
    q.prepaid =
      [
        SELECT COUNT()
        FROM PMS_Room_Night__c
        WHERE Reservation__c = :b.Id AND Status__c = 'Posted'
      ] > 0;
    if (q.prepaid && q.difference > 0) {
      q.additionalDue = q.difference;
    } else if (q.prepaid && q.difference < 0) {
      q.refund = -q.difference;
    }
    q.allowed = true;
    return q;
  }

  public static ChangeQuote quoteChange(
    Id bookingId,
    String accessKey,
    Date newStart,
    Date newEnd
  ) {
    PMS_Booking__c b = authorised(bookingId, accessKey);
    ChangeQuote q = buildChangeQuote(b, newStart, newEnd, false);
    if (q.allowed && q.refund > 0) {
      PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
      q.refund = Math.min(q.refund, refundable(b, pl));
      q.refundManual = pl.stripeAvailable < q.refund;
    }
    return q;
  }

  public static ActionResult changeDates(
    Id bookingId,
    String accessKey,
    Date newStart,
    Date newEnd
  ) {
    authorised(bookingId, accessKey);
    PMS_Booking__c b = lockAndReload(bookingId);
    ChangeQuote q;
    try {
      q = buildChangeQuote(b, newStart, newEnd, true);
    } catch (PMS_SlotTakenException ex) {
      throw new PMS_Exception(ROOM_TAKEN_MESSAGE);
    }
    if (!q.allowed) {
      throw new PMS_Exception(q.blockedReason);
    }
    PMS_RefundService.Plan pl;
    PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
    Id creditNoteId;
    PMS_Booking__c upd;
    if (q.refund > 0) {
      pl = PMS_RefundService.plan(b.Id);
      q.refund = Math.min(q.refund, refundable(b, pl)); // only what was paid and is not already on its way back
    }
    Savepoint sp = Database.setSavepoint();
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      PMS_BookingService.changeDates(b.Id, newStart, newEnd, q.newSpaceId);
      upd = new PMS_Booking__c(Id = b.Id);
      Boolean touched = false;
      CreditResult credit = new CreditResult();
      if (q.prepaid && q.difference < 0) {
        credit = creditPriceDrop(b.Id, -q.difference, b.Name);
        if (!credit.notes.isEmpty()) {
          creditNoteId = credit.notes[0]; // the newest invoice's credit note
        }
      }
      if (pl != null) {
        // The card refund never exceeds what was credited. With no issued invoice nothing was invoiced, so the
        // Pending charges are voided and what was paid is refunded without a credit note. Anything the credit
        // notes did not cover goes to staff. The card part is sent from a Queueable after commit (no callout
        // while rows are locked); what Stripe cannot take (non-card payments) is flagged for staff right here.
        Decimal covered = credit.hasInvoice
          ? Math.min(q.refund, credit.credited)
          : q.refund;
        o.sent = Math.min(covered, pl.stripeAvailable);
        holdIfInFlight(b, pl, o);
        o.manual = q.refund - o.sent;
        if (q.refund > covered + 0.005) {
          o.note =
            'The price difference was larger than the credit notes could cover (' +
            (q.refund - covered).setScale(2) +
            ' not credited): check the invoices before paying it.';
        }
      }
      if (q.prepaid && q.additionalDue > 0) {
        Decimal rate = b.Rate_Plan__r?.Tax_Rate__c != null
          ? b.Rate_Plan__r.Tax_Rate__c
          : PMS_ModuleConfig.defaultTaxRate(PMS_ModuleConfig.HOTEL);
        insert new PMS_Charge__c(
          Booking__c = b.Id,
          Account__c = b.Account__c,
          Charge_Type__c = 'Extra',
          Description__c = 'Change of dates - booking ' + b.Name,
          Quantity__c = 1,
          Unit_Price__c = (q.additionalDue / (1 + rate / 100))
            .setScale(2, RoundingMode.HALF_UP),
          Tax_Rate__c = rate,
          Service_Date__c = Date.today(),
          Status__c = 'Pending'
        );
        PMS_WebBookingHold.invoiceHotelStay(b.Id);
      }
      if (pl != null) {
        // Pending + Refund Requested for the card part, Manual + Refund Due + Task for the rest.
        PMS_RefundService.applyTo(upd, b, pl, o);
        if (o.sent > 0) {
          PMS_RefundService.markPending(
            upd,
            PMS_RefundService.newScope(creditNoteId, b.Id)
          );
        }
        touched = true;
      }
      if (touched) {
        update upd;
      }
    } catch (PMS_SlotTakenException e) {
      Database.rollback(sp);
      throw new PMS_Exception(ROOM_TAKEN_MESSAGE);
    } catch (Exception e) {
      Database.rollback(sp);
      System.debug(LoggingLevel.ERROR, 'Date change failed: ' + e.getMessage());
      throw new PMS_Exception(
        'We could not change your dates. Please try again; you will not be refunded twice.'
      );
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
    Boolean queued = true;
    if (o.sent > 0) {
      // The scope is stored in Refund_Scope__c (markPending, once): job retries and the sweep reuse it, so
      // Stripe's Idempotency-Key de-duplicates them, while a later change gets a new one.
      queued = sendRefund(b, pl, o.sent);
    }
    ActionResult r = new ActionResult();
    r.success = true;
    r.additionalDue = q.additionalDue;
    r.refund = q.refund;
    // If the card refund could not be queued it was handed to staff, so report Manual, not Pending.
    r.refundStatus = (o.manual > 0 || !queued)
      ? 'Manual'
      : (o.sent > 0 ? 'Pending' : 'None');
    return r;
  }

  /**
   * A cheaper stay: the unbilled (Pending) room charges are voided and the price difference is credited on the
   * issued invoices that hold room lines, newest first, each never for more than is left on it (at most
   * MAX_CREDIT_INVOICES). credited is what the credit notes cover; hasInvoice is false when nothing was invoiced.
   */
  private static CreditResult creditPriceDrop(
    Id bookingId,
    Decimal drop,
    String bookingName
  ) {
    CreditResult res = new CreditResult();
    List<PMS_Charge__c> pending = [
      SELECT Id
      FROM PMS_Charge__c
      WHERE
        Booking__c = :bookingId
        AND Status__c = 'Pending'
        AND Invoice__c = NULL
        AND Charge_Type__c = 'Room Night'
    ];
    for (PMS_Charge__c c : pending) {
      c.Status__c = 'Void';
    }
    if (!pending.isEmpty()) {
      update pending;
    }
    List<PMS_Invoice__c> invoices = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE
        Booking__c = :bookingId
        AND Credit_Note_For__c = NULL
        AND Status__c IN :PMS_FinanceTriggerHandler.LOCKED_INVOICE
        AND Id IN (
          SELECT Invoice__c
          FROM PMS_Charge__c
          WHERE Status__c = 'Invoiced' AND Charge_Type__c = 'Room Night'
        )
      ORDER BY CreatedDate DESC, Id DESC
      LIMIT :MAX_CREDIT_INVOICES
    ];
    if (invoices.isEmpty()) {
      return res;
    }
    res.hasInvoice = true;
    Map<Id, Decimal> room = remainingGross(
      new Map<Id, PMS_Invoice__c>(invoices).keySet()
    );
    Decimal todo = drop;
    for (PMS_Invoice__c inv : invoices) {
      if (todo <= 0.005) {
        break;
      }
      Decimal amount = Math.min(todo, room.get(inv.Id))
        .setScale(2, RoundingMode.HALF_UP);
      if (amount <= 0) {
        continue;
      }
      res.notes.add(
        issueCredit(inv.Id, amount, 'Change of dates - booking ' + bookingName)
      );
      res.credited += amount;
      todo -= amount;
    }
    return res;
  }

  /**
   * The dates are already changed and committed-to-be. The Stripe refund runs in PMS_RefundJob. If it cannot
   * be queued (queueable limit) the amount is handed to staff instead, so it is never lost.
   * Returns true when queued, false when it fell back to Manual.
   */
  private static Boolean sendRefund(
    PMS_Booking__c b,
    PMS_RefundService.Plan pl,
    Decimal amount
  ) {
    try {
      if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
        throw new PMS_Exception('No queueable capacity.');
      }
      System.enqueueJob(new PMS_RefundJob(b.Id, amount)); // reads Refund_Scope__c
      return true;
    } catch (Exception e) {
      System.debug(LoggingLevel.ERROR, 'Refund not queued: ' + e.getMessage());
      PMS_RefundService.Outcome o = new PMS_RefundService.Outcome();
      o.manual = amount;
      o.stripeFailed = true;
      o.message = 'The refund could not be queued: ' + e.getMessage();
      PMS_Booking__c reloaded = PMS_PolicyService.loadOne(b.Id);
      PMS_Booking__c upd = new PMS_Booking__c(
        Id = b.Id,
        Refund_Requested__c = pl.committed()
      );
      Boolean prev = PMS_TriggerBypass.policyFees;
      PMS_TriggerBypass.policyFees = true;
      try {
        PMS_RefundService.applyTo(upd, reloaded, pl, o);
        update upd;
      } finally {
        PMS_TriggerBypass.policyFees = prev;
      }
      return false;
    }
  }
}
