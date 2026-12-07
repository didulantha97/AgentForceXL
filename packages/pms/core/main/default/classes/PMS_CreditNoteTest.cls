@isTest
private class PMS_CreditNoteTest {
  private static final List<Decimal> PRICES = new List<Decimal>{
    333.33,
    111.11,
    77.77
  };
  private static final List<Decimal> RATES = new List<Decimal>{ 25, 12, 6 };

  /**
   * issue() runs in user mode, so the running (admin) user needs field access to the credit fields, which only
   * the PMS_Core_Admin permission set grants.
   */
  @TestSetup
  static void grantCoreAdmin() {
    Id ps = [SELECT Id FROM PermissionSet WHERE Name = 'PMS_Core_Admin' LIMIT 1]
    .Id;
    insert new PermissionSetAssignment(
      AssigneeId = UserInfo.getUserId(),
      PermissionSetId = ps
    );
  }

  /** An Issued invoice with three Invoiced lines at 25 / 12 / 6 percent VAT. */
  private static PMS_Invoice__c issuedInvoice(Account a) {
    PMS_Invoice__c inv = new PMS_Invoice__c(
      RecordTypeId = PMS_TestDataFactory.rt(
        PMS_Invoice__c.SObjectType,
        'Client_Bill'
      ),
      Account__c = a.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today().addDays(30),
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0,
      Status__c = 'Issued'
    );
    insert inv;
    List<PMS_Charge__c> lines = new List<PMS_Charge__c>();
    for (Integer i = 0; i < PRICES.size(); i++) {
      lines.add(
        new PMS_Charge__c(
          Account__c = a.Id,
          Invoice__c = inv.Id,
          Charge_Type__c = 'Other',
          Description__c = 'Line ' + i,
          Quantity__c = 1,
          Unit_Price__c = PRICES[i],
          Tax_Rate__c = RATES[i],
          Service_Date__c = Date.today(),
          Status__c = 'Invoiced'
        )
      );
    }
    insert lines;
    return reload(inv.Id);
  }

  private static PMS_Invoice__c reload(Id id) {
    return [
      SELECT
        Id,
        Name,
        Status__c,
        Subtotal__c,
        Tax_Total__c,
        Total__c,
        Balance__c,
        Amount_Paid__c,
        Credit_Note_For__c,
        RecordType.DeveloperName
      FROM PMS_Invoice__c
      WHERE Id = :id
    ];
  }

  private static List<PMS_Charge__c> originalLines(Id invoiceId) {
    return [
      SELECT Id, Unit_Price__c, Tax_Rate__c
      FROM PMS_Charge__c
      WHERE Invoice__c = :invoiceId
      ORDER BY Unit_Price__c DESC
    ];
  }

  @isTest
  static void fullCreditOnUnpaidInvoiceAllocatesAndKeepsOriginal() {
    Account a = PMS_TestDataFactory.account('Credit Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Decimal origSub = orig.Subtotal__c;
    Decimal origTax = orig.Tax_Total__c;
    PMS_TestDataFactory.num(522.21, origSub, 'original subtotal');
    PMS_TestDataFactory.num(
      (333.33 * 0.25 +
        111.11 * 0.12 +
        77.77 * 0.06)
        .setScale(2, RoundingMode.HALF_UP),
      origTax,
      'original VAT'
    );

    Test.startTest();
    Id cnId = PMS_CreditNoteService.issue(orig.Id, null, 'Guest complaint');
    Test.stopTest();

    PMS_Invoice__c cn = reload(cnId);
    Assert.areEqual('Credit_Note', cn.RecordType.DeveloperName);
    Assert.areEqual('Issued', cn.Status__c);
    Assert.areEqual(orig.Id, cn.Credit_Note_For__c);
    PMS_TestDataFactory.num(-origSub, cn.Subtotal__c, 'credit subtotal');
    PMS_TestDataFactory.num(-origTax, cn.Tax_Total__c, 'credit VAT');
    List<PMS_Charge__c> lines = [
      SELECT Quantity__c, Unit_Price__c, Tax_Rate__c, Credit_For_Charge__c
      FROM PMS_Charge__c
      WHERE Invoice__c = :cnId
    ];
    Assert.areEqual(3, lines.size());
    Set<Decimal> rates = new Set<Decimal>();
    for (PMS_Charge__c l : lines) {
      Assert.isTrue(l.Unit_Price__c < 0, 'credit lines carry a negative price');
      Assert.areEqual(1, l.Quantity__c);
      Assert.isNotNull(l.Credit_For_Charge__c);
      rates.add(l.Tax_Rate__c);
    }
    Assert.areEqual(new Set<Decimal>{ 25, 12, 6 }, rates);

    PMS_Invoice__c after = reload(orig.Id);
    PMS_TestDataFactory.num(origSub, after.Subtotal__c, 'original untouched');
    PMS_TestDataFactory.num(
      origTax,
      after.Tax_Total__c,
      'original VAT untouched'
    );
    Assert.areNotEqual('Credited', after.Status__c);
    Assert.areEqual(
      'Paid',
      after.Status__c,
      'allocation settles the open balance'
    );
    PMS_TestDataFactory.num(0, after.Balance__c, 'original balance');
    List<PMS_Payment__c> alloc = [
      SELECT Amount__c, Status__c
      FROM PMS_Payment__c
      WHERE Invoice__c = :orig.Id AND Payment_Type__c = 'Credit Allocation'
    ];
    Assert.areEqual(1, alloc.size());
    Assert.areEqual('Succeeded', alloc[0].Status__c);
    PMS_TestDataFactory.num(
      origSub + origTax,
      alloc[0].Amount__c,
      'allocation'
    );
  }

  @isTest
  static void partialCreditRoundsOereOnLastLine() {
    Account a = PMS_TestDataFactory.account('Partial Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Map<Id, Decimal> f = new Map<Id, Decimal>();
    Decimal exactNet = 0;
    Decimal exactTax = 0;
    for (PMS_Charge__c c : originalLines(orig.Id)) {
      f.put(c.Id, 0.3333);
      exactNet += c.Unit_Price__c * 0.3333;
      exactTax += c.Unit_Price__c * 0.3333 * c.Tax_Rate__c / 100;
    }
    Id cnId = PMS_CreditNoteService.issue(orig.Id, f, 'Partial');
    PMS_Invoice__c cn = reload(cnId);
    PMS_TestDataFactory.num(
      -exactNet.setScale(2, RoundingMode.HALF_UP),
      cn.Subtotal__c,
      'credit net equals the proportional original'
    );
    PMS_TestDataFactory.num(
      -exactTax.setScale(2, RoundingMode.HALF_UP),
      cn.Tax_Total__c,
      'credit VAT equals the proportional original'
    );
    Decimal lineSum = 0;
    for (PMS_Charge__c l : [
      SELECT Unit_Price__c
      FROM PMS_Charge__c
      WHERE Invoice__c = :cnId
    ]) {
      lineSum += l.Unit_Price__c;
    }
    PMS_TestDataFactory.num(
      cn.Subtotal__c,
      lineSum,
      'lines add up to the total'
    );
    Assert.areEqual(
      'Partially Paid',
      reload(orig.Id).Status__c,
      'the part not credited stays open'
    );
  }

  @isTest
  static void overCreditIsBlocked() {
    Account a = PMS_TestDataFactory.account('Over Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Map<Id, Decimal> f = new Map<Id, Decimal>();
    for (PMS_Charge__c c : originalLines(orig.Id)) {
      f.put(c.Id, 0.6);
    }
    PMS_CreditNoteService.issue(orig.Id, f, 'First');
    try {
      PMS_CreditNoteService.issue(orig.Id, f, 'Second');
      Assert.fail('A second 60 percent credit must be refused');
    } catch (PMS_CreditNoteService.CreditException e) {
      Assert.isTrue(e.getMessage().contains('more than'), e.getMessage());
    }
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM PMS_Invoice__c WHERE Credit_Note_For__c = :orig.Id]
    );
    try {
      PMS_CreditNoteService.issueAmount(orig.Id, 9999, 'Too much');
      Assert.fail('An amount above the remainder must be refused');
    } catch (PMS_CreditNoteService.CreditException e) {
      Assert.isNotNull(e.getMessage());
    }
  }

  /** A user with no object permissions at all: user mode refuses, system mode (guest/portal path) works. */
  @isTest
  static void systemModeCreditsForACallerWithoutObjectAccess() {
    Account a = PMS_TestDataFactory.account('Guest Credit Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    User u = new User(
      Alias = 'cnguest',
      Email = 'cnguest@example.com',
      EmailEncodingKey = 'UTF-8',
      LastName = 'CnGuest',
      LanguageLocaleKey = 'en_US',
      LocaleSidKey = 'en_US',
      TimeZoneSidKey = 'Europe/Stockholm',
      ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1]
      .Id,
      Username = 'cnguest' + System.currentTimeMillis() + '@example.com.pms'
    );
    insert u;
    Id cnId;
    System.runAs(u) {
      try {
        PMS_CreditNoteService.issue(orig.Id, null, 'user mode');
        Assert.fail('user mode must enforce the caller permissions');
      } catch (Exception e) {
        Assert.isFalse(
          e.getMessage().contains('user mode must'),
          e.getMessage()
        );
      }
      PMS_CreditNoteService.systemMode = true;
      try {
        cnId = PMS_CreditNoteService.issue(orig.Id, null, 'system mode');
      } finally {
        PMS_CreditNoteService.systemMode = false;
      }
    }
    Assert.isNotNull(cnId);
    Assert.areEqual(orig.Id, reload(cnId).Credit_Note_For__c);
  }

  @isTest
  static void paidInvoiceGetsNoAllocation() {
    Account a = PMS_TestDataFactory.account('Paid Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    insert new PMS_Payment__c(
      Invoice__c = orig.Id,
      Account__c = a.Id,
      Amount__c = orig.Total__c,
      Payment_Type__c = 'Payment',
      Status__c = 'Succeeded',
      Method__c = 'Cash',
      Received_Date__c = Date.today()
    );
    Assert.areEqual('Paid', reload(orig.Id).Status__c);
    PMS_CreditNoteService.issue(orig.Id, null, 'Refund of paid invoice');
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Payment__c
        WHERE Invoice__c = :orig.Id AND Payment_Type__c = 'Credit Allocation'
      ]
    );
  }

  @isTest
  static void issueAmountCreditsExactGross() {
    Account a = PMS_TestDataFactory.account('Amount Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Id cnId = PMS_CreditNoteService.issueAmount(orig.Id, 100, 'Date change');
    PMS_Invoice__c cn = reload(cnId);
    PMS_TestDataFactory.num(-100, cn.Total__c, 'credit total incl. VAT');
    Assert.isTrue(cn.Tax_Total__c < 0);
    Assert.areEqual(
      3,
      [SELECT COUNT() FROM PMS_Charge__c WHERE Invoice__c = :cnId]
    );
  }

  @isTest
  static void draftAndPendingAreNotCredited() {
    Account a = PMS_TestDataFactory.account('Draft Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    update new PMS_Invoice__c(Id = orig.Id, Status__c = 'Draft');
    try {
      PMS_CreditNoteService.issue(orig.Id, null, 'x');
      Assert.fail('A Draft invoice is edited, not credited');
    } catch (PMS_CreditNoteService.CreditException e) {
      Assert.isNotNull(e.getMessage());
    }
  }

  @isTest
  static void guardBlocksDirectEditsAndDeletes() {
    Account a = PMS_TestDataFactory.account('Guard Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    PMS_Charge__c line = originalLines(orig.Id)[0];

    try {
      update new PMS_Charge__c(Id = line.Id, Unit_Price__c = 1);
      Assert.fail('Editing an invoiced price must be blocked');
    } catch (DmlException e) {
      Assert.isTrue(e.getMessage().contains('locked'), e.getMessage());
    }
    // An issued subtotal can't change: the edit is ignored (stale copies must still save other fields).
    Decimal subtotalBefore = [
      SELECT Subtotal__c
      FROM PMS_Invoice__c
      WHERE Id = :orig.Id
    ]
    .Subtotal__c;
    update new PMS_Invoice__c(Id = orig.Id, Subtotal__c = 1);
    Assert.areEqual(
      subtotalBefore,
      [SELECT Subtotal__c FROM PMS_Invoice__c WHERE Id = :orig.Id].Subtotal__c,
      'issued subtotal must not change'
    );
    try {
      delete new PMS_Charge__c(Id = line.Id);
      Assert.fail('Deleting an invoiced charge must be blocked');
    } catch (DmlException e) {
      Assert.isTrue(e.getMessage().contains('locked'), e.getMessage());
    }
    try {
      delete new PMS_Invoice__c(Id = orig.Id);
      Assert.fail('Deleting an issued invoice must be blocked');
    } catch (DmlException e) {
      Assert.isTrue(e.getMessage().contains('locked'), e.getMessage());
    }
    // payments and status changes still work
    insert new PMS_Payment__c(
      Invoice__c = orig.Id,
      Account__c = a.Id,
      Amount__c = 10,
      Payment_Type__c = 'Payment',
      Status__c = 'Succeeded',
      Method__c = 'Cash',
      Received_Date__c = Date.today()
    );
    PMS_TestDataFactory.num(10, reload(orig.Id).Amount_Paid__c, 'paid');
    update new PMS_Charge__c(Id = line.Id, Status__c = 'Void');
    // a Draft invoice and a Pending charge stay editable
    PMS_Invoice__c draft = issuedInvoice(a);
    update new PMS_Invoice__c(Id = draft.Id, Status__c = 'Draft');
    PMS_Charge__c dl = originalLines(draft.Id)[0];
    update new PMS_Charge__c(Id = dl.Id, Unit_Price__c = 5);
    PMS_Charge__c pending = new PMS_Charge__c(
      Account__c = a.Id,
      Charge_Type__c = 'Other',
      Quantity__c = 1,
      Unit_Price__c = 50,
      Tax_Rate__c = 25,
      Status__c = 'Pending'
    );
    insert pending;
    update new PMS_Charge__c(Id = pending.Id, Unit_Price__c = 60);
    delete pending;
  }

  @isTest
  static void creditNoteCannotBeEdited() {
    Account a = PMS_TestDataFactory.account('Immutable Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Id cnId = PMS_CreditNoteService.issue(orig.Id, null, 'x');
    try {
      update new PMS_Invoice__c(Id = cnId, Credit_Reason__c = 'changed');
      Assert.fail('A credit note is never edited');
    } catch (DmlException e) {
      Assert.isTrue(e.getMessage().contains('credit note'), e.getMessage());
    }
    try {
      PMS_CreditNoteService.issue(cnId, null, 'credit the credit');
      Assert.fail('A credit note cannot be credited');
    } catch (PMS_CreditNoteService.CreditException e) {
      Assert.isNotNull(e.getMessage());
    }
  }

  @isTest
  static void recalcNeverZeroesIssuedInvoiceAndKeepsCreditNotesIssued() {
    Account a = PMS_TestDataFactory.account('Recalc Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Decimal sub = orig.Subtotal__c;
    Decimal tax = orig.Tax_Total__c;
    Id cnId = PMS_CreditNoteService.issue(orig.Id, null, 'x');
    List<PMS_Charge__c> voids = new List<PMS_Charge__c>();
    for (PMS_Charge__c c : originalLines(orig.Id)) {
      voids.add(new PMS_Charge__c(Id = c.Id, Status__c = 'Void'));
    }
    update voids; // every line gone: the trigger recalculates the invoice
    PMS_BillingService.recalcInvoices(new Set<Id>{ orig.Id, cnId });
    PMS_Invoice__c after = reload(orig.Id);
    PMS_TestDataFactory.num(sub, after.Subtotal__c, 'issued subtotal kept');
    PMS_TestDataFactory.num(tax, after.Tax_Total__c, 'issued VAT kept');
    PMS_Invoice__c cn = reload(cnId);
    Assert.areEqual(
      'Issued',
      cn.Status__c,
      'a credit note never becomes Paid or Overdue'
    );
    PMS_TestDataFactory.num(
      -sub,
      cn.Subtotal__c,
      'credit note recalculated from its lines'
    );
    PMS_TestDataFactory.num(-tax, cn.Tax_Total__c, 'credit VAT kept');
  }

  @isTest
  static void overdueCreditNoteStaysOutOfArrears() {
    Account a = PMS_TestDataFactory.account('Arrears Co');
    PMS_Invoice__c orig = issuedInvoice(a);
    Id cnId = PMS_CreditNoteService.issue(orig.Id, null, 'x');
    PMS_BillingService.recalcInvoices(new Set<Id>{ cnId });
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Invoice__c
        WHERE Id = :cnId AND Balance__c > 0 AND Status__c = 'Overdue'
      ],
      'a credit note has a negative balance and is never Overdue'
    );
  }
}
