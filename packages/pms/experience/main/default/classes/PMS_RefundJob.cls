/**
 * Sends a guest refund to Stripe after the booking change that earned it has committed, so no callout runs
 * while inventory rows are locked. Enqueued by PMS_BookingManageService.changeDates, which has already set
 * Refund Status = Pending and Refund Requested on the booking.
 *
 * Reuses PMS_RefundService.refund (same Stripe call, same Idempotency-Key refund:<booking>:<scope>:<pi>:<minor>),
 * so a re-run of the same job never pays twice. The scope is read ONLY from PMS_Booking__c.Refund_Scope__c, written
 * once by whoever set the booking Pending; the job never rewrites it or Refund_Pending_Since__c, so the sweep
 * retries with the very same key. Success leaves Pending: the refund.* webhook moves it to Refunded
 * (PMS_RefundService.confirmRefund). A transient Stripe failure (5xx, 429, network) also leaves Pending:
 * PMS_RefundSweepJob (via PMS_RefundSweepWorker) retries it and goes Manual after 3 attempts. A permanent failure (4xx) or a payment that
 * was not taken through Stripe becomes Manual with Refund Due and one Task for staff (flagManual).
 *
 * Runs WITHOUT sharing on purpose: a Queueable runs as the user who queued it, and that is the site guest or a
 * portal user who cannot see the Booking or Payment rows. Access was already proven (access key / ownership)
 * by PMS_BookingManageService before the job was queued; the job only touches the one booking id it was given.
 *
 * Concurrency: the Stripe call runs first with no locks. Afterwards the booking is re-read FOR UPDATE and the
 * recorded refunds re-counted, so a charge.refunded webhook that landed in between is never overwritten with
 * Pending (status is never downgraded). Stripe's "already refunded" error means the money is already with the
 * guest and is a no-op. "Amount too large" and the dispute errors are not: they become Manual with a Task that
 * tells staff to check Stripe first. A Finalizer covers failures the job cannot catch (limits, DML
 * errors): it flags the booking Manual and creates one Task, once.
 */
public without sharing class PMS_RefundJob implements Queueable, Database.AllowsCallouts {
  private Id bookingId;
  private Decimal amount;

  public PMS_RefundJob(Id bookingId, Decimal amount) {
    this.bookingId = bookingId;
    this.amount = amount;
  }

  /** The scope and creditNoteId arguments are ignored: the job reads Refund_Scope__c (cn-<id> names the credit note). */
  public PMS_RefundJob(Id bookingId, Decimal amount, String scope) {
    this(bookingId, amount);
  }

  public PMS_RefundJob(
    Id bookingId,
    Decimal amount,
    String scope,
    Id creditNoteId
  ) {
    this(bookingId, amount);
  }

  private static PMS_Booking__c load(Id bookingId, Boolean lock) {
    List<PMS_Booking__c> bs = Database.query(
      'SELECT ' +
        PMS_PolicyService.bookingFields() +
        ', Refund_Requested__c, Refund_Scope__c, Refund_Status__c ' +
        'FROM PMS_Booking__c WHERE Id = :bookingId' +
        (lock ? ' FOR UPDATE' : '')
    );
    return bs.isEmpty() ? null : bs[0];
  }

  public void execute(QueueableContext ctx) {
    if (ctx != null) {
      // null only when a test calls execute() directly
      System.attachFinalizer(new FailureFinalizer(bookingId, amount));
    }
    PMS_Booking__c b = load(bookingId, false);
    if (b == null) {
      return;
    }
    PMS_RefundService.Plan pl = PMS_RefundService.plan(b.Id);
    Decimal requested = b.Refund_Requested__c == null
      ? 0
      : b.Refund_Requested__c;
    if (pl.committed() + 0.005 >= requested) {
      return; // recorded or already accepted by Stripe (Pending): nothing to send
    }
    PMS_RefundService.Outcome o;
    try {
      if (String.isBlank(b.Refund_Scope__c)) {
        throw new PMS_Exception(
          'The refund has no scope, so it cannot be sent safely.'
        );
      }
      o = PMS_RefundService.refund(
        b,
        pl,
        amount,
        b.Refund_Scope__c,
        PMS_RefundService.creditNoteOfScope(b.Refund_Scope__c)
      ); // callouts only, no DML
    } catch (Exception e) {
      o = new PMS_RefundService.Outcome();
      o.stripeFailed = true;
      o.transient = e instanceof PMS_Exception
        ? false
        : PMS_RefundService.isTransient(e);
      o.message = e.getMessage();
      o.manual = amount == null ? 0 : amount;
    }
    if (o.stripeFailed && o.transient && !o.alreadyRefunded) {
      // Stripe is down or busy: the booking stays Pending and PMS_RefundSweepJob retries with the same keys.
      System.debug(
        LoggingLevel.WARN,
        'Refund job: transient Stripe failure for ' + b.Id + ': ' + o.message
      );
      return;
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
      if (latest.committed() + 0.005 >= curRequested) {
        // Everything asked for is recorded or accepted by Stripe: never write Pending over that.
        if (
          cur.Refund_Status__c == 'Pending' &&
          latest.recorded + 0.005 >= curRequested
        ) {
          update new PMS_Booking__c(Id = cur.Id, Refund_Status__c = 'Refunded');
        }
        return;
      }
      PMS_Booking__c upd = new PMS_Booking__c(Id = cur.Id);
      PMS_RefundService.applyTo(upd, cur, latest, o); // sent: Pending + Requested; manual: Manual, Refund Due, Task
      if (o.sent <= 0) {
        upd.Refund_Requested__c = latest.committed(); // nothing new in flight
      } else {
        // Requested was set when the refund started; only what could not go to Stripe comes off it.
        upd.Refund_Requested__c = Math.max(
          latest.committed(),
          curRequested - o.manual
        );
      }
      // upd carries no Refund_Pending_Since__c, Refund_Scope__c or Refund_Attempts__c: the job never resets them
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
    failManual(bookingId, amount, message);
  }

  public static void failManual(Id bookingId, Decimal amount, String message) {
    PMS_Booking__c cur = load(bookingId, true);
    if (cur == null || amount == null || amount <= 0) {
      return;
    }
    PMS_RefundService.Plan pl = PMS_RefundService.plan(cur.Id);
    Decimal requested = cur.Refund_Requested__c == null
      ? 0
      : cur.Refund_Requested__c;
    if (pl.committed() + 0.005 >= requested) {
      return; // nothing outstanding
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      PMS_Booking__c upd = PMS_RefundService.flagManual(
        cur,
        amount,
        'The automatic refund stopped unexpectedly: ' +
          message +
          ' Check Stripe first (the refund may already have gone through), then refund the guest if it has not.'
      );
      upd.Refund_Requested__c = pl.committed();
      update upd;
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  public without sharing class FailureFinalizer implements Finalizer {
    private Id bookingId;
    private Decimal amount;

    public FailureFinalizer(Id bookingId, Decimal amount) {
      this.bookingId = bookingId;
      this.amount = amount;
    }

    public void execute(FinalizerContext fc) {
      if (fc.getResult() != ParentJobResult.UNHANDLED_EXCEPTION) {
        return;
      }
      Exception ex = fc.getException();
      failManual(
        bookingId,
        amount,
        ex == null ? 'unknown error.' : ex.getMessage()
      );
    }
  }
}
