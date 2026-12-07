/**
 * Business rules for work orders, vendor quotes and vendor bills (triggers PMS_WorkOrderTrigger,
 * PMS_VendorQuoteTrigger, PMS_VendorBillTrigger) and the emails between staff and vendors.
 *
 *  Work order from a Case    Site, Space, Subject, Description and Entry Permission are copied when blank.
 *  Vendor assigned           status New becomes Assigned; the vendor's portal users are emailed
 *                            (also when staff move it to Quote Requested).
 *  Quote Accepted            the work order becomes Approved with Not to Exceed = quote total; other
 *                            open quotes are Rejected; the vendor is emailed. Rejected quotes are emailed too.
 *  Bill                      Site and Vendor are copied from the work order; the vendor is emailed when a
 *                            bill is Approved, Rejected or Paid.
 *  Vendor actions in the portal (quote, start, complete, bill) email the work order's owner.
 */
@NamespaceAccessible
public without sharing class PMS_WorkOrderService {
  @NamespaceAccessible
  public static final String PORTAL_NAME = 'PMS Partner Portal';
  @NamespaceAccessible
  public static final Set<String> NOTIFY_VENDOR_STATUSES = new Set<String>{
    'Assigned',
    'Quote Requested'
  };
  @TestVisible
  private static List<Messaging.SingleEmailMessage> outbox = new List<Messaging.SingleEmailMessage>();

  // ------------------------------------------------------------------ work orders

  @NamespaceAccessible
  public static void beforeWorkOrders(
    List<PMS_Work_Order__c> rows,
    Map<Id, PMS_Work_Order__c> oldMap
  ) {
    Set<Id> caseIds = new Set<Id>();
    Set<Id> siteIds = new Set<Id>();
    for (PMS_Work_Order__c w : rows) {
      if (w.Case__c != null) {
        caseIds.add(w.Case__c);
      }
      if (w.Site__c != null) {
        siteIds.add(w.Site__c);
      }
    }
    Map<Id, Case> cases = caseIds.isEmpty()
      ? new Map<Id, Case>()
      : new Map<Id, Case>(
          [
            SELECT
              Id,
              Subject,
              Description,
              PMS_Site__c,
              PMS_Space__c,
              Entry_Permission__c,
              Priority
            FROM Case
            WHERE Id IN :caseIds
          ]
        );
    for (Case c : cases.values()) {
      if (c.PMS_Site__c != null) {
        siteIds.add(c.PMS_Site__c);
      }
    }
    Map<Id, PMS_Site__c> sites = siteIds.isEmpty()
      ? new Map<Id, PMS_Site__c>()
      : new Map<Id, PMS_Site__c>(
          [SELECT Id, Currency_Code__c FROM PMS_Site__c WHERE Id IN :siteIds]
        );
    for (PMS_Work_Order__c w : rows) {
      Case c = w.Case__c == null ? null : cases.get(w.Case__c);
      if (c != null && oldMap == null) {
        if (w.Site__c == null) {
          w.Site__c = c.PMS_Site__c;
        }
        if (w.Space__c == null) {
          w.Space__c = c.PMS_Space__c;
        }
        if (String.isBlank(w.Subject__c)) {
          w.Subject__c = c.Subject == null ? null : c.Subject.left(255);
        }
        if (String.isBlank(w.Description__c)) {
          w.Description__c = c.Description;
        }
        if (c.Entry_Permission__c == true) {
          w.Entry_Permission__c = true;
        }
        if (
          w.Priority__c == null &&
          c.Priority != null &&
          new Set<String>{ 'Low', 'Medium', 'High' }.contains(c.Priority)
        ) {
          w.Priority__c = c.Priority;
        }
      }
      if (oldMap == null && w.Priority__c == null) {
        w.Priority__c = 'Medium'; // no field default, so flows, the agent and data loads reach this branch
      }
      if (
        String.isBlank(w.Currency_Code__c) &&
        w.Site__c != null &&
        sites.containsKey(w.Site__c)
      ) {
        w.Currency_Code__c = sites.get(w.Site__c).Currency_Code__c;
      }
      if (
        w.Vendor_Account__c != null &&
        (w.Status__c == null ||
        w.Status__c == 'New')
      ) {
        w.Status__c = 'Assigned';
      }
      if (w.Status__c == 'Completed' && w.Completed_Date__c == null) {
        w.Completed_Date__c = Date.today();
      }
    }
  }

  public static final String CUSTOMER_STATUS_ARRANGING = 'We\'re arranging a technician';
  private static final Set<String> CLOSED_WO_STATUSES = new Set<String>{
    'Completed',
    'Closed',
    'Cancelled'
  };

  /**
   * Staff action on a Case: creates a work order for the vendor (beforeWorkOrders copies the rest from the
   * Case; the vendor assignment moves it to Assigned and emails the vendor) and tells the customer on the Case.
   * The optional description replaces the Case text so staff can remove guest personal data first.
   * Runs in user mode (CRUD, FLS, sharing of the caller). The Case row is locked so two clicks cannot both
   * pass the duplicate check, and the work order and Case update are rolled back together on failure.
   */
  @NamespaceAccessible
  public static Id createFromCase(
    Id caseId,
    Id vendorAccountId,
    String description
  ) {
    if (caseId == null) {
      throw new PMS_Exception('Choose a case.');
    }
    if (vendorAccountId == null) {
      throw new PMS_Exception('Choose a vendor.');
    }
    if (String.isBlank(description)) {
      // Blank would make the trigger copy the Case Description, which may hold guest personal data.
      throw new PMS_Exception('Add a description for the vendor.');
    }
    if (PMS_Entitlements.isLocked()) {
      throw new PMS_Exception(
        'Your PMS licence is not active. PMS is read-only until a valid licence key is entered, so no work order can be created.'
      );
    }
    List<Case> cases = [
      SELECT Id, PMS_Site__c, PMS_Customer_Status__c, Priority
      FROM Case
      WHERE Id = :caseId
      WITH USER_MODE
      FOR UPDATE
    ];
    if (cases.isEmpty()) {
      throw new PMS_Exception(
        'Case not found or you do not have access to it.'
      );
    }
    Case c = cases[0];
    if (c.PMS_Site__c == null) {
      throw new PMS_Exception(
        'Add a site to the case before creating a work order.'
      );
    }
    List<PMS_Work_Order__c> existing = [
      SELECT Id, Name
      FROM PMS_Work_Order__c
      WHERE Case__c = :caseId AND Status__c NOT IN :CLOSED_WO_STATUSES
      WITH USER_MODE
      LIMIT 1
    ];
    if (!existing.isEmpty()) {
      throw new PMS_Exception(
        'Work order ' +
          existing[0].Name +
          ' is already open for this case. Update it instead of creating another.'
      );
    }
    List<Account> vendors = [
      SELECT Id, PMS_Vendor_Inactive__c
      FROM Account
      WHERE Id = :vendorAccountId AND PMS_Party_Role__c INCLUDES ('Vendor')
      WITH USER_MODE
      LIMIT 1
    ];
    if (vendors.isEmpty()) {
      throw new PMS_Exception('Choose an account that is marked as a vendor.');
    }
    if (vendors[0].PMS_Vendor_Inactive__c == true) {
      throw new PMS_Exception(
        'That vendor is marked inactive. Choose another vendor.'
      );
    }
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Case__c = caseId,
      Vendor_Account__c = vendorAccountId
    );
    if (
      c.Priority != null &&
      new Set<String>{ 'Low', 'Medium', 'High' }.contains(c.Priority)
    ) {
      wo.Priority__c = c.Priority;
    }
    if (String.isNotBlank(description)) {
      wo.Description__c = description.trim();
    }
    Savepoint sp = Database.setSavepoint();
    try {
      insert as user wo;
      c.PMS_Customer_Status__c = CUSTOMER_STATUS_ARRANGING;
      update as user c;
    } catch (DmlException e) {
      Database.rollback(sp);
      throw new PMS_Exception(e.getDmlMessage(0));
    } catch (Exception e) {
      Database.rollback(sp);
      throw e;
    }
    return wo.Id;
  }

  private static final Map<String, String> CUSTOMER_STATUS_BY_WO_STATUS = new Map<String, String>{
    'New' => CUSTOMER_STATUS_ARRANGING,
    'Assigned' => CUSTOMER_STATUS_ARRANGING,
    'Accepted' => CUSTOMER_STATUS_ARRANGING,
    'Quote Requested' => CUSTOMER_STATUS_ARRANGING,
    'Quoted' => CUSTOMER_STATUS_ARRANGING,
    'Approved' => 'Scheduled',
    'In Progress' => 'Work in progress',
    'Completed' => 'Completed',
    'Closed' => 'Completed',
    'Cancelled' => 'Under review'
  };
  /** Standard Case Status value set in the org. The Case is never closed automatically. */
  private static final String CASE_STATUS_WORKING = 'Working';

  private static final Set<String> FINISHED_WO_STATUSES = new Set<String>{
    'Completed',
    'Closed',
    'Cancelled'
  };

  /**
   * Keeps the customer-facing text on the Case in step with its work orders. Two queries (Cases, then all their
   * work orders) and at most one update per transaction; only Cases whose value would change are written, so the
   * Case update cannot loop back here. Closed Cases are skipped entirely.
   * The text comes from the most relevant work order of the Case, not from the one that triggered: the most
   * recently modified open one (LastModifiedDate, then CreatedDate, then Id); else "Completed" if any work order
   * is Completed/Closed; else (all Cancelled) "Under review".
   * Runs in SYSTEM mode on purpose: vendors move work orders from the partner portal and have no access to
   * Case, so a user-mode update would fail for exactly the people who trigger it. Only the two
   * status fields are written, and the work order trigger has already passed PMS_Entitlements.guardWrites()
   * (a suspended licence never reaches this method).
   */
  private static void syncCustomerStatus(
    List<PMS_Work_Order__c> rows,
    Map<Id, PMS_Work_Order__c> oldMap
  ) {
    Set<Id> caseIds = new Set<Id>();
    for (PMS_Work_Order__c w : rows) {
      PMS_Work_Order__c old = oldMap == null ? null : oldMap.get(w.Id);
      if (
        w.Case__c != null &&
        CUSTOMER_STATUS_BY_WO_STATUS.containsKey(w.Status__c) &&
        (old == null ||
        old.Status__c != w.Status__c)
      ) {
        caseIds.add(w.Case__c);
      }
    }
    if (caseIds.isEmpty()) {
      return;
    }
    Map<Id, Case> openCases = new Map<Id, Case>(
      [
        SELECT Id, Status, PMS_Customer_Status__c
        FROM Case
        WHERE Id IN :caseIds AND IsClosed = FALSE
      ]
    );
    if (openCases.isEmpty()) {
      return;
    }
    // Newest first, so the first open work order seen per Case is the most relevant one.
    Map<Id, String> chosenStatus = new Map<Id, String>();
    Set<Id> hasOpen = new Set<Id>();
    Set<Id> hasCompleted = new Set<Id>();
    for (PMS_Work_Order__c w : [
      SELECT Id, Case__c, Status__c
      FROM PMS_Work_Order__c
      WHERE Case__c IN :openCases.keySet()
      ORDER BY LastModifiedDate DESC, CreatedDate DESC, Id DESC
    ]) {
      if (!FINISHED_WO_STATUSES.contains(w.Status__c)) {
        if (hasOpen.add(w.Case__c)) {
          chosenStatus.put(w.Case__c, w.Status__c);
        }
      } else if (w.Status__c == 'Completed' || w.Status__c == 'Closed') {
        hasCompleted.add(w.Case__c);
      }
    }
    Boolean workingExists = caseStatusExists(CASE_STATUS_WORKING);
    List<Case> toUpdate = new List<Case>();
    for (Case c : openCases.values()) {
      String chosen = chosenStatus.get(c.Id);
      String wanted;
      if (chosen != null) {
        wanted = CUSTOMER_STATUS_BY_WO_STATUS.get(chosen);
      } else if (hasCompleted.contains(c.Id)) {
        wanted = 'Completed';
      } else {
        wanted = 'Under review';
      }
      Boolean changed = false;
      if (c.PMS_Customer_Status__c != wanted) {
        c.PMS_Customer_Status__c = wanted;
        changed = true;
      }
      if (
        workingExists &&
        (chosen == 'Approved' ||
        chosen == 'In Progress') &&
        c.Status != CASE_STATUS_WORKING
      ) {
        c.Status = CASE_STATUS_WORKING;
        changed = true;
      }
      if (changed) {
        toUpdate.add(c);
      }
    }
    if (!toUpdate.isEmpty()) {
      update toUpdate; // system mode: see method comment
    }
  }

  private static Boolean caseStatusExists(String value) {
    for (
      Schema.PicklistEntry e : Case.Status.getDescribe().getPicklistValues()
    ) {
      if (e.isActive() && e.getValue() == value) {
        return true;
      }
    }
    return false;
  }

  @NamespaceAccessible
  public static void afterWorkOrders(
    List<PMS_Work_Order__c> rows,
    Map<Id, PMS_Work_Order__c> oldMap
  ) {
    syncCustomerStatus(rows, oldMap);
    List<PMS_Work_Order__c> toNotify = new List<PMS_Work_Order__c>();
    for (PMS_Work_Order__c w : rows) {
      PMS_Work_Order__c old = oldMap == null ? null : oldMap.get(w.Id);
      Boolean becameRelevant =
        old == null ||
        old.Vendor_Account__c != w.Vendor_Account__c ||
        old.Status__c != w.Status__c;
      if (
        w.Vendor_Account__c != null &&
        NOTIFY_VENDOR_STATUSES.contains(w.Status__c) &&
        becameRelevant
      ) {
        toNotify.add(w);
      }
    }
    if (toNotify.isEmpty()) {
      return;
    }
    Map<Id, PMS_Work_Order__c> full = new Map<Id, PMS_Work_Order__c>(
      [
        SELECT
          Id,
          Name,
          Subject__c,
          Status__c,
          Priority__c,
          Vendor_Account__c,
          Site__r.Name,
          Space__r.Name,
          Scheduled_Date__c
        FROM PMS_Work_Order__c
        WHERE Id IN :new Map<Id, PMS_Work_Order__c>(toNotify).keySet()
      ]
    );
    prefetchVendorRecipients(vendorIds(full.values(), 'Vendor_Account__c'));
    List<Messaging.SingleEmailMessage> vendorMails = new List<Messaging.SingleEmailMessage>();
    for (PMS_Work_Order__c w : full.values()) {
      Boolean quote = w.Status__c == 'Quote Requested';
      queueVendorEmail(
        vendorMails,
        w.Vendor_Account__c,
        (quote ? 'Quote requested: ' : 'New work order: ') +
          w.Name +
          ' ' +
          nz(w.Subject__c),
        quote
          ? 'We would like a quote for the job below. Please submit your price in the partner portal.'
          : 'You have been assigned the job below. Please accept it in the partner portal.',
        new List<String[]>{
          new List<String>{ 'Work order', w.Name },
          new List<String>{ 'Job', nz(w.Subject__c) },
          new List<String>{ 'Location', location(w) },
          new List<String>{ 'Priority', nz(w.Priority__c) },
          new List<String>{
            'Scheduled',
            w.Scheduled_Date__c == null ? '' : w.Scheduled_Date__c.format()
          }
        }
      );
    }
    sendVendorMails(vendorMails);
  }

  // ------------------------------------------------------------------ quotes

  @NamespaceAccessible
  public static void afterQuotes(
    List<PMS_Vendor_Quote__c> rows,
    Map<Id, PMS_Vendor_Quote__c> oldMap
  ) {
    Map<Id, PMS_Vendor_Quote__c> accepted = new Map<Id, PMS_Vendor_Quote__c>();
    List<PMS_Vendor_Quote__c> rejected = new List<PMS_Vendor_Quote__c>();
    for (PMS_Vendor_Quote__c q : rows) {
      PMS_Vendor_Quote__c old = oldMap == null ? null : oldMap.get(q.Id);
      if (old != null && old.Status__c == q.Status__c) {
        continue;
      }
      if (q.Status__c == 'Accepted') {
        if (accepted.containsKey(q.Work_Order__c)) {
          q.addError('Only one quote per work order can be accepted.');
          continue;
        }
        accepted.put(q.Work_Order__c, q);
      } else if (q.Status__c == 'Rejected' && old != null) {
        rejected.add(q);
      }
    }
    if (!accepted.isEmpty()) {
      List<PMS_Work_Order__c> wos = new List<PMS_Work_Order__c>();
      for (PMS_Vendor_Quote__c q : accepted.values()) {
        wos.add(
          new PMS_Work_Order__c(
            Id = q.Work_Order__c,
            Status__c = 'Approved',
            Not_To_Exceed__c = nz(q.Amount__c) + nz(q.Tax_Amount__c),
            Vendor_Account__c = q.Vendor_Account__c
          )
        );
      }
      update wos;
      Set<Id> acceptedIds = new Map<Id, PMS_Vendor_Quote__c>(accepted.values())
        .keySet();
      List<PMS_Vendor_Quote__c> others = [
        SELECT Id
        FROM PMS_Vendor_Quote__c
        WHERE
          Work_Order__c IN :accepted.keySet()
          AND Status__c = 'Submitted'
          AND Id NOT IN :acceptedIds
      ];
      for (PMS_Vendor_Quote__c o : others) {
        o.Status__c = 'Rejected';
        o.Decision_Notes__c = 'Another quote was accepted.';
      }
      update others; // re-enters this trigger and emails those vendors
    }
    List<PMS_Vendor_Quote__c> decided = new List<PMS_Vendor_Quote__c>(
      accepted.values()
    );
    decided.addAll(rejected);
    if (decided.isEmpty()) {
      return;
    }
    List<PMS_Vendor_Quote__c> decidedFull = [
      SELECT
        Id,
        Name,
        Status__c,
        Total__c,
        Decision_Notes__c,
        Vendor_Account__c,
        Work_Order__r.Name,
        Work_Order__r.Subject__c,
        Work_Order__r.Currency_Code__c,
        Work_Order__r.Site__r.Name,
        Work_Order__r.Space__r.Name
      FROM PMS_Vendor_Quote__c
      WHERE Id IN :new Map<Id, PMS_Vendor_Quote__c>(decided).keySet()
    ];
    prefetchVendorRecipients(vendorIds(decidedFull, 'Vendor_Account__c'));
    List<Messaging.SingleEmailMessage> vendorMails = new List<Messaging.SingleEmailMessage>();
    for (PMS_Vendor_Quote__c q : decidedFull) {
      Boolean ok = q.Status__c == 'Accepted';
      queueVendorEmail(
        vendorMails,
        q.Vendor_Account__c,
        'Quote ' +
          (ok ? 'accepted' : 'not accepted') +
          ': ' +
          q.Work_Order__r.Name +
          ' ' +
          nz(q.Work_Order__r.Subject__c),
        ok
          ? 'Your quote has been accepted. You can start the work and report progress in the partner portal.'
          : 'Thank you for your quote. We will not go ahead with it this time.',
        new List<String[]>{
          new List<String>{ 'Work order', q.Work_Order__r.Name },
          new List<String>{ 'Job', nz(q.Work_Order__r.Subject__c) },
          new List<String>{
            'Quote',
            q.Name +
            ', ' +
            money(q.Total__c, q.Work_Order__r.Currency_Code__c)
          },
          new List<String>{ 'Notes', nz(q.Decision_Notes__c) }
        }
      );
    }
    sendVendorMails(vendorMails);
  }

  // ------------------------------------------------------------------ bills

  @NamespaceAccessible
  public static void beforeBills(List<PMS_Vendor_Bill__c> rows) {
    Set<Id> woIds = new Set<Id>();
    for (PMS_Vendor_Bill__c b : rows) {
      if (b.Work_Order__c != null) {
        woIds.add(b.Work_Order__c);
      }
    }
    if (woIds.isEmpty()) {
      return;
    }
    Map<Id, PMS_Work_Order__c> wos = new Map<Id, PMS_Work_Order__c>(
      [
        SELECT Id, Site__c, Vendor_Account__c
        FROM PMS_Work_Order__c
        WHERE Id IN :woIds
      ]
    );
    for (PMS_Vendor_Bill__c b : rows) {
      PMS_Work_Order__c w = wos.get(b.Work_Order__c);
      if (w == null) {
        continue;
      }
      if (b.Site__c == null) {
        b.Site__c = w.Site__c;
      }
      if (b.Vendor_Account__c == null) {
        b.Vendor_Account__c = w.Vendor_Account__c;
      }
    }
  }

  @NamespaceAccessible
  public static void afterBills(
    List<PMS_Vendor_Bill__c> rows,
    Map<Id, PMS_Vendor_Bill__c> oldMap
  ) {
    Set<Id> changed = new Set<Id>();
    for (PMS_Vendor_Bill__c b : rows) {
      PMS_Vendor_Bill__c old = oldMap == null ? null : oldMap.get(b.Id);
      if (
        old != null &&
        old.Status__c != b.Status__c &&
        new Set<String>{ 'Approved', 'Rejected', 'Paid' }.contains(b.Status__c)
      ) {
        changed.add(b.Id);
      }
    }
    if (changed.isEmpty()) {
      return;
    }
    List<PMS_Vendor_Bill__c> changedFull = [
      SELECT
        Id,
        Name,
        Status__c,
        Total__c,
        Paid_Date__c,
        Notes__c,
        Vendor_Invoice_Number__c,
        Vendor_Account__c,
        Work_Order__r.Name,
        Work_Order__r.Currency_Code__c,
        Site__r.Currency_Code__c
      FROM PMS_Vendor_Bill__c
      WHERE Id IN :changed
    ];
    prefetchVendorRecipients(vendorIds(changedFull, 'Vendor_Account__c'));
    List<Messaging.SingleEmailMessage> vendorMails = new List<Messaging.SingleEmailMessage>();
    for (PMS_Vendor_Bill__c b : changedFull) {
      String ccy = b.Work_Order__r?.Currency_Code__c != null
        ? b.Work_Order__r.Currency_Code__c
        : b.Site__r?.Currency_Code__c;
      String intro = b.Status__c == 'Paid'
        ? 'Your invoice has been paid.'
        : b.Status__c == 'Approved'
            ? 'Your invoice has been approved for payment.'
            : 'Your invoice could not be approved. Please see the notes below and contact us if anything is unclear.';
      queueVendorEmail(
        vendorMails,
        b.Vendor_Account__c,
        'Invoice ' +
          nz(b.Vendor_Invoice_Number__c) +
          ' ' +
          b.Status__c.toLowerCase() +
          (b.Work_Order__r == null ? '' : ' (' + b.Work_Order__r.Name + ')'),
        intro,
        new List<String[]>{
          new List<String>{ 'Your invoice', nz(b.Vendor_Invoice_Number__c) },
          new List<String>{ 'Our reference', b.Name },
          new List<String>{ 'Amount', money(b.Total__c, ccy) },
          new List<String>{
            'Paid on',
            b.Paid_Date__c == null ? '' : b.Paid_Date__c.format()
          },
          new List<String>{ 'Notes', nz(b.Notes__c) }
        }
      );
    }
    sendVendorMails(vendorMails);
  }

  // ------------------------------------------------------------------ emails

  /** Tells the work order's owner (a staff user) what the vendor just did in the portal. */
  @NamespaceAccessible
  public static void emailStaff(
    Id workOrderId,
    String what,
    List<String[]> rows
  ) {
    try {
      PMS_Work_Order__c w = [
        SELECT Id, Name, Subject__c, OwnerId, Vendor_Account__r.Name
        FROM PMS_Work_Order__c
        WHERE Id = :workOrderId
      ];
      if (w.OwnerId == null || w.OwnerId.getSObjectType() != User.SObjectType) {
        return;
      }
      List<String[]> all = new List<String[]>{
        new List<String>{ 'Work order', w.Name + ' ' + nz(w.Subject__c) },
        new List<String>{
          'Vendor',
          w.Vendor_Account__r == null ? '' : w.Vendor_Account__r.Name
        }
      };
      all.addAll(rows);
      Messaging.SingleEmailMessage m = compose(
        null,
        what + ': ' + w.Name,
        what + '.',
        all,
        URL.getOrgDomainURL().toExternalForm() + '/' + w.Id
      );
      m.setTargetObjectId(w.OwnerId);
      m.setSaveAsActivity(false);
      send(new List<Messaging.SingleEmailMessage>{ m });
    } catch (Exception e) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS staff email failed: ' + e.getMessage()
      );
    }
  }

  @NamespaceAccessible
  public static void emailVendor(
    Id vendorAccountId,
    String subject,
    String intro,
    List<String[]> rows
  ) {
    List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
    queueVendorEmail(mails, vendorAccountId, subject, intro, rows);
    sendVendorMails(mails);
  }

  // Active portal user emails per vendor account, filled once per transaction.
  private static Map<Id, List<String>> vendorRecipients = new Map<Id, List<String>>();

  private static Set<Id> vendorIds(List<SObject> records, String field) {
    Set<Id> ids = new Set<Id>();
    for (SObject r : records) {
      Id v = (Id) r.get(field);
      if (v != null) {
        ids.add(v);
      }
    }
    return ids;
  }

  /** One query for all vendors not yet cached (max 20 recipients each). */
  private static void prefetchVendorRecipients(Set<Id> accountIds) {
    Set<Id> missing = new Set<Id>();
    for (Id a : accountIds) {
      if (a != null && !vendorRecipients.containsKey(a)) {
        missing.add(a);
        vendorRecipients.put(a, new List<String>());
      }
    }
    if (missing.isEmpty()) {
      return;
    }
    Integer maxRows = missing.size() * 20;
    try {
      // without sharing is deliberate: staff cannot see portal users, and this only reads active
      // portal users of the record's own vendor account (email address only, never exposed to the caller).
      for (User u : [
        SELECT Email, Contact.AccountId
        FROM User
        WHERE
          Contact.AccountId IN :missing
          AND IsActive = TRUE
          AND ContactId != NULL
        ORDER BY Id
        LIMIT :maxRows
      ]) {
        List<String> to = vendorRecipients.get(u.Contact.AccountId);
        if (to != null && to.size() < 20) {
          to.add(u.Email);
        }
      }
    } catch (Exception e) {
      // keep the empty placeholders so we do not retry the query for every record
      System.debug(
        LoggingLevel.ERROR,
        'PMS vendor email failed: ' + e.getMessage()
      );
    }
  }

  private static void queueVendorEmail(
    List<Messaging.SingleEmailMessage> mails,
    Id vendorAccountId,
    String subject,
    String intro,
    List<String[]> rows
  ) {
    try {
      if (vendorAccountId == null) {
        return;
      }
      prefetchVendorRecipients(new Set<Id>{ vendorAccountId });
      List<String> to = vendorRecipients.get(vendorAccountId);
      if (to == null || to.isEmpty()) {
        return;
      }
      mails.add(compose(to.clone(), subject, intro, rows, portalUrl()));
    } catch (Exception e) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS vendor email failed: ' + e.getMessage()
      );
    }
  }

  private static void sendVendorMails(
    List<Messaging.SingleEmailMessage> mails
  ) {
    if (mails.isEmpty()) {
      return;
    }
    try {
      send(mails);
    } catch (Exception e) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS vendor email failed: ' + e.getMessage()
      );
    }
  }

  // PMS org-wide sender, looked up once per transaction (compose runs once per mail).
  private static Boolean orgWideLoaded = false;
  private static Id orgWideId;

  private static Messaging.SingleEmailMessage compose(
    List<String> to,
    String subject,
    String intro,
    List<String[]> rows,
    String link
  ) {
    List<String> text = new List<String>{ 'Hello,', '', intro, '' };
    String html =
      '<div style="font-family:Arial,Helvetica,sans-serif;font-size:15px;color:#222;line-height:1.5;max-width:560px">' +
      '<p>Hello,</p><p>' +
      intro.escapeHtml4() +
      '</p><table cellpadding="6" cellspacing="0" style="border-collapse:collapse;width:100%">';
    for (String[] r : rows) {
      if (String.isBlank(r[1])) {
        continue;
      }
      text.add(r[0] + ': ' + r[1]);
      html +=
        '<tr><td style="color:#666;border-bottom:1px solid #eee;white-space:nowrap;vertical-align:top">' +
        r[0].escapeHtml4() +
        '</td><td style="border-bottom:1px solid #eee"><strong>' +
        r[1].escapeHtml4() +
        '</strong></td></tr>';
    }
    html += '</table>';
    if (String.isNotBlank(link)) {
      text.add('');
      text.add('Open: ' + link);
      html +=
        '<p><a href="' +
        link.escapeHtml4() +
        '">Open in the portal</a></p>';
    }
    html += '</div>';
    Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
    if (to != null) {
      m.setToAddresses(to);
    }
    m.setSubject(subject.left(255));
    m.setPlainTextBody(String.join(text, '\n'));
    m.setHtmlBody(html);
    m.setSaveAsActivity(false);
    if (!orgWideLoaded) {
      List<OrgWideEmailAddress> owea = [
        SELECT Id
        FROM OrgWideEmailAddress
        WHERE DisplayName LIKE 'PMS%'
        ORDER BY DisplayName
        LIMIT 1
      ];
      orgWideId = owea.isEmpty() ? null : owea[0].Id;
      orgWideLoaded = true;
    }
    if (orgWideId != null) {
      m.setOrgWideEmailAddressId(orgWideId);
    }
    return m;
  }

  private static void send(List<Messaging.SingleEmailMessage> mails) {
    outbox.addAll(mails);
    for (Messaging.SendEmailResult r : Messaging.sendEmail(mails, false)) {
      if (!r.isSuccess()) {
        System.debug(
          LoggingLevel.ERROR,
          'PMS partner email not sent: ' + r.getErrors()
        );
      }
    }
  }

  private static String cachedPortalUrl;

  @NamespaceAccessible
  public static String portalUrl() {
    if (cachedPortalUrl == null) {
      try {
        List<Network> n = [
          SELECT Id
          FROM Network
          WHERE Name = :PORTAL_NAME
          LIMIT 1
        ];
        cachedPortalUrl = n.isEmpty() ? '' : Network.getLoginUrl(n[0].Id);
      } catch (Exception e) {
        cachedPortalUrl = '';
      }
      if (cachedPortalUrl == null) {
        cachedPortalUrl = '';
      }
    }
    return cachedPortalUrl;
  }

  // ------------------------------------------------------------------ helpers

  private static String location(PMS_Work_Order__c w) {
    String s = w.Space__r == null ? '' : w.Space__r.Name;
    if (w.Site__r != null) {
      s += (String.isBlank(s) ? '' : ', ') + w.Site__r.Name;
    }
    return s;
  }

  @NamespaceAccessible
  public static String money(Decimal amount, String currencyCode) {
    if (amount == null) {
      return '';
    }
    return amount.setScale(2).format() +
      (String.isBlank(currencyCode) ? '' : ' ' + currencyCode);
  }

  private static String nz(String s) {
    return s == null ? '' : s;
  }

  private static Decimal nz(Decimal d) {
    return d == null ? 0 : d;
  }
}
