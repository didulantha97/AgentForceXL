@isTest
private class PMS_ExtrasServiceTest {
  private static PMS_TestDataFactory.Hotel hotel;
  private static Date monday;

  private static PMS_Booking__c book(Integer nights) {
    if (hotel == null) {
      hotel = PMS_TestDataFactory.hotel(3);
      monday = PMS_TestDataFactory.futureMonday();
    }
    return PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(hotel, monday, nights)
    );
  }

  private static PMS_Extra__c extra(
    String name,
    String basis,
    Decimal price,
    Decimal tax
  ) {
    if (hotel == null) {
      book(1);
    }
    PMS_Extra__c x = new PMS_Extra__c(
      Name = name,
      Site__c = hotel.site.Id,
      Pricing_Basis__c = basis,
      Unit_Price__c = price,
      Tax_Rate__c = tax,
      Active__c = true,
      Bookable_At__c = 'Both',
      Charge_Type__c = 'Extra'
    );
    insert x;
    return x;
  }

  private static PMS_ExtrasService.Selection sel(Id extraId, Integer qty) {
    return new PMS_ExtrasService.Selection(extraId, qty);
  }

  private static List<PMS_ExtrasService.Selection> one(
    Id extraId,
    Integer qty
  ) {
    return new List<PMS_ExtrasService.Selection>{ sel(extraId, qty) };
  }

  private static String refusal(
    Id bookingId,
    Id extraId,
    Integer qty,
    String context
  ) {
    try {
      PMS_ExtrasService.add(bookingId, one(extraId, qty), context, false);
    } catch (PMS_Exception e) {
      return e.getMessage();
    }
    return null;
  }

  @isTest
  static void pricesEveryBasisWithVat() {
    PMS_Booking__c b = book(3); // 3 nights, 2 adults
    PMS_Extra__c stay = extra('Parking', 'Per Stay', 100, 25);
    PMS_Extra__c night = extra('Late bar', 'Per Night', 100, 25);
    PMS_Extra__c person = extra('Spa', 'Per Person', 100, 25);
    PMS_Extra__c ppn = extra('Breakfast', 'Per Person Per Night', 100, 25);

    PMS_ExtrasService.Pricing p = PMS_ExtrasService.price(b.Id, stay.Id, 1);
    PMS_TestDataFactory.num(100, p.net, 'per stay net');
    PMS_TestDataFactory.num(25, p.tax, 'per stay vat');
    PMS_TestDataFactory.num(125, p.gross, 'per stay gross');
    Assert.areEqual(1, p.lines.size());

    p = PMS_ExtrasService.price(b.Id, night.Id, 1);
    Assert.areEqual(3, p.lines.size(), 'one line per night');
    PMS_TestDataFactory.num(300, p.net, 'per night net');
    PMS_TestDataFactory.num(375, p.gross, 'per night gross');

    p = PMS_ExtrasService.price(b.Id, person.Id, 2);
    Assert.areEqual(1, p.lines.size());
    PMS_TestDataFactory.num(200, p.net, 'per person net');
    PMS_TestDataFactory.num(50, p.tax, 'per person vat');

    p = PMS_ExtrasService.price(b.Id, ppn.Id, 2);
    Assert.areEqual(3, p.lines.size());
    PMS_TestDataFactory.num(600, p.net, 'per person per night net');
    PMS_TestDataFactory.num(150, p.tax, 'per person per night vat');
    PMS_TestDataFactory.num(750, p.gross, 'per person per night gross');
  }

  @isTest
  static void blankTaxRateFallsBackToModuleDefault() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c x = extra('Flowers', 'Per Stay', 200, null);
    PMS_ExtrasService.Pricing p = PMS_ExtrasService.price(b.Id, x.Id, 1);
    Decimal rate = PMS_ModuleConfig.defaultTaxRate('Hotel');
    PMS_TestDataFactory.num(rate, p.taxRate, 'module default');
    PMS_TestDataFactory.num((200 * rate / 100).setScale(2), p.tax, 'vat');
  }

  @isTest
  static void addCreatesChargesWithSourceAndTotals() {
    PMS_Booking__c b = book(2);
    PMS_Extra__c x = extra('Breakfast', 'Per Person Per Night', 100, 12);
    Test.startTest();
    PMS_ExtrasService.AddResult r = PMS_ExtrasService.add(
      b.Id,
      one(x.Id, 2),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    Test.stopTest();
    Assert.areEqual(2, r.chargeIds.size(), 'a line per night');
    PMS_TestDataFactory.num(
      448,
      r.gross,
      'gross 2 nights x 2 people x 100 + 12%'
    );
    Assert.isFalse(r.invoiced);
    List<PMS_Charge__c> cs = [
      SELECT
        Extra__c,
        Source__c,
        Status__c,
        Quantity__c,
        Unit_Price__c,
        Tax_Rate__c,
        Charge_Type__c,
        Account__c,
        Invoice__c
      FROM PMS_Charge__c
      WHERE Booking__c = :b.Id AND Extra__c = :x.Id
    ];
    Assert.areEqual(2, cs.size());
    for (PMS_Charge__c c : cs) {
      Assert.areEqual('Portal', c.Source__c);
      Assert.areEqual('Pending', c.Status__c);
      Assert.areEqual('Extra', c.Charge_Type__c);
      Assert.areEqual(hotel.guestAccount.Id, c.Account__c);
      Assert.isNull(c.Invoice__c);
      PMS_TestDataFactory.num(2, c.Quantity__c, 'qty');
      PMS_TestDataFactory.num(
        100,
        c.Unit_Price__c,
        'unit price is the extra\'s, not the client\'s'
      );
    }
  }

  @isTest
  static void bookingEngineAddsToOpenInvoiceSoCheckoutIncludesIt() {
    PMS_Booking__c b = book(1);
    PMS_Invoice__c inv = new PMS_Invoice__c(
      RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId('Hotel'),
      Account__c = hotel.guestAccount.Id,
      Booking__c = b.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today(),
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0,
      Status__c = 'Issued'
    );
    insert inv;
    PMS_Extra__c paid = extra('Parking', 'Per Stay', 100, 25);
    PMS_Extra__c later = extra('Minibar pack', 'Per Stay', 80, 25);
    later.Pay_At_Property__c = true;
    update later;

    PMS_ExtrasService.AddResult r = PMS_ExtrasService.add(
      b.Id,
      new List<PMS_ExtrasService.Selection>{
        sel(paid.Id, 1),
        sel(later.Id, 1)
      },
      PMS_ExtrasService.CTX_BOOKING,
      true
    );
    Assert.isTrue(r.invoiced);
    PMS_TestDataFactory.num(
      125,
      r.grossOnline,
      'online part excludes pay at property'
    );
    PMS_TestDataFactory.num(225, r.gross, 'total');
    inv = [
      SELECT Subtotal__c, Tax_Total__c
      FROM PMS_Invoice__c
      WHERE Id = :inv.Id
    ];
    PMS_TestDataFactory.num(100, inv.Subtotal__c, 'invoice net');
    PMS_TestDataFactory.num(25, inv.Tax_Total__c, 'invoice vat');
    PMS_Charge__c pap = [
      SELECT Status__c, Invoice__c, Source__c
      FROM PMS_Charge__c
      WHERE Extra__c = :later.Id
    ];
    Assert.areEqual('Pending', pap.Status__c);
    Assert.isNull(
      pap.Invoice__c,
      'pay at property is not pushed to online payment'
    );
    Assert.areEqual('Booking Engine', pap.Source__c);
    Assert.isTrue(
      PMS_ExtrasService.hasExtrasFrom(b.Id, PMS_ExtrasService.CTX_BOOKING)
    );
    Assert.isFalse(
      PMS_ExtrasService.hasExtrasFrom(b.Id, PMS_ExtrasService.CTX_CHECKIN)
    );
  }

  @isTest
  static void paidInvoiceIsNotReopened() {
    PMS_Booking__c b = book(1);
    insert new PMS_Invoice__c(
      RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId('Hotel'),
      Account__c = hotel.guestAccount.Id,
      Booking__c = b.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today(),
      Subtotal__c = 1000,
      Tax_Total__c = 0,
      Amount_Paid__c = 1000,
      Status__c = 'Paid'
    );
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100, 25);
    PMS_ExtrasService.AddResult r = PMS_ExtrasService.add(
      b.Id,
      one(x.Id, 1),
      PMS_ExtrasService.CTX_BOOKING,
      true
    );
    Assert.isFalse(
      r.invoiced,
      'a paid invoice is never reopened; the charge stays Pending'
    );
    Assert.areEqual(
      'Pending',
      [SELECT Status__c FROM PMS_Charge__c WHERE Id = :r.chargeIds[0]].Status__c
    );
  }

  @isTest
  static void dailyCapIsSharedAcrossBookingsAndFreedByCancellation() {
    PMS_Booking__c a = book(1);
    PMS_Booking__c c = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(hotel, monday, 1)
    );
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100, 25);
    x.Daily_Cap__c = 3;
    update x;

    PMS_ExtrasService.add(
      a.Id,
      one(x.Id, 2),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    String msg = refusal(c.Id, x.Id, 2, PMS_ExtrasService.CTX_PORTAL);
    Assert.isNotNull(msg, 'second buyer is refused: only 1 left');
    Assert.isTrue(msg.contains('sold out'), msg);
    Assert.isNull(
      refusal(c.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL),
      'the last unit is still sold'
    );
    Assert.isNotNull(
      refusal(c.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL),
      'and now it is gone'
    );
    List<PMS_ExtrasService.Offer> offers = PMS_ExtrasService.listAvailable(
      c.Id,
      PMS_ExtrasService.CTX_PORTAL
    );
    Assert.isTrue(offers[0].soldOut);
    Assert.areEqual(0, offers[0].maxAddQty);

    // a cancelled booking releases its units
    update new PMS_Booking__c(Id = a.Id, Status__c = 'Cancelled');
    offers = PMS_ExtrasService.listAvailable(
      c.Id,
      PMS_ExtrasService.CTX_PORTAL
    );
    Assert.isFalse(offers[0].soldOut);
    Assert.areEqual(2, offers[0].maxAddQty);
  }

  @isTest
  static void perNightCapIsCheckedOnEveryNight() {
    PMS_Booking__c a = book(1); // night 1 only
    PMS_Booking__c c = PMS_BookingService.createBooking(
      PMS_TestDataFactory.hotelRequest(hotel, monday, 3)
    );
    PMS_Extra__c x = extra('Breakfast', 'Per Night', 10, 12);
    x.Daily_Cap__c = 1;
    update x;
    PMS_ExtrasService.add(
      a.Id,
      one(x.Id, 1),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    String msg = refusal(c.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL);
    Assert.isNotNull(
      msg,
      'night 1 is full, so the 3-night request fails as a whole'
    );
    Assert.areEqual(
      0,
      [
        SELECT COUNT()
        FROM PMS_Charge__c
        WHERE Booking__c = :c.Id AND Extra__c = :x.Id
      ],
      'all or nothing: no partial lines'
    );
  }

  @isTest
  static void cutOffPassedBlocksAddAndRemove() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c x = extra('Late checkout', 'Per Stay', 100, 25);
    PMS_ExtrasService.add(
      b.Id,
      one(x.Id, 1),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    x.Cut_Off_Hours__c = 24 * 60; // 60 days before arrival: long gone
    update x;
    String msg = refusal(b.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL);
    Assert.isNotNull(msg);
    Assert.isTrue(msg.contains('cut-off'), msg);
    try {
      PMS_ExtrasService.remove(b.Id, x.Id);
      Assert.fail('remove after cut-off must fail');
    } catch (PMS_Exception e) {
      Assert.isTrue(
        e.getMessage().contains('no longer be removed'),
        e.getMessage()
      );
    }
    List<PMS_ExtrasService.Offer> offers = PMS_ExtrasService.listAvailable(
      b.Id,
      PMS_ExtrasService.CTX_PORTAL
    );
    Assert.isTrue(offers[0].pastCutOff);
    Assert.isFalse(offers[0].removable);
  }

  @isTest
  static void inactiveOtherSiteAndWrongPlacementAreAllRefusedAlike() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c inactive = extra('Old', 'Per Stay', 10, 0);
    inactive.Active__c = false;
    update inactive;
    PMS_Site__c other = hotel.site.clone(false, true, false, false);
    other.Name = 'Other Hotel';
    insert other;
    PMS_Extra__c elsewhere = new PMS_Extra__c(
      Name = 'Elsewhere',
      Site__c = other.Id,
      Pricing_Basis__c = 'Per Stay',
      Unit_Price__c = 10,
      Active__c = true,
      Bookable_At__c = 'Both'
    );
    insert elsewhere;
    PMS_Extra__c checkinOnly = extra('Checkin only', 'Per Stay', 10, 0);
    checkinOnly.Bookable_At__c = 'Check-in';
    update checkinOnly;

    String m1 = refusal(b.Id, inactive.Id, 1, PMS_ExtrasService.CTX_BOOKING);
    String m2 = refusal(b.Id, elsewhere.Id, 1, PMS_ExtrasService.CTX_BOOKING);
    String m3 = refusal(b.Id, checkinOnly.Id, 1, PMS_ExtrasService.CTX_BOOKING);
    Assert.isNotNull(m1);
    Assert.areEqual(m1, m2, 'no hint whether the extra exists');
    Assert.areEqual(m1, m3);
    Assert.isNull(
      refusal(b.Id, checkinOnly.Id, 1, PMS_ExtrasService.CTX_CHECKIN)
    );
    Set<String> offered = new Set<String>();
    for (
      PMS_ExtrasService.Offer o : PMS_ExtrasService.listAvailable(
        b.Id,
        PMS_ExtrasService.CTX_BOOKING
      )
    ) {
      offered.add(o.name);
    }
    Assert.isFalse(offered.contains('Old'), 'inactive extras are not offered');
    Assert.isFalse(
      offered.contains('Elsewhere'),
      'other site\'s extras are not offered'
    );
    Assert.isFalse(
      offered.contains('Checkin only'),
      'wrong placement is not offered'
    );
  }

  @isTest
  static void quantityLimitsAndGarbageInput() {
    PMS_Booking__c b = book(1); // 2 adults
    PMS_Extra__c ltd = extra('Bike', 'Per Stay', 10, 0);
    ltd.Max_Qty_Per_Booking__c = 2;
    update ltd;
    PMS_Extra__c spa = extra('Spa', 'Per Person', 10, 0);
    Assert.isNull(refusal(b.Id, ltd.Id, 2, PMS_ExtrasService.CTX_PORTAL));
    Assert.isNotNull(
      refusal(b.Id, ltd.Id, 1, PMS_ExtrasService.CTX_PORTAL),
      'over max per booking incl. existing'
    );
    Assert.isNotNull(
      refusal(b.Id, spa.Id, 3, PMS_ExtrasService.CTX_PORTAL),
      'more people than the party'
    );
    Assert.isNotNull(refusal(b.Id, spa.Id, 0, PMS_ExtrasService.CTX_PORTAL));
    Assert.isNotNull(refusal(b.Id, spa.Id, -4, PMS_ExtrasService.CTX_PORTAL));
    Assert.isNotNull(refusal(b.Id, null, 1, PMS_ExtrasService.CTX_PORTAL));
    try {
      PMS_ExtrasService.add(b.Id, null, PMS_ExtrasService.CTX_PORTAL, false);
      Assert.fail('empty selection');
    } catch (PMS_Exception e) {
      Assert.isNotNull(e.getMessage());
    }
  }

  @isTest
  static void removeVoidsPendingButNotInvoicedCharges() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100, 25);
    PMS_Extra__c y = extra('Flowers', 'Per Stay', 50, 25);
    PMS_ExtrasService.AddResult rx = PMS_ExtrasService.add(
      b.Id,
      one(x.Id, 1),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    PMS_ExtrasService.add(
      b.Id,
      one(y.Id, 1),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    Assert.areEqual(1, PMS_ExtrasService.remove(b.Id, x.Id));
    Assert.areEqual(
      'Void',
      [SELECT Status__c FROM PMS_Charge__c WHERE Id = :rx.chargeIds[0]]
      .Status__c
    );
    // the freed extra can be bought again
    Assert.isNull(refusal(b.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL));

    // invoice the flowers: removal is then refused
    PMS_Invoice__c inv = new PMS_Invoice__c(
      RecordTypeId = PMS_ModuleConfig.invoiceRecordTypeId('Hotel'),
      Account__c = hotel.guestAccount.Id,
      Booking__c = b.Id,
      Issue_Date__c = Date.today(),
      Due_Date__c = Date.today(),
      Subtotal__c = 0,
      Tax_Total__c = 0,
      Amount_Paid__c = 0,
      Status__c = 'Issued'
    );
    insert inv;
    update new PMS_Charge__c(
      Id = [SELECT Id FROM PMS_Charge__c WHERE Extra__c = :y.Id LIMIT 1]
      .Id,
      Invoice__c = inv.Id,
      Status__c = 'Invoiced'
    );
    try {
      PMS_ExtrasService.remove(b.Id, y.Id);
      Assert.fail('invoiced extras can\'t be removed online');
    } catch (PMS_Exception e) {
      Assert.isTrue(e.getMessage().contains('invoiced'), e.getMessage());
    }
  }

  @isTest
  static void cancelledBookingCannotBuyExtras() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c x = extra('Parking', 'Per Stay', 100, 25);
    update new PMS_Booking__c(Id = b.Id, Status__c = 'Cancelled');
    Assert.isNotNull(refusal(b.Id, x.Id, 1, PMS_ExtrasService.CTX_PORTAL));
    Assert.isTrue(
      PMS_ExtrasService.listAvailable(b.Id, PMS_ExtrasService.CTX_PORTAL)
        .isEmpty()
    );
  }

  @isTest
  static void payAtPropertyChargesAreNotInvoicedBeforeArrival() {
    PMS_Booking__c b = book(1);
    PMS_Extra__c x = extra('Minibar pack', 'Per Stay', 80, 25);
    x.Pay_At_Property__c = true;
    update x;
    PMS_ExtrasService.add(
      b.Id,
      one(x.Id, 1),
      PMS_ExtrasService.CTX_PORTAL,
      false
    );
    List<PMS_Charge__c> due = Database.query(
      PMS_BillingService.pendingChargeQuery()
    );
    Assert.isTrue(
      due.isEmpty(),
      'not offered to the invoice run while Confirmed'
    );
    update new PMS_Booking__c(Id = b.Id, Status__c = 'Completed');
    due = Database.query(PMS_BillingService.pendingChargeQuery());
    Assert.areEqual(1, due.size(), 'billed once the stay is over');
  }
}
