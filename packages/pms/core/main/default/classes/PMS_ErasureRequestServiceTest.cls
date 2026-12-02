@isTest
private class PMS_ErasureRequestServiceTest {
  private static PMS_Erasure_Request__c request(Contact c) {
    PMS_Erasure_Request__c r = new PMS_Erasure_Request__c(
      Contact__c = c.Id,
      Status__c = 'Requested',
      Requested_At__c = Datetime.now(),
      Reason__c = 'Please erase'
    );
    insert r;
    return r;
  }

  private static Contact guest() {
    Account a = new Account(Name = 'Guest Acc');
    insert a;
    Contact c = new Contact(
      AccountId = a.Id,
      FirstName = 'Anna',
      LastName = 'Andersson',
      Email = 'anna@example.com'
    );
    insert c;
    return c;
  }

  @isTest
  static void approvalAnonymisesAndRecordsTheResult() {
    Contact c = guest();
    PMS_Erasure_Request__c r = request(c);
    PMS_GuestErasureService.permissionOverride = true;
    PMS_ErasureRequestService.Decision d = PMS_ErasureRequestService.decide(
      r.Id,
      true,
      null
    );
    Assert.isTrue(d.success, d.message);
    PMS_Erasure_Request__c after = [
      SELECT Status__c, Result__c, Decided_By__c, Decided_At__c
      FROM PMS_Erasure_Request__c
      WHERE Id = :r.Id
    ];
    Assert.areEqual('Done', after.Status__c);
    Assert.isNotNull(after.Decided_At__c);
    Assert.areEqual(UserInfo.getUserId(), after.Decided_By__c);
    Contact anon = [
      SELECT LastName, PMS_Anonymised__c
      FROM Contact
      WHERE Id = :c.Id
    ];
    Assert.areEqual(true, anon.PMS_Anonymised__c);
    Assert.areNotEqual('Andersson', anon.LastName);
  }

  @isTest
  static void withoutPermissionNothingIsAnonymisedAndTheReasonIsKept() {
    Contact c = guest();
    PMS_Erasure_Request__c r = request(c);
    PMS_GuestErasureService.permissionOverride = false;
    PMS_ErasureRequestService.Decision d = PMS_ErasureRequestService.decide(
      r.Id,
      true,
      null
    );
    Assert.isFalse(d.success);
    PMS_Erasure_Request__c after = [
      SELECT Status__c, Result__c
      FROM PMS_Erasure_Request__c
      WHERE Id = :r.Id
    ];
    Assert.areEqual(
      'Approved',
      after.Status__c,
      'stays open so staff can retry'
    );
    Assert.isTrue(after.Result__c.contains('permission'));
    Assert.areNotEqual(
      true,
      [SELECT PMS_Anonymised__c FROM Contact WHERE Id = :c.Id].PMS_Anonymised__c
    );
  }

  @isTest
  static void rejectionRecordsTheNoteAndKeepsTheData() {
    Contact c = guest();
    PMS_Erasure_Request__c r = request(c);
    PMS_ErasureRequestService.Decision d = PMS_ErasureRequestService.decide(
      r.Id,
      false,
      'Open invoice'
    );
    Assert.isTrue(d.success);
    Assert.areEqual(
      'Rejected',
      [SELECT Status__c FROM PMS_Erasure_Request__c WHERE Id = :r.Id].Status__c
    );
    Assert.areNotEqual(
      true,
      [SELECT PMS_Anonymised__c FROM Contact WHERE Id = :c.Id].PMS_Anonymised__c
    );
    Assert.isFalse(
      PMS_ErasureRequestService.decide(r.Id, true, null).success,
      'a closed request cannot be decided again'
    );
  }

  @isTest
  static void invocableApproves() {
    Contact c = guest();
    PMS_Erasure_Request__c r = request(c);
    PMS_GuestErasureService.permissionOverride = true;
    PMS_ErasureRequestInvocable.Request q = new PMS_ErasureRequestInvocable.Request();
    q.requestId = r.Id;
    q.approve = true;
    List<PMS_ErasureRequestInvocable.Response> out = PMS_ErasureRequestInvocable.decide(
      new List<PMS_ErasureRequestInvocable.Request>{ q }
    );
    Assert.isTrue(out[0].success, out[0].message);
  }
}
