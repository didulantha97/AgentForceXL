/**
 * Case -> work order: PMS_WorkOrderService.createFromCase, the customer-status sync that runs from the work order
 * trigger (afterWorkOrders), and the PMS_CaseWorkOrderController quick action.
 * Self-contained: it uses PMS_TestDataFactory and creates its own users and vendors.
 */
@isTest
private class PMS_CaseWorkOrderTest {
  private static final String WO_DESC = 'Kitchen tap drips; access via reception.';
  private static final String ARRANGING = 'We\'re arranging a technician';
  private static final List<String> OPEN_STATUSES = new List<String>{
    'New',
    'Assigned',
    'Accepted',
    'Quote Requested',
    'Quoted',
    'Approved',
    'In Progress'
  };
  private static final List<String> CLOSED_STATUSES = new List<String>{
    'Completed',
    'Closed',
    'Cancelled'
  };

  @TestSetup
  static void setup() {
    // Setup objects (permission set assignment, user) are kept apart from the data DML in the tests.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      for (PermissionSet ps : [
        SELECT Id
        FROM PermissionSet
        WHERE Name IN ('PMS_Core_Admin', 'PMS_App_Access')
      ]) {
        if (
          [
            SELECT COUNT()
            FROM PermissionSetAssignment
            WHERE
              PermissionSetId = :ps.Id
              AND AssigneeId = :UserInfo.getUserId()
          ] == 0
        ) {
          insert new PermissionSetAssignment(
            PermissionSetId = ps.Id,
            AssigneeId = UserInfo.getUserId()
          );
        }
      }
      List<Profile> noAccess = [
        SELECT Id
        FROM Profile
        WHERE Name = 'Minimum Access - Salesforce'
        LIMIT 1
      ];
      if (noAccess.isEmpty()) {
        noAccess = [
          SELECT Id
          FROM Profile
          WHERE Name = 'Standard User'
          LIMIT 1
        ];
      }
      String key = String.valueOf(Crypto.getRandomInteger()).replace('-', 'n');
      insert new User(
        ProfileId = noAccess[0].Id,
        FirstName = 'Vendor',
        LastName = 'Technician',
        Alias = 'vtech',
        Email = 'pms.cwo.vendor@example.com',
        Username = 'pms.cwo.vendor' + key + '@example.com.test',
        TimeZoneSidKey = 'Europe/Stockholm',
        LocaleSidKey = 'en_US',
        LanguageLocaleKey = 'en_US',
        EmailEncodingKey = 'UTF-8'
      );
    }
  }

  // ---------------------------------------------------------------- helpers

  private static Account vendor(String name) {
    Account a = new Account(Name = name, PMS_Party_Role__c = 'Vendor');
    insert a;
    return a;
  }

  private static Case requestCase(
    PMS_TestDataFactory.Property p,
    String subject
  ) {
    Case c = new Case(
      Subject = subject,
      Description = 'Guest Anna Svensson 070-1234567 says the tap drips',
      Origin = 'Web',
      Status = 'New',
      Priority = 'High',
      PMS_Site__c = p.site.Id,
      PMS_Space__c = p.unit.Id,
      Entry_Permission__c = true
    );
    insert c;
    return c;
  }

  private static Case reload(Id caseId) {
    return [
      SELECT Id, Status, PMS_Customer_Status__c, PMS_Site__c
      FROM Case
      WHERE Id = :caseId
    ];
  }

  private static List<PMS_Work_Order__c> workOrdersOf(Id caseId) {
    return [
      SELECT
        Id,
        Name,
        Case__c,
        Vendor_Account__c,
        Status__c,
        Site__c,
        Space__c,
        Subject__c,
        Description__c,
        Entry_Permission__c,
        Priority__c
      FROM PMS_Work_Order__c
      WHERE Case__c = :caseId
    ];
  }

  private static String errorOf(Id caseId, Id vendorId, String description) {
    try {
      PMS_WorkOrderService.createFromCase(caseId, vendorId, description);
    } catch (PMS_Exception e) {
      return e.getMessage();
    }
    return null;
  }

  private static User vendorUser() {
    return [
      SELECT Id, Profile.Name
      FROM User
      WHERE Username LIKE 'pms.cwo.vendor%'
      LIMIT 1
    ];
  }

  // ---------------------------------------------------------------- createFromCase

  @isTest
  static void createFromCaseAssignsTheVendorAndCopiesTheCase() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');

    Test.startTest();
    Id woId = PMS_WorkOrderService.createFromCase(c.Id, v.Id, WO_DESC);
    Test.stopTest();

    List<PMS_Work_Order__c> wos = workOrdersOf(c.Id);
    Assert.areEqual(1, wos.size());
    PMS_Work_Order__c wo = wos[0];
    Assert.areEqual(woId, wo.Id);
    Assert.areEqual(v.Id, wo.Vendor_Account__c);
    Assert.areEqual('Assigned', wo.Status__c, 'a vendor moves New to Assigned');
    Assert.areEqual(p.site.Id, wo.Site__c);
    Assert.areEqual(p.unit.Id, wo.Space__c);
    Assert.areEqual('Leaking tap', wo.Subject__c);
    Assert.areEqual(WO_DESC, wo.Description__c, 'the staff-written text');
    Assert.isTrue(wo.Entry_Permission__c);
    Assert.areEqual('High', wo.Priority__c);
    Assert.areEqual(
      'We\'re arranging a technician',
      reload(c.Id).PMS_Customer_Status__c
    );
    Assert.areEqual(
      PMS_WorkOrderService.CUSTOMER_STATUS_ARRANGING,
      reload(c.Id).PMS_Customer_Status__c
    );
  }

  @isTest
  static void aCustomDescriptionReplacesTheCaseText() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case withText = requestCase(p, 'Leaking tap');

    PMS_WorkOrderService.createFromCase(
      withText.Id,
      v.Id,
      '  Kitchen tap drips, access via reception.  '
    );
    PMS_Work_Order__c edited = workOrdersOf(withText.Id)[0];
    Assert.areEqual(
      'Kitchen tap drips, access via reception.',
      edited.Description__c,
      'trimmed custom text'
    );
    Assert.isFalse(
      edited.Description__c.contains('Anna'),
      'guest personal data is not passed on'
    );
  }

  @isTest
  static void aBlankDescriptionIsRejectedAndNeverFallsBackToTheCaseText() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Dripping shower');

    for (String blank : new List<String>{ null, '', '   ' }) {
      Assert.areEqual(
        'Add a description for the vendor.',
        errorOf(c.Id, v.Id, blank)
      );
    }
    Assert.areEqual(0, workOrdersOf(c.Id).size(), 'no work order is created');
  }

  @isTest
  static void aCaseWithoutASiteIsRejected() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = new Case(Subject = 'No site', Origin = 'Web', Status = 'New');
    insert c;

    String msg = errorOf(c.Id, v.Id, WO_DESC);

    Assert.areEqual(
      'Add a site to the case before creating a work order.',
      msg
    );
    Assert.areEqual(0, workOrdersOf(c.Id).size());
    Assert.isNull(reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void anOpenWorkOrderBlocksAnotherOne() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Map<String, Case> caseByStatus = new Map<String, Case>();
    List<PMS_Work_Order__c> existing = new List<PMS_Work_Order__c>();
    for (String s : OPEN_STATUSES) {
      Case c = requestCase(p, 'Open ' + s);
      caseByStatus.put(s, c);
      existing.add(
        new PMS_Work_Order__c(
          Case__c = c.Id,
          Vendor_Account__c = v.Id,
          Status__c = s
        )
      );
    }
    insert existing;

    for (String s : OPEN_STATUSES) {
      Id caseId = caseByStatus.get(s).Id;
      String msg = errorOf(caseId, v.Id, WO_DESC);
      Assert.isNotNull(msg, 'a ' + s + ' work order must block');
      Assert.isTrue(
        msg.contains('is already open for this case'),
        s + ': ' + msg
      );
      Assert.areEqual(1, workOrdersOf(caseId).size(), s + ': nothing created');
    }
  }

  @isTest
  static void completedClosedAndCancelledWorkOrdersDoNotBlock() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Map<String, Case> caseByStatus = new Map<String, Case>();
    List<PMS_Work_Order__c> existing = new List<PMS_Work_Order__c>();
    for (String s : CLOSED_STATUSES) {
      Case c = requestCase(p, 'Done ' + s);
      caseByStatus.put(s, c);
      existing.add(
        new PMS_Work_Order__c(
          Case__c = c.Id,
          Vendor_Account__c = v.Id,
          Status__c = s
        )
      );
    }
    insert existing;

    for (String s : CLOSED_STATUSES) {
      Id caseId = caseByStatus.get(s).Id;
      Id woId = PMS_WorkOrderService.createFromCase(caseId, v.Id, WO_DESC);
      Assert.isNotNull(woId, s + ' must not block a new work order');
      Assert.areEqual(2, workOrdersOf(caseId).size(), s);
      Assert.areEqual(
        ARRANGING,
        reload(caseId).PMS_Customer_Status__c,
        s + ': customer sees the new job'
      );
    }
  }

  @isTest
  static void aNonVendorAccountIsRejected() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Case c = requestCase(p, 'Leaking tap');
    Account plain = new Account(Name = 'Plain Co');
    Account owner = new Account(Name = 'Owner Co', PMS_Party_Role__c = 'Owner');
    insert new List<Account>{ plain, owner };

    for (Account a : new List<Account>{ plain, owner, p.tenant }) {
      Assert.areEqual(
        'Choose an account that is marked as a vendor.',
        errorOf(c.Id, a.Id, WO_DESC),
        a.Name
      );
    }
    Assert.areEqual(0, workOrdersOf(c.Id).size());
    Assert.isNull(reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aVendorWhoIsAlsoAnOwnerIsAccepted() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Case c = requestCase(p, 'Leaking tap');
    Account both = new Account(
      Name = 'Both Co',
      PMS_Party_Role__c = 'Owner;Vendor'
    );
    insert both;

    Assert.isNull(errorOf(c.Id, both.Id, WO_DESC));
    Assert.areEqual(1, workOrdersOf(c.Id).size());
  }

  @isTest
  static void aNullOrMissingCaseOrVendorIsRejected() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    Case gone = requestCase(p, 'Deleted');
    delete gone;

    Assert.areEqual('Choose a case.', errorOf(null, v.Id, null));
    Assert.areEqual('Choose a vendor.', errorOf(c.Id, null, null));
    Assert.areEqual('Choose a case.', errorOf(null, null, null));
    Assert.areEqual(
      'Case not found or you do not have access to it.',
      errorOf(gone.Id, v.Id, WO_DESC)
    );
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Work_Order__c]);
  }

  @isTest
  static void aSuspendedLicenceCreatesNothing() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');

    PMS_Entitlements.forceStateForTest(PMS_Entitlements.SUSPENDED);
    String msg;
    try {
      msg = errorOf(c.Id, v.Id, WO_DESC);
    } finally {
      PMS_Entitlements.forceStateForTest(null);
    }

    Assert.isNotNull(msg, 'a locked licence must throw');
    Assert.isTrue(msg.contains('licence is not active'), msg);
    Assert.areEqual(0, workOrdersOf(c.Id).size());
    Assert.isNull(reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aSecondCallGetsTheDuplicateError() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Account other = vendor('Sparks AB');
    Case c = requestCase(p, 'Leaking tap');

    PMS_WorkOrderService.createFromCase(c.Id, v.Id, WO_DESC);
    PMS_Work_Order__c first = workOrdersOf(c.Id)[0];
    String again = errorOf(c.Id, v.Id, WO_DESC);
    String otherVendor = errorOf(c.Id, other.Id, WO_DESC);

    Assert.areEqual(
      'Work order ' +
        [SELECT Name FROM PMS_Work_Order__c WHERE Id = :first.Id]
        .Name +
        ' is already open for this case. Update it instead of creating another.',
      again
    );
    Assert.areEqual(again, otherVendor, 'another vendor does not bypass it');
    Assert.areEqual(1, workOrdersOf(c.Id).size());
  }

  // ---------------------------------------------------------------- status sync

  @isTest
  static void everyWorkOrderStatusMapsToTheExpectedCustomerText() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Map<String, String> expected = new Map<String, String>{
      'New' => ARRANGING,
      'Assigned' => ARRANGING,
      'Accepted' => ARRANGING,
      'Quote Requested' => ARRANGING,
      'Quoted' => ARRANGING,
      'Approved' => 'Scheduled',
      'In Progress' => 'Work in progress',
      'Completed' => 'Completed',
      'Closed' => 'Completed',
      'Cancelled' => 'Under review'
    };
    Map<String, PMS_Work_Order__c> woByTarget = new Map<String, PMS_Work_Order__c>();
    Map<String, Id> caseByTarget = new Map<String, Id>();
    List<PMS_Work_Order__c> wos = new List<PMS_Work_Order__c>();
    for (String target : expected.keySet()) {
      Case c = requestCase(p, 'Status ' + target);
      caseByTarget.put(target, c.Id);
      // start somewhere different so the update is a real status change
      PMS_Work_Order__c wo = new PMS_Work_Order__c(
        Case__c = c.Id,
        Vendor_Account__c = v.Id,
        Status__c = target == 'Accepted' ? 'Quoted' : 'Accepted'
      );
      woByTarget.put(target, wo);
      wos.add(wo);
    }
    insert wos;
    // wipe the text so the assertion proves the sync wrote it
    List<Case> wipe = new List<Case>();
    for (Id cid : caseByTarget.values()) {
      wipe.add(new Case(Id = cid, PMS_Customer_Status__c = null));
    }
    update wipe;

    Test.startTest();
    for (String target : expected.keySet()) {
      woByTarget.get(target).Status__c = target;
    }
    update woByTarget.values();
    Test.stopTest();

    for (String target : expected.keySet()) {
      Assert.areEqual(
        expected.get(target),
        reload(caseByTarget.get(target)).PMS_Customer_Status__c,
        'work order status ' + target
      );
    }
  }

  @isTest
  static void aWorkOrderInsertedWithAVendorShowsArrangingOnTheCase() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');

    insert new PMS_Work_Order__c(Case__c = c.Id, Vendor_Account__c = v.Id);

    Assert.areEqual(ARRANGING, reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void startingWorkMovesTheCaseToWorkingButNeverClosesIt() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    insert wo;

    Boolean workingExists = false;
    for (
      Schema.PicklistEntry e : Case.Status.getDescribe().getPicklistValues()
    ) {
      if (e.isActive() && e.getValue() == 'Working') {
        workingExists = true;
      }
    }
    wo.Status__c = 'In Progress';
    update wo;
    Assert.areEqual(workingExists ? 'Working' : 'New', reload(c.Id).Status);
    wo.Status__c = 'Completed';
    update wo;
    Assert.areNotEqual(
      'Closed',
      reload(c.Id).Status,
      'completing the work does not close the Case'
    );
    Assert.areEqual('Completed', reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aClosedCaseKeepsItsStatus() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    insert wo;
    update new Case(Id = c.Id, Status = 'Closed');
    String customerBefore = reload(c.Id).PMS_Customer_Status__c;

    wo.Status__c = 'In Progress';
    update wo;

    Assert.areEqual(
      'Closed',
      reload(c.Id).Status,
      'a Closed Case is not reopened as Working'
    );
    Assert.areEqual(
      customerBefore,
      reload(c.Id).PMS_Customer_Status__c,
      'a Closed Case keeps its customer status'
    );
  }

  @isTest
  static void noCaseUpdateWhenNothingChanges() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    insert wo;
    Assert.areEqual(ARRANGING, reload(c.Id).PMS_Customer_Status__c);

    // Assigned -> Accepted maps to the same text, so the Case must not be written.
    wo.Status__c = 'Accepted';
    Integer before = Limits.getDmlStatements();
    update wo;
    Assert.areEqual(
      1,
      Limits.getDmlStatements() - before,
      'only the work order update, no Case DML'
    );

    // A non-status edit does not touch the Case either.
    wo.Subject__c = 'Renamed';
    before = Limits.getDmlStatements();
    update wo;
    Assert.areEqual(1, Limits.getDmlStatements() - before);
    Assert.areEqual(ARRANGING, reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aWorkOrderWithoutACaseIsIgnored() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case bystander = requestCase(p, 'Unrelated');
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Site__c = p.site.Id,
      Space__c = p.unit.Id,
      Subject__c = 'Routine check',
      Vendor_Account__c = v.Id
    );
    insert wo;

    wo.Status__c = 'In Progress';
    Integer before = Limits.getDmlStatements();
    update wo;
    Assert.areEqual(1, Limits.getDmlStatements() - before, 'no Case DML');
    wo.Status__c = 'Completed';
    update wo;

    Assert.isNull(reload(bystander.Id).PMS_Customer_Status__c);
    Assert.areEqual(
      'Completed',
      [SELECT Status__c FROM PMS_Work_Order__c WHERE Id = :wo.Id].Status__c
    );
  }

  @isTest
  static void aBulkInsertOf200WorkOrdersStaysWithinLimits() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    List<Case> cases = new List<Case>();
    for (Integer i = 0; i < 200; i++) {
      cases.add(
        new Case(
          Subject = 'Bulk ' + i,
          Origin = 'Web',
          Status = 'New',
          PMS_Site__c = p.site.Id,
          PMS_Space__c = p.unit.Id
        )
      );
    }
    insert cases;
    List<PMS_Work_Order__c> wos = new List<PMS_Work_Order__c>();
    for (Case c : cases) {
      wos.add(new PMS_Work_Order__c(Case__c = c.Id, Vendor_Account__c = v.Id));
    }

    Test.startTest();
    insert wos;
    Integer insertQueries = Limits.getQueries();
    Integer insertDml = Limits.getDmlStatements();
    for (PMS_Work_Order__c w : wos) {
      w.Status__c = 'In Progress';
    }
    update wos;
    Test.stopTest();

    Assert.isTrue(insertQueries < 50, 'insert queries: ' + insertQueries);
    Assert.isTrue(insertDml < 20, 'insert DML statements: ' + insertDml);
    Assert.areEqual(
      200,
      [
        SELECT COUNT()
        FROM Case
        WHERE Id IN :cases AND PMS_Customer_Status__c = 'Work in progress'
      ]
    );
  }

  @isTest
  static void aBatchWithTwoOpenWorkOrdersOnOneCaseUsesTheMostRecentOne() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    insert new List<PMS_Work_Order__c>{
      new PMS_Work_Order__c(
        Case__c = c.Id,
        Vendor_Account__c = v.Id,
        Status__c = 'Assigned'
      ),
      new PMS_Work_Order__c(
        Case__c = c.Id,
        Vendor_Account__c = v.Id,
        Status__c = 'In Progress'
      )
    };

    // Both are open and written in the same instant, so the tie breaks on Id: the one inserted last.
    Assert.areEqual('Work in progress', reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aCompletedWorkOrderDoesNotOverrideAnOpenOneOnTheSameCase() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c woA = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id,
      Status__c = 'In Progress'
    );
    PMS_Work_Order__c woB = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id,
      Status__c = 'Completed'
    );
    insert new List<PMS_Work_Order__c>{ woA, woB };
    Assert.areEqual('Work in progress', reload(c.Id).PMS_Customer_Status__c);

    woB.Status__c = 'Closed';
    update woB;

    Assert.areEqual('Work in progress', reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aCaseWithOnlyCancelledWorkOrdersShowsUnderReview() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c woA = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    PMS_Work_Order__c woB = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    insert new List<PMS_Work_Order__c>{ woA, woB };

    woA.Status__c = 'Cancelled';
    woB.Status__c = 'Cancelled';
    update new List<PMS_Work_Order__c>{ woA, woB };

    Assert.areEqual('Under review', reload(c.Id).PMS_Customer_Status__c);
  }

  @isTest
  static void aVendorWithNoCaseAccessStillSyncsTheCase() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    PMS_Work_Order__c wo = new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = v.Id
    );
    insert wo;
    User vu = vendorUser();

    System.runAs(vu) {
      if (vu.Profile.Name == 'Minimum Access - Salesforce') {
        Assert.isFalse(
          Schema.SObjectType.Case.isAccessible(),
          'the vendor user has no Case access'
        );
      }
      Test.startTest();
      PMS_Work_Order__c change = new PMS_Work_Order__c(
        Id = wo.Id,
        Status__c = 'Approved'
      );
      update change;
      change.Status__c = 'In Progress';
      update change;
      Test.stopTest();
    }

    Assert.areEqual('Work in progress', reload(c.Id).PMS_Customer_Status__c);
  }

  // ---------------------------------------------------------------- controller

  @isTest
  static void getContextListsOnlyVendorAccounts() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account a = vendor('A Plumbing');
    Account b = new Account(
      Name = 'B Electric',
      PMS_Party_Role__c = 'Owner;Vendor'
    );
    Account owner = new Account(
      Name = 'C Owner Only',
      PMS_Party_Role__c = 'Owner'
    );
    Account plain = new Account(Name = 'D No Role');
    insert new List<Account>{ b, owner, plain };
    Case c = requestCase(p, 'Leaking tap');

    Test.startTest();
    PMS_CaseWorkOrderController.Context ctx = PMS_CaseWorkOrderController.getContext(
      c.Id
    );
    Test.stopTest();

    Assert.areEqual(c.Id, ctx.caseId);
    Assert.areEqual('Leaking tap', ctx.subject);
    Assert.areEqual(c.Description, ctx.description);
    Assert.areEqual(p.site.Id, ctx.siteId);
    Assert.areEqual('Test Building', ctx.siteName);
    Assert.isNotNull(ctx.caseNumber);
    Set<String> values = new Set<String>();
    List<String> labels = new List<String>();
    for (PMS_CaseWorkOrderController.Option o : ctx.vendors) {
      values.add(o.value);
      labels.add(o.label);
    }
    Assert.isTrue(values.contains(a.Id));
    Assert.isTrue(values.contains(b.Id));
    Assert.isFalse(values.contains(owner.Id), 'owner-only is not a vendor');
    Assert.isFalse(values.contains(plain.Id));
    Assert.isFalse(values.contains(p.tenant.Id));
    List<String> sorted = labels.clone();
    sorted.sort();
    Assert.areEqual(sorted, labels, 'vendors are ordered by name');
  }

  @isTest
  static void getContextOfACaseWithoutASiteHasNoSite() {
    Case c = new Case(Subject = 'No site', Origin = 'Web', Status = 'New');
    insert c;

    PMS_CaseWorkOrderController.Context ctx = PMS_CaseWorkOrderController.getContext(
      c.Id
    );

    Assert.isNull(ctx.siteId);
    Assert.isNull(ctx.siteName);
  }

  @isTest
  static void getContextReturnsErrorsAsAuraHandledException() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Case gone = requestCase(p, 'Deleted');
    delete gone;

    try {
      PMS_CaseWorkOrderController.getContext(gone.Id);
      Assert.fail('a missing case must throw');
    } catch (AuraHandledException e) {
      Assert.areEqual(
        'Case not found or you do not have access to it.',
        e.getMessage()
      );
    }
    try {
      PMS_CaseWorkOrderController.getContext(null);
      Assert.fail('a null case must throw');
    } catch (AuraHandledException e) {
      Assert.areEqual(
        'Case not found or you do not have access to it.',
        e.getMessage()
      );
    }
  }

  @isTest
  static void getContextRefusesAUserWithoutAccess() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Case c = requestCase(p, 'Leaking tap');
    Boolean denied = false;
    System.runAs(vendorUser()) {
      try {
        PMS_CaseWorkOrderController.getContext(c.Id);
      } catch (AuraHandledException e) {
        denied = true;
        Assert.isFalse(String.isBlank(e.getMessage()));
      }
    }
    Assert.isTrue(denied, 'USER_MODE must stop a user with no Case/PMS access');
  }

  @isTest
  static void createReturnsTheWorkOrderIdAndErrorsBecomeAuraExceptions() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account v = vendor('Pipe Fixers AB');
    Case c = requestCase(p, 'Leaking tap');
    Case noSite = new Case(Subject = 'No site', Origin = 'Web', Status = 'New');
    insert noSite;
    Account plain = new Account(Name = 'Plain Co');
    insert plain;

    Id woId = PMS_CaseWorkOrderController.create(c.Id, v.Id, 'Safe text');

    Assert.areEqual(
      'Safe text',
      [SELECT Description__c FROM PMS_Work_Order__c WHERE Id = :woId]
      .Description__c
    );
    Assert.areEqual(ARRANGING, reload(c.Id).PMS_Customer_Status__c);
    Map<String, List<Id>> failing = new Map<String, List<Id>>{
      'Add a site to the case before creating a work order.' => new List<Id>{
        noSite.Id,
        v.Id
      },
      'Choose an account that is marked as a vendor.' => new List<Id>{
        requestCase(p, 'Another').Id,
        plain.Id
      },
      'Choose a vendor.' => new List<Id>{ c.Id, null },
      'Choose a case.' => new List<Id>{ null, v.Id }
    };
    for (String expected : failing.keySet()) {
      try {
        PMS_CaseWorkOrderController.create(
          failing.get(expected)[0],
          failing.get(expected)[1],
          WO_DESC
        );
        Assert.fail('expected: ' + expected);
      } catch (AuraHandledException e) {
        Assert.areEqual(expected, e.getMessage());
      }
    }
    try {
      PMS_CaseWorkOrderController.create(c.Id, v.Id, WO_DESC);
      Assert.fail('duplicate must throw');
    } catch (AuraHandledException e) {
      Assert.isTrue(
        e.getMessage().contains('is already open for this case'),
        e.getMessage()
      );
    }
    Assert.areEqual(1, workOrdersOf(c.Id).size());
  }

  // ---------------------------------------------------------------- inactive vendors, priority

  @isTest
  static void anInactiveVendorIsNotListedAndIsRejected() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Account active = vendor('Active Plumbing');
    Account gone = vendor('Gone Plumbing');
    gone.PMS_Vendor_Inactive__c = true;
    update gone;
    Case c = requestCase(p, 'Leaking tap');

    Test.startTest();
    PMS_CaseWorkOrderController.Context ctx = PMS_CaseWorkOrderController.getContext(
      c.Id
    );
    String err = errorOf(c.Id, gone.Id, WO_DESC);
    Test.stopTest();

    Set<String> values = new Set<String>();
    for (PMS_CaseWorkOrderController.Option o : ctx.vendors) {
      values.add(o.value);
    }
    Assert.isTrue(values.contains(active.Id));
    Assert.isFalse(values.contains(gone.Id), 'inactive vendor is hidden');
    Assert.areEqual(
      'That vendor is marked inactive. Choose another vendor.',
      err
    );
    Assert.areEqual(0, workOrdersOf(c.Id).size());
    Assert.isNull(
      errorOf(c.Id, active.Id, WO_DESC),
      'active vendor still works'
    );
  }

  @isTest
  static void workOrderPriorityComesFromTheCaseOtherwiseMediumAndExplicitWins() {
    PMS_TestDataFactory.Property p = PMS_TestDataFactory.property();
    Case high = requestCase(p, 'Leaking tap'); // Priority High
    PMS_Work_Order__c fromCase = new PMS_Work_Order__c(Case__c = high.Id);
    PMS_Work_Order__c noCase = new PMS_Work_Order__c(
      Site__c = p.site.Id,
      Subject__c = 'No case'
    );
    PMS_Work_Order__c explicit = new PMS_Work_Order__c(
      Site__c = p.site.Id,
      Subject__c = 'Explicit',
      Priority__c = 'Urgent'
    );
    insert new List<PMS_Work_Order__c>{ fromCase, noCase, explicit };
    Map<Id, PMS_Work_Order__c> got = new Map<Id, PMS_Work_Order__c>(
      [
        SELECT Id, Priority__c
        FROM PMS_Work_Order__c
        WHERE Id IN :new List<Id>{ fromCase.Id, noCase.Id, explicit.Id }
      ]
    );
    Assert.areEqual('High', got.get(fromCase.Id).Priority__c);
    Assert.areEqual('Medium', got.get(noCase.Id).Priority__c);
    Assert.areEqual('Urgent', got.get(explicit.Id).Priority__c);
  }
}
