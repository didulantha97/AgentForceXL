/**
 * Refund sweep: every 15 minutes it retries card refunds that have stayed Pending for more than 30 minutes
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
 * Install / schedule once per org (Developer Console > Execute Anonymous):
 *   PMS_RefundSweepJob.scheduleEvery15Minutes();
 * It is also listed in packages/pms/README.md (Scheduled jobs).
 *
 */
public without sharing class PMS_RefundSweepJob implements Schedulable {
  public static final String JOB_PREFIX = 'PMS Refund Sweep';

  public void execute(SchedulableContext sc) {
    if (PMS_Entitlements.jobsBlocked('PMS_RefundSweepJob')) {
      return; // licence suspended: PMS is read-only
    }
    System.enqueueJob(new PMS_RefundSweepWorker());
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
}
