@isTest
private class PMS_PortalPaymentsControllerTest {
  private static PMS_Payment__c pay(
    Id acct,
    Id inv,
    String type,
    String status,
    Decimal amount
  ) {
    return new PMS_Payment__c(
      Account__c = acct,
      Invoice__c = inv,
      Payment_Type__c = type,
      Status__c = status,
      Amount__c = amount,
      Method__c = 'Card',
      Received_Date__c = Date.today(),
      Payment_Intent__c = 'pi_secret_123'
    );
  }

  @isTest
  static void returnsOnlyOwnCustomerSafeRows() {
    PMS_ExperienceTestFactory.Property p = PMS_ExperienceTestFactory.property();
    Account other = PMS_ExperienceTestFactory.account('Other Payer AB');
    PMS_Invoice__c inv = new PMS_Invoice__c(
      Account__c = p.tenant.Id,
      Status__c = 'Issued',
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today().addDays(10),
      Currency_Code__c = 'SEK'
    );
    insert inv;
    insert new List<PMS_Payment__c>{
      pay(p.tenant.Id, inv.Id, 'Payment', 'Succeeded', 100),
      pay(p.tenant.Id, inv.Id, 'Payment', 'Pending', 50),
      pay(p.tenant.Id, inv.Id, 'Refund', 'Succeeded', 30),
      pay(p.tenant.Id, inv.Id, 'Refund Due', 'Pending', 20),
      pay(p.tenant.Id, inv.Id, 'Credit Allocation', 'Succeeded', 10),
      pay(p.tenant.Id, null, 'Deposit', 'Succeeded', 500),
      pay(p.tenant.Id, inv.Id, 'Payment', 'Failed', 70),
      pay(p.tenant.Id, null, 'Owner Payout', 'Succeeded', 80),
      pay(other.Id, null, 'Payment', 'Succeeded', 999)
    };
    PMS_PortalContext.testAccountId = p.tenant.Id;
    Test.startTest();
    List<PMS_PortalPaymentsController.PaymentRow> rows = PMS_PortalPaymentsController.getMyPayments();
    Test.stopTest();

    Assert.areEqual(
      6,
      rows.size(),
      'failed, payouts and other accounts are hidden'
    );
    Map<String, Integer> byState = new Map<String, Integer>();
    for (PMS_PortalPaymentsController.PaymentRow r : rows) {
      byState.put(
        r.kind + '/' + r.state,
        byState.containsKey(r.kind + '/' + r.state)
          ? byState.get(r.kind + '/' + r.state) + 1
          : 1
      );
      Assert.isTrue(r.amount > 0, 'amounts are positive');
      Assert.isNotNull(r.paymentDate);
    }
    Assert.areEqual(1, byState.get('Payment/Paid'));
    Assert.areEqual(1, byState.get('Payment/Pending'));
    Assert.areEqual(1, byState.get('Refund/Refunded'));
    Assert.areEqual(1, byState.get('Refund/Refund Due'));
    Assert.areEqual(1, byState.get('Credit/Credit'));
    Assert.areEqual(1, byState.get('Deposit/Paid'));
    for (PMS_PortalPaymentsController.PaymentRow r : rows) {
      if (r.invoiceName != null) {
        Assert.areEqual('SEK', r.currencyCode);
      }
    }
    Assert.isFalse(
      JSON.serialize(rows).contains('pi_secret_123'),
      'no gateway reference leaves the controller'
    );
  }

  @isTest
  static void refundedPaymentAndPendingRefund() {
    PMS_ExperienceTestFactory.Property p = PMS_ExperienceTestFactory.property();
    insert new List<PMS_Payment__c>{
      pay(p.tenant.Id, null, 'Payment', 'Refunded', 100),
      pay(p.tenant.Id, null, 'Deposit Return', 'Pending', 40)
    };
    PMS_PortalContext.testAccountId = p.tenant.Id;
    List<PMS_PortalPaymentsController.PaymentRow> rows = PMS_PortalPaymentsController.getMyPayments();
    Assert.areEqual(2, rows.size());
    Set<String> states = new Set<String>();
    for (PMS_PortalPaymentsController.PaymentRow r : rows) {
      states.add(r.state);
      Assert.areEqual(UserInfo.getDefaultCurrency(), r.currencyCode);
    }
    Assert.isTrue(states.contains('Refunded'));
    Assert.isTrue(states.contains('Pending'));
  }

  @isTest
  static void userWithoutPortalAccountGetsFriendlyError() {
    PMS_PortalContext.testAccountId = null;
    try {
      PMS_PortalPaymentsController.getMyPayments();
      Assert.fail('a staff user has no portal account');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('portal'));
    }
  }
}
