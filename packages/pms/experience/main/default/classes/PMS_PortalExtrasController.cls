/**
 * Extras (upsells) for the customer portal (LWC pmsMyExtras, and pmsMyCheckIn at check-in).
 * Runs without sharing; every call is pinned to the signed-in user's account (User.Contact.AccountId) through
 * PMS_CheckInService.resolveForAccount, which answers "Booking not found." for a booking that is not theirs or does
 * not exist. The page sends booking id, extra id and quantity only; prices, VAT, caps and cut-offs are server-side
 * in PMS_ExtrasService (Core).
 */
public without sharing class PMS_PortalExtrasController {
  private static final Integer MAX_BOOKINGS = 10;

  /** Upcoming and current hotel stays of the account with the extras each can still add. context: portal | checkin. */
  @AuraEnabled
  public static List<PMS_ExtraRows.BookingExtras> getMyExtras(String context) {
    try {
      Id acct = PMS_PortalContext.accountId();
      String ctx = PMS_ExtraRows.contextOf(context);
      Datetime now = Datetime.now();
      Map<Id, PMS_Booking__c> bookings = new Map<Id, PMS_Booking__c>(
        [
          SELECT Id, Name, Start__c, End__c, Site__r.Name
          FROM PMS_Booking__c
          WHERE
            Account__c = :acct
            AND Status__c IN ('Tentative', 'Confirmed', 'Active')
            AND End__c >= :now
            AND Site__r.Module__c = 'Hotel'
          ORDER BY Start__c
          LIMIT :MAX_BOOKINGS
        ]
      );
      List<PMS_ExtraRows.BookingExtras> out = new List<PMS_ExtraRows.BookingExtras>();
      if (bookings.isEmpty()) {
        return out;
      }
      Map<Id, List<PMS_ExtrasService.Offer>> offers = PMS_ExtrasService.listAvailable(
        bookings.keySet(),
        ctx
      );
      for (PMS_Booking__c b : bookings.values()) {
        List<PMS_ExtrasService.Offer> o = offers.get(b.Id);
        if (o != null && !o.isEmpty()) {
          out.add(PMS_ExtraRows.build(b, o));
        }
      }
      return out;
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal extras');
    }
  }

  @AuraEnabled
  public static PMS_ExtraRows.BookingExtras getBookingExtras(
    Id bookingId,
    String context
  ) {
    try {
      PMS_Booking__c b = mine(bookingId);
      return PMS_ExtraRows.view(b, PMS_ExtraRows.contextOf(context));
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal extras');
    }
  }

  /** selectionsJson is [{"extraId":"...","qty":1}]. All or nothing. Charges stay Pending for the next invoice run. */
  @AuraEnabled
  public static PMS_ExtraRows.BookingExtras addExtras(
    Id bookingId,
    String selectionsJson,
    String context
  ) {
    try {
      PMS_Booking__c b = mine(bookingId);
      return PMS_ExtraRows.add(
        b,
        selectionsJson,
        PMS_ExtraRows.contextOf(context),
        false
      );
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal extras');
    }
  }

  @AuraEnabled
  public static PMS_ExtraRows.BookingExtras removeExtra(
    Id bookingId,
    Id extraId,
    String context
  ) {
    try {
      PMS_Booking__c b = mine(bookingId);
      PMS_ExtrasService.remove(b.Id, extraId);
      return PMS_ExtraRows.view(b, PMS_ExtraRows.contextOf(context));
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal extras');
    }
  }

  private static PMS_Booking__c mine(Id bookingId) {
    return PMS_CheckInService.resolveForAccount(
      bookingId,
      PMS_PortalContext.accountId()
    );
  }
}
