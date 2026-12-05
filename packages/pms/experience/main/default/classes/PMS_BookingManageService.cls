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
        ', Web_Access_Key__c, Refund_Status__c, Room_Type_Requested__c, Space__c, Space__r.Name, ' +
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
    q.refund = Math.max(0, pl.netPaid - d.gross);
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

    // Callouts first: no DML has happened in this transaction yet.
    PMS_RefundService.Outcome o = PMS_RefundService.refund(
      b,
      pl,
      q.refund,
      'cancel'
    );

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
      PMS_Booking__c upd = new PMS_Booking__c(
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
      if (d.gross > 0 && b.Account__c != null) {
        PMS_GuaranteeService.FeePosting fp = new PMS_GuaranteeService.FeePosting(
          b,
          d
        );
        fp.post();
        moveStayPayments(b.Id, fp.invoice.Id);
      }
      PMS_RefundService.applyTo(upd, b, pl, o);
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
    ActionResult r = new ActionResult();
    r.success = true;
    r.fee = d.gross;
    r.refund = q.refund;
    r.additionalDue = q.owed;
    r.refundStatus = o.manual > 0
      ? 'Manual'
      : (o.sent > 0 ? 'Pending' : 'None');
    return r;
  }

  /**
   * The cancelled stay's prepayment invoice is credited and the money it holds now pays the fee invoice,
   * so the guest is never asked to pay a fee that the deposit already covers.
   */
  private static void moveStayPayments(Id bookingId, Id feeInvoiceId) {
    List<PMS_Invoice__c> stay = [
      SELECT
        Id,
        (SELECT Id, Charge_Type__c FROM Charges__r),
        (
          SELECT Id, Payment_Type__c
          FROM Payments__r
          WHERE Status__c = 'Succeeded'
        )
      FROM PMS_Invoice__c
      WHERE
        Booking__c = :bookingId
        AND Id != :feeInvoiceId
        AND Status__c NOT IN ('Void', 'Credited', 'Draft')
    ];
    List<PMS_Payment__c> moved = new List<PMS_Payment__c>();
    List<PMS_Charge__c> voided = new List<PMS_Charge__c>();
    List<PMS_Invoice__c> credited = new List<PMS_Invoice__c>();
    for (PMS_Invoice__c inv : stay) {
      Boolean stayOnly = true;
      for (PMS_Charge__c c : inv.Charges__r) {
        if (c.Charge_Type__c != 'Room Night') {
          stayOnly = false;
        }
      }
      if (!stayOnly || inv.Charges__r.isEmpty()) {
        continue;
      }
      for (PMS_Charge__c c : inv.Charges__r) {
        voided.add(new PMS_Charge__c(Id = c.Id, Status__c = 'Void'));
      }
      for (PMS_Payment__c pay : inv.Payments__r) {
        if (PMS_RefundService.PAID_TYPES.contains(pay.Payment_Type__c)) {
          moved.add(new PMS_Payment__c(Id = pay.Id, Invoice__c = feeInvoiceId));
        }
      }
      credited.add(new PMS_Invoice__c(Id = inv.Id, Status__c = 'Credited'));
    }
    if (!moved.isEmpty()) {
      update moved;
    }
    if (!voided.isEmpty()) {
      update voided;
    }
    if (!credited.isEmpty()) {
      update credited;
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
      q.refund = Math.min(q.refund, pl.netPaid);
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
    String scope; // fixed after the change commits (below) so a retry of the job reuses it
    if (q.refund > 0) {
      pl = PMS_RefundService.plan(b.Id);
      q.refund = Math.min(q.refund, pl.netPaid);
      // The card part goes to Stripe from a Queueable after commit (no callout while rows are locked).
      // Anything Stripe cannot take (non-card payments) is flagged for staff right here.
      o.sent = Math.min(q.refund, pl.stripeAvailable);
      o.manual = q.refund - o.sent;
    }
    Savepoint sp = Database.setSavepoint();
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      PMS_BookingService.changeDates(b.Id, newStart, newEnd, q.newSpaceId);
      PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
      Boolean touched = false;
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
        touched = true;
      }
      if (touched) {
        update upd;
        // Per-change nonce: the booking's own LastModifiedDate after this change. The job's retries reuse the
        // scope (so Stripe's Idempotency-Key de-duplicates them), while a later A-B-A-B change gets a new one.
        scope =
          'chg-' +
          String.valueOf(newStart) +
          '-' +
          String.valueOf(newEnd) +
          '-' +
          String.valueOf(
            [SELECT LastModifiedDate FROM PMS_Booking__c WHERE Id = :b.Id]
              .LastModifiedDate.getTime()
          );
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
      queued = sendRefund(b, pl, o.sent, scope);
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
   * The dates are already changed and committed-to-be. The Stripe refund runs in PMS_RefundJob. If it cannot
   * be queued (queueable limit) the amount is handed to staff instead, so it is never lost.
   * Returns true when queued, false when it fell back to Manual.
   */
  private static Boolean sendRefund(
    PMS_Booking__c b,
    PMS_RefundService.Plan pl,
    Decimal amount,
    String scope
  ) {
    try {
      if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
        throw new PMS_Exception('No queueable capacity.');
      }
      System.enqueueJob(new PMS_RefundJob(b.Id, amount, scope));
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
        Refund_Requested__c = pl.recorded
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
