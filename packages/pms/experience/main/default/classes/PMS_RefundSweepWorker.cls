/**
 * Refund sweep worker (queued by the schedulable PMS_RefundSweepJob; a class cannot be both Schedulable and Queueable): every 15 minutes it retries card refunds that have stayed Pending for more than 30 minutes
 * (Refund_Pending_Since__c), for example because Stripe was down when PMS_RefundJob ran or the
 * charge.refunded webhook never arrived.
 *
 *  - Each retry uses the same Idempotency-Key as the first job: the scope is read ONLY from
 *    PMS_Booking__c.Refund_Scope__c (cn-<creditNoteId> or rf-<bookingId>-<epoch>, written once when the booking
 *    went Pending), so Stripe returns the existing refund instead of paying twice. The sweep counts an attempt in
 *    Refund_Attempts__c and never rewrites Refund_Pending_Since__c or Refund_Scope__c. A booking with no stored
 *    scope is not retried: it goes to staff.
 *  - It also picks up Manual bookings where a card refund was requested and is not recorded yet (mixed card +
 *    manual refunds). Refunds Stripe has accepted but not paid (Pending rows) count as in flight, not outstanding.
 *  - After 3 attempts the amount still outstanding goes to staff: Refund Due, Refund Status Manual and one
 *    Task (PMS_RefundService.manualTask / saveTasks), telling them to check Stripe first.
 *  - A permanent Stripe failure (4xx) goes to staff straight away; a transient one just counts an attempt.
 *  - All callouts run first, then all DML (Apex forbids a callout after uncommitted work). At most 20
 *    bookings per run; the rest wait for the next run.
 *
 (Developer Console > Execute Anonymous):
 *   PMS_RefundSweepJob.scheduleEvery15Minutes();
 * It is also listed in packages/pms/README.md (Scheduled jobs).
 *
 * Runs WITHOUT sharing: it is a system job that must see every booking and payment.
 */
public without sharing class PMS_RefundSweepWorker implements Queueable, Database.AllowsCallouts {
  public static final Integer MAX_ATTEMPTS = 3;
  public static final Integer MIN_PENDING_MINUTES = 30;
  public static final Integer BATCH_SIZE = 20;
  /** Stripe forgets an Idempotency-Key after 24 hours, so a retry later than this could refund twice. */
  public static final Integer MAX_RETRY_HOURS = 23;

  public void execute(QueueableContext ctx) {
    run();
  }

  private class Item {
    PMS_Booking__c booking;
    PMS_RefundService.Plan plan;
    Decimal outstanding;
    Integer attempts;
    String action; // retry, manual, confirm
    PMS_RefundService.Outcome outcome;
  }

  public static void run() {
    Datetime cutoff = Datetime.now().addMinutes(-MIN_PENDING_MINUTES);
    Datetime keyExpiry = Datetime.now().addHours(-MAX_RETRY_HOURS);
    // Pending bookings that stayed Pending too long, plus Manual bookings where a card refund was requested and
    // is not recorded yet (a mixed card + manual refund). Settled Manual bookings are filtered out below.
    // Oldest first, so old refunds are not starved. A Manual booking's card-requested-vs-recorded test needs the
    // payment rows, so it is finished in Apex below.
    // Two queries, so settled Manual bookings (which stay Manual with Refund Requested > 0) cannot starve the
    // Pending ones inside one LIMIT.
    String cols =
      'SELECT ' +
      PMS_PolicyService.bookingFields() +
      ', Refund_Requested__c, Refund_Attempts__c, Refund_Pending_Since__c, Refund_Scope__c, Refund_Status__c FROM PMS_Booking__c WHERE ';
    List<PMS_Booking__c> found = Database.query(
      cols +
        '(Refund_Status__c = \'Pending\' AND Refund_Requested__c > 0 AND ' +
        '(Refund_Pending_Since__c <= :cutoff OR (Refund_Pending_Since__c = NULL AND LastModifiedDate <= :cutoff))) ' +
        'ORDER BY Refund_Pending_Since__c ASC NULLS LAST LIMIT 200'
    );
    found.addAll(
      (List<PMS_Booking__c>) Database.query(
        cols +
          '(Refund_Status__c = \'Manual\' AND Refund_Requested__c > 0 AND Refund_Scope__c != NULL ' +
          'AND Refund_Pending_Since__c <= :cutoff AND Refund_Pending_Since__c = LAST_N_DAYS:30) ' +
          'ORDER BY Refund_Pending_Since__c ASC NULLS LAST LIMIT 200'
      )
    );
    if (found.isEmpty()) {
      return;
    }
    Map<Id, PMS_RefundService.Plan> plans = PMS_RefundService.planAll(
      new Map<Id, PMS_Booking__c>(found).keySet()
    );
    List<PMS_Booking__c> candidates = new List<PMS_Booking__c>();
    for (PMS_Booking__c b : found) {
      Decimal requested = b.Refund_Requested__c == null
        ? 0
        : b.Refund_Requested__c;
      PMS_RefundService.Plan pl = plans.get(b.Id);
      // a Manual booking with nothing outstanding is settled; a Pending one is confirmed below
      if (
        b.Refund_Status__c == 'Pending' ||
        requested - pl.committed() > 0.005
      ) {
        candidates.add(b);
      }
      if (candidates.size() >= BATCH_SIZE) {
        break;
      }
    }
    if (candidates.isEmpty()) {
      return;
    }
    Set<Id> ids = new Map<Id, PMS_Booking__c>(candidates).keySet();

    // 1. callouts only
    List<Item> items = new List<Item>();
    for (PMS_Booking__c b : candidates) {
      Item it = new Item();
      it.booking = b;
      it.plan = plans.get(b.Id);
      Decimal requested = b.Refund_Requested__c == null
        ? 0
        : b.Refund_Requested__c;
      it.outstanding = Math.max(0, requested - it.plan.committed());
      it.attempts = b.Refund_Attempts__c == null
        ? 0
        : b.Refund_Attempts__c.intValue();
      if (it.outstanding <= 0.005) {
        it.action = 'confirm';
      } else if (
        it.attempts >= MAX_ATTEMPTS ||
        String.isBlank(b.Refund_Scope__c) ||
        (b.Refund_Pending_Since__c != null &&
        b.Refund_Pending_Since__c < keyExpiry)
      ) {
        // no stored scope (a refund from before Refund_Scope__c) or a key Stripe may have forgotten (older than
        // 23 hours): no safe Idempotency-Key, so staff check Stripe
        it.action = 'manual';
      } else {
        it.action = 'retry';
        try {
          it.outcome = PMS_RefundService.refund(
            b,
            it.plan,
            it.outstanding,
            b.Refund_Scope__c, // the only source of the key: written once when the booking went Pending
            PMS_RefundService.creditNoteOfScope(b.Refund_Scope__c)
          );
        } catch (Exception e) {
          it.outcome = new PMS_RefundService.Outcome();
          it.outcome.stripeFailed = true;
          it.outcome.transient = PMS_RefundService.isTransient(e);
          it.outcome.message = e.getMessage();
          it.outcome.manual = it.outstanding;
        }
      }
      items.add(it);
    }

    // 2. DML, with the bookings locked and the recorded refunds counted again
    Map<Id, PMS_Booking__c> locked = new Map<Id, PMS_Booking__c>(
      [
        SELECT Id, Refund_Status__c, Refund_Requested__c, Refund_Due__c
        FROM PMS_Booking__c
        WHERE Id IN :ids
        FOR UPDATE
      ]
    );
    Map<Id, PMS_RefundService.Plan> latest = PMS_RefundService.planAll(ids);
    List<PMS_Booking__c> updates = new List<PMS_Booking__c>();
    List<Task> tasks = new List<Task>();
    for (Item it : items) {
      PMS_Booking__c b = it.booking;
      PMS_Booking__c cur = locked.get(b.Id);
      if (
        cur == null ||
        (cur.Refund_Status__c != 'Pending' &&
        cur.Refund_Status__c != 'Manual')
      ) {
        continue; // the webhook or staff settled it meanwhile
      }
      Decimal curRequested = cur.Refund_Requested__c == null
        ? 0
        : cur.Refund_Requested__c;
      PMS_RefundService.Plan pl = latest.get(b.Id);
      PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
      if (pl.recorded + 0.005 >= curRequested) {
        if (cur.Refund_Status__c == 'Pending') {
          upd.Refund_Status__c = 'Refunded';
          updates.add(upd);
        }
        continue;
      }
      Decimal stillOut = curRequested - pl.committed();
      if (stillOut <= 0.005) {
        continue; // accepted by Stripe, waiting for refund.updated
      }
      // None of the updates below touches Refund_Pending_Since__c or Refund_Scope__c.
      if (it.action == 'manual') {
        PMS_RefundService.markManual(upd, cur, stillOut);
        upd.Refund_Requested__c = pl.committed();
        tasks.add(
          PMS_RefundService.manualTask(
            b,
            stillOut,
            'The automatic refund did not complete' +
              (String.isBlank(b.Refund_Scope__c)
                ? ' (it has no stored scope).'
                : (b.Refund_Pending_Since__c != null &&
                    b.Refund_Pending_Since__c < keyExpiry
                    ? ' within ' +
                      MAX_RETRY_HOURS +
                      ' hours (Stripe forgets the retry key after 24 hours).'
                    : ' after ' + MAX_ATTEMPTS + ' attempts.')) +
              ' Check Stripe first: it may already have gone through.'
          )
        );
      } else if (it.action == 'retry') {
        PMS_RefundService.Outcome o = it.outcome;
        Boolean passes = o.stripeFailed && (o.transient || o.alreadyRefunded);
        if (o.manual > 0 && !passes) {
          // a permanent failure, or money that is not on a Stripe payment: staff take over
          if (o.sent <= 0) {
            upd.Refund_Requested__c = pl.committed();
          }
          PMS_RefundService.applyTo(upd, cur, pl, o, tasks);
        }
        upd.Refund_Attempts__c = it.attempts + 1;
      } else {
        continue;
      }
      updates.add(upd);
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      PMS_RefundService.saveTasks(tasks);
      if (!updates.isEmpty()) {
        update updates;
      }
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }
}
