/** Guest ID image and signature storage: type sniffing, size caps, link visibility, retention date. */
@isTest
private class PMS_IdDocumentServiceTest {
  private static final String PNG = '89504e470d0a1a0a';
  private static final String PDF = '255044462d312e34';
  private static final String JPG = 'ffd8ffe000104a46';

  private static String b64(String hex, Integer padBytes) {
    return EncodingUtil.base64Encode(
      EncodingUtil.convertFromHex(hex + '00'.repeat(padBytes))
    );
  }

  private static PMS_Booking__c booking() {
    PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(1);
    PMS_Booking__c b = PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(h, Date.today().addDays(3), 2)
    );
    return [
      SELECT Id, Account__c, End__c, Site__r.Time_Zone__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
  }

  private static PMS_Check_In__c checkIn(PMS_Booking__c b) {
    PMS_Check_In__c ci = new PMS_Check_In__c(
      Booking__c = b.Id,
      Account__c = b.Account__c,
      Type__c = 'Hotel Stay',
      Submitted_At__c = Datetime.now(),
      Terms_Accepted__c = true
    );
    insert ci;
    return [SELECT Id, Name FROM PMS_Check_In__c WHERE Id = :ci.Id];
  }

  private static void expectRefused(
    PMS_Check_In__c ci,
    PMS_Booking__c b,
    String name,
    String data,
    String msgPart
  ) {
    try {
      PMS_IdDocumentService.attachId(ci, b, name, data);
      Assert.fail('must refuse ' + name);
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains(msgPart), e.getMessage());
    }
  }

  @isTest
  static void attachIdStoresInternalOnlyLinkAndRetentionDate() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    Test.startTest();
    Id doc = PMS_IdDocumentService.attachId(
      ci,
      b,
      'Passport.JPG',
      'data:image/jpeg;base64,' + b64(JPG, 100)
    );
    Test.stopTest();
    PMS_Check_In__c after = [
      SELECT ID_File_Id__c, ID_Retention_Due__c
      FROM PMS_Check_In__c
      WHERE Id = :ci.Id
    ];
    Assert.areEqual(doc, after.ID_File_Id__c);
    Assert.areEqual(
      PMS_IdRetentionBatch.dueDate(
        b.End__c,
        b.Site__r.Time_Zone__c,
        PMS_IdRetentionBatch.retentionDays()
      ),
      after.ID_Retention_Due__c
    );
    ContentDocumentLink l = [
      SELECT Visibility, ShareType
      FROM ContentDocumentLink
      WHERE LinkedEntityId = :ci.Id AND ContentDocumentId = :doc
    ];
    Assert.areEqual('InternalUsers', l.Visibility);
    Assert.areEqual('V', l.ShareType);
    Assert.areEqual(0, [SELECT COUNT() FROM ContentDistribution]);
  }

  @isTest
  static void pdfAndPngAndJpegExtensionAreAccepted() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    Assert.isNotNull(
      PMS_IdDocumentService.attachId(ci, b, 'id.pdf', b64(PDF, 50))
    );
    Assert.isNotNull(
      PMS_IdDocumentService.attachId(ci, b, 'id.png', b64(PNG, 50))
    );
    Assert.isNotNull(
      PMS_IdDocumentService.attachId(ci, b, 'id.jpeg', b64(JPG, 50)),
      'jpeg extension matches jpg bytes'
    );
  }

  @isTest
  static void missingBookingEndFallsBackToTodayPlusRetention() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    PMS_IdDocumentService.attachId(ci, null, 'id.pdf', b64(PDF, 50));
    Assert.areEqual(
      Date.today().addDays(PMS_IdRetentionBatch.retentionDays()),
      [SELECT ID_Retention_Due__c FROM PMS_Check_In__c WHERE Id = :ci.Id]
      .ID_Retention_Due__c
    );
  }

  @isTest
  static void badNamesTypesAndContentAreRefusedAndNothingIsStored() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    String pdf = b64(PDF, 50);
    expectRefused(ci, b, 'virus.exe', pdf, 'JPG, PNG or PDF');
    expectRefused(ci, b, 'noext', pdf, 'JPG, PNG or PDF');
    expectRefused(ci, b, null, pdf, 'JPG, PNG or PDF');
    expectRefused(ci, b, 'photo.png', pdf, 'does not look like a PNG');
    expectRefused(
      ci,
      b,
      'photo.jpg',
      b64('4d5a9000', 50),
      'does not look like'
    );
    expectRefused(ci, b, 'tiny.png', 'AAAA', 'does not look like');
    expectRefused(ci, b, 'bad.png', '!!!!!!!!!!!!!!!!', 'does not look like');
    expectRefused(ci, b, 'id.pdf', null, 'empty');
    expectRefused(ci, b, 'id.pdf', '   ', 'empty');
    Assert.areEqual(0, [SELECT COUNT() FROM ContentVersion]);
    Assert.isNull(
      [SELECT ID_File_Id__c FROM PMS_Check_In__c WHERE Id = :ci.Id]
      .ID_File_Id__c
    );
  }

  @isTest
  static void oversizedIdIsRefused() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    // PNG header then roughly 1.56 MB of zero bytes, over the 1.5 MB cap
    String big = 'iVBORw0KGgoA' + 'AAAA'.repeat(520000);
    expectRefused(ci, b, 'big.png', big, 'too large');
    // far beyond the cap: refused on string length before decoding
    expectRefused(
      ci,
      b,
      'huge.png',
      'iVBORw0KGgoA' + 'AAAA'.repeat(700000),
      'too large'
    );
    Assert.areEqual(0, [SELECT COUNT() FROM ContentVersion]);
  }

  @isTest
  static void attachSignatureStoresPngLinkedToTheCheckIn() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    Id doc = PMS_IdDocumentService.attachSignature(
      ci,
      'data:image/png;base64,' + b64(PNG, 40)
    );
    Assert.areEqual(
      doc,
      [SELECT Signature_File_Id__c FROM PMS_Check_In__c WHERE Id = :ci.Id]
      .Signature_File_Id__c
    );
    Assert.areEqual(
      'InternalUsers',
      [
        SELECT Visibility
        FROM ContentDocumentLink
        WHERE LinkedEntityId = :ci.Id AND ContentDocumentId = :doc
      ]
      .Visibility
    );
  }

  @isTest
  static void signatureMustBeASmallPng() {
    PMS_Booking__c b = booking();
    PMS_Check_In__c ci = checkIn(b);
    for (String bad : new List<String>{ b64(JPG, 40), b64(PDF, 40), 'AAAA' }) {
      try {
        PMS_IdDocumentService.attachSignature(ci, bad);
        Assert.fail('not a png');
      } catch (PMS_Exception e) {
        Assert.isTrue(e.getMessage().contains('signature could not be read'));
      }
    }
    try {
      PMS_IdDocumentService.attachSignature(
        ci,
        'iVBORw0KGgoA' + 'AAAA'.repeat(120000)
      );
      Assert.fail('over 300 KB');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains('too large'), e.getMessage());
    }
    try {
      PMS_IdDocumentService.attachSignature(ci, '');
      Assert.fail('empty');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains('empty'));
    }
    Assert.areEqual(0, [SELECT COUNT() FROM ContentVersion]);
  }
}
