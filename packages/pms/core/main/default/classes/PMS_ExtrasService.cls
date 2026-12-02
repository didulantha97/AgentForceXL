/**
 * Extras (upsells) for bookings: list what a booking can add, price it on the server, add it as charges
 * and remove it again. Core package, no UI.
 *
 * A booked extra IS a PMS_Charge__c (Extra__c set, Charge_Type from the extra), so invoicing, VAT, Stripe pay-now
 * and Guest 360 stats work with no extra plumbing. The client only ever sends extra ids and quantities; prices,
 * tax rates, availability, cut-offs and caps are always read here.
 *
 * Pricing basis (qty is what the guest picks):
 *   Per Stay             qty units, one charge line dated on the arrival date
 *   Per Night            qty units for each night, one line per night (so daily caps are exact)
 *   Per Person           qty = number of people (at most the party size), one line on the arrival date
 *   Per Person Per Night qty people for each night, one line per night
 * Unit_Price__c is NET; the tax rate (extra's, else the module default) is added on top.
 *
 * Capacity: Daily_Cap__c counts quantity per service date across all non-void charges of non-cancelled bookings.
 * add() locks the extra rows (FOR UPDATE) before it counts, so two guests booking the last unit at the same time
 * are serialised: the second sees the first one's charges and is refused. A lock timeout surfaces as a
 * "please try again" message and nothing is saved (all or nothing).
 *
 * Security: inherited sharing, but reads and writes are made in system mode on purpose, because the callers are
 * guest or portal users with no object access. Every caller MUST verify first that the user may act on the booking
 * (portal: Booking.Account__c = the user's account; guest link: booking id + Check_In_Key__c; booking site:
 * booking id + Web_Access_Key__c) and pass only that verified booking id.
 */
@NamespaceAccessible
public inherited sharing class PMS_ExtrasService {
  @NamespaceAccessible
  public static final String CTX_BOOKING = 'Booking'; // booking engine: extras Bookable At Booking or Both
  @NamespaceAccessible
  public static final String CTX_CHECKIN = 'Check-in'; // online check-in: Check-in or Both
  @NamespaceAccessible
  public static final String CTX_PORTAL = 'Portal'; // guest portal "my extras": any bookable extra
  @NamespaceAccessible
  public static final String CTX_STAFF = 'Staff';

  @NamespaceAccessible
  public static final Integer MAX_SELECTIONS = 20;
  @NamespaceAccessible
  public static final Integer MAX_QTY = 999;
  private static final Integer MAX_NIGHT_LINES = 60;
  private static final String FALLBACK_TZ = 'Europe/Stockholm';
  private static final Set<String> OPEN_STATUSES = new Set<String>{
    'Tentative',
    'Confirmed',
    'Active'
  };
  private static final String NOT_AVAILABLE = 'That extra is not available for this booking.';

  // ------------------------------------------------------------------ DTOs

  @NamespaceAccessible
  public class Offer {
    @NamespaceAccessible
    public Id extraId;
    @NamespaceAccessible
    public String name;
    @NamespaceAccessible
    public String description;
    @NamespaceAccessible
    public String pricingBasis;
    @NamespaceAccessible
    public Decimal unitNet;
    @NamespaceAccessible
    public Decimal taxRate;
    @NamespaceAccessible
    public Decimal unitGross;
    @NamespaceAccessible
    public String currencyCode;
    @NamespaceAccessible
    public Boolean payAtProperty;
    /** Quantity already on the booking (largest per date). */
    @NamespaceAccessible
    public Integer qtyOnBooking = 0;
    /** How many more can be added right now (0 when sold out, at the limit or past the cut-off). */
    @NamespaceAccessible
    public Integer maxAddQty = 0;
    @NamespaceAccessible
    public Boolean soldOut = false;
    @NamespaceAccessible
    public Boolean pastCutOff = false;
    @NamespaceAccessible
    public Datetime cutOffAt;
    /** True when the booked extra can still be removed (before cut-off, not invoiced). */
    @NamespaceAccessible
    public Boolean removable = false;
  }

  @NamespaceAccessible
  public class Selection {
    @NamespaceAccessible
    public Selection() {
    }
    @NamespaceAccessible
    public Selection(Id extraId, Integer qty) {
      this.extraId = extraId;
      this.qty = qty;
    }
    @NamespaceAccessible
    public Id extraId;
    @NamespaceAccessible
    public Integer qty;
  }

  @NamespaceAccessible
  public class Line {
    @NamespaceAccessible
    public Date serviceDate;
    @NamespaceAccessible
    public Decimal qty;
    @NamespaceAccessible
    public Decimal net;
    @NamespaceAccessible
    public Decimal tax;
    @NamespaceAccessible
    public Decimal gross;
  }

  @NamespaceAccessible
  public class Pricing {
    @NamespaceAccessible
    public Id extraId;
    @NamespaceAccessible
    public String name;
    @NamespaceAccessible
    public Integer qty;
    @NamespaceAccessible
    public Decimal taxRate;
    @NamespaceAccessible
    public Decimal net = 0;
    @NamespaceAccessible
    public Decimal tax = 0;
    @NamespaceAccessible
    public Decimal gross = 0;
    @NamespaceAccessible
    public List<Line> lines = new List<Line>();
  }

  @NamespaceAccessible
  public class AddResult {
    @NamespaceAccessible
    public List<Id> chargeIds = new List<Id>();
    @NamespaceAccessible
    public Decimal net = 0;
    @NamespaceAccessible
    public Decimal tax = 0;
    @NamespaceAccessible
    public Decimal gross = 0;
    /** Gross that is payable online now (excludes pay-at-property extras). */
    @NamespaceAccessible
    public Decimal grossOnline = 0;
    /** True when the online part was put on the booking's open prepayment invoice. */
    @NamespaceAccessible
    public Boolean invoiced = false;
    @NamespaceAccessible
    public Id invoiceId;
  }

  // ------------------------------------------------------------------ reading

  /** Extras the booking can still add in this context. Empty when the booking is not open or its site has none. */
  @NamespaceAccessible
  public static List<Offer> listAvailable(Id bookingId, String context) {
    List<Offer> result = listAvailable(new Set<Id>{ bookingId }, context)
      .get(bookingId);
    return result == null ? new List<Offer>() : result;
  }

  /** Bulk form: one extras query, one charges query and one capacity query for all bookings. */
  @NamespaceAccessible
  public static Map<Id, List<Offer>> listAvailable(
    Set<Id> bookingIds,
    String context
  ) {
    Map<Id, List<Offer>> result = new Map<Id, List<Offer>>();
    Map<Id, PMS_Booking__c> bookings = loadBookings(bookingIds);
    Set<Id> siteIds = new Set<Id>();
    for (PMS_Booking__c b : bookings.values()) {
      result.put(b.Id, new List<Offer>());
      if (OPEN_STATUSES.contains(b.Status__c) && b.Start__c != null) {
        siteIds.add(b.Site__c);
      }
    }
    if (siteIds.isEmpty()) {
      return result;
    }
    Set<String> placements = placements(context);
    Map<Id, List<PMS_Extra__c>> bySite = new Map<Id, List<PMS_Extra__c>>();
    Set<Id> extraIds = new Set<Id>();
    for (PMS_Extra__c x : [
      SELECT
        Id,
        Name,
        Site__c,
        Description__c,
        Charge_Type__c,
        Pricing_Basis__c,
        Unit_Price__c,
        Tax_Rate__c,
        Active__c,
        Bookable_At__c,
        Daily_Cap__c,
        Max_Qty_Per_Booking__c,
        Cut_Off_Hours__c,
        Pay_At_Property__c
      FROM PMS_Extra__c
      WHERE
        Site__c IN :siteIds
        AND Active__c = TRUE
        AND Bookable_At__c IN :placements
      ORDER BY Sort_Order__c ASC NULLS LAST, Name ASC
      LIMIT 200
    ]) {
      if (!bySite.containsKey(x.Site__c)) {
        bySite.put(x.Site__c, new List<PMS_Extra__c>());
      }
      bySite.get(x.Site__c).add(x);
      extraIds.add(x.Id);
    }
    if (extraIds.isEmpty()) {
      return result;
    }
    Map<Id, List<PMS_Charge__c>> onBooking = chargesByBooking(
      bookingIds,
      extraIds
    );
    Map<String, Decimal> usage = capUsage(extraIds, bookings.values());
    Datetime now = Datetime.now();
    for (PMS_Booking__c b : bookings.values()) {
      if (!OPEN_STATUSES.contains(b.Status__c) || b.Start__c == null) {
        continue;
      }
      Integer party = partySize(b);
      for (PMS_Extra__c x : bySite.get(b.Site__c) ?? new List<PMS_Extra__c>()) {
        result.get(b.Id).add(offer(b, x, party, onBooking, usage, now));
      }
    }
    return result;
  }

  private static Offer offer(
    PMS_Booking__c b,
    PMS_Extra__c x,
    Integer party,
    Map<Id, List<PMS_Charge__c>> onBooking,
    Map<String, Decimal> usage,
    Datetime now
  ) {
    Offer o = new Offer();
    o.extraId = x.Id;
    o.name = x.Name;
    o.description = x.Description__c;
    o.pricingBasis = x.Pricing_Basis__c;
    o.unitNet = nz(x.Unit_Price__c);
    o.taxRate = taxRate(x, b);
    o.unitGross = (o.unitNet * (1 + o.taxRate / 100)).setScale(2);
    o.currencyCode = b.Site__r?.Currency_Code__c;
    o.payAtProperty = x.Pay_At_Property__c == true;
    o.cutOffAt = cutOffAt(b, x);
    o.pastCutOff = now >= o.cutOffAt;

    Map<Date, Decimal> mine = new Map<Date, Decimal>();
    Boolean allUninvoiced = true;
    for (PMS_Charge__c c : onBooking.get(b.Id) ?? new List<PMS_Charge__c>()) {
      if (c.Extra__c != x.Id) {
        continue;
      }
      mine.put(
        c.Service_Date__c,
        nz(mine.get(c.Service_Date__c)) + c.Quantity__c
      );
      allUninvoiced = allUninvoiced && c.Invoice__c == null;
    }
    Decimal booked = 0;
    for (Decimal q : mine.values()) {
      booked = Math.max(booked, q);
    }
    o.qtyOnBooking = booked.intValue();
    o.removable = booked > 0 && allUninvoiced && !o.pastCutOff;

    Decimal room = MAX_QTY;
    if (x.Max_Qty_Per_Booking__c != null) {
      room = Math.min(room, x.Max_Qty_Per_Booking__c - booked);
    }
    if (isPerPerson(x)) {
      room = Math.min(room, party - booked);
    }
    if (x.Daily_Cap__c != null) {
      for (Date d : serviceDates(b, x)) {
        room = Math.min(
          room,
          x.Daily_Cap__c - nz(usage.get(usageKey(x.Id, d)))
        );
      }
      o.soldOut = room <= 0 && !o.pastCutOff;
    }
    o.maxAddQty = o.pastCutOff || room < 0 ? 0 : room.intValue();
    return o;
  }

  // ------------------------------------------------------------------ pricing

  /** What qty of the extra costs on this booking. Throws when the extra can't be sold to it. */
  @NamespaceAccessible
  public static Pricing price(Id bookingId, Id extraId, Integer qty) {
    PMS_Booking__c b = loadBooking(bookingId);
    PMS_Extra__c x = queryExtras(new Set<Id>{ extraId }, false).get(extraId);
    if (x == null || x.Site__c != b.Site__c) {
      throw new PMS_Exception(NOT_AVAILABLE);
    }
    checkQty(qty);
    return price(b, x, qty);
  }

  private static Pricing price(PMS_Booking__c b, PMS_Extra__c x, Integer qty) {
    Pricing p = new Pricing();
    p.extraId = x.Id;
    p.name = x.Name;
    p.qty = qty;
    p.taxRate = taxRate(x, b);
    for (Date d : serviceDates(b, x)) {
      Line l = new Line();
      l.serviceDate = d;
      l.qty = qty;
      l.net = (qty * nz(x.Unit_Price__c)).setScale(2);
      l.tax = (l.net * p.taxRate / 100).setScale(2);
      l.gross = l.net + l.tax;
      p.lines.add(l);
      p.net += l.net;
      p.tax += l.tax;
      p.gross += l.gross;
    }
    return p;
  }

  // ------------------------------------------------------------------ adding

  /**
   * Adds the selected extras to the booking as charges. All or nothing: if any selection is refused nothing is
   * saved. attachToOpenInvoice (the booking site, where the guest is about to pay) puts the online part on the
   * booking's open, unpaid prepayment invoice so the Stripe checkout amount includes it; otherwise the charges
   * stay Pending for the next invoice run. Pay-at-property extras are always left Pending.
   */
  @NamespaceAccessible
  public static AddResult add(
    Id bookingId,
    List<Selection> selections,
    String context,
    Boolean attachToOpenInvoice
  ) {
    Map<Id, Integer> wanted = mergeSelections(selections);
    PMS_Booking__c b = loadBooking(bookingId);
    if (!OPEN_STATUSES.contains(b.Status__c) || b.Start__c == null) {
      throw new PMS_Exception('Extras can\'t be added to this booking.');
    }
    // 1. lock the extras (serialises concurrent buyers), 2. count, 3. write.
    Map<Id, PMS_Extra__c> extras = queryExtras(wanted.keySet(), true);
    Set<String> placements = placements(context);
    Datetime now = Datetime.now();
    for (Id extraId : wanted.keySet()) {
      PMS_Extra__c x = extras.get(extraId);
      if (
        x == null ||
        x.Site__c != b.Site__c ||
        x.Active__c != true ||
        !placements.contains(x.Bookable_At__c)
      ) {
        throw new PMS_Exception(NOT_AVAILABLE); // same message for missing, other site, inactive: no probing
      }
      if (now >= cutOffAt(b, x)) {
        throw new PMS_Exception(
          x.Name + ' can no longer be added: the cut-off has passed.'
        );
      }
    }
    Map<Id, List<PMS_Charge__c>> onBooking = chargesByBooking(
      new Set<Id>{ b.Id },
      extras.keySet()
    );
    Map<String, Decimal> usage = capUsage(
      extras.keySet(),
      new List<PMS_Booking__c>{ b }
    );
    Integer party = partySize(b);

    AddResult res = new AddResult();
    List<PMS_Charge__c> charges = new List<PMS_Charge__c>();
    List<PMS_Charge__c> online = new List<PMS_Charge__c>();
    String source = sourceFor(context);
    for (Id extraId : wanted.keySet()) {
      PMS_Extra__c x = extras.get(extraId);
      Integer qty = wanted.get(extraId);
      checkLimits(b, x, qty, party, onBooking, usage);
      Pricing p = price(b, x, qty);
      for (Line l : p.lines) {
        PMS_Charge__c c = new PMS_Charge__c(
          Booking__c = b.Id,
          Account__c = b.Account__c,
          Extra__c = x.Id,
          Source__c = source,
          Charge_Type__c = String.isBlank(x.Charge_Type__c)
            ? 'Extra'
            : x.Charge_Type__c,
          Description__c = describe(x, qty, l.serviceDate).left(255),
          Quantity__c = l.qty,
          Unit_Price__c = nz(x.Unit_Price__c),
          Tax_Rate__c = p.taxRate,
          Service_Date__c = l.serviceDate,
          Status__c = 'Pending'
        );
        charges.add(c);
        if (x.Pay_At_Property__c != true) {
          online.add(c);
          res.grossOnline += l.gross;
        }
        res.net += l.net;
        res.tax += l.tax;
        res.gross += l.gross;
      }
    }
    if (attachToOpenInvoice == true && !online.isEmpty()) {
      Id invoiceId = lockOpenInvoice(b.Id);
      if (invoiceId != null) {
        for (PMS_Charge__c c : online) {
          c.Invoice__c = invoiceId;
          c.Status__c = 'Invoiced';
        }
        res.invoiced = true;
        res.invoiceId = invoiceId;
      }
    }
    try {
      insert charges; // one bulk insert; the charge trigger re-totals the invoice and the booking
    } catch (DmlException e) {
      throw new PMS_Exception('We couldn\'t add the extras. Please try again.');
    }
    for (PMS_Charge__c c : charges) {
      res.chargeIds.add(c.Id);
    }
    return res;
  }

  // ------------------------------------------------------------------ removing

  /**
   * Removes (voids) every charge of the extra on the booking. Only before the cut-off and only while none of
   * them is invoiced or paid. Voided charges stay for the audit trail and no longer count for caps or totals.
   */
  @NamespaceAccessible
  public static Integer remove(Id bookingId, Id extraId) {
    PMS_Booking__c b = loadBooking(bookingId);
    PMS_Extra__c x = queryExtras(new Set<Id>{ extraId }, true).get(extraId); // lock: same order as add()
    if (x == null || x.Site__c != b.Site__c) {
      throw new PMS_Exception(NOT_AVAILABLE);
    }
    if (b.Start__c != null && Datetime.now() >= cutOffAt(b, x)) {
      throw new PMS_Exception(
        x.Name + ' can no longer be removed online. Please contact us.'
      );
    }
    List<PMS_Charge__c> mine = [
      SELECT Id, Invoice__c, Status__c
      FROM PMS_Charge__c
      WHERE Booking__c = :b.Id AND Extra__c = :x.Id AND Status__c != 'Void'
      LIMIT 2000
    ];
    if (mine.isEmpty()) {
      throw new PMS_Exception('That extra is not on this booking.');
    }
    List<PMS_Charge__c> upd = new List<PMS_Charge__c>();
    for (PMS_Charge__c c : mine) {
      if (c.Invoice__c != null || c.Status__c != 'Pending') {
        throw new PMS_Exception(
          x.Name + ' is already invoiced. Please contact us to change it.'
        );
      }
      upd.add(new PMS_Charge__c(Id = c.Id, Status__c = 'Void'));
    }
    update upd;
    return upd.size();
  }

  /** True when the booking already has non-void charges of extras from this source (retry guard). */
  @NamespaceAccessible
  public static Boolean hasExtrasFrom(Id bookingId, String context) {
    String source = sourceFor(context);
    return ![
        SELECT Id
        FROM PMS_Charge__c
        WHERE
          Booking__c = :bookingId
          AND Extra__c != NULL
          AND Source__c = :source
          AND Status__c != 'Void'
        LIMIT 1
      ]
      .isEmpty();
  }

  // ------------------------------------------------------------------ rules

  private static void checkLimits(
    PMS_Booking__c b,
    PMS_Extra__c x,
    Integer qty,
    Integer party,
    Map<Id, List<PMS_Charge__c>> onBooking,
    Map<String, Decimal> usage
  ) {
    Map<Date, Decimal> mine = new Map<Date, Decimal>();
    for (PMS_Charge__c c : onBooking.get(b.Id) ?? new List<PMS_Charge__c>()) {
      if (c.Extra__c == x.Id) {
        mine.put(
          c.Service_Date__c,
          nz(mine.get(c.Service_Date__c)) + c.Quantity__c
        );
      }
    }
    Decimal booked = 0;
    for (Decimal q : mine.values()) {
      booked = Math.max(booked, q);
    }
    if (
      x.Max_Qty_Per_Booking__c != null &&
      booked + qty > x.Max_Qty_Per_Booking__c
    ) {
      throw new PMS_Exception(
        'You can book at most ' +
          x.Max_Qty_Per_Booking__c.intValue() +
          ' of ' +
          x.Name +
          ' per booking.'
      );
    }
    if (isPerPerson(x) && booked + qty > party) {
      throw new PMS_Exception(
        x.Name + ' is priced per person: choose up to ' + party + '.'
      );
    }
    if (x.Daily_Cap__c != null) {
      for (Date d : serviceDates(b, x)) {
        if (nz(usage.get(usageKey(x.Id, d))) + qty > x.Daily_Cap__c) {
          throw new PMS_Exception(
            x.Name +
              ' is sold out' +
              (isNightBased(x) ? ' for ' + String.valueOf(d) : '') +
              '. Please choose a smaller quantity or another extra.'
          );
        }
      }
    }
  }

  private static Map<Id, Integer> mergeSelections(List<Selection> selections) {
    Map<Id, Integer> wanted = new Map<Id, Integer>();
    if (selections == null || selections.isEmpty()) {
      throw new PMS_Exception('Choose at least one extra.');
    }
    if (selections.size() > MAX_SELECTIONS) {
      throw new PMS_Exception('Too many extras selected.');
    }
    for (Selection s : selections) {
      if (s == null || s.extraId == null) {
        throw new PMS_Exception(NOT_AVAILABLE);
      }
      checkQty(s.qty);
      Integer have = wanted.containsKey(s.extraId) ? wanted.get(s.extraId) : 0;
      wanted.put(s.extraId, Math.min(have + s.qty, MAX_QTY));
    }
    return wanted;
  }

  private static void checkQty(Integer qty) {
    if (qty == null || qty < 1 || qty > MAX_QTY) {
      throw new PMS_Exception('Choose a quantity of at least 1.');
    }
  }

  private static Set<String> placements(String context) {
    if (context == CTX_BOOKING) {
      return new Set<String>{ 'Booking', 'Both' };
    }
    if (context == CTX_CHECKIN) {
      return new Set<String>{ 'Check-in', 'Both' };
    }
    return new Set<String>{ 'Booking', 'Check-in', 'Both' }; // portal, staff
  }

  private static String sourceFor(String context) {
    if (context == CTX_BOOKING) {
      return 'Booking Engine';
    }
    if (context == CTX_CHECKIN) {
      return 'Check-in';
    }
    return context == CTX_STAFF ? 'Staff' : 'Portal';
  }

  private static Boolean isPerPerson(PMS_Extra__c x) {
    return x.Pricing_Basis__c == 'Per Person' ||
      x.Pricing_Basis__c == 'Per Person Per Night';
  }

  private static Boolean isNightBased(PMS_Extra__c x) {
    return x.Pricing_Basis__c == 'Per Night' ||
      x.Pricing_Basis__c == 'Per Person Per Night';
  }

  private static Integer partySize(PMS_Booking__c b) {
    Integer n =
      (b.Adults__c == null ? 1 : b.Adults__c.intValue()) +
      (b.Children__c == null ? 0 : b.Children__c.intValue());
    return Math.max(1, n);
  }

  private static Decimal taxRate(PMS_Extra__c x, PMS_Booking__c b) {
    if (x.Tax_Rate__c != null) {
      return x.Tax_Rate__c;
    }
    String module = b.Site__r?.Module__c;
    return module == null ? 0 : PMS_ModuleConfig.defaultTaxRate(module);
  }

  private static String zone(PMS_Booking__c b) {
    String z = b.Site__r?.Time_Zone__c;
    return String.isBlank(z) ? FALLBACK_TZ : z;
  }

  private static Datetime cutOffAt(PMS_Booking__c b, PMS_Extra__c x) {
    Integer hours = x.Cut_Off_Hours__c == null
      ? 0
      : x.Cut_Off_Hours__c.intValue();
    return b.Start__c.addHours(-hours);
  }

  /** Dates the extra's quantity is counted on: the arrival date, or each night for night-based extras. */
  private static List<Date> serviceDates(PMS_Booking__c b, PMS_Extra__c x) {
    Date arrival = PMS_DateUtil.toLocalDate(b.Start__c, zone(b));
    List<Date> dates = new List<Date>{ arrival };
    if (!isNightBased(x)) {
      return dates;
    }
    Date departure = b.End__c == null
      ? arrival.addDays(1)
      : PMS_DateUtil.toLocalDate(b.End__c, zone(b));
    Integer nights = Math.max(1, arrival.daysBetween(departure));
    if (nights > MAX_NIGHT_LINES) {
      throw new PMS_Exception(
        x.Name +
        ' can\'t be booked per night for a stay this long. Please contact us.'
      );
    }
    dates = new List<Date>();
    for (Integer i = 0; i < nights; i++) {
      dates.add(arrival.addDays(i));
    }
    return dates;
  }

  private static String describe(PMS_Extra__c x, Integer qty, Date d) {
    String s = x.Name + ' x ' + qty;
    if (isNightBased(x)) {
      s += ' (night of ' + String.valueOf(d) + ')';
    }
    return x.Pay_At_Property__c == true ? s + ' (pay at property)' : s;
  }

  // ------------------------------------------------------------------ data access (system mode, see class doc)

  private static PMS_Booking__c loadBooking(Id bookingId) {
    Map<Id, PMS_Booking__c> m = loadBookings(new Set<Id>{ bookingId });
    if (bookingId == null || !m.containsKey(bookingId)) {
      throw new PMS_Exception('Booking not found.');
    }
    return m.get(bookingId);
  }

  private static Map<Id, PMS_Booking__c> loadBookings(Set<Id> bookingIds) {
    Set<Id> ids = bookingIds.clone();
    ids.remove(null);
    return new Map<Id, PMS_Booking__c>(
      [
        SELECT
          Id,
          Name,
          Account__c,
          Site__c,
          Site__r.Module__c,
          Site__r.Time_Zone__c,
          Site__r.Currency_Code__c,
          Start__c,
          End__c,
          Status__c,
          Adults__c,
          Children__c
        FROM PMS_Booking__c
        WHERE Id IN :ids
        LIMIT 200
      ]
    );
  }

  /** forUpdate takes row locks, so the capacity count that follows sees every committed charge. No ORDER BY: not allowed with locks. */
  private static Map<Id, PMS_Extra__c> queryExtras(
    Set<Id> ids,
    Boolean forUpdate
  ) {
    if (forUpdate) {
      return new Map<Id, PMS_Extra__c>(
        [
          SELECT
            Id,
            Name,
            Site__c,
            Charge_Type__c,
            Pricing_Basis__c,
            Unit_Price__c,
            Tax_Rate__c,
            Active__c,
            Bookable_At__c,
            Daily_Cap__c,
            Max_Qty_Per_Booking__c,
            Cut_Off_Hours__c,
            Pay_At_Property__c
          FROM PMS_Extra__c
          WHERE Id IN :ids
          FOR UPDATE
        ]
      );
    }
    return new Map<Id, PMS_Extra__c>(
      [
        SELECT
          Id,
          Name,
          Site__c,
          Charge_Type__c,
          Pricing_Basis__c,
          Unit_Price__c,
          Tax_Rate__c,
          Active__c,
          Bookable_At__c,
          Daily_Cap__c,
          Max_Qty_Per_Booking__c,
          Cut_Off_Hours__c,
          Pay_At_Property__c
        FROM PMS_Extra__c
        WHERE Id IN :ids
      ]
    );
  }

  private static Map<Id, List<PMS_Charge__c>> chargesByBooking(
    Set<Id> bookingIds,
    Set<Id> extraIds
  ) {
    Map<Id, List<PMS_Charge__c>> m = new Map<Id, List<PMS_Charge__c>>();
    for (PMS_Charge__c c : [
      SELECT Booking__c, Extra__c, Service_Date__c, Quantity__c, Invoice__c
      FROM PMS_Charge__c
      WHERE
        Booking__c IN :bookingIds
        AND Extra__c IN :extraIds
        AND Status__c != 'Void'
      LIMIT 10000
    ]) {
      if (!m.containsKey(c.Booking__c)) {
        m.put(c.Booking__c, new List<PMS_Charge__c>());
      }
      m.get(c.Booking__c).add(c);
    }
    return m;
  }

  /** Quantity sold per extra and date over the bookings' stay dates, across all non-cancelled bookings. */
  private static Map<String, Decimal> capUsage(
    Set<Id> extraIds,
    List<PMS_Booking__c> bookings
  ) {
    Date fromDate;
    Date toDate;
    for (PMS_Booking__c b : bookings) {
      if (b.Start__c == null) {
        continue;
      }
      Date a = PMS_DateUtil.toLocalDate(b.Start__c, zone(b));
      Date z = b.End__c == null
        ? a
        : PMS_DateUtil.toLocalDate(b.End__c, zone(b));
      fromDate = fromDate == null || a < fromDate ? a : fromDate;
      toDate = toDate == null || z > toDate ? z : toDate;
    }
    Map<String, Decimal> usage = new Map<String, Decimal>();
    if (fromDate == null) {
      return usage;
    }
    for (AggregateResult ar : [
      SELECT Extra__c ex, Service_Date__c dt, SUM(Quantity__c) qty
      FROM PMS_Charge__c
      WHERE
        Extra__c IN :extraIds
        AND Service_Date__c >= :fromDate
        AND Service_Date__c <= :toDate
        AND Status__c != 'Void'
        AND (Booking__c = NULL
        OR Booking__r.Status__c NOT IN ('Cancelled', 'No Show'))
      GROUP BY Extra__c, Service_Date__c
    ]) {
      usage.put(
        usageKey((Id) ar.get('ex'), (Date) ar.get('dt')),
        (Decimal) ar.get('qty')
      );
    }
    return usage;
  }

  private static String usageKey(Id extraId, Date d) {
    return extraId + '|' + String.valueOf(d);
  }

  /** The newest unpaid prepayment invoice of the booking, locked; null when none (then charges stay Pending). */
  private static Id lockOpenInvoice(Id bookingId) {
    List<PMS_Invoice__c> latest = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE
        Booking__c = :bookingId
        AND Status__c IN ('Issued', 'Overdue')
        AND Amount_Paid__c = 0
      ORDER BY CreatedDate DESC
      LIMIT 1
    ];
    if (latest.isEmpty()) {
      return null;
    }
    List<PMS_Invoice__c> locked = [
      SELECT Id, Status__c, Amount_Paid__c
      FROM PMS_Invoice__c
      WHERE Id = :latest[0].Id
      FOR UPDATE
    ];
    // a payment may have landed between the two reads
    return locked.isEmpty() ||
      (locked[0].Status__c != 'Issued' &&
      locked[0].Status__c != 'Overdue') ||
      (locked[0].Amount_Paid__c != null &&
      locked[0].Amount_Paid__c > 0)
      ? null
      : locked[0].Id;
  }

  private static Decimal nz(Decimal d) {
    return d == null ? 0 : d;
  }
}
