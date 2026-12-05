/**
 * Refunds of booking payments through Stripe (POST /v1/refunds), used by guest self-service cancellation
 * and date changes.
 *
 * Rules
 *  - refund() makes callouts only and does no DML, so callers run it BEFORE their own DML (Apex forbids a
 *    callout after uncommitted work). If the later DML fails, the guest retries and the idempotency keys
 *    make Stripe return the same refunds instead of paying twice.
 *  - One refund per PaymentIntent, newest payment first, limited to what Stripe payments still hold.
 *    Idempotency-Key = refund:<bookingId>:<scope>:<paymentIntent>:<amountMinor>.
 *  - Only Stripe PaymentIntents (pi_...) can be refunded here. Anything else, or a Stripe failure, leaves the
 *    amount for staff: Refund Due, Refund Status Manual and a Task for the booking owner.
 *  - Refund Status becomes Refunded only when the charge.refunded webhook has recorded the money
 *    (confirmRefund, called by PMS_StripeWebhook). The webhook upserts on refund:<chargeId>, so a retry or
 *    a refund started in the Stripe dashboard is never recorded twice.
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

  public class Plan {
    public Decimal netPaid = 0; // every payment taken, less every refund recorded
    public Decimal stripeAvailable = 0; // card payments less card refunds recorded
    public Decimal recorded = 0; // refunds recorded so far
    public List<PMS_Payment__c> stripePayments = new List<PMS_Payment__c>();
  }

  public class Outcome {
    public Decimal sent = 0; // accepted by Stripe, awaiting the webhook
    public Decimal manual = 0; // staff must refund
    public Boolean stripeFailed = false;
    public Boolean alreadyRefunded = false; // Stripe says the charge is already (fully) refunded or the amount is too large
    public String message;
  }

  /** Stripe error codes meaning the money is already back with the guest: not a failure staff must fix. */
  public static final Set<String> ALREADY_REFUNDED_CODES = new Set<String>{
    'charge_already_refunded',
    'amount_too_large'
  };

  public static Boolean isAlreadyRefunded(Exception e) {
    if (e instanceof PMS_StripeClient.StripeException) {
      String code = ((PMS_StripeClient.StripeException) e).code;
      return code != null && ALREADY_REFUNDED_CODES.contains(code);
    }
    return false;
  }

  public static Plan plan(Id bookingId) {
    Plan pl = new Plan();
    Decimal stripePaid = 0;
    Decimal cardRefunded = 0;
    for (PMS_Payment__c p : [
      SELECT Id, Amount__c, Payment_Type__c, Method__c, Gateway_Reference__c
      FROM PMS_Payment__c
      WHERE Booking__c = :bookingId AND Status__c = 'Succeeded'
      ORDER BY Received_Date__c DESC NULLS LAST, CreatedDate DESC
    ]) {
      Decimal amt = p.Amount__c == null ? 0 : p.Amount__c;
      if (PAID_TYPES.contains(p.Payment_Type__c)) {
        pl.netPaid += amt;
        if (isStripe(p)) {
          stripePaid += amt;
          pl.stripePayments.add(p);
        }
      } else if (RETURN_TYPES.contains(p.Payment_Type__c)) {
        pl.netPaid -= amt;
        pl.recorded += amt;
        if (p.Method__c == 'Card') {
          cardRefunded += amt;
        }
      }
    }
    pl.stripeAvailable = Math.max(0, stripePaid - cardRefunded);
    pl.netPaid = Math.max(0, pl.netPaid);
    return pl;
  }

  private static Boolean isStripe(PMS_Payment__c p) {
    return String.isNotBlank(p.Gateway_Reference__c) &&
      p.Gateway_Reference__c.startsWith('pi_');
  }

  private static String intentOf(PMS_Payment__c p) {
    return p.Gateway_Reference__c.substringBefore(':');
  }

  /** Sends the refund to Stripe. No DML. scope separates independent refunds on one booking (cancel, a date change). */
  public static Outcome refund(
    PMS_Booking__c b,
    Plan pl,
    Decimal amount,
    String scope
  ) {
    Outcome o = new Outcome();
    Decimal remaining = amount == null ? 0 : amount.setScale(2);
    if (remaining <= 0) {
      return o;
    }
    String cur = PMS_PolicyService.currencyOf(b);
    Decimal room = pl.stripeAvailable;
    // A split capture is several rows sharing one PaymentIntent (ref pi_x or pi_x:<n>): refund per intent.
    List<String> intents = new List<String>();
    Map<String, Decimal> heldBy = new Map<String, Decimal>();
    for (PMS_Payment__c p : pl.stripePayments) {
      String pi = intentOf(p);
      if (!heldBy.containsKey(pi)) {
        intents.add(pi);
        heldBy.put(pi, 0);
      }
      heldBy.put(pi, heldBy.get(pi) + (p.Amount__c == null ? 0 : p.Amount__c));
    }
    for (String pi : intents) {
      if (remaining <= 0 || room <= 0) {
        break;
      }
      Decimal part = Math.min(Math.min(remaining, room), heldBy.get(pi));
      Long minor = PMS_StripeClient.toMinor(part, cur);
      if (minor <= 0) {
        continue;
      }
      try {
        PMS_StripeClient.post(
          '/v1/refunds',
          new Map<String, String>{
            'payment_intent' => pi,
            'amount' => String.valueOf(minor),
            'reason' => 'requested_by_customer',
            'metadata[bookingId]' => String.valueOf(b.Id),
            'metadata[scope]' => scope
          },
          'refund:' + b.Id + ':' + scope + ':' + pi + ':' + minor
        );
        o.sent += part;
        remaining -= part;
        room -= part;
      } catch (Exception e) {
        o.stripeFailed = true;
        o.alreadyRefunded = isAlreadyRefunded(e);
        o.message = e.getMessage();
        break;
      }
    }
    o.manual = remaining > 0 ? remaining : 0;
    return o;
  }

  /**
   * Writes the outcome onto the booking update (caller saves it) and creates the owner Task when staff
   * must refund. Refund Requested is cumulative so the webhook can tell when everything has arrived.
   */
  public static void applyTo(
    PMS_Booking__c upd,
    PMS_Booking__c b,
    Plan pl,
    Outcome o
  ) {
    if (o.sent <= 0 && o.manual <= 0) {
      return;
    }
    if (o.sent > 0) {
      upd.Refund_Requested__c = pl.recorded + o.sent;
    }
    if (o.manual > 0) {
      // Add to any manual amount already on the booking (e.g. a payment flagged by the Stripe webhook).
      upd.Refund_Due__c =
        (b.Refund_Due__c == null ? 0 : b.Refund_Due__c) + o.manual;
      upd.Refund_Status__c = 'Manual';
      Task t = new Task(
        Subject = 'Refund guest manually - booking ' + b.Name,
        WhatId = b.Id,
        Priority = 'High',
        Status = 'Not Started',
        ActivityDate = Date.today().addDays(1),
        Description = 'Refund ' +
          o.manual.setScale(2) +
          ' ' +
          PMS_PolicyService.currencyOf(b) +
          ' to the guest. ' +
          (o.stripeFailed
            ? 'The Stripe refund failed: ' + o.message
            : 'The payment was not taken through Stripe.')
      );
      Id owner = [SELECT OwnerId FROM PMS_Booking__c WHERE Id = :b.Id].OwnerId;
      if (owner != null && String.valueOf(owner).startsWith('005')) {
        t.OwnerId = owner; // a queue owner cannot own a Task: it falls to the running user
      }
      insert t;
    } else {
      if (b.Refund_Due__c == null || b.Refund_Due__c <= 0) {
        upd.Refund_Due__c = null;
        upd.Refund_Status__c = 'Pending';
      } // else keep the manual amount and status staff still have to settle
    }
  }

  /** Called by the Stripe webhook after it records a refund: Pending becomes Refunded once all money is in. */
  public static void confirmRefund(Id bookingId) {
    if (bookingId == null) {
      return;
    }
    List<PMS_Booking__c> bs = [
      SELECT Id, Refund_Status__c, Refund_Requested__c
      FROM PMS_Booking__c
      WHERE Id = :bookingId AND Refund_Status__c = 'Pending'
      LIMIT 1
    ];
    if (bs.isEmpty()) {
      return;
    }
    Decimal recorded = plan(bookingId).recorded;
    Decimal target = bs[0].Refund_Requested__c == null
      ? 0
      : bs[0].Refund_Requested__c;
    if (recorded + 0.005 >= target) {
      Boolean prev = PMS_TriggerBypass.policyFees;
      PMS_TriggerBypass.policyFees = true;
      try {
        update new PMS_Booking__c(
          Id = bookingId,
          Refund_Status__c = 'Refunded'
        );
      } finally {
        PMS_TriggerBypass.policyFees = prev;
      }
    }
  }
}
