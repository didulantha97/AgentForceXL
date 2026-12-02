/**
 * Aura-facing shapes and glue for extras (PMS_ExtrasService, Core). Core DTOs are not returned to Aura directly:
 * these Experience-owned rows are, so serialisation never depends on another package's classes.
 * Callers (portal, guest link, booking site) verify access to the booking first, then use these methods.
 * The page only ever sends extra ids and quantities.
 */
public inherited sharing class PMS_ExtraRows {
  public class OfferRow {
    @AuraEnabled
    public Id extraId;
    @AuraEnabled
    public String name;
    @AuraEnabled
    public String description;
    @AuraEnabled
    public String pricingBasis;
    @AuraEnabled
    public Decimal unitGross;
    @AuraEnabled
    public Decimal unitNet;
    @AuraEnabled
    public Decimal taxRate;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public Boolean payAtProperty;
    @AuraEnabled
    public Integer qtyOnBooking;
    @AuraEnabled
    public Integer maxAddQty;
    @AuraEnabled
    public Boolean soldOut;
    @AuraEnabled
    public Boolean pastCutOff;
    @AuraEnabled
    public Datetime cutOffAt;
    @AuraEnabled
    public Boolean removable;
  }

  public class BookingExtras {
    @AuraEnabled
    public Id bookingId;
    @AuraEnabled
    public String bookingNumber;
    @AuraEnabled
    public String title;
    @AuraEnabled
    public String siteName;
    @AuraEnabled
    public Datetime startAt;
    @AuraEnabled
    public Datetime endAt;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public List<OfferRow> offers = new List<OfferRow>();
    /** Set after an add: gross of what was just added, and the part payable online now. */
    @AuraEnabled
    public Decimal addedGross;
    @AuraEnabled
    public Decimal addedOnline;
    @AuraEnabled
    public Boolean addedToInvoice;
    @AuraEnabled
    public Boolean alreadyAdded = false;
  }

  /** What the page sends: [{"extraId":"a0X...","qty":2}]. */
  private class SelRow {
    Id extraId;
    Integer qty;
  }

  public static List<PMS_ExtrasService.Selection> parse(String json) {
    List<SelRow> rows;
    try {
      rows = (List<SelRow>) System.JSON.deserialize(json, List<SelRow>.class);
    } catch (Exception e) {
      throw new PMS_Exception('Choose at least one extra.');
    }
    List<PMS_ExtrasService.Selection> sels = new List<PMS_ExtrasService.Selection>();
    for (SelRow r : rows == null ? new List<SelRow>() : rows) {
      if (r != null) {
        sels.add(new PMS_ExtrasService.Selection(r.extraId, r.qty));
      }
    }
    return sels;
  }

  public static BookingExtras view(PMS_Booking__c b, String context) {
    return build(b, PMS_ExtrasService.listAvailable(b.Id, context));
  }

  public static BookingExtras build(
    PMS_Booking__c b,
    List<PMS_ExtrasService.Offer> offers
  ) {
    BookingExtras v = new BookingExtras();
    v.bookingId = b.Id;
    v.bookingNumber = b.Name;
    v.siteName = b.Site__r?.Name;
    v.title = b.Site__r?.Name == null
      ? b.Name
      : b.Site__r.Name + ' (' + b.Name + ')';
    v.startAt = b.Start__c;
    v.endAt = b.End__c;
    for (PMS_ExtrasService.Offer o : offers) {
      OfferRow r = new OfferRow();
      r.extraId = o.extraId;
      r.name = o.name;
      r.description = o.description;
      r.pricingBasis = o.pricingBasis;
      r.unitGross = o.unitGross;
      r.unitNet = o.unitNet;
      r.taxRate = o.taxRate;
      r.currencyCode = o.currencyCode;
      r.payAtProperty = o.payAtProperty;
      r.qtyOnBooking = o.qtyOnBooking;
      r.maxAddQty = o.maxAddQty;
      r.soldOut = o.soldOut;
      r.pastCutOff = o.pastCutOff;
      r.cutOffAt = o.cutOffAt;
      r.removable = o.removable;
      v.offers.add(r);
      v.currencyCode = v.currencyCode == null ? o.currencyCode : v.currencyCode;
    }
    return v;
  }

  /** Adds the selections to a verified booking and returns the refreshed view. */
  public static BookingExtras add(
    PMS_Booking__c b,
    String selectionsJson,
    String context,
    Boolean attachToOpenInvoice
  ) {
    PMS_ExtrasService.AddResult r = PMS_ExtrasService.add(
      b.Id,
      parse(selectionsJson),
      context,
      attachToOpenInvoice
    );
    BookingExtras v = view(b, context);
    v.addedGross = r.gross;
    v.addedOnline = r.grossOnline;
    v.addedToInvoice = r.invoiced;
    return v;
  }

  /** "checkin" and "portal" are the only contexts a page may ask for; anything else is the portal. */
  public static String contextOf(String fromPage) {
    return fromPage != null &&
      fromPage.toLowerCase() == 'checkin'
      ? PMS_ExtrasService.CTX_CHECKIN
      : PMS_ExtrasService.CTX_PORTAL;
  }
}
