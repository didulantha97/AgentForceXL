/**
 * Portal service requests: the category on createRequest, and the customer status and scheduled date that
 * getRequests returns (never vendor or cost detail, never another account's requests).
 */
@isTest
private class PMS_PortalRequestTest {
  private static final String ARRANGING = 'We\'re arranging a technician';

  private static User admin() {
    return [
      SELECT Id
      FROM User
      WHERE Username LIKE 'pms.portalreq.admin%'
      LIMIT 1
    ];
  }

  private static User portalUser() {
    return [
      SELECT Id, ContactId, Contact.AccountId
      FROM User
      WHERE Username LIKE 'pms.portalreq.customer%'
      LIMIT 1
    ];
  }

  @TestSetup
  static void setup() {
    UserRole role = new UserRole(
      Name = 'PMS Portal Request Test Role',
      DeveloperName = 'PMS_Portal_Request_Test_Role'
    );
    insert role;
    Profile sysAdmin = [
      SELECT Id
      FROM Profile
      WHERE Name = 'System Administrator'
      LIMIT 1
    ];
    String stamp = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
    User adm = new User(
      ProfileId = sysAdmin.Id,
      UserRoleId = role.Id,
      FirstName = 'Portal',
      LastName = 'ReqAdmin',
      Alias = 'preq',
      Email = 'pms.portalreq.admin@example.com',
      Username = 'pms.portalreq.admin' + stamp + '@example.com',
      TimeZoneSidKey = 'Europe/Stockholm',
      LocaleSidKey = 'sv_SE',
      LanguageLocaleKey = 'en_US',
      EmailEncodingKey = 'UTF-8'
    );
    insert adm;

    Id contactId;
    System.runAs(adm) {
      PMS_ExperienceTestFactory.Property p = PMS_ExperienceTestFactory.property();
      Account other = PMS_ExperienceTestFactory.account('Other Tenant AB');
      Contact c = PMS_ExperienceTestFactory.contact(p.tenant.Id, 'Reqtenant');
      contactId = c.Id;
      insert new Case(
        Subject = 'Other tenant case',
        AccountId = other.Id,
        PMS_Site__c = p.site.Id,
        PMS_Space__c = p.unit.Id,
        Status = 'New',
        Origin = 'Phone'
      );
    }
    // Separate runAs block: the portal user (a setup object) can't share a DML context with the data above.
    System.runAs(adm) {
      List<Profile> portalProfiles = [
        SELECT Id
        FROM Profile
        WHERE Name = 'PMS Customer Portal User'
        LIMIT 1
      ];
      if (portalProfiles.isEmpty()) {
        portalProfiles = [
          SELECT Id
          FROM Profile
          WHERE UserLicense.Name = 'Customer Community Plus'
          LIMIT 1
        ];
      }
      insert new User(
        ProfileId = portalProfiles[0].Id,
        ContactId = contactId,
        FirstName = 'Rae',
        LastName = 'Reqtenant',
        Alias = 'rqtn',
        Email = 'reqtenant@example.com',
        Username = 'pms.portalreq.customer' + stamp + '@example.com',
        TimeZoneSidKey = 'Europe/Stockholm',
        LocaleSidKey = 'sv_SE',
        LanguageLocaleKey = 'en_US',
        EmailEncodingKey = 'UTF-8'
      );
    }
  }

  private static Case caseFor(Id accountId, String subject) {
    PMS_Site__c site = [SELECT Id FROM PMS_Site__c LIMIT 1];
    Case c = new Case(
      Subject = subject,
      AccountId = accountId,
      PMS_Site__c = site.Id,
      Status = 'New',
      Origin = 'Phone'
    );
    insert c;
    return c;
  }

  private static PMS_Work_Order__c workOrder(
    Case c,
    Account vendor,
    String status,
    Date scheduled
  ) {
    return new PMS_Work_Order__c(
      Case__c = c.Id,
      Vendor_Account__c = vendor.Id,
      Status__c = status,
      Scheduled_Date__c = scheduled,
      Not_To_Exceed__c = 777.77,
      Vendor_Notes__c = 'SECRET vendor note'
    );
  }

  private static String categoryOf(String subject) {
    return [
      SELECT PMS_Request_Category__c
      FROM Case
      WHERE Subject = :subject
    ]
    .PMS_Request_Category__c;
  }

  // ---------------------------------------------------------------- category

  @isTest
  static void aValidCategoryIsSaved() {
    User u = portalUser();
    System.runAs(u) {
      Test.startTest();
      PMS_PortalController.createRequest(
        'Heater broken',
        null,
        null,
        false,
        'Maintenance'
      );
      PMS_PortalController.createRequest(
        'Wrong invoice',
        null,
        null,
        false,
        'Billing'
      );
      PMS_PortalController.createRequest(
        'Opening hours',
        null,
        null,
        false,
        'General'
      );
      PMS_PortalController.createRequest(
        'Padded',
        null,
        null,
        false,
        '  Billing '
      );
      Test.stopTest();
    }
    Assert.areEqual('Maintenance', categoryOf('Heater broken'));
    Assert.areEqual('Billing', categoryOf('Wrong invoice'));
    Assert.areEqual('General', categoryOf('Opening hours'));
    Assert.areEqual(
      'Billing',
      categoryOf('Padded'),
      'surrounding spaces are trimmed'
    );
  }

  @isTest
  static void aBlankCategoryBecomesGeneral() {
    User u = portalUser();
    System.runAs(u) {
      PMS_PortalController.createRequest(
        'Null category',
        null,
        null,
        false,
        null
      );
      PMS_PortalController.createRequest(
        'Empty category',
        null,
        null,
        false,
        ''
      );
      PMS_PortalController.createRequest(
        'Spaces category',
        null,
        null,
        false,
        '   '
      );
    }
    Assert.areEqual('General', categoryOf('Null category'));
    Assert.areEqual('General', categoryOf('Empty category'));
    Assert.areEqual('General', categoryOf('Spaces category'));
  }

  @isTest
  static void anInvalidCategoryIsRejectedAndNothingIsSaved() {
    User u = portalUser();
    System.runAs(u) {
      for (
        String bad : new List<String>{
          'Bogus',
          'maintenance',
          'Maintenance;Billing',
          'Urgent'
        }
      ) {
        try {
          PMS_PortalController.createRequest(
            'Bad ' + bad,
            null,
            null,
            false,
            bad
          );
          Assert.fail('category "' + bad + '" should be rejected');
        } catch (AuraHandledException e) {
          Assert.areEqual(
            'Choose a valid request category.',
            e.getMessage(),
            bad
          );
        }
      }
    }
    Assert.areEqual(0, [SELECT COUNT() FROM Case WHERE Subject LIKE 'Bad %']);
  }

  // ---------------------------------------------------------------- getRequests

  @isTest
  static void getRequestsReturnsCustomerStatusAndTheEarliestOpenScheduledDate() {
    User u = portalUser();
    Id mine = u.Contact.AccountId;
    Account vendor;
    Case withDates;
    Case onlyClosedOrUndated;
    Case noWorkOrder;
    Date today = Date.today(); // read once: the portal user's time zone can differ
    System.runAs(admin()) {
      vendor = new Account(
        Name = 'Pipe Fixers AB',
        PMS_Party_Role__c = 'Vendor'
      );
      insert vendor;
      withDates = caseFor(mine, 'Has dates');
      onlyClosedOrUndated = caseFor(mine, 'No usable dates');
      noWorkOrder = caseFor(mine, 'No work order');
      insert new List<PMS_Work_Order__c>{
        workOrder(withDates, vendor, 'Approved', today.addDays(10)),
        workOrder(withDates, vendor, 'Approved', today.addDays(3)),
        workOrder(withDates, vendor, 'Completed', today.addDays(1)),
        workOrder(withDates, vendor, 'Cancelled', today.addDays(2)),
        workOrder(withDates, vendor, 'Closed', today.addDays(-5)),
        workOrder(withDates, vendor, 'Assigned', null),
        workOrder(onlyClosedOrUndated, vendor, 'Completed', today.addDays(4)),
        workOrder(onlyClosedOrUndated, vendor, 'In Progress', null)
      };
      update new List<Case>{
        new Case(Id = withDates.Id, PMS_Customer_Status__c = 'Scheduled'),
        new Case(
          Id = onlyClosedOrUndated.Id,
          PMS_Customer_Status__c = 'Work in progress'
        ),
        new Case(Id = noWorkOrder.Id, PMS_Customer_Status__c = '')
      };
    }

    Map<String, PMS_PortalController.RequestRow> bySubject = new Map<String, PMS_PortalController.RequestRow>();
    System.runAs(u) {
      Test.startTest();
      for (
        PMS_PortalController.RequestRow r : PMS_PortalController.getRequests()
      ) {
        bySubject.put(r.subject, r);
      }
      Test.stopTest();
    }

    Assert.areEqual(3, bySubject.size(), 'own three requests only');
    PMS_PortalController.RequestRow a = bySubject.get('Has dates');
    Assert.areEqual('Scheduled', a.customerStatus);
    Assert.areEqual(
      today.addDays(3),
      a.scheduledDate,
      'earliest open dated work order'
    );
    PMS_PortalController.RequestRow b = bySubject.get('No usable dates');
    Assert.areEqual('Work in progress', b.customerStatus);
    Assert.isNull(
      b.scheduledDate,
      'completed or undated work orders are ignored'
    );
    PMS_PortalController.RequestRow c = bySubject.get('No work order');
    Assert.isNull(
      c.customerStatus,
      'a blank status comes back as null so the UI falls back to the Case status'
    );
    Assert.isNull(c.scheduledDate);
    Assert.areEqual('New', c.status);
    Assert.isTrue(c.isOpen);
  }

  @isTest
  static void aWorkOrderInsertedThroughTheServiceShowsArrangingToTheCustomer() {
    User u = portalUser();
    System.runAs(admin()) {
      Account vendor = new Account(
        Name = 'Pipe Fixers AB',
        PMS_Party_Role__c = 'Vendor'
      );
      insert vendor;
      Case c = caseFor(u.Contact.AccountId, 'Sync check');
      insert workOrder(c, vendor, 'Assigned', null);
    }
    System.runAs(u) {
      List<PMS_PortalController.RequestRow> rows = PMS_PortalController.getRequests();
      Assert.areEqual(1, rows.size());
      Assert.areEqual(ARRANGING, rows[0].customerStatus);
    }
  }

  @isTest
  static void getRequestsNeverLeaksAnotherAccountsRequests() {
    User u = portalUser();
    Date today = Date.today();
    Account other = [SELECT Id FROM Account WHERE Name = 'Other Tenant AB'];
    System.runAs(admin()) {
      Account vendor = new Account(
        Name = 'Pipe Fixers AB',
        PMS_Party_Role__c = 'Vendor'
      );
      insert vendor;
      Case theirs = [SELECT Id FROM Case WHERE Subject = 'Other tenant case'];
      insert workOrder(theirs, vendor, 'Approved', today.addDays(2));
      update new Case(Id = theirs.Id, PMS_Customer_Status__c = 'Scheduled');
      Case mine = caseFor(u.Contact.AccountId, 'My case');
      insert workOrder(mine, vendor, 'Approved', today.addDays(9));
    }

    System.runAs(u) {
      List<PMS_PortalController.RequestRow> rows = PMS_PortalController.getRequests();
      Assert.areEqual(1, rows.size());
      Assert.areEqual('My case', rows[0].subject);
      Assert.areEqual(
        today.addDays(9),
        rows[0].scheduledDate,
        'the other account\'s date is not mixed in'
      );
    }
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM Case WHERE AccountId = :other.Id],
      'the other account\'s case still exists'
    );
  }

  @isTest
  static void getRequestsNeverIncludesVendorOrCostFields() {
    User u = portalUser();
    System.runAs(admin()) {
      Account vendor = new Account(
        Name = 'Pipe Fixers AB',
        PMS_Party_Role__c = 'Vendor'
      );
      insert vendor;
      Case c = caseFor(u.Contact.AccountId, 'Leak check');
      insert workOrder(c, vendor, 'Approved', Date.today().addDays(5));
    }

    String body;
    System.runAs(u) {
      body = JSON.serialize(PMS_PortalController.getRequests());
    }

    Set<String> allowed = new Set<String>{
      'id',
      'caseNumber',
      'subject',
      'status',
      'createdDate',
      'siteName',
      'spaceName',
      'isOpen',
      'customerStatus',
      'scheduledDate'
    };
    List<Object> rows = (List<Object>) JSON.deserializeUntyped(body);
    Assert.areEqual(1, rows.size());
    for (Object row : rows) {
      for (String key : ((Map<String, Object>) row).keySet()) {
        Assert.isTrue(
          allowed.contains(key),
          'unexpected field in the portal response: ' + key
        );
      }
    }
    Assert.isFalse(body.contains('Pipe Fixers'), 'vendor name must not leak');
    Assert.isFalse(body.contains('777.77'), 'cost must not leak');
    Assert.isFalse(body.contains('SECRET'), 'vendor notes must not leak');
    Assert.isFalse(body.contains('WO-'), 'work order number must not leak');
  }
}
