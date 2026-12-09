/**
 * Keeps track of the Stripe Checkout Sessions created for invoices so that a pay link cannot be used
 * after the invoice is voided or credited. Session ids are stored on the invoice
 * (Checkout_Session_Ids__c) when a session is created; when the invoice becomes Void or Credited the
 * invoice trigger queues ExpireJob, which expires each open session in Stripe.
 */
public without sharing class PMS_CheckoutSessions {
  private static final Integer MAX_IDS = 10;
  private static final Integer CALLOUT_RESERVE = 5;

  private static Map<Id, List<String>> pending = new Map<Id, List<String>>();

  /**
   * Buffers a newly created session id for its invoice. Nothing is enqueued here: an enqueue is
   * uncommitted work and would make the next Stripe callout in the same transaction fail. Every entry
   * point calls flush() after its last callout.
   */
  public static void remember(Id invoiceId, String sessionId) {
    if (invoiceId == null || String.isBlank(sessionId)) {
      return;
    }
    List<String> ids = pending.get(invoiceId);
    if (ids == null) {
      ids = new List<String>();
      pending.put(invoiceId, ids);
    }
    ids.add(sessionId);
  }

  /**
   * Stores every buffered session id on its invoice in ONE Queueable, then clears the buffer. Call
   * only after the last callout of the transaction. If there is no queueable room the ids are
   * dropped with a warning; the webhook void-invoice fallback covers that case.
   */
  public static void flush() {
    if (pending.isEmpty()) {
      return;
    }
    Map<Id, List<String>> batch = pending;
    pending = new Map<Id, List<String>>();
    if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
      System.debug(
        LoggingLevel.WARN,
        'Checkout sessions not recorded (queueable limit) for ' +
          batch.size() +
          ' invoice(s); they will not be expired on void.'
      );
      return;
    }
    System.enqueueJob(new RememberJob(batch));
  }

  public class RememberJob implements Queueable {
    private Map<Id, List<String>> sessionsByInvoice;

    public RememberJob(Map<Id, List<String>> sessionsByInvoice) {
      this.sessionsByInvoice = sessionsByInvoice;
    }

    public void execute(QueueableContext ctx) {
      List<PMS_Invoice__c> updates = new List<PMS_Invoice__c>();
      Set<Id> deadInvoices = new Set<Id>();
      for (PMS_Invoice__c inv : [
        SELECT Id, Checkout_Session_Ids__c, Status__c
        FROM PMS_Invoice__c
        WHERE Id IN :sessionsByInvoice.keySet()
      ]) {
        Boolean dead = inv.Status__c == 'Void' || inv.Status__c == 'Credited';
        List<String> ids = split(inv.Checkout_Session_Ids__c);
        Boolean changed = false;
        for (String sid : sessionsByInvoice.get(inv.Id)) {
          if (!ids.contains(sid)) {
            // the same session can come back inside Stripe's idempotency window
            ids.add(sid);
            changed = true;
          }
        }
        if (dead && !ids.isEmpty()) {
          deadInvoices.add(inv.Id); // voided before the session was recorded: expire it now
        }
        if (!changed) {
          continue;
        }
        while (ids.size() > MAX_IDS) {
          ids.remove(0);
        }
        updates.add(
          new PMS_Invoice__c(
            Id = inv.Id,
            Checkout_Session_Ids__c = String.join(ids, ',')
          )
        );
      }
      if (!updates.isEmpty()) {
        update updates;
      }
      if (!deadInvoices.isEmpty()) {
        expireAsync(deadInvoices);
      }
    }
  }

  // Per transaction: invoices already looked at (value = has open sessions) and already queued for expiry. A
  // cancel issues one credit note per invoice, so the invoices of a booking are read in one query, not per note.
  private static Map<Id, Boolean> sessionsOf = new Map<Id, Boolean>();
  private static Set<Id> queuedForExpiry = new Set<Id>();

  /**
   * A credit note settles its invoice to Paid (never Credited), so the invoice's open Checkout sessions would stay
   * payable. Called by the invoice trigger on insert: expires the sessions of every invoice that was credited.
   */
  public static void expireForCreditNotes(List<PMS_Invoice__c> created) {
    Set<Id> parents = new Set<Id>();
    Set<Id> bookings = new Set<Id>();
    for (PMS_Invoice__c cn : created) {
      if (cn.Credit_Note_For__c != null) {
        parents.add(cn.Credit_Note_For__c);
        if (
          cn.Booking__c != null &&
          !sessionsOf.containsKey(cn.Credit_Note_For__c)
        ) {
          bookings.add(cn.Booking__c);
        }
      }
    }
    if (parents.isEmpty()) {
      return;
    }
    Set<Id> unknown = new Set<Id>();
    for (Id p : parents) {
      if (!sessionsOf.containsKey(p)) {
        unknown.add(p);
      }
    }
    if (!unknown.isEmpty()) {
      // long text can't be filtered in SOQL: read the credited invoices and their siblings, skip blanks here
      for (PMS_Invoice__c inv : [
        SELECT Id, Checkout_Session_Ids__c
        FROM PMS_Invoice__c
        WHERE
          Id IN :unknown
          OR (Booking__c IN :bookings
          AND Credit_Note_For__c = NULL)
      ]) {
        sessionsOf.put(inv.Id, String.isNotBlank(inv.Checkout_Session_Ids__c));
      }
    }
    Set<Id> toExpire = new Set<Id>();
    for (Id p : parents) {
      if (sessionsOf.get(p) == true && !queuedForExpiry.contains(p)) {
        toExpire.add(p);
      }
    }
    if (!toExpire.isEmpty()) {
      queuedForExpiry.addAll(toExpire);
      expireAsync(toExpire);
    }
  }

  /** Queues the expiry of every open session of the given invoices (called by the invoice trigger). */
  public static void expireAsync(Set<Id> invoiceIds) {
    if (invoiceIds == null || invoiceIds.isEmpty()) {
      return;
    }
    if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
      System.debug(
        LoggingLevel.WARN,
        'Checkout sessions not expired (queueable limit) for ' +
          invoiceIds.size() +
          ' invoice(s).'
      );
      return;
    }
    System.enqueueJob(new ExpireJob(invoiceIds));
  }

  public class ExpireJob implements Queueable, Database.AllowsCallouts {
    private Set<Id> invoiceIds;

    public ExpireJob(Set<Id> invoiceIds) {
      this.invoiceIds = invoiceIds;
    }

    public void execute(QueueableContext ctx) {
      List<PMS_Invoice__c> done = new List<PMS_Invoice__c>();
      Set<Id> left = new Set<Id>();
      for (PMS_Invoice__c inv : [
        SELECT Id, Checkout_Session_Ids__c
        FROM PMS_Invoice__c
        WHERE Id IN :invoiceIds
      ]) {
        // Long text can't be filtered in SOQL, so skip blanks here.
        if (String.isBlank(inv.Checkout_Session_Ids__c)) {
          continue;
        }
        List<String> sessions = split(inv.Checkout_Session_Ids__c);
        if (
          Limits.getCallouts() + sessions.size() >
          Limits.getLimitCallouts() - CALLOUT_RESERVE
        ) {
          left.add(inv.Id);
          continue;
        }
        List<String> keep = new List<String>();
        for (String sid : sessions) {
          try {
            PMS_StripeClient.post(
              '/v1/checkout/sessions/' + sid + '/expire',
              null,
              null
            );
          } catch (Exception e) {
            // Already completed or expired (or unknown) is final; a timeout or 5xx is retried later.
            if (transientFailure(e)) {
              keep.add(sid);
            }
            System.debug(
              LoggingLevel.WARN,
              'Checkout session ' + sid + ' not expired: ' + e.getMessage()
            );
          }
        }
        done.add(
          new PMS_Invoice__c(
            Id = inv.Id,
            Checkout_Session_Ids__c = keep.isEmpty()
              ? null
              : String.join(keep, ',')
          )
        );
      }
      if (!done.isEmpty()) {
        update done;
      }
      if (
        !left.isEmpty() &&
        left.size() < invoiceIds.size() &&
        !Test.isRunningTest()
      ) {
        System.enqueueJob(new ExpireJob(left));
      } else if (!left.isEmpty()) {
        System.debug(
          LoggingLevel.WARN,
          'Checkout sessions not expired for ' +
            left.size() +
            ' invoice(s); no room this run.'
        );
      }
    }
  }

  /** True when the expire may succeed on a later try: no HTTP answer, 5xx, 408, 409 or 429. */
  @TestVisible
  private static Boolean transientFailure(Exception e) {
    if (e instanceof PMS_StripeClient.StripeException) {
      PMS_StripeClient.StripeException se = (PMS_StripeClient.StripeException) e;
      if (se.code == 'resource_missing') {
        return false;
      }
      Integer h = se.httpStatus;
      return h == null || h >= 500 || h == 408 || h == 409 || h == 429;
    }
    return true; // callout exception (timeout, network)
  }

  private static List<String> split(String csv) {
    List<String> out = new List<String>();
    if (String.isNotBlank(csv)) {
      for (String s : csv.split(',')) {
        if (String.isNotBlank(s.trim())) {
          out.add(s.trim());
        }
      }
    }
    return out;
  }
}
