/**
 * Stripe webhook: POST /services/apexrest/pms/stripe, exposed to Stripe through the "PMS Payments" site.
 *
 * Every call is checked against the Stripe-Signature header using the endpoint's signing secret
 * (whsec_...), stored in PMS Settings > Webhook Secret. Calls older than 5 minutes are rejected.
 * Licence suspended: confirmed payments and refunds are still recorded (the money has already moved), so the
 * post-verification path runs inside PMS_Entitlements.beginInbound()/endInbound(). New online payments are
 * refused earlier, in PMS_StripeCheckout.
 * Payments are upserted on Gateway Reference (the PaymentIntent id), so Stripe retries never double-count,
 * and a Succeeded payment is never downgraded by a late event.
 *
 * Handled events (anything else is acknowledged with 200 and ignored):
 *   checkout.session.completed               -> Payment (Succeeded, or Pending for delayed methods);
 *                                               setup-mode sessions (card guarantees) are skipped here
 *   checkout.session.async_payment_succeeded -> Payment Succeeded
 *   checkout.session.async_payment_failed    -> Payment Failed, then a retry link is sent to the guest
 *   checkout.session.expired                 -> the Pending payment row for the session becomes Expired and the guest
 *                                               is sent a retry link (PMS_PaymentRetryService.issueRetry)
 *   refund.created, refund.updated           -> one Refund payment per Stripe refund id (refund:<re_id>), booked on the
 *                                               credit note named in the refund metadata credit_note_id, otherwise newest
 *                                               invoice first; Succeeded, or Pending while Stripe says pending; a failed or
 *                                               cancelled refund is reversed and handed to staff (Manual); duplicates and
 *                                               out-of-order events are no-ops
 *   charge.refunded                          -> fallback: the same, for the charge's refunds (listed with
 *                                               GET /v1/refunds?charge= when the event carries no refunds list)
 *   setup_intent.succeeded, payment_intent.* -> card guarantees, deposits, holds and policy fees
 *                                               (PMS_GuaranteeEvents; only intents PMS created)
 *
 * The invoice or booking comes from the Checkout metadata (invoiceNumber / bookingNumber), which
 * PMS_StripeCheckout sets. Runs without sharing because Stripe calls in as the site guest user.
 */
@RestResource(urlMapping='/pms/stripe')
global without sharing class PMS_StripeWebhook {
  @TestVisible
  private static final Integer TOLERANCE_SECONDS = 300;
  @TestVisible
  private static Long clockOverride; // seconds since epoch, for tests

  private static final Set<String> ALLOWED_TYPES = new Set<String>{
    'Payment',
    'Deposit',
    'Retainer'
  };

  @HttpPost
  global static void receive() {
    RestRequest req = RestContext.request;
    RestResponse res = RestContext.response;
    res.addHeader('Content-Type', 'application/json');
    String body = req.requestBody == null ? '' : req.requestBody.toString();
    if (!signatureValid(body, header(req, 'Stripe-Signature'))) {
      respond(
        res,
        401,
        new Map<String, Object>{ 'error' => 'invalid signature' }
      );
      return;
    }
    try {
      Map<String, Object> event = (Map<String, Object>) JSON.deserializeUntyped(
        body
      );
      PMS_Payment__c p;
      PMS_Entitlements.beginInbound(); // signature verified above; money already moved must be recorded
      try {
        p = handle(event);
      } finally {
        PMS_Entitlements.endInbound();
      }
      respond(
        res,
        200,
        p == null
          ? new Map<String, Object>{ 'ignored' => event.get('type') }
          : new Map<String, Object>{ 'id' => p.Id, 'status' => p.Status__c }
      );
    } catch (Exception e) {
      System.debug(
        LoggingLevel.ERROR,
        'Stripe webhook failed: ' +
          e.getMessage() +
          '\n' +
          e.getStackTraceString()
      );
      respond(
        res,
        400,
        new Map<String, Object>{ 'error' => 'Webhook could not be processed' }
      );
    }
  }

  // ---------------------------------------------------------------- signature

  @TestVisible
  private static Boolean signatureValid(String body, String header) {
    PMS_Settings__c settings = PMS_Settings__c.getOrgDefaults();
    String secret = settings == null ? null : settings.Webhook_Secret__c;
    if (String.isBlank(secret) || String.isBlank(header)) {
      return false;
    }
    String ts;
    List<String> signatures = new List<String>();
    for (String part : header.split(',')) {
      List<String> kv = part.trim().split('=', 2);
      if (kv.size() != 2) {
        continue;
      }
      if (kv[0] == 't') {
        ts = kv[1];
      } else if (kv[0] == 'v1') {
        signatures.add(kv[1]);
      }
    }
    if (String.isBlank(ts) || !ts.isNumeric() || signatures.isEmpty()) {
      return false;
    }
    if (Math.abs(now() - Long.valueOf(ts)) > TOLERANCE_SECONDS) {
      return false;
    }
    String expected = sign(ts + '.' + body, secret);
    for (String s : signatures) {
      if (constantTimeEquals(expected, s)) {
        return true;
      }
    }
    return false;
  }

  /** Compares two strings without stopping at the first difference (always walks the longer one). */
  @TestVisible
  private static Boolean constantTimeEquals(String a, String b) {
    if (a == null || b == null) {
      return false;
    }
    Integer diff = a.length() ^ b.length();
    Integer n = Math.max(a.length(), b.length());
    for (Integer i = 0; i < n; i++) {
      Integer x = i < a.length() ? a.charAt(i) : 0;
      Integer y = i < b.length() ? b.charAt(i) : 0;
      diff |= x ^ y;
    }
    return diff == 0;
  }

  @TestVisible
  private static String sign(String payload, String secret) {
    return EncodingUtil.convertToHex(
      Crypto.generateMac(
        'hmacSHA256',
        Blob.valueOf(payload),
        Blob.valueOf(secret)
      )
    );
  }

  private static Long now() {
    return clockOverride != null
      ? clockOverride
      : Datetime.now().getTime() / 1000;
  }

  // ---------------------------------------------------------------- events

  @TestVisible
  private static PMS_Payment__c handle(Map<String, Object> event) {
    String eventType = (String) event.get('type');
    Map<String, Object> data = (Map<String, Object>) event.get('data');
    Map<String, Object> obj = data == null
      ? null
      : (Map<String, Object>) data.get('object');
    if (obj == null) {
      return null;
    }
    Date received = eventDate(event);
    switch on eventType {
      when 'checkout.session.expired' {
        if (str(obj, 'mode') == 'setup') {
          return null;
        }
        return closeSession(
          str(obj, 'id'),
          str(obj, 'payment_intent'),
          'Expired'
        );
      }
      when 'checkout.session.completed',
        'checkout.session.async_payment_succeeded',
        'checkout.session.async_payment_failed' {
        if (str(obj, 'mode') == 'setup') {
          return null; // card saved without a payment: setup_intent.succeeded carries the card
        }
        if (eventType == 'checkout.session.async_payment_failed') {
          PMS_Payment__c closed = closeSession(
            str(obj, 'id'),
            str(obj, 'payment_intent'),
            'Failed'
          );
          if (closed != null) {
            return closed;
          }
        }
        String status;
        if (eventType == 'checkout.session.async_payment_failed') {
          status = 'Failed';
        } else if (str(obj, 'payment_status') == 'unpaid') {
          status = 'Pending';
        } else {
          status = 'Succeeded';
        }
        String ref = String.isNotBlank(str(obj, 'payment_intent'))
          ? str(obj, 'payment_intent')
          : str(obj, 'id');
        Decimal amount = toMajor(obj.get('amount_total'), str(obj, 'currency'));
        return recordPayment(
          ref,
          amount,
          status,
          metadata(obj),
          received,
          str(obj, 'id')
        );
      }
      when 'refund.created', 'refund.updated' {
        return recordRefund(
          str(obj, 'payment_intent'),
          str(obj, 'currency'),
          new List<Map<String, Object>>{ obj },
          received
        );
      }
      when 'charge.refunded' {
        // fallback to the refund.* events; any callout it needs happens here, before the first DML
        return recordRefund(
          str(obj, 'payment_intent'),
          str(obj, 'currency'),
          refundsOf(obj),
          received
        );
      }
      when 'setup_intent.succeeded' {
        return PMS_GuaranteeEvents.setupSucceeded(obj);
      }
      when 'payment_intent.succeeded',
        'payment_intent.payment_failed',
        'payment_intent.amount_capturable_updated',
        'payment_intent.canceled' {
        return PMS_GuaranteeEvents.paymentIntent(eventType, obj, received);
      }
      when else {
        return null;
      }
    }
  }

  /**
   * The Pending row PMS created for a Checkout session (Gateway Reference = the cs_ id) ends as Expired or
   * Failed, and only on that change the guest gets a retry link. A row that is not Pending (already
   * settled, or a redelivered event) is left alone, so a Stripe retry never mails a second link.
   * Returns null when there is no such row.
   */
  private static PMS_Payment__c closeSession(
    String sessionId,
    String paymentIntent,
    String status
  ) {
    if (String.isBlank(sessionId)) {
      return null;
    }
    // The row is keyed on the session id, or on the PaymentIntent once checkout.session.completed upgraded it.
    List<String> refs = new List<String>{ sessionId };
    if (String.isNotBlank(paymentIntent)) {
      refs.add(paymentIntent);
    }
    List<PMS_Payment__c> rows = [
      SELECT Id, Status__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c IN :refs
      LIMIT 1
      FOR UPDATE
    ];
    if (rows.isEmpty()) {
      return null;
    }
    PMS_Payment__c row = rows[0];
    if (row.Status__c == 'Pending') {
      row.Status__c = status;
      update row;
      PMS_PaymentRetryService.issueRetry(row.Id); // DML and email only, no callout
    }
    return row;
  }

  private static PMS_Payment__c recordPayment(
    String ref,
    Decimal amount,
    String status,
    Map<String, Object> md,
    Date received,
    String sessionId
  ) {
    if (String.isBlank(ref) || amount == null || amount <= 0) {
      throw new PMS_Exception(
        'The Stripe event has no payment reference or amount'
      );
    }
    List<PMS_Payment__c> existing = [
      SELECT Id, Status__c
      FROM PMS_Payment__c
      WHERE Gateway_Reference__c = :ref
      LIMIT 1
    ];
    if (
      !existing.isEmpty() &&
      existing[0].Status__c == 'Succeeded' &&
      status != 'Succeeded'
    ) {
      return existing[0]; // late or out-of-order event: never undo a confirmed payment
    }
    PMS_Invoice__c inv;
    String invoiceNumber = str(md, 'invoiceNumber');
    if (String.isNotBlank(invoiceNumber)) {
      List<PMS_Invoice__c> invs = [
        SELECT
          Id,
          Account__c,
          Booking__c,
          Status__c,
          Total__c,
          Booking__r.Status__c,
          Booking__r.Channel__c
        FROM PMS_Invoice__c
        WHERE Name = :invoiceNumber
        LIMIT 1
      ];
      inv = invs.isEmpty() ? null : invs[0];
    }
    PMS_Booking__c bkg;
    String bookingNumber = str(md, 'bookingNumber');
    if (String.isNotBlank(bookingNumber)) {
      List<PMS_Booking__c> bks = [
        SELECT Id, Account__c
        FROM PMS_Booking__c
        WHERE Name = :bookingNumber
        LIMIT 1
      ];
      bkg = bks.isEmpty() ? null : bks[0];
    }
    if (inv == null && bkg == null) {
      throw new PMS_Exception(
        'No invoice or booking matches this payment (Checkout metadata invoiceNumber / bookingNumber)'
      );
    }
    Id accountId = inv != null &&
      inv.Account__c != null
      ? inv.Account__c
      : bkg?.Account__c;
    if (accountId == null) {
      throw new PMS_Exception(
        'The invoice or booking has no account to credit'
      );
    }
    // The invoice was voided or credited after the pay link went out (or its session could not be
    // expired): the money is real, so record it as unapplied booking credit, not against the dead
    // invoice, and flag the booking for a manual refund (Refund Status = Manual, Refund Due).
    Boolean toRefund = false;
    // Same for a website hold that was released (booking Cancelled, nights back on sale) while its invoice
    // somehow stayed open: the room may already be re-sold, so never confirm it; flag the money for refund.
    // Credit notes settle an invoice to Paid (never Credited), so a fully credited invoice is detected from its
    // credit notes; a cancelled booking (any channel) is dead as well.
    Boolean releasedHold =
      inv != null &&
      inv.Booking__c != null &&
      inv.Booking__r.Status__c == 'Cancelled';
    Boolean fullyCredited = false;
    if (
      inv != null &&
      !releasedHold &&
      inv.Total__c != null &&
      inv.Total__c > 0
    ) {
      Decimal credited = 0;
      for (AggregateResult ar : [
        SELECT SUM(Total__c) t
        FROM PMS_Invoice__c
        WHERE Credit_Note_For__c = :inv.Id
      ]) {
        credited = ar.get('t') == null ? 0 : (Decimal) ar.get('t');
      }
      fullyCredited = inv.Total__c + credited <= 0.005; // credit note totals are negative
    }
    if (
      inv != null &&
      (inv.Status__c == 'Void' ||
      inv.Status__c == 'Credited' ||
      fullyCredited ||
      releasedHold)
    ) {
      toRefund = status == 'Succeeded';
      if (bkg == null && inv.Booking__c != null) {
        bkg = new PMS_Booking__c(Id = inv.Booking__c);
      }
      inv = null;
      System.debug(
        LoggingLevel.WARN,
        'Payment ' +
          ref +
          ' arrived for a void or credited invoice; recorded without an invoice.'
      );
    }
    // Lock the booking first, then re-read the payment, so two concurrent deliveries of the same event
    // cannot both see "not recorded yet" and both add to Refund Due.
    PMS_Booking__c locked;
    if (toRefund && bkg != null) {
      locked = [
        SELECT Id, Refund_Due__c
        FROM PMS_Booking__c
        WHERE Id = :bkg.Id
        FOR UPDATE
      ];
      existing = [
        SELECT Id, Status__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = :ref
        LIMIT 1
      ];
    }
    Boolean alreadyRecorded =
      !existing.isEmpty() && existing[0].Status__c == 'Succeeded';
    String paymentType = str(md, 'paymentType');
    PMS_Payment__c pay = new PMS_Payment__c(
      Gateway_Reference__c = ref,
      Amount__c = amount,
      Account__c = accountId,
      Invoice__c = inv == null ? null : inv.Id,
      Booking__c = bkg != null ? bkg.Id : inv?.Booking__c,
      Payment_Type__c = toRefund
        ? 'Refund Due'
        : (ALLOWED_TYPES.contains(paymentType) ? paymentType : 'Payment'),
      Method__c = 'Card',
      Received_Date__c = received,
      Status__c = status
    );
    if (ref.startsWith('pi_')) {
      pay.Payment_Intent__c = ref.substringBefore(':');
    }
    if (String.isNotBlank(sessionId) && sessionId.startsWith('cs_')) {
      pay.Checkout_Session_Id__c = sessionId; // survives the upgrade of a session-keyed row to the PaymentIntent
    }
    // The checkout flow already wrote a Pending row keyed on the session id: upgrade it, never add a second one.
    List<PMS_Payment__c> sessionRows = String.isNotBlank(sessionId) &&
      sessionId != ref &&
      existing.isEmpty()
      ? [
          SELECT Id
          FROM PMS_Payment__c
          WHERE Gateway_Reference__c = :sessionId AND Status__c = 'Pending'
          LIMIT 1
          FOR UPDATE
        ]
      : new List<PMS_Payment__c>();
    if (!sessionRows.isEmpty()) {
      pay.Id = sessionRows[0].Id;
      update pay;
    } else {
      upsert pay Gateway_Reference__c;
    }
    if (toRefund && !alreadyRecorded) {
      if (locked != null) {
        update new PMS_Booking__c(
          Id = locked.Id,
          Refund_Due__c = (locked.Refund_Due__c == null
              ? 0
              : locked.Refund_Due__c) + amount,
          Refund_Status__c = 'Manual'
        );
      } else {
        System.debug(
          LoggingLevel.WARN,
          'Payment ' +
            ref +
            ' for a void invoice has no booking to flag; refund it in Stripe.'
        );
      }
    }
    return pay;
  }

  /**
   * Records Stripe refunds, from refund.created / refund.updated (the refund object carries metadata, status and
   * payment_intent: the primary source) or from charge.refunded (fallback: the refunds on the charge, listed with
   * GET /v1/refunds?charge= when the event has no refunds list; that callout runs before any DML).
   * One PMS_Payment__c per Stripe refund id, Gateway Reference refund:<re_id> (a refund that has to be split over
   * several invoices adds refund:<re_id>:2, :3 ...), so event order and redelivery never double count.
   *  - succeeded (or no status): a Succeeded Refund row; a row recorded as Pending earlier becomes Succeeded
   *  - pending / requires_action: a Pending row only. It reserves the card amount but is not "recorded" money, so
   *    the booking stays Pending until refund.updated says succeeded
   *  - failed / canceled: the row is reversed (Status Failed), the amount goes back to Refund Due and the booking
   *    to Manual with one Task (flagManual); Refund Requested drops by the same amount so no sweep retries it
   * The original payment is found by PaymentIntent. A refund goes to the credit note named in its metadata
   * credit_note_id; without one the newest invoice is refunded first, capped at what each invoice has net paid.
   */
  private static PMS_Payment__c recordRefund(
    String paymentIntent,
    String cur,
    List<Map<String, Object>> refunds,
    Date received
  ) {
    if (String.isBlank(paymentIntent) || refunds == null || refunds.isEmpty()) {
      return null;
    }
    String piLike = paymentIntent + '%';
    List<PMS_Payment__c> originals = [
      SELECT Account__c, Invoice__c, Booking__c
      FROM PMS_Payment__c
      WHERE
        (Payment_Intent__c = :paymentIntent
        OR Gateway_Reference__c LIKE :piLike)
        AND Payment_Type__c IN :PMS_RefundService.PAID_TYPES
      ORDER BY CreatedDate
      LIMIT 1
    ];
    if (originals.isEmpty()) {
      throw new PMS_Exception('No PMS payment found for ' + paymentIntent);
    }
    PMS_Payment__c original = originals[0];
    Id bookingId = original.Booking__c;
    PMS_Booking__c locked;
    if (bookingId != null) {
      locked = [
        SELECT
          Id,
          Name,
          Site__r.Currency_Code__c,
          Refund_Status__c,
          Refund_Requested__c,
          Refund_Due__c
        FROM PMS_Booking__c
        WHERE Id = :bookingId
        FOR UPDATE
      ];
    }
    // rows already recorded for this intent's refunds, grouped by refund (refund:<re_id>, split rows share the base)
    Map<String, List<PMS_Payment__c>> existing = new Map<String, List<PMS_Payment__c>>();
    for (PMS_Payment__c p : [
      SELECT Id, Gateway_Reference__c, Amount__c, Status__c
      FROM PMS_Payment__c
      WHERE
        Payment_Intent__c = :paymentIntent
        AND Payment_Type__c = 'Refund'
        AND Gateway_Reference__c LIKE 'refund:%'
    ]) {
      String base = baseRef(p.Gateway_Reference__c);
      if (!existing.containsKey(base)) {
        existing.put(base, new List<PMS_Payment__c>());
      }
      existing.get(base).add(p);
    }
    Map<Id, Decimal> net = new Map<Id, Decimal>(); // null key = payments without an invoice
    Set<Id> invoiceIds = new Set<Id>();
    List<PMS_Payment__c> held = bookingId != null
      ? [
          SELECT Invoice__c, Amount__c, Payment_Type__c
          FROM PMS_Payment__c
          WHERE Booking__c = :bookingId AND Status__c = 'Succeeded'
        ]
      : [
          SELECT Invoice__c, Amount__c, Payment_Type__c
          FROM PMS_Payment__c
          WHERE
            Status__c = 'Succeeded'
            AND (Payment_Intent__c = :paymentIntent
            OR Gateway_Reference__c LIKE :piLike)
        ];
    for (PMS_Payment__c p : held) {
      Decimal a = p.Amount__c == null ? 0 : p.Amount__c;
      Decimal base = net.containsKey(p.Invoice__c) ? net.get(p.Invoice__c) : 0;
      if (PMS_RefundService.PAID_TYPES.contains(p.Payment_Type__c)) {
        net.put(p.Invoice__c, base + a);
      } else if (PMS_RefundService.RETURN_TYPES.contains(p.Payment_Type__c)) {
        net.put(p.Invoice__c, base - a);
      }
      if (p.Invoice__c != null) {
        invoiceIds.add(p.Invoice__c);
      }
    }
    // newest invoice first, then payments that sit on no invoice
    List<Id> order = new List<Id>();
    for (PMS_Invoice__c inv : [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE Id IN :invoiceIds
      ORDER BY CreatedDate DESC, Id DESC
    ]) {
      order.add(inv.Id);
    }
    order.add(null);

    PMS_RefundService.Plan planBefore = bookingId == null
      ? null
      : PMS_RefundService.plan(bookingId);
    Decimal recordedBefore = planBefore == null ? 0 : planBefore.recorded;
    Decimal inFlightBefore = planBefore == null ? 0 : planBefore.pending;
    List<PMS_Payment__c> rows = new List<PMS_Payment__c>();
    List<PMS_Payment__c> changed = new List<PMS_Payment__c>();
    Decimal newTotal = 0; // money that became Succeeded in this event
    Decimal reversed = 0; // money Stripe will not pay after all
    for (Map<String, Object> r : refunds) {
      String reId = str(r, 'id');
      Decimal amount = toMajor(
        r.get('amount'),
        String.isNotBlank(str(r, 'currency')) ? str(r, 'currency') : cur
      );
      if (String.isBlank(reId) || amount == null || amount <= 0) {
        continue;
      }
      String ref = 'refund:' + reId;
      String st = str(r, 'status');
      Boolean failed = st == 'failed' || st == 'canceled';
      Boolean pending = st == 'pending' || st == 'requires_action';
      List<PMS_Payment__c> have = existing.get(ref);
      if (failed) {
        if (have != null) {
          for (PMS_Payment__c p : have) {
            if (p.Status__c != 'Failed') {
              reversed += p.Amount__c == null ? 0 : p.Amount__c;
              p.Status__c = 'Failed';
              changed.add(p);
            }
          }
        } else if (
          locked != null &&
          locked.Refund_Requested__c != null &&
          locked.Refund_Requested__c -
          recordedBefore -
          inFlightBefore -
          reversed + 0.005 >= amount
        ) {
          reversed += amount; // asked for, never recorded, and Stripe has given up on it
        }
        if (have == null) {
          // refund.updated(failed) can arrive before refund.created: keep the failure, so the later created
          // event (which still says pending) finds a row for this refund and does not record it as money paid
          rows.add(
            refundRow(
              original,
              original.Invoice__c,
              amount,
              reId,
              1,
              paymentIntent,
              received,
              'Failed'
            )
          );
        }
        continue;
      }
      if (have != null) {
        if (!pending) {
          for (PMS_Payment__c p : have) {
            if (p.Status__c == 'Pending') {
              p.Status__c = 'Succeeded';
              changed.add(p);
              newTotal += p.Amount__c == null ? 0 : p.Amount__c;
            }
          }
        }
        continue; // already recorded (a Stripe retry, or an earlier event listed it too)
      }
      String rowStatus = pending ? 'Pending' : 'Succeeded';
      if (!pending) {
        newTotal += amount;
      }
      Id creditNote = creditNoteOf(r, bookingId);
      Decimal left = amount;
      Integer n = 0;
      if (creditNote != null) {
        rows.add(
          refundRow(
            original,
            creditNote,
            amount,
            reId,
            ++n,
            paymentIntent,
            received,
            rowStatus
          )
        );
        left = 0;
      }
      for (Id invId : order) {
        if (left <= 0) {
          break;
        }
        Decimal room = net.containsKey(invId) ? net.get(invId) : 0;
        if (room <= 0) {
          continue;
        }
        Decimal take = Math.min(left, room);
        rows.add(
          refundRow(
            original,
            invId,
            take,
            reId,
            ++n,
            paymentIntent,
            received,
            rowStatus
          )
        );
        net.put(invId, room - take);
        left -= take;
      }
      if (left > 0) {
        // more than any invoice holds net (refund after a credit note was issued elsewhere): keep it on the original's invoice
        rows.add(
          refundRow(
            original,
            original.Invoice__c,
            left,
            reId,
            ++n,
            paymentIntent,
            received,
            rowStatus
          )
        );
      }
    }
    if (rows.isEmpty() && changed.isEmpty() && reversed <= 0) {
      return null; // every refund in the event was already recorded
    }
    if (!changed.isEmpty()) {
      update changed;
    }
    if (!rows.isEmpty()) {
      insert rows;
    }
    if (locked != null) {
      if (reversed > 0) {
        reverseRefund(locked, reversed);
      } else if (newTotal > 0) {
        reduceDue(locked, recordedBefore, newTotal);
        PMS_RefundService.confirmRefund(bookingId); // Pending / Manual -> Refunded once the money is recorded
      }
    }
    if (!rows.isEmpty()) {
      return rows[0];
    }
    return changed.isEmpty() ? null : changed[0];
  }

  /** refund:<re_id>:2 -> refund:<re_id> */
  private static String baseRef(String ref) {
    List<String> parts = ref.split(':');
    return parts.size() > 2 ? parts[0] + ':' + parts[1] : ref;
  }

  /** Stripe will not pay this card refund: the money goes back to Refund Due and staff are told (Manual + Task). */
  private static void reverseRefund(PMS_Booking__c locked, Decimal amount) {
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      PMS_Booking__c upd = PMS_RefundService.flagManual(
        locked,
        amount,
        'Stripe reported the card refund as failed or cancelled. Refund the guest manually.'
      );
      Decimal requested = locked.Refund_Requested__c == null
        ? 0
        : locked.Refund_Requested__c;
      upd.Refund_Requested__c = Math.max(0, requested - amount);
      update upd;
      locked.Refund_Due__c = upd.Refund_Due__c;
      locked.Refund_Status__c = 'Manual';
      locked.Refund_Requested__c = upd.Refund_Requested__c;
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  private static PMS_Payment__c refundRow(
    PMS_Payment__c original,
    Id invoiceId,
    Decimal amount,
    String reId,
    Integer n,
    String paymentIntent,
    Date received,
    String status
  ) {
    return new PMS_Payment__c(
      Gateway_Reference__c = 'refund:' + reId + (n > 1 ? ':' + n : ''),
      Payment_Intent__c = paymentIntent,
      Amount__c = amount,
      Account__c = original.Account__c,
      Invoice__c = invoiceId,
      Booking__c = original.Booking__c,
      Payment_Type__c = 'Refund',
      Method__c = 'Card',
      Received_Date__c = received,
      Status__c = status
    );
  }

  /**
   * A refund recorded on a Manual booking lowers Refund Due, but only by what exceeds the card refund that is
   * still in flight (Refund Requested less what was recorded): that part is expected and is not manual money.
   */
  private static void reduceDue(
    PMS_Booking__c locked,
    Decimal recordedBefore,
    Decimal newTotal
  ) {
    Decimal due = locked.Refund_Due__c == null ? 0 : locked.Refund_Due__c;
    if (locked.Refund_Status__c != 'Manual' || due <= 0) {
      return;
    }
    Decimal requested = locked.Refund_Requested__c == null
      ? 0
      : locked.Refund_Requested__c;
    Decimal inFlight = Math.max(0, requested - recordedBefore);
    Decimal reduce = Math.min(due, Math.max(0, newTotal - inFlight));
    if (reduce <= 0) {
      return;
    }
    Boolean prev = PMS_TriggerBypass.policyFees;
    PMS_TriggerBypass.policyFees = true;
    try {
      Decimal left = due - reduce;
      update new PMS_Booking__c(
        Id = locked.Id,
        Refund_Due__c = left <= 0.005 ? null : left
      );
      locked.Refund_Due__c = left <= 0.005 ? null : left;
    } finally {
      PMS_TriggerBypass.policyFees = prev;
    }
  }

  /**
   * The refunds of a charge.refunded event: its own refunds list when it has one, otherwise listed from Stripe
   * (GET /v1/refunds?charge=). The callout runs first in the request, before any DML. A failed lookup throws, so
   * Stripe redelivers the event later (refund.created / refund.updated normally record it first).
   */
  private static List<Map<String, Object>> refundsOf(
    Map<String, Object> charge
  ) {
    Object list0 = charge.get('refunds');
    List<Object> data;
    if (list0 instanceof Map<String, Object>) {
      Object d = ((Map<String, Object>) list0).get('data');
      if (d instanceof List<Object>) {
        data = (List<Object>) d;
      }
    }
    if (data == null) {
      Decimal refunded = toMajor(
        charge.get('amount_refunded'),
        str(charge, 'currency')
      );
      if (
        String.isBlank(str(charge, 'id')) ||
        refunded == null ||
        refunded <= 0
      ) {
        return new List<Map<String, Object>>();
      }
      Map<String, Object> res = PMS_StripeClient.get(
        '/v1/refunds',
        new Map<String, String>{
          'charge' => str(charge, 'id'),
          'limit' => '100'
        }
      );
      Object d = res.get('data');
      data = d instanceof List<Object> ? (List<Object>) d : new List<Object>();
    }
    List<Map<String, Object>> out = new List<Map<String, Object>>();
    for (Object o : data) {
      if (o instanceof Map<String, Object>) {
        out.add((Map<String, Object>) o);
      }
    }
    return out;
  }

  /** The credit note named in the refund's metadata, only if it really is a credit note of this booking. */
  private static Id creditNoteOf(Map<String, Object> refund, Id bookingId) {
    String raw = str(metadata(refund), 'credit_note_id');
    if (String.isBlank(raw) || bookingId == null) {
      return null;
    }
    Id cnId;
    try {
      cnId = Id.valueOf(raw);
    } catch (Exception e) {
      return null;
    }
    if (cnId.getSobjectType() != PMS_Invoice__c.SObjectType) {
      return null;
    }
    List<PMS_Invoice__c> cn = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE
        Id = :cnId
        AND Booking__c = :bookingId
        AND Credit_Note_For__c != NULL
      LIMIT 1
    ];
    return cn.isEmpty() ? null : cn[0].Id;
  }

  // ---------------------------------------------------------------- helpers

  /** Stripe amounts are in the smallest currency unit (öre, cents); zero-decimal currencies are not divided. */
  @TestVisible
  private static Decimal toMajor(Object minor, String currencyCode) {
    if (minor == null) {
      return null;
    }
    Decimal d = Decimal.valueOf(String.valueOf(minor));
    if (
      currencyCode != null &&
      PMS_StripeCheckout.ZERO_DECIMAL.contains(currencyCode.toLowerCase())
    ) {
      return d;
    }
    return (d / 100).setScale(2);
  }

  private static Date eventDate(Map<String, Object> event) {
    Object created = event.get('created');
    if (created == null) {
      return Date.today();
    }
    return Datetime.newInstance(Long.valueOf(String.valueOf(created)) * 1000)
      .date();
  }

  private static Map<String, Object> metadata(Map<String, Object> obj) {
    Object md = obj.get('metadata');
    return md instanceof Map<String, Object>
      ? (Map<String, Object>) md
      : new Map<String, Object>();
  }

  private static String str(Map<String, Object> m, String key) {
    Object v = m == null ? null : m.get(key);
    return v == null ? null : String.valueOf(v);
  }

  private static String header(RestRequest req, String name) {
    if (req.headers == null) {
      return null;
    }
    for (String k : req.headers.keySet()) {
      if (k != null && k.equalsIgnoreCase(name)) {
        return req.headers.get(k);
      }
    }
    return null;
  }

  private static void respond(
    RestResponse res,
    Integer code,
    Map<String, Object> body
  ) {
    res.statusCode = code;
    res.responseBody = Blob.valueOf(JSON.serialize(body));
  }
}
