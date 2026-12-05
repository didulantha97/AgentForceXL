/**
 * Sends a guest refund to Stripe after the booking change that earned it has committed, so no callout runs
 * while inventory rows are locked. Enqueued by PMS_BookingManageService.changeDates, which has already set
 * Refund Status = Pending and Refund Requested on the booking.
 *
 * Reuses PMS_RefundService.refund (same Stripe call, same Idempotency-Key refund:<booking>:<scope>:<pi>:<minor>),
 * so a re-run of the same job never pays twice. Success leaves Pending: the charge.refunded webhook moves it to
 * Refunded (PMS_RefundService.confirmRefund). A Stripe failure, or any other error, becomes Manual with Refund Due
 * and a Task for staff. There is no automatic retry loop.
 *
 * Runs WITHOUT sharing on purpose: a Queueable runs as the user who queued it, and that is the site guest or a
 * portal user who cannot see the Booking or Payment rows. Access was already proven (access key / ownership)
 * by PMS_BookingManageService before the job was queued; the job only touches the one booking id it was given.
 *
 * Concurrency: the Stripe call runs first with no locks. Afterwards the booking is re-read FOR UPDATE and the
 * recorded refunds re-counted, so a charge.refunded webhook that landed in between is never overwritten with
 * Pending (status is never downgraded). Stripe's "already refunded" / "amount too large" errors mean the money
 * is already with the guest and are a no-op. A Finalizer covers failures the job cannot catch (limits, DML
 * errors): it flags the booking Manual and creates one Task, once.
 */
public without sharing class PMS_RefundJob implements Queueable, Database.AllowsCallouts {
  private Id bookingId;
  private Decimal amount;
  private String scope;

  public PMS_RefundJob(Id bookingId, Decimal amount, String scope) {
    this.bookingId = bookingId;
    this.amount = amount;
    this.scope = scope;
  }

  private static PMS_Booking__c load(Id bookingId, Boolean lock) {
    List<PMS_Booking__c> bs = Database.query(
      'SELECT ' +
        PMS_PolicyService.bookingFields() +
        ', Refund_Requested__c ' +
        'FROM PMS_Booking__c WHERE Id = :bookingId' +
        (lock ? ' FOR UPDATE' : '')
    );
    return bs.isEmpty() ? null : bs[0];
  }

  public void execute(QueueableContext ctx) {
    if (ctx != null) {
      // null only when a test calls execute() directly
      System.attachFinalizer(new FailureFinalizer(bookingId, amount, scope));
    }
    PMS_Booking__c b = load(bookingId, false);
    if (b == null) {
      return;
    }
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Decimal requested = b.Refund_Requested__c == null
      ? 0
      : b.Refund_Requested__c;
    if (pl.recorded + 0.005 >= requested) {
      return; // the webhook has recorded everything asked for (or nothing is outstanding): nothing to send
    }
    PMS_RefundService.Outcome o;
    try {
      o = PMS_RefundService.refund(b, pl, amount, scope); // callouts only, no DML
    } catch (Exception e) {
      o = new PMS_RefundService.Outcome();
      o.stripeFailed = true;
      o.message = e.getMessage();
      o.manual = amount == null ? 0 : amount;
    }
    if (o.alreadyRefunded) {
      // Stripe already holds this refund (or the charge is fully refunded): the webhook records it. Not a failure.
      System.debug(
        LoggingLevel.WARN,
        'Refund job: already refunded at Stripe for ' + b.Id + ': ' + o.message
      );
      return;
    }

    // Re-read under a lock: the charge.refunded webhook may have committed while the callout ran.
    PMS_Booking__c cur = load(b.Id, true);
    if (cur == null) {
      return;
    }
    PMS_RefundService.Plan latest = PMS_RefundService.plan(b.Id);
    Decimal curRequested = cur.Refund_Requested__c == null
      ? 0
      : cur.Refund_Requested__c;
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      if (latest.recorded + 0.005 >= curRequested) {
        // Everything asked for is recorded: never write Pending over that.
        if (cur.Refund_Status__c == 'Pending') {
          update new PMS_Booking__c(Id = cur.Id, Refund_Status__c = 'Refunded');
        }
        return;
      }
      PMS_Booking__c upd = new PMS_Booking__c(Id = cur.Id);
      if (o.sent <= 0) {
        upd.Refund_Requested__c = latest.recorded; // nothing in flight
      }
      PMS_RefundService.applyTo(upd, cur, latest, o); // sent: Pending + Requested; manual: Manual, Refund Due, Task
      update upd;
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  /**
   * Last resort when the job died in a way execute() could not catch. Idempotent: does nothing when the money is
   * recorded, and creates its Task only once per scope. The Stripe call may have succeeded before the failure,
   * so the Task tells staff to check Stripe first.
   */
  public static void failManual(
    Id bookingId,
    Decimal amount,
    String scope,
    String message
  ) {
    PMS_Booking__c cur = load(bookingId, true);
    if (cur == null || amount == null || amount <= 0) {
      return;
    }
    PMS_RefundService.Plan pl = PMS_RefundService.plan(cur.Id);
    Decimal requested = cur.Refund_Requested__c == null
      ? 0
      : cur.Refund_Requested__c;
    if (pl.recorded + 0.005 >= requested) {
      return; // nothing outstanding
    }
    String subject = ('Refund guest manually - booking ' +
      cur.Name +
      ' (job ' +
      scope +
      ')')
      .left(255);
    if (
      ![
          SELECT Id
          FROM Task
          WHERE WhatId = :cur.Id AND Subject = :subject
          LIMIT 1
        ]
        .isEmpty()
    ) {
      return; // already flagged by an earlier finalizer run
    }
    Task t = new Task(
      Subject = subject,
      WhatId = cur.Id,
      Priority = 'High',
      Status = 'Not Started',
      ActivityDate = Date.today().addDays(1),
      Description = 'The automatic refund of ' +
        amount.setScale(2) +
        ' ' +
        PMS_PolicyService.currencyOf(cur) +
        ' stopped unexpectedly: ' +
        message +
        ' Check Stripe first (the refund may already have gone through), then refund the guest if it has not.'
    );
    Id owner = [SELECT OwnerId FROM PMS_Booking__c WHERE Id = :cur.Id].OwnerId;
    if (owner != null && String.valueOf(owner).startsWith('005')) {
      t.OwnerId = owner;
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      insert t;
      update new PMS_Booking__c(
        Id = cur.Id,
        Refund_Requested__c = pl.recorded,
        Refund_Due__c = (cur.Refund_Due__c == null ? 0 : cur.Refund_Due__c) +
          amount,
        Refund_Status__c = 'Manual'
      );
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  public without sharing class FailureFinalizer implements Finalizer {
    private Id bookingId;
    private Decimal amount;
    private String scope;

    public FailureFinalizer(Id bookingId, Decimal amount, String scope) {
      this.bookingId = bookingId;
      this.amount = amount;
      this.scope = scope;
    }

    public void execute(FinalizerContext fc) {
      if (fc.getResult() != ParentJobResult.UNHANDLED_EXCEPTION) {
        return;
      }
      Exception ex = fc.getException();
      failManual(
        bookingId,
        amount,
        scope,
        ex == null ? 'unknown error.' : ex.getMessage()
      );
    }
  }
}
