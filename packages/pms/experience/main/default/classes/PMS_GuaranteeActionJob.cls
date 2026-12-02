/**
 * Runs guarantee work straight after a booking change (queued by PMS_GuaranteeTriggerHandler):
 * emailing card or deposit links for new bookings, or applying a cancellation / no-show policy.
 * Handles 25 bookings per run and chains the rest.
 */
public without sharing class PMS_GuaranteeActionJob implements Queueable, Database.AllowsCallouts {
  public static final String SEND_LINKS = 'links';
  public static final String APPLY_POLICY = 'policy';
  private static final Integer MAX_PER_RUN = 25;

  private String action;
  private Set<Id> bookingIds;

  public PMS_GuaranteeActionJob(String action, Set<Id> bookingIds) {
    this.action = action;
    this.bookingIds = bookingIds;
  }

  public void execute(QueueableContext ctx) {
    if (PMS_Entitlements.jobsBlocked('PMS_GuaranteeActionJob')) {
      return; // suspended: no guarantee links or policy fees are started
    }
    Set<Id> now = new Set<Id>();
    Set<Id> later = new Set<Id>();
    for (Id i : bookingIds) {
      if (now.size() < MAX_PER_RUN) {
        now.add(i);
      } else {
        later.add(i);
      }
    }
    if (action == SEND_LINKS) {
      later.addAll(PMS_GuaranteeJob.sendLinks(now));
    } else if (action == APPLY_POLICY) {
      later.addAll(PMS_GuaranteeJob.applyPolicies(now));
    }
    // Bookings beyond this run's limits go to a chained job, but only if this run made progress;
    // otherwise they are left to the hourly PMS_GuaranteeJob (Policy Pending stays set).
    if (later.isEmpty()) {
      return;
    }
    String skipped = null;
    if (later.size() >= bookingIds.size()) {
      skipped = 'no progress this run';
    } else if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
      skipped = 'queueable limit reached';
    } else if (Test.isRunningTest()) {
      skipped = 'test context';
    }
    if (skipped == null) {
      System.enqueueJob(new PMS_GuaranteeActionJob(action, later));
    } else {
      System.debug(
        LoggingLevel.WARN,
        'PMS_GuaranteeActionJob chaining skipped (' +
          skipped +
          '); ' +
          later.size() +
          ' booking(s) left to the hourly job.'
      );
    }
  }
}
