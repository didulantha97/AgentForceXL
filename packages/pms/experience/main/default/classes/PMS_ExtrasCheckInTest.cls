@isTest
private class PMS_ExtrasCheckInTest {
  private static PMS_ExperienceTestFactory.Hotel h;

  private static PMS_Booking__c stay(Integer startInDays, Integer nights) {
    if (h == null) {
      h = PMS_ExperienceTestFactory.hotel(4);
    }
    return PMS_BookingService.createBooking(
      PMS_ExperienceTestFactory.hotelRequest(
        h,
        Date.today().addDays(startInDays),
        nights
      )
    );
  }

  private static PMS_Extra__c extra(String name, String basis, Decimal price) {
    PMS_Extra__c x = new PMS_Extra__c(
      Name = name,
      Site__c = h.site.Id,
      Pricing_Basis__c = basis,
      Unit_Price__c = price,
      Tax_Rate__c = 25,
      Active__c = true,
      Bookable_At__c = 'Both'
    );
    insert x;
    return x;
  }

  private static String sel(Id extraId, Integer qty) {
    return JSON.serialize(
      new List<Map<String, Object>>{
        new Map<String, Object>{ 'extraId' => extraId, 'qty' => qty }
      }
    );
  }

  private static String b64(String hex, Integer padBytes) {
    return EncodingUtil.base64Encode(
      EncodingUtil.convertFromHex(hex + '00'.repeat(padBytes))
    );
  }

  private static void eq(Decimal expected, Decimal actual) {
    Assert.isTrue(
      expected == actual,
      'expected ' + expected + ' but got ' + actual
    );
  }

  private static final String PNG = '89504e470d0a1a0a';
  private static final String PDF = '255044462d312e34';
  private static final String JPG = 'ffd8ffe000104a46';

  private static String form(Map<String, Object> extra) {
    Map<String, Object> m = new Map<String, Object>{
      'fullName' => 'Ada Guest',
      'arrivalTime' => '16:00',
      'guests' => 2,
      'terms' => true
    };
    m.putAll(extra);
    return JSON.serialize(m);
  }

  private static String errorOf(System.Callable c) {
    // An uncaught Aura exception rolls the whole request back in production; a test that catches it
    // stays in one transaction, so roll back to the savepoint to model the same thing.
    Savepoint sp = Database.setSavepoint();
    try {
      c.call('run', null);
    } catch (Exception e) {
      Database.rollback(sp);
      return e.getMessage();
    }
    return null;
  }

  private class PortalSubmit implements System.Callable {
    Id bookingId;
    String json;
    PortalSubmit(Id b, String j) {
      bookingId = b;
      json = j;
    }
    public Object call(String a, Map<String, Object> m) {
      return PMS_PortalCheckInController.submitCheckIn(bookingId, json);
    }
  }

  // ------------------------------------------------------------------ extras: portal

  @isTest
  static void portalGuestAddsAndRemovesExtrasOnOwnBookingOnly() {
    PMS_Booking__c mine = stay(30, 2);
    Account otherAcct = PMS_ExperienceTestFactory.account('Other Co');
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100);
    PMS_PortalContext.testAccountId = h.guestAccount.Id;

    List<PMS_ExtraRows.BookingExtras> list1 = PMS_PortalExtrasController.getMyExtras(
      'portal'
    );
    Assert.areEqual(1, list1.size());
    Assert.areEqual(1, list1[0].offers.size());
    eq(125, list1[0].offers[0].unitGross); // 100 + 25%

    PMS_ExtraRows.BookingExtras v = PMS_PortalExtrasController.addExtras(
      mine.Id,
      sel(x.Id, 1),
      'portal'
    );
    Assert.areEqual(1, v.offers[0].qtyOnBooking);
    eq(125, v.addedGross);
    PMS_Charge__c c = [
      SELECT Source__c, Status__c
      FROM PMS_Charge__c
      WHERE Booking__c = :mine.Id AND Extra__c = :x.Id
    ];
    Assert.areEqual('Portal', c.Source__c);
    Assert.areEqual('Pending', c.Status__c);

    v = PMS_PortalExtrasController.removeExtra(mine.Id, x.Id, 'portal');
    Assert.areEqual(0, v.offers[0].qtyOnBooking);

    // IDOR: another customer's session cannot read, add or remove on this booking
    PMS_PortalContext.testAccountId = otherAcct.Id;
    for (Integer i = 0; i < 3; i++) {
      try {
        if (i == 0) {
          PMS_PortalExtrasController.getBookingExtras(mine.Id, 'portal');
        } else if (i == 1) {
          PMS_PortalExtrasController.addExtras(mine.Id, sel(x.Id, 1), 'portal');
        } else {
          PMS_PortalExtrasController.removeExtra(mine.Id, x.Id, 'portal');
        }
        Assert.fail('another account must be refused');
      } catch (AuraHandledException e) {
        Assert.areEqual('Booking not found.', e.getMessage());
      }
    }
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE
          Booking__c = :mine.Id
          AND Extra__c = :x.Id
          AND Status__c != 'Void'
          AND Source__c = 'Portal'
      ]
    );
  }

  @isTest
  static void clientCannotChoosePriceOrSlipInOtherSitesExtra() {
    PMS_Booking__c mine = stay(30, 1);
    PMS_Site__c other = h.site.clone(false, true, false, false);
    other.Name = 'Other';
    insert other;
    PMS_Extra__c foreign = new PMS_Extra__c(
      Name = 'Foreign',
      Site__c = other.Id,
      Pricing_Basis__c = 'Per Stay',
      Unit_Price__c = 1,
      Active__c = true,
      Bookable_At__c = 'Both'
    );
    insert foreign;
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100);
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    // a "price" field in the JSON is ignored: the charge uses the extra's price
    PMS_PortalExtrasController.addExtras(
      mine.Id,
      '[{"extraId":"' + x.Id + '","qty":1,"price":0.01,"unitPrice":0}]',
      'portal'
    );
    Assert.areEqual(
      100,
      [SELECT Unit_Price__c FROM PMS_Charge__c WHERE Extra__c = :x.Id]
      .Unit_Price__c
    );
    try {
      PMS_PortalExtrasController.addExtras(
        mine.Id,
        sel(foreign.Id, 1),
        'portal'
      );
      Assert.fail('other site\'s extra');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('not available'), e.getMessage());
    }
    try {
      PMS_PortalExtrasController.addExtras(mine.Id, 'not json', 'portal');
      Assert.fail('garbage');
    } catch (AuraHandledException e) {
      Assert.isNotNull(e.getMessage());
    }
  }

  // ------------------------------------------------------------------ extras: guest link and booking site

  @isTest
  static void guestLinkNeedsTheKeyForExtras() {
    PMS_Booking__c b = stay(3, 2);
    String key = PMS_CheckInService.newKey();
    update new PMS_Booking__c(Id = b.Id, Check_In_Key__c = key);
    PMS_Extra__c x = extra('Breakfast', 'Per Person Per Night', 10);
    x.Bookable_At__c = 'Check-in';
    update x;
    PMS_ExtraRows.BookingExtras v = PMS_GuestCheckInController.addExtras(
      b.Id,
      key,
      sel(x.Id, 2)
    );
    Assert.areEqual(2, v.offers[0].qtyOnBooking);
    Assert.areEqual(
      'Check-in',
      [SELECT Source__c FROM PMS_Charge__c WHERE Extra__c = :x.Id LIMIT 1]
      .Source__c
    );
    String wrong = key.replace(key.left(1), key.left(1) == 'a' ? 'b' : 'a');
    for (Integer i = 0; i < 3; i++) {
      try {
        if (i == 0) {
          PMS_GuestCheckInController.getExtras(b.Id, wrong);
        } else if (i == 1) {
          PMS_GuestCheckInController.addExtras(b.Id, wrong, sel(x.Id, 1));
        } else {
          PMS_GuestCheckInController.removeExtra(b.Id, wrong, x.Id);
        }
        Assert.fail('wrong key');
      } catch (AuraHandledException e) {
        Assert.isTrue(e.getMessage().contains('not valid'), e.getMessage());
      }
    }
    // booking-only extras are not offered at check-in
    PMS_Extra__c bookingOnly = extra('Welcome pack', 'Per Stay', 5);
    bookingOnly.Bookable_At__c = 'Booking';
    update bookingOnly;
    for (
      PMS_ExtraRows.OfferRow o : PMS_GuestCheckInController.getExtras(b.Id, key)
        .offers
    ) {
      Assert.areNotEqual('Welcome pack', o.name);
    }
  }

  @isTest
  static void bookingSiteExtrasJoinTheStripeInvoiceAndRetryDoesNotDoubleCharge() {
    PMS_Booking__c b = stay(30, 2);
    String key = PMS_CheckInService.newKey();
    update new PMS_Booking__c(
      Id = b.Id,
      Channel__c = PMS_WebBookingHold.CHANNEL,
      Status__c = 'Tentative',
      Web_Access_Key__c = key
    );
    PMS_Invoice__c inv = PMS_WebBookingHold.invoiceHotelStay(b.Id);
    Decimal before = [SELECT Balance__c FROM PMS_Invoice__c WHERE Id = :inv.Id]
    .Balance__c;
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100);
    PMS_Extra__c later = extra('Minibar', 'Per Stay', 40);
    later.Pay_At_Property__c = true;
    update later;

    Assert.areEqual(
      2,
      PMS_PublicBookingController.getExtras(b.Id, key).offers.size()
    );
    String both = JSON.serialize(
      new List<Map<String, Object>>{
        new Map<String, Object>{ 'extraId' => x.Id, 'qty' => 1 },
        new Map<String, Object>{ 'extraId' => later.Id, 'qty' => 1 }
      }
    );
    PMS_ExtraRows.BookingExtras v = PMS_PublicBookingController.addExtras(
      b.Id,
      key,
      both
    );
    Assert.isTrue(v.addedToInvoice);
    eq(125, v.addedOnline);
    Decimal after = [SELECT Balance__c FROM PMS_Invoice__c WHERE Id = :inv.Id]
    .Balance__c;
    eq(before + 125, after);
    // retry (lost response): nothing more is added
    v = PMS_PublicBookingController.addExtras(b.Id, key, both);
    Assert.isTrue(v.alreadyAdded);
    eq(
      after,
      [SELECT Balance__c FROM PMS_Invoice__c WHERE Id = :inv.Id].Balance__c
    );
    Assert.areEqual(
      2,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Booking__c = :b.Id AND Extra__c != NULL
      ]
    );
    // wrong key
    try {
      PMS_PublicBookingController.addExtras(b.Id, key.reverse(), both);
      Assert.fail('wrong key');
    } catch (AuraHandledException e) {
      Assert.isTrue(
        e.getMessage().contains('expired or was not found'),
        e.getMessage()
      );
    }
  }

  // ------------------------------------------------------------------ online check-in

  private static PMS_Booking__c readyStay() {
    PMS_Booking__c b = stay(2, 3);
    update new PMS_Booking__c(
      Id = b.Id,
      Check_In_Key__c = PMS_CheckInService.newKey()
    );
    return b;
  }

  @isTest
  static void portalCheckInStoresSignatureIdAndRetentionDate() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    String terms = PMS_CheckInService.termsVersion();
    PMS_PortalCheckInController.submitCheckIn(
      b.Id,
      form(
        new Map<String, Object>{
          'signatureTyped' => 'Ada Guest',
          'signatureConsent' => true,
          'termsVersion' => terms,
          'signaturePng' => 'data:image/png;base64,' + b64(PNG, 40),
          'idFileName' => 'passport.JPG',
          'idFileBase64' => b64(JPG, 200),
          'requireId' => true,
          'requireSignature' => true
        }
      )
    );
    PMS_Check_In__c ci = [
      SELECT
        Signature_Typed__c,
        Signed_At__c,
        Signed_Terms_Version__c,
        ID_File_Id__c,
        ID_Retention_Due__c,
        Signature_File_Id__c,
        Submitted_Via__c
      FROM PMS_Check_In__c
      WHERE Booking__c = :b.Id
    ];
    Assert.areEqual('Ada Guest', ci.Signature_Typed__c);
    Assert.isNotNull(ci.Signed_At__c);
    Assert.areEqual(terms, ci.Signed_Terms_Version__c);
    Assert.areEqual('Customer Portal', ci.Submitted_Via__c);
    Assert.isNotNull(ci.ID_File_Id__c);
    Assert.isNotNull(ci.Signature_File_Id__c);
    PMS_Booking__c bk = [
      SELECT End__c, Site__r.Time_Zone__c, Online_Check_In__c
      FROM PMS_Booking__c
      WHERE Id = :b.Id
    ];
    Assert.isTrue(bk.Online_Check_In__c);
    Assert.areEqual(
      PMS_DateUtil.toLocalDate(bk.End__c, bk.Site__r.Time_Zone__c)
        .addDays(PMS_IdRetentionBatch.retentionDays()),
      ci.ID_Retention_Due__c,
      'check-out date + ID retention days, not the 36-month guest retention'
    );
    ContentDocumentLink l = [
      SELECT LinkedEntityId, Visibility, ShareType
      FROM ContentDocumentLink
      WHERE LinkedEntityId = :ci.Id AND ContentDocumentId = :ci.ID_File_Id__c
    ];
    Assert.areEqual('InternalUsers', l.Visibility);
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM ContentDistribution],
      'no public link'
    );
    Assert.areEqual(
      1,
      [
        SELECT COUNT()
        FROM ContentDocumentLink
        WHERE LinkedEntityId = :ci.Id AND ContentDocumentId = :ci.ID_File_Id__c
      ]
    );
  }

  @isTest
  static void keyPathAndPortalPathResolveToTheSameBooking() {
    PMS_Booking__c b = readyStay();
    String key = [SELECT Check_In_Key__c FROM PMS_Booking__c WHERE Id = :b.Id]
    .Check_In_Key__c;
    PMS_Booking__c viaKey = PMS_CheckInService.resolveByKey(b.Id, key);
    PMS_Booking__c viaAccount = PMS_CheckInService.resolveForAccount(
      b.Id,
      h.guestAccount.Id
    );
    Assert.areEqual(viaKey.Id, viaAccount.Id);
    PMS_GuestCheckInController.GuestView gv = PMS_GuestCheckInController.submitCheckIn(
      b.Id,
      key,
      form(new Map<String, Object>())
    );
    Assert.isTrue(gv.checkIn.done);
    Assert.areEqual(
      'Email Link',
      [SELECT Submitted_Via__c FROM PMS_Check_In__c WHERE Booking__c = :b.Id]
      .Submitted_Via__c
    );
    // the second submit (double click, retry) is refused and creates nothing
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    String msg = errorOf(
      new PortalSubmit(b.Id, form(new Map<String, Object>()))
    );
    Assert.isNotNull(msg);
    Assert.isTrue(msg.contains('already done'), msg);
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM PMS_Check_In__c WHERE Booking__c = :b.Id]
    );
  }

  @isTest
  static void checkInIdorAndBadKeys() {
    PMS_Booking__c b = readyStay();
    Account other = PMS_ExperienceTestFactory.account('Intruder Co');
    PMS_PortalContext.testAccountId = other.Id;
    Assert.areEqual(
      'Booking not found.',
      errorOf(new PortalSubmit(b.Id, form(new Map<String, Object>())))
    );
    Assert.isTrue(
      PMS_PortalCheckInController.getCheckIns().isEmpty(),
      'sees none of the other account\'s bookings'
    );
    try {
      PMS_GuestCheckInController.getCheckIn(b.Id, 'short');
      Assert.fail('short key');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('not valid'), e.getMessage());
    }
    try {
      PMS_GuestCheckInController.getCheckIn(b.Id, '0'.repeat(64));
      Assert.fail('wrong key');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('not valid'), e.getMessage());
    }
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Check_In__c]);
  }

  @isTest
  static void idUploadRejectsWrongTypeSpoofedContentAndOversize() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    Map<String, String> bad = new Map<String, String>{
      'virus.exe' => b64(PDF, 50),
      'noext' => b64(PDF, 50),
      'photo.png' => b64(PDF, 50), // PDF bytes named .png
      'photo.jpg' => b64('4d5a9000', 50), // Windows executable named .jpg
      'doc.pdf' => 'not base64 !!!'
    };
    for (String name : bad.keySet()) {
      String msg = errorOf(
        new PortalSubmit(
          b.Id,
          form(
            new Map<String, Object>{
              'idFileName' => name,
              'idFileBase64' => bad.get(name)
            }
          )
        )
      );
      Assert.isNotNull(msg, name + ' must be rejected');
    }
    // over the size cap: rejected before anything is stored
    String big = 'iVBORw0KGgoA' + 'AAAA'.repeat(520000); // PNG header, then about 1.56 MB of zero bytes
    String msg = errorOf(
      new PortalSubmit(
        b.Id,
        form(
          new Map<String, Object>{
            'idFileName' => 'big.png',
            'idFileBase64' => big
          }
        )
      )
    );
    Assert.isNotNull(msg);
    Assert.isTrue(msg.contains('too large'), msg);
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM PMS_Check_In__c],
      'a rejected file rolls the whole check-in back'
    );
    Assert.areEqual(0, [SELECT COUNT() FROM ContentVersion]);
    Assert.isFalse(
      [SELECT Online_Check_In__c FROM PMS_Booking__c WHERE Id = :b.Id]
      .Online_Check_In__c
    );
    // a valid retry then works
    PMS_PortalCheckInController.submitCheckIn(
      b.Id,
      form(
        new Map<String, Object>{
          'idFileName' => 'id.pdf',
          'idFileBase64' => b64(PDF, 50)
        }
      )
    );
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM PMS_Check_In__c WHERE ID_File_Id__c != NULL]
    );
  }

  @isTest
  static void signatureAndIdRequirementsAreEnforced() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    String m1 = errorOf(
      new PortalSubmit(
        b.Id,
        form(new Map<String, Object>{ 'requireId' => true })
      )
    );
    Assert.isTrue(m1.contains('ID'), m1);
    String m2 = errorOf(
      new PortalSubmit(
        b.Id,
        form(new Map<String, Object>{ 'requireSignature' => true })
      )
    );
    Assert.isTrue(m2.contains('signature'), m2);
    String m3 = errorOf(
      new PortalSubmit(
        b.Id,
        form(new Map<String, Object>{ 'signatureTyped' => 'Ada Guest' })
      )
    );
    Assert.isTrue(m3.contains('agree to sign'), m3);
    String m4 = errorOf(
      new PortalSubmit(
        b.Id,
        form(
          new Map<String, Object>{
            'signatureTyped' => 'Ada Guest',
            'signatureConsent' => true,
            'termsVersion' => 'stale-version'
          }
        )
      )
    );
    Assert.isTrue(m4.contains('terms were updated'), m4);
    String m5 = errorOf(
      new PortalSubmit(
        b.Id,
        form(
          new Map<String, Object>{
            'signatureTyped' => 'Ada Guest',
            'signatureConsent' => true,
            'signaturePng' => b64(PDF, 30)
          }
        )
      )
    );
    Assert.isNotNull(m5, 'a drawn signature must be a PNG');
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Check_In__c]);
  }

  @isTest
  static void optionalSignatureAndIdAreSkippedWhenNotRequired() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    PMS_PortalCheckInController.submitCheckIn(
      b.Id,
      form(new Map<String, Object>())
    );
    PMS_Check_In__c ci = [
      SELECT
        Signature_Typed__c,
        Signed_At__c,
        ID_File_Id__c,
        ID_Retention_Due__c
      FROM PMS_Check_In__c
      WHERE Booking__c = :b.Id
    ];
    Assert.isNull(ci.Signature_Typed__c);
    Assert.isNull(ci.Signed_At__c);
    Assert.isNull(ci.ID_File_Id__c);
    Assert.isNull(ci.ID_Retention_Due__c);
  }

  @isTest
  static void retentionBatchKeepsImageUntilCheckOutPlusDays() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    PMS_PortalCheckInController.submitCheckIn(
      b.Id,
      form(
        new Map<String, Object>{
          'idFileName' => 'id.png',
          'idFileBase64' => b64(PNG, 50)
        }
      )
    );
    Id doc = [
      SELECT ID_File_Id__c
      FROM PMS_Check_In__c
      WHERE Booking__c = :b.Id
    ]
    .ID_File_Id__c;
    Test.startTest();
    Database.executeBatch(
      new PMS_IdRetentionBatch(),
      PMS_IdRetentionBatch.SCOPE_SIZE
    );
    Test.stopTest();
    Assert.areEqual(
      1,
      [SELECT COUNT() FROM ContentDocument WHERE Id = :doc],
      'stay not over: image kept'
    );
    Assert.isNotNull(
      [SELECT ID_File_Id__c FROM PMS_Check_In__c WHERE Booking__c = :b.Id]
      .ID_File_Id__c
    );
  }

  @isTest
  static void retentionBatchDeletesTheUploadedImageAfterCheckOutPlusDays() {
    PMS_Booking__c b = readyStay();
    PMS_PortalContext.testAccountId = h.guestAccount.Id;
    PMS_PortalCheckInController.submitCheckIn(
      b.Id,
      form(
        new Map<String, Object>{
          'idFileName' => 'id.png',
          'idFileBase64' => b64(PNG, 50)
        }
      )
    );
    PMS_Check_In__c ci = [
      SELECT Id, ID_File_Id__c
      FROM PMS_Check_In__c
      WHERE Booking__c = :b.Id
    ];
    Id doc = ci.ID_File_Id__c;
    Datetime endAt = Datetime.now()
      .addDays(-(PMS_IdRetentionBatch.retentionDays() + 5));
    update new PMS_Booking__c(
      Id = b.Id,
      Start__c = endAt.addDays(-3),
      End__c = endAt
    );
    update new PMS_Check_In__c(
      Id = ci.Id,
      ID_Retention_Due__c = Date.today().addDays(-1)
    );
    Test.startTest();
    Database.executeBatch(
      new PMS_IdRetentionBatch(),
      PMS_IdRetentionBatch.SCOPE_SIZE
    );
    Test.stopTest();
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM ContentDocument WHERE Id = :doc],
      'image deleted'
    );
    Assert.isNull(
      [SELECT ID_File_Id__c FROM PMS_Check_In__c WHERE Id = :ci.Id]
      .ID_File_Id__c
    );
  }

  @isTest
  static void guestLinkReportsClosedCheckInAndHidesUnexpectedErrors() {
    PMS_Booking__c b = readyStay();
    String key = [SELECT Check_In_Key__c FROM PMS_Booking__c WHERE Id = :b.Id]
    .Check_In_Key__c;
    PMS_GuestCheckInController.GuestView open = PMS_GuestCheckInController.getCheckIn(
      b.Id,
      key
    );
    Assert.isNotNull(open.checkIn);
    Assert.isNull(open.message);
    update new PMS_Booking__c(Id = b.Id, Status__c = 'Cancelled');
    PMS_GuestCheckInController.GuestView closed = PMS_GuestCheckInController.getCheckIn(
      b.Id,
      key
    );
    Assert.isNull(closed.checkIn);
    Assert.isTrue(closed.message.contains('closed'), closed.message);
    // malformed JSON is not a PMS_Exception: the guest gets the generic message, not internals
    try {
      PMS_GuestCheckInController.submitCheckIn(b.Id, key, 'not json');
      Assert.fail('bad form');
    } catch (AuraHandledException e) {
      Assert.isNotNull(e.getMessage());
      Assert.isFalse(e.getMessage().contains('Unexpected'), e.getMessage());
    }
    Assert.areEqual(0, [SELECT COUNT() FROM PMS_Check_In__c]);
  }

  @isTest
  static void guestLinkRemovesAnExtraAndRefusesWrongKeyOnSubmit() {
    PMS_Booking__c b = stay(3, 2);
    String key = PMS_CheckInService.newKey();
    update new PMS_Booking__c(Id = b.Id, Check_In_Key__c = key);
    PMS_Extra__c x = extra('Parking', 'Per Stay', 20);
    x.Bookable_At__c = 'Check-in';
    update x;
    PMS_GuestCheckInController.addExtras(b.Id, key, sel(x.Id, 1));
    PMS_ExtraRows.BookingExtras v = PMS_GuestCheckInController.removeExtra(
      b.Id,
      key,
      x.Id
    );
    Assert.areEqual(0, v.offers[0].qtyOnBooking);
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Extra__c = :x.Id AND Status__c != 'Void'
      ]
    );
    try {
      PMS_GuestCheckInController.submitCheckIn(
        b.Id,
        '1'.repeat(64),
        form(new Map<String, Object>())
      );
      Assert.fail('wrong key');
    } catch (AuraHandledException e) {
      Assert.isTrue(e.getMessage().contains('not valid'), e.getMessage());
    }
  }
}
