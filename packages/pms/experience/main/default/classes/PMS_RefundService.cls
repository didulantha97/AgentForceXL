/**
 * Refunds of booking payments through Stripe (POST /v1/refunds), used by guest self-service cancellation
 * and date changes (both through PMS_RefundJob), the PMS_RefundSweepJob retry, and staff recording a
 * manual (cash / bank) refund.
 *
 * Rules
 *  - refund() makes callouts only and does no DML, so callers run it BEFORE their own DML (Apex forbids a
 *    callout after uncommitted work). Idempotency keys make Stripe return the same refund on a retry.
 *  - One refund per PaymentIntent, newest payment first, limited to what each intent still holds: captured
 *    minus the card refunds recorded for it (PMS_Payment__c.Payment_Intent__c). A Stripe amount_too_large on
 *    one intent moves on to the next. Idempotency-Key = refund:<bookingId>:<scope>:<paymentIntent>:<minor>.
 *    The scope is PMS_Booking__c.Refund_Scope__c, written once when the booking goes Pending (newScope:
 *    cn-<creditNoteId>, else rf-<bookingId>-<epoch>). PMS_RefundJob and PMS_RefundSweepJob read ONLY that field
 *    and never rewrite it or Refund_Pending_Since__c, so every retry sends the same key.
 *  - Only Stripe PaymentIntents (pi_...) can be refunded here. Anything else, or a permanent Stripe failure,
 *    leaves the amount for staff: Refund Due, Refund Status Manual and ONE open Task (flagManual).
 *    A transient failure (5xx, 429, network) stays Pending: PMS_RefundSweepJob retries it.
 *  - Refund Status becomes Refunded only when the refund.* / charge.refunded webhook has recorded the money
 *    (confirmRefund) or when staff record the manual refund (recordManualRefund).
 */
public inherited sharing class PMS_RefundService {
  public static final Set<String> PAID_TYPES = new Set<String>{
    'Payment',
    'Deposit',
    'Retainer'
  };
  public static final Set<String> RETURN_TYPES = new Set<String>{
    'Refund',
    'Deposit Return'
  };
  public static final Set<String> MANUAL_METHODS = new Set<String>{
    'Cash',
    'Bank Transfer'
  };
  public static final String PERMISSION = 'PMS_Record_Manual_Refund';
  public static final String TASK_PREFIX = 'Refund guest manually - booking ';
  public static final String CREDIT_TASK_PREFIX = 'Issue credit notes manually - booking ';
  @TestVisible
  private static Boolean permissionOverride; // tests only: FeatureManagement needs a real assignment otherwise

  public class Plan {
    public Decimal netPaid = 0; // every payment taken, less every refund recorded
    public Decimal stripeAvailable = 0; // card payments less card refunds recorded
    public Decimal recorded = 0; // refunds recorded (Succeeded) so far
    public Decimal pending = 0; // refunds Stripe accepted but has not paid yet (Pending rows): in flight, not recorded
    public List<PMS_Payment__c> stripePayments = new List<PMS_Payment__c>();
    public List<String> intents = new List<String>(); // newest capture first
    public Decimal committed() {
      return recorded + pending;
    }
    public Map<String, Decimal> heldBy = new Map<String, Decimal>(); // captured less refunds recorded, per intent
  }

  public class Outcome {
    public Decimal sent = 0; // accepted by Stripe, awaiting the webhook
    public Decimal manual = 0; // staff must refund
    public Boolean stripeFailed = false;
    public Boolean transient = false; // the failure may pass: keep Pending and let the sweep retry
    public Boolean alreadyRefunded = false; // Stripe says the charge is already (fully) refunded
    public String message;
    public String note; // extra sentence for staff in the Task
    public String failureCode; // Stripe error code of the failure, if any
  }

  public static final Set<String> ALREADY_REFUNDED_CODES = new Set<String>{
    'charge_already_refunded'
  };

  /** Codes where part of the money may already be refunded or disputed: staff check Stripe before paying. */
  public static final Set<String> CHECK_STRIPE_CODES = new Set<String>{
    'amount_too_large',
    'charge_disputed',
    'refund_disputed_payment'
  };

  private static final Set<String> TRANSIENT_CODES = new Set<String>{
    'api_error',
    'api_connection_error',
    'rate_limit',
    'lock_timeout'
  };

  public static String failureCodeOf(Exception e) {
    return e instanceof PMS_StripeClient.StripeException
      ? ((PMS_StripeClient.StripeException) e).code
      : null;
  }

  public static Boolean isAlreadyRefunded(Exception e) {
    String code = failureCodeOf(e);
    return code != null && ALREADY_REFUNDED_CODES.contains(code);
  }

  /** Server errors, rate limits, network failures and a suspended licence may pass; a 4xx is final. */
  public static Boolean isTransient(Exception e) {
    if (e instanceof PMS_StripeClient.StripeException) {
      PMS_StripeClient.StripeException se = (PMS_StripeClient.StripeException) e;
      if (se.code != null && TRANSIENT_CODES.contains(se.code)) {
        return true;
      }
      return se.httpStatus == null ||
        se.httpStatus >= 500 ||
        se.httpStatus == 429;
    }
    return true; // CalloutException (timeout, unreachable)
  }

  public static Plan plan(Id bookingId) {
    return planAll(new Set<Id>{ bookingId }).get(bookingId);
  }

  /** One query for many bookings. */
  public static Map<Id, Plan> planAll(Set<Id> bookingIds) {
    Map<Id, Plan> plans = new Map<Id, Plan>();
    Map<Id, Decimal> stripePaid = new Map<Id, Decimal>();
    Map<Id, Decimal> cardRefunded = new Map<Id, Decimal>();
    Map<Id, Decimal> cardPending = new Map<Id, Decimal>();
    Map<Id, Map<String, Decimal>> refundedByIntent = new Map<Id, Map<String, Decimal>>();
    for (Id id : bookingIds) {
      plans.put(id, new Plan());
      stripePaid.put(id, 0);
      cardRefunded.put(id, 0);
      cardPending.put(id, 0);
      refundedByIntent.put(id, new Map<String, Decimal>());
    }
    for (PMS_Payment__c p : [
      SELECT
        Id,
        Booking__c,
        Amount__c,
        Payment_Type__c,
        Method__c,
        Gateway_Reference__c,
        Payment_Intent__c,
        Status__c
      FROM PMS_Payment__c
      WHERE
        Booking__c IN :bookingIds
        AND (Status__c = 'Succeeded'
        OR (Status__c = 'Pending'
        AND Payment_Type__c IN :RETURN_TYPES))
      ORDER BY Received_Date__c DESC NULLS LAST, CreatedDate DESC
    ]) {
      Plan pl = plans.get(p.Booking__c);
      Decimal amt = p.Amount__c == null ? 0 : p.Amount__c;
      if (p.Status__c == 'Pending') {
        // a refund Stripe has accepted but not paid: it holds the money (no second refund of it) but is not recorded
        pl.pending += amt;
        if (p.Method__c == 'Card') {
          cardPending.put(p.Booking__c, cardPending.get(p.Booking__c) + amt);
          if (String.isNotBlank(p.Payment_Intent__c)) {
            Map<String, Decimal> m = refundedByIntent.get(p.Booking__c);
            m.put(
              p.Payment_Intent__c,
              (m.containsKey(p.Payment_Intent__c)
                ? m.get(p.Payment_Intent__c)
                : 0) + amt
            );
          }
        }
        continue;
      }
      if (PAID_TYPES.contains(p.Payment_Type__c)) {
        pl.netPaid += amt;
        if (isStripe(p)) {
          stripePaid.put(p.Booking__c, stripePaid.get(p.Booking__c) + amt);
          pl.stripePayments.add(p);
        }
      } else if (RETURN_TYPES.contains(p.Payment_Type__c)) {
        pl.netPaid -= amt;
        pl.recorded += amt;
        if (p.Method__c == 'Card') {
          cardRefunded.put(p.Booking__c, cardRefunded.get(p.Booking__c) + amt);
          if (String.isNotBlank(p.Payment_Intent__c)) {
            Map<String, Decimal> m = refundedByIntent.get(p.Booking__c);
            m.put(
              p.Payment_Intent__c,
              (m.containsKey(p.Payment_Intent__c)
                ? m.get(p.Payment_Intent__c)
                : 0) + amt
            );
          }
        }
      }
    }
    for (Id id : plans.keySet()) {
      Plan pl = plans.get(id);
      // A split capture is several rows sharing one PaymentIntent (pi_x or pi_x:<n>).
      for (PMS_Payment__c p : pl.stripePayments) {
        String pi = intentOf(p);
        if (!pl.heldBy.containsKey(pi)) {
          pl.intents.add(pi);
          pl.heldBy.put(pi, 0);
        }
        pl.heldBy.put(
          pi,
          pl.heldBy.get(pi) + (p.Amount__c == null ? 0 : p.Amount__c)
        );
      }
      // Card refunds recorded with their intent come off that intent. A refund without one (recorded before
      // Payment_Intent__c existed) comes off the newest captures first, the order refund() pays in.
      Map<String, Decimal> named = refundedByIntent.get(id);
      Decimal namedTotal = 0;
      for (String pi : pl.intents) {
        Decimal held = pl.heldBy.get(pi);
        Decimal take = Math.min(
          held,
          named.containsKey(pi) ? named.get(pi) : 0
        );
        pl.heldBy.put(pi, held - take);
      }
      for (Decimal d : named.values()) {
        namedTotal += d;
      }
      Decimal toTake = Math.max(
        0,
        cardRefunded.get(id) + cardPending.get(id) - namedTotal
      );
      for (String pi : pl.intents) {
        if (toTake <= 0) {
          break;
        }
        Decimal held = pl.heldBy.get(pi);
        Decimal take = Math.min(held, toTake);
        pl.heldBy.put(pi, held - take);
        toTake -= take;
      }
      pl.stripeAvailable = Math.max(
        0,
        stripePaid.get(id) - cardRefunded.get(id) - cardPending.get(id)
      );
      pl.netPaid = Math.max(0, pl.netPaid);
    }
    return plans;
  }

  private static Boolean isStripe(PMS_Payment__c p) {
    return String.isNotBlank(p.Gateway_Reference__c) &&
      p.Gateway_Reference__c.startsWith('pi_');
  }

  private static String intentOf(PMS_Payment__c p) {
    return String.isNotBlank(p.Payment_Intent__c)
      ? p.Payment_Intent__c
      : p.Gateway_Reference__c.substringBefore(':');
  }

  /** Whole seconds, so the value read back from the database equals the one the scope was built from. */
  public static Datetime nowSecond() {
    return Datetime.newInstance(Datetime.now().getTime() / 1000 * 1000);
  }

  /**
   * The Stripe idempotency scope of a new refund: cn-<creditNoteId> when a credit note caused it, otherwise
   * rf-<bookingId>-<epoch ms now>. Computed ONCE, when the booking goes Pending, and stored in Refund_Scope__c.
   */
  public static String newScope(Id creditNoteId, Id bookingId) {
    return creditNoteId != null
      ? 'cn-' + creditNoteId
      : 'rf-' + bookingId + '-' + String.valueOf(Datetime.now().getTime());
  }

  /** The credit note id inside a cn-<id> scope, else null. */
  public static Id creditNoteOfScope(String scope) {
    if (String.isBlank(scope) || !scope.startsWith('cn-')) {
      return null;
    }
    try {
      return Id.valueOf(scope.substring(3));
    } catch (Exception e) {
      return null;
    }
  }

  /**
   * The moment the booking goes Pending with a card refund in flight: stores the scope and starts the sweep clock.
   * Called only by the code that starts the refund (cancel, date change, guarantee), never by the job or the sweep.
   */
  public static void markPending(PMS_Booking__c upd, String scope) {
    upd.Refund_Scope__c = scope;
    upd.Refund_Pending_Since__c = nowSecond();
    upd.Refund_Attempts__c = 0;
  }

  /** The newest credit note on a booking (the one a refund pays out), or null. */
  public static Id latestCreditNote(Id bookingId) {
    List<PMS_Invoice__c> cn = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE Booking__c = :bookingId AND Credit_Note_For__c != NULL
      ORDER BY CreatedDate DESC, Id DESC
      LIMIT 1
    ];
    return cn.isEmpty() ? null : cn[0].Id;
  }

  public static Outcome refund(
    PMS_Booking__c b,
    Plan pl,
    Decimal amount,
    String scope
  ) {
    return refund(b, pl, amount, scope, null);
  }

  /** Sends the refund to Stripe. No DML. scope separates independent refunds on one booking. */
  public static Outcome refund(
    PMS_Booking__c b,
    Plan pl,
    Decimal amount,
    String scope,
    Id creditNoteId
  ) {
    Outcome o = new Outcome();
    Decimal remaining = amount == null ? 0 : amount.setScale(2);
    if (remaining <= 0) {
      return o;
    }
    String cur = PMS_PolicyService.currencyOf(b);
    Decimal room = pl.stripeAvailable;
    Exception tooLarge; // amount_too_large on an intent: try the next one, report only if money is left over
    for (String pi : pl.intents) {
      if (remaining <= 0 || room <= 0) {
        break;
      }
      Decimal part = Math.min(
        Math.min(remaining, room),
        pl.heldBy.get(pi) == null ? 0 : pl.heldBy.get(pi)
      );
      Long minor = PMS_StripeClient.toMinor(part, cur);
      if (minor <= 0) {
        continue;
      }
      Map<String, String> params = new Map<String, String>{
        'payment_intent' => pi,
        'amount' => String.valueOf(minor),
        'reason' => 'requested_by_customer',
        'metadata[bookingId]' => String.valueOf(b.Id),
        'metadata[scope]' => scope
      };
      if (creditNoteId != null) {
        params.put('metadata[credit_note_id]', String.valueOf(creditNoteId));
      }
      try {
        PMS_StripeClient.post(
          '/v1/refunds',
          params,
          'refund:' + b.Id + ':' + scope + ':' + pi + ':' + minor
        );
        o.sent += part;
        remaining -= part;
        room -= part;
      } catch (Exception e) {
        if ('amount_too_large' == failureCodeOf(e)) {
          tooLarge = e;
          continue; // this intent holds less than we thought: the next one may take it
        }
        fail(o, e);
        break;
      }
    }
    if (!o.stripeFailed && remaining > 0 && tooLarge != null) {
      fail(o, tooLarge);
    }
    o.manual = remaining > 0 ? remaining : 0;
    return o;
  }

  private static void fail(Outcome o, Exception e) {
    o.stripeFailed = true;
    o.alreadyRefunded = isAlreadyRefunded(e);
    o.transient = isTransient(e);
    o.message = e.getMessage();
    o.failureCode = failureCodeOf(e);
  }

  // ---------------------------------------------------------------- manual flag

  /** An unsaved Task for staff. Save a batch with saveTasks (it de-duplicates). */
  public static Task manualTask(PMS_Booking__c b, Decimal amount, String note) {
    return new Task(
      Subject = (TASK_PREFIX + b.Name).left(255),
      WhatId = b.Id,
      Priority = 'High',
      Status = 'Not Started',
      ActivityDate = Date.today().addDays(1),
      Description = ('Refund ' +
        amount.setScale(2) +
        ' ' +
        PMS_PolicyService.currencyOf(b) +
        ' to the guest. ' +
        (note == null ? '' : note))
        .left(32000)
    );
  }

  /** Inserts the Tasks that have no open Task with the same booking and subject. Two queries, one insert. */
  public static void saveTasks(List<Task> tasks) {
    if (tasks == null || tasks.isEmpty()) {
      return;
    }
    Set<Id> whatIds = new Set<Id>();
    for (Task t : tasks) {
      whatIds.add(t.WhatId);
    }
    String subjectLike = TASK_PREFIX + '%';
    Set<String> open = new Set<String>();
    for (Task t : [
      SELECT WhatId, Subject
      FROM Task
      WHERE
        WhatId IN :whatIds
        AND Status != 'Completed'
        AND Subject LIKE :subjectLike
    ]) {
      open.add(String.valueOf(t.WhatId) + '|' + t.Subject);
    }
    Map<Id, Id> owners = new Map<Id, Id>();
    for (PMS_Booking__c b : [
      SELECT Id, OwnerId
      FROM PMS_Booking__c
      WHERE Id IN :whatIds
    ]) {
      owners.put(b.Id, b.OwnerId);
    }
    List<Task> toInsert = new List<Task>();
    for (Task t : tasks) {
      String key = String.valueOf(t.WhatId) + '|' + t.Subject;
      if (open.contains(key)) {
        continue;
      }
      open.add(key);
      Id owner = owners.get(t.WhatId);
      if (owner != null && String.valueOf(owner).startsWith('005')) {
        t.OwnerId = owner; // a queue owner cannot own a Task: it falls to the running user
      }
      toInsert.add(t);
    }
    if (!toInsert.isEmpty()) {
      insert toInsert;
    }
  }

  /** Adds the amount to Refund Due and sets Manual on the update object (caller saves it). */
  public static void markManual(
    PMS_Booking__c upd,
    PMS_Booking__c current,
    Decimal amount
  ) {
    upd.Refund_Due__c =
      (current.Refund_Due__c == null ? 0 : current.Refund_Due__c) + amount;
    upd.Refund_Status__c = 'Manual';
  }

  /**
   * The one way to hand a refund to staff: one open Task per booking (de-duplicated) and an update object
   * with Refund Due increased and Refund Status Manual. The caller saves the returned booking.
   * Bulk callers use manualTask + markManual + one saveTasks instead.
   */
  public static PMS_Booking__c flagManual(
    PMS_Booking__c booking,
    Decimal amount,
    String note
  ) {
    saveTasks(new List<Task>{ manualTask(booking, amount, note) });
    PMS_Booking__c upd = new PMS_Booking__c(Id = booking.Id);
    markManual(upd, booking, amount);
    return upd;
  }

  public static String noteFor(Outcome o) {
    if (o.note != null && !o.stripeFailed) {
      return o.note;
    }
    if (!o.stripeFailed) {
      return 'The payment was not taken through Stripe.';
    }
    Boolean check =
      o.alreadyRefunded ||
      (o.failureCode != null && CHECK_STRIPE_CODES.contains(o.failureCode));
    return 'The Stripe refund failed: ' +
      o.message +
      (check
        ? ' Check Stripe first: part of this may already be refunded or disputed.'
        : '');
  }

  public static void applyTo(
    PMS_Booking__c upd,
    PMS_Booking__c b,
    Plan pl,
    Outcome o
  ) {
    List<Task> sink = new List<Task>();
    applyTo(upd, b, pl, o, sink);
    saveTasks(sink);
  }

  /**
   * Writes the outcome onto the booking update (caller saves it). A Task for staff is added to sink; the
   * caller saves the sink with saveTasks. Refund Requested is cumulative (recorded + in flight + newly sent) so the webhook can tell when
   * everything has arrived.
   */
  public static void applyTo(
    PMS_Booking__c upd,
    PMS_Booking__c b,
    Plan pl,
    Outcome o,
    List<Task> sink
  ) {
    if (o.sent <= 0 && o.manual <= 0) {
      return;
    }
    // Never touches Refund_Pending_Since__c, Refund_Scope__c or Refund_Attempts__c: markPending does that, once.
    if (o.sent > 0) {
      upd.Refund_Requested__c = pl.committed() + o.sent;
    }
    if (o.manual > 0) {
      markManual(upd, b, o.manual);
      sink.add(manualTask(b, o.manual, noteFor(o)));
    } else if (
      !staffHolds(b) && (b.Refund_Due__c == null || b.Refund_Due__c <= 0)
    ) {
      upd.Refund_Due__c = null;
      upd.Refund_Status__c = 'Pending';
    } // else keep the manual amount and status staff still have to settle
  }

  /**
   * True while a Manual booking is still with staff: money is due by hand (Refund Due) or an open staff Task
   * exists. A card refund in flight must not move such a booking back to Pending or Refunded.
   */
  public static Boolean staffHolds(PMS_Booking__c b) {
    String status = b.isSet('Refund_Status__c')
      ? b.Refund_Status__c
      : [SELECT Refund_Status__c FROM PMS_Booking__c WHERE Id = :b.Id]
        .Refund_Status__c;
    if (status != 'Manual') {
      return false;
    }
    if (b.Refund_Due__c != null && b.Refund_Due__c > 0.005) {
      return true;
    }
    String refundTask = TASK_PREFIX + '%';
    String creditTask = CREDIT_TASK_PREFIX + '%';
    return ![
        SELECT Id
        FROM Task
        WHERE
          WhatId = :b.Id
          AND Status != 'Completed'
          AND (Subject LIKE :refundTask
          OR Subject LIKE :creditTask)
        LIMIT 1
      ]
      .isEmpty();
  }

  // ---------------------------------------------------------------- confirm

  /**
   * Called by the Stripe webhook after it records a refund: Pending becomes Refunded once all money is in;
   * Manual does too once nothing is due any more and the card part is in.
   */
  public static void confirmRefund(Id bookingId) {
    if (bookingId == null) {
      return;
    }
    List<PMS_Booking__c> bs = [
      SELECT Id, Refund_Status__c, Refund_Requested__c, Refund_Due__c
      FROM PMS_Booking__c
      WHERE Id = :bookingId AND Refund_Status__c IN ('Pending', 'Manual')
      LIMIT 1
    ];
    if (bs.isEmpty()) {
      return;
    }
    PMS_Booking__c b = bs[0];
    if (b.Refund_Status__c == 'Manual' && staffHolds(b)) {
      return; // staff still owe money or have an open Task: they close it, not a card refund arriving
    }
    Decimal recorded = plan(bookingId).recorded;
    Decimal target = b.Refund_Requested__c == null ? 0 : b.Refund_Requested__c;
    Decimal due = b.Refund_Due__c == null ? 0 : b.Refund_Due__c;
    if (
      recorded + 0.005 < target ||
      (b.Refund_Status__c == 'Manual' &&
      due > 0.005)
    ) {
      return;
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      update new PMS_Booking__c(
        Id = bookingId,
        Refund_Status__c = 'Refunded',
        Refund_Due__c = null
      );
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  // ---------------------------------------------------------------- manual refund by staff

  /**
   * Staff paid the guest by cash or bank transfer. Needs the PMS_Record_Manual_Refund custom permission.
   * Inserts a Refund payment against the newest credit note (else no invoice: a booking-level refund), lowers Refund Due and,
   * at zero, sets Refunded (or Pending while a card refund is still in flight). The booking is locked, so a
   * double click cannot record the same money twice: the second call exceeds what is still due.
   */
  public static PMS_Payment__c recordManualRefund(
    Id bookingId,
    Decimal amount,
    String method,
    String reference
  ) {
    Boolean allowed = permissionOverride != null
      ? permissionOverride
      : FeatureManagement.checkPermission(PERMISSION);
    if (!allowed) {
      throw new PMS_Exception(
        'You do not have permission to record a manual refund.'
      );
    }
    if (bookingId == null || amount == null || amount <= 0) {
      throw new PMS_Exception('Enter a refund amount greater than zero.');
    }
    if (method == null || !MANUAL_METHODS.contains(method)) {
      throw new PMS_Exception('The method must be Cash or Bank Transfer.');
    }
    amount = amount.setScale(2, RoundingMode.HALF_UP);
    List<PMS_Booking__c> bs = [
      SELECT Id, Account__c, Refund_Due__c, Refund_Requested__c
      FROM PMS_Booking__c
      WHERE Id = :bookingId
      FOR UPDATE
    ];
    if (bs.isEmpty()) {
      throw new PMS_Exception('Booking not found.');
    }
    PMS_Booking__c b = bs[0];
    Decimal due = b.Refund_Due__c == null ? 0 : b.Refund_Due__c;
    if (amount > due + 0.005) {
      throw new PMS_Exception(
        'The amount is more than the refund still due (' +
          due.setScale(2) +
          ').'
      );
    }
    // Booked on the newest credit note. Without one this is a booking-level refund: Invoice stays empty rather
    // than guessing an invoice (nothing was credited, so no invoice owes the money back).
    Id invoiceId = latestCreditNote(bookingId);
    Decimal recordedBefore = plan(bookingId).recorded;
    PMS_Payment__c pay = new PMS_Payment__c(
      Booking__c = bookingId,
      Account__c = b.Account__c,
      Invoice__c = invoiceId,
      Amount__c = amount,
      Payment_Type__c = 'Refund',
      Method__c = method,
      Status__c = 'Succeeded',
      Received_Date__c = Date.today(),
      Gateway_Reference__c = String.isBlank(reference)
        ? null
        : ('manual:' + bookingId + ':' + reference.trim().left(60))
    );
    insert pay;
    Decimal left = Math.max(0, due - amount);
    Decimal requested = b.Refund_Requested__c == null
      ? 0
      : b.Refund_Requested__c;
    PMS_Booking__c upd = new PMS_Booking__c(Id = bookingId);
    if (left <= 0.005) {
      upd.Refund_Due__c = null;
      Boolean cardInFlight = requested > recordedBefore + amount + 0.005;
      upd.Refund_Status__c = cardInFlight ? 'Pending' : 'Refunded';
      if (cardInFlight) {
        upd.Refund_Pending_Since__c = nowSecond();
      }
    } else {
      upd.Refund_Due__c = left;
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      update upd;
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
    return pay;
  }
}
