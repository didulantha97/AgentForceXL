/**
 * Refund sweep: every 15 minutes it retries card refunds that have stayed Pending for more than 30 minutes
 * (Refund_Pending_Since__c), for example because Stripe was down when PMS_RefundJob ran or the
 * charge.refunded webhook never arrived.
 *
 *  - Each retry uses the same Idempotency-Key as the first job (scope cn-<creditNoteId>, or rf-<pending since>
 *    when no credit note), so Stripe returns the existing refund instead of paying twice, and counts an attempt
 *    in Refund_Attempts__c.
 *  - After 3 attempts the amount still outstanding goes to staff: Refund Due, Refund Status Manual and one
 *    Task (PMS_RefundService.manualTask / saveTasks), telling them to check Stripe first.
 *  - A permanent Stripe failure (4xx) goes to staff straight away; a transient one just counts an attempt.
 *  - All callouts run first, then all DML (Apex forbids a callout after uncommitted work). At most 20
 *    bookings per run; the rest wait for the next run.
 *
 * Install / schedule once per org (Developer Console > Execute Anonymous):
 *   PMS_RefundSweepJob.scheduleEvery15Minutes();
 * It is also listed in packages/pms/README.md (Scheduled jobs).
 *
 * Runs WITHOUT sharing: it is a system job that must see every booking and payment.
 */
public without sharing class PMS_RefundSweepJob implements Schedulable, Queueable, Database.AllowsCallouts {
  public static final String JOB_PREFIX = 'PMS Refund Sweep';
  public static final Integer MAX_ATTEMPTS = 3;
  public static final Integer MIN_PENDING_MINUTES = 30;
  public static final Integer BATCH_SIZE = 20;

  public void execute(SchedulableContext sc) {
    if (PMS_Entitlements.jobsBlocked('PMS_RefundSweepJob')) {
      return; // licence suspended: PMS is read-only
    }
    System.enqueueJob(new PMS_RefundSweepJob());
  }

  public void execute(QueueableContext ctx) {
    run();
  }

  /** Four hourly jobs at :00, :15, :30 and :45. Returns the job ids. */
  public static List<Id> scheduleEvery15Minutes() {
    List<Id> ids = new List<Id>();
    for (Integer minute : new List<Integer>{ 0, 15, 30, 45 }) {
      ids.add(
        System.schedule(
          JOB_PREFIX + ' :' + String.valueOf(minute).leftPad(2, '0'),
          '0 ' + minute + ' * * * ?',
          new PMS_RefundSweepJob()
        )
      );
    }
    return ids;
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
    List<PMS_Booking__c> candidates = Database.query(
      'SELECT ' +
        PMS_PolicyService.bookingFields() +
        ', Refund_Requested__c, Refund_Attempts__c, Refund_Pending_Since__c ' +
        'FROM PMS_Booking__c WHERE Refund_Status__c = \'Pending\' AND ' +
        '(Refund_Pending_Since__c <= :cutoff OR (Refund_Pending_Since__c = NULL AND LastModifiedDate <= :cutoff)) ' +
        'ORDER BY Refund_Pending_Since__c NULLS FIRST LIMIT ' +
        BATCH_SIZE
    );
    if (candidates.isEmpty()) {
      return;
    }
    Set<Id> ids = new Map<Id, PMS_Booking__c>(candidates).keySet();
    Map<Id, PMS_RefundService.Plan> plans = PMS_RefundService.planAll(ids);
    Map<Id, PMS_Invoice__c> creditNotes = new Map<Id, PMS_Invoice__c>();
    for (PMS_Invoice__c cn : [
      SELECT Id, Booking__c, CreatedDate
      FROM PMS_Invoice__c
      WHERE Booking__c IN :ids AND Credit_Note_For__c != NULL
      ORDER BY CreatedDate ASC, Id ASC
    ]) {
      creditNotes.put(cn.Booking__c, cn); // the newest wins
    }

    // 1. callouts only
    List<Item> items = new List<Item>();
    for (PMS_Booking__c b : candidates) {
      Item it = new Item();
      it.booking = b;
      it.plan = plans.get(b.Id);
      Decimal requested = b.Refund_Requested__c == null
        ? 0
        : b.Refund_Requested__c;
      it.outstanding = Math.max(0, requested - it.plan.recorded);
      it.attempts = b.Refund_Attempts__c == null
        ? 0
        : b.Refund_Attempts__c.intValue();
      if (it.outstanding <= 0.005) {
        it.action = 'confirm';
      } else if (it.attempts >= MAX_ATTEMPTS) {
        it.action = 'manual';
      } else {
        it.action = 'retry';
        Id cnId = creditNoteFor(
          creditNotes.get(b.Id),
          b.Refund_Pending_Since__c
        );
        try {
          it.outcome = PMS_RefundService.refund(
            b,
            it.plan,
            it.outstanding,
            PMS_RefundService.scopeFor(cnId, b.Refund_Pending_Since__c),
            cnId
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
      if (cur == null || cur.Refund_Status__c != 'Pending') {
        continue; // the webhook or staff settled it meanwhile
      }
      Decimal curRequested = cur.Refund_Requested__c == null
        ? 0
        : cur.Refund_Requested__c;
      PMS_RefundService.Plan pl = latest.get(b.Id);
      PMS_Booking__c upd = new PMS_Booking__c(Id = b.Id);
      if (pl.recorded + 0.005 >= curRequested) {
        upd.Refund_Status__c = 'Refunded';
        updates.add(upd);
        continue;
      }
      Decimal stillOut = curRequested - pl.recorded;
      if (it.action == 'manual') {
        PMS_RefundService.markManual(upd, cur, stillOut);
        upd.Refund_Requested__c = pl.recorded;
        tasks.add(
          PMS_RefundService.manualTask(
            b,
            stillOut,
            'The automatic refund did not complete after ' +
              MAX_ATTEMPTS +
              ' attempts. Check Stripe first: it may already have gone through.'
          )
        );
      } else if (it.action == 'retry') {
        PMS_RefundService.Outcome o = it.outcome;
        Boolean passes = o.stripeFailed && (o.transient || o.alreadyRefunded);
        if (o.manual > 0 && !passes) {
          // a permanent failure, or money that is not on a Stripe payment: staff take over
          if (o.sent <= 0) {
            upd.Refund_Requested__c = pl.recorded;
          }
          PMS_RefundService.applyTo(upd, cur, pl, o, tasks);
        }
        upd.Refund_Attempts__c = it.attempts + 1;
        upd.Refund_Pending_Since__c = b.Refund_Pending_Since__c; // keep the scope stable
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

  /** A credit note belongs to this refund only if it was issued in the same moment the booking became Pending. */
  @TestVisible
  private static Id creditNoteFor(PMS_Invoice__c cn, Datetime pendingSince) {
    if (cn == null) {
      return null;
    }
    if (pendingSince == null || cn.CreatedDate >= pendingSince.addMinutes(-5)) {
      return cn.Id;
    }
    return null;
  }
}
