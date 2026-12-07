@isTest
private class PMS_IdRetentionBatchTest {
  private static Id file(String title) {
    ContentVersion v = new ContentVersion(
      Title = title,
      PathOnClient = title + '.png',
      VersionData = Blob.valueOf('x')
    );
    insert v;
    return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :v.Id]
    .ContentDocumentId;
  }

  private static PMS_Check_In__c checkIn(PMS_Booking__c b, Id docId) {
    PMS_Check_In__c ci = new PMS_Check_In__c(
      Booking__c = b.Id,
      Account__c = b.Account__c,
      Type__c = 'Hotel Stay',
      Full_Name__c = 'Guest',
      Submitted_At__c = Datetime.now(),
      ID_File_Id__c = docId,
      ID_Retention_Due__c = Date.today().addDays(-1)
    );
    insert ci;
    return ci;
  }

  private static PMS_Booking__c endedStay(
    PMS_TestDataFactory.Hotel h,
    Integer endedDaysAgo
  ) {
    PMS_Booking__c b = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(h, PMS_TestDataFactory.futureMonday(), 1)
    );
    Datetime endAt = Datetime.now().addDays(-endedDaysAgo);
    update new PMS_Booking__c(
      Id = b.Id,
      Start__c = endAt.addDays(-2),
      End__c = endAt
    );
    return b;
  }

  @isTest
  static void deletesImagesAfterCheckOutPlusRetentionDaysAndClearsField() {
    PMS_Settings__c s = PMS_Settings__c.getOrgDefaults();
    s.ID_Retention_Days__c = 30;
    upsert s;
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(3);
    PMS_Booking__c old = endedStay(h, 45); // 45 days ago: due
    PMS_Booking__c recent = endedStay(h, 5); // due in 25 days
    Id docOld = file('id-old');
    Id docRecent = file('id-recent');
    PMS_Check_In__c ciOld = checkIn(old, docOld);
    PMS_Check_In__c ciRecent = checkIn(recent, docRecent); // stored due date is wrong (yesterday): batch re-derives

    Test.startTest();
    Database.executeBatch(
      new PMS_IdRetentionBatch(),
      PMS_IdRetentionBatch.SCOPE_SIZE
    );
    Test.stopTest();

    Assert.areEqual(
      0,
      [SELECT COUNT() FROM ContentDocument WHERE Id = :docOld],
      'due image deleted'
    );
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM ContentDocument WHERE Id = :docRecent],
      'recent stay keeps its image'
    );
    Assert.isNull(
      [SELECT ID_File_Id__c FROM PMS_Check_In__c WHERE Id = :ciOld.Id]
      .ID_File_Id__c
    );
    PMS_Check_In__c kept = [
      SELECT ID_File_Id__c, ID_Retention_Due__c
      FROM PMS_Check_In__c
      WHERE Id = :ciRecent.Id
    ];
    Assert.isNotNull(kept.ID_File_Id__c);
    Assert.isTrue(
      kept.ID_Retention_Due__c > Date.today(),
      'due date corrected to check-out + 30 days'
    );
  }

  @isTest
  static void alreadyDeletedDocumentJustClearsTheField() {
    PMS_TestDataFactory.Hotel h = PMS_TestDataFactory.hotel(1);
    PMS_Booking__c b = endedStay(h, 90);
    Id doc = file('id-gone');
    PMS_Check_In__c ci = checkIn(b, doc);
    delete [SELECT Id FROM ContentDocument WHERE Id = :doc];
    Test.startTest();
    Database.executeBatch(
      new PMS_IdRetentionBatch(),
      PMS_IdRetentionBatch.SCOPE_SIZE
    );
    Test.stopTest();
    Assert.isNull(
      [SELECT ID_File_Id__c FROM PMS_Check_In__c WHERE Id = :ci.Id]
      .ID_File_Id__c
    );
  }

  @isTest
  static void dueDateUsesSiteTimeZoneAndSettingsDefault() {
    Assert.areEqual(30, PMS_IdRetentionBatch.retentionDays());
    PMS_Settings__c s = PMS_Settings__c.getOrgDefaults();
    s.ID_Retention_Days__c = 7;
    upsert s;
    Assert.areEqual(7, PMS_IdRetentionBatch.retentionDays());
    Datetime co = Datetime.newInstanceGmt(2027, 3, 10, 23, 30, 0); // already the 11th in Stockholm
    Assert.areEqual(
      Date.newInstance(2027, 3, 18),
      PMS_IdRetentionBatch.dueDate(co, 'Europe/Stockholm', 7)
    );
    Assert.isNull(PMS_IdRetentionBatch.dueDate(null, null, 7));
  }
}
