import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getMyExtras from "@salesforce/apex/PMS_PortalExtrasController.getMyExtras";
import getBookingExtras from "@salesforce/apex/PMS_PortalExtrasController.getBookingExtras";
import addPortalExtras from "@salesforce/apex/PMS_PortalExtrasController.addExtras";
import removePortalExtra from "@salesforce/apex/PMS_PortalExtrasController.removeExtra";
import getGuestExtras from "@salesforce/apex/PMS_GuestCheckInController.getExtras";
import addGuestExtras from "@salesforce/apex/PMS_GuestCheckInController.addExtras";
import removeGuestExtra from "@salesforce/apex/PMS_GuestCheckInController.removeExtra";
import { errorText, format, formatDate, formatMoney } from "c/pmsUiUtils";

/**
 * Extras (upsells) for a guest's upcoming stays: breakfast, parking, late check-out. Prices, VAT, daily caps and
 * cut-offs come from the server; the page only sends extra ids and quantities.
 *
 * Three ways in, all through the same server rules:
 *  - on a portal page with no bookingId: every upcoming stay of the signed-in customer (account scoped);
 *  - with bookingId (portal): one stay, e.g. inside pmsMyCheckIn (context "checkin");
 *  - with bookingId + accessKey: the emailed check-in link on the public site (booking id + secret key).
 * bookingId, accessKey and context are set by parent components, not in Experience Builder.
 */
export default class PmsMyExtras extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  /** Internal: show one booking only. */
  @api bookingId;
  /** Internal: the secret of the emailed check-in link (guest path). */
  @api accessKey;
  /** Internal: "portal" (default) or "checkin". */
  @api context;

  bookings = [];
  qty = {};
  busyId;
  actionError;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  get isGuestLink() {
    return !!(this.bookingId && this.accessKey);
  }
  get ctx() {
    return this.context === "checkin" ? "checkin" : "portal";
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      if (this.isGuestLink) {
        this.bookings = [
          await getGuestExtras({
            bookingId: this.bookingId,
            key: this.accessKey
          })
        ];
      } else if (this.bookingId) {
        this.bookings = [
          await getBookingExtras({
            bookingId: this.bookingId,
            context: this.ctx
          })
        ];
      } else {
        this.bookings = (await getMyExtras({ context: this.ctx })) || [];
      }
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.extrasTitle;
  }
  get defaultEmpty() {
    return this.labels.extrasEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }

  basisLabel(basis) {
    return (
      {
        "Per Stay": this.labels.extrasBasisStay,
        "Per Night": this.labels.extrasBasisNight,
        "Per Person": this.labels.extrasBasisPerson,
        "Per Person Per Night": this.labels.extrasBasisPersonNight
      }[basis] || ""
    );
  }

  get groups() {
    return this.limit(this.bookings)
      .filter((b) => b && b.offers && b.offers.length)
      .map((b) => ({
        key: b.bookingId,
        title: b.title,
        dates: b.startAt
          ? format(
              this.labels.dateRange,
              formatDate(b.startAt),
              formatDate(b.endAt)
            )
          : "",
        offers: b.offers.map((o) => {
          const canAdd = o.maxAddQty > 0 && !o.soldOut && !o.pastCutOff;
          const value = this.qty[o.extraId] || 1;
          return {
            ...o,
            key: b.bookingId + o.extraId,
            bookingId: b.bookingId,
            priceText:
              `${formatMoney(o.unitGross, o.currencyCode)} ${this.basisLabel(o.pricingBasis)} ${this.labels.extrasInclTax}`.trim(),
            onBookingText:
              o.qtyOnBooking > 0
                ? format(this.labels.extrasOnBooking, o.qtyOnBooking)
                : "",
            note: o.soldOut
              ? this.labels.extrasSoldOut
              : o.pastCutOff && o.qtyOnBooking === 0
                ? this.labels.extrasClosed
                : "",
            canAdd,
            canRemove: o.removable === true,
            value,
            max: o.maxAddQty,
            qtyLabel: format(this.labels.extrasQtyFor, o.name),
            addAria: format(this.labels.extrasAddAria, o.name),
            removeAria: format(this.labels.extrasRemoveAria, o.name),
            working: this.busyId === b.bookingId + o.extraId
          };
        })
      }));
  }
  get isEmpty() {
    return this.groups.length === 0;
  }

  handleQty(event) {
    const id = event.target.dataset.extra;
    const max = parseInt(event.target.dataset.max, 10) || 1;
    const n = parseInt(event.detail.value, 10);
    this.qty = {
      ...this.qty,
      [id]: Number.isNaN(n) ? 1 : Math.max(1, Math.min(n, max))
    };
  }

  replaceBooking(updated) {
    this.bookings = this.bookings.map((b) => {
      return b.bookingId === updated.bookingId ? updated : b;
    });
  }

  async handleAdd(event) {
    const { booking, extra } = event.currentTarget.dataset;
    if (this.busyId) return; // blocks a double click
    const row = this.groups
      .find((g) => g.key === booking)
      ?.offers.find((o) => o.extraId === extra);
    if (!row) return;
    this.busyId = booking + extra;
    this.actionError = undefined;
    this.notice = undefined;
    try {
      const selectionsJson = JSON.stringify([
        { extraId: extra, qty: row.value }
      ]);
      const updated = this.isGuestLink
        ? await addGuestExtras({
            bookingId: booking,
            key: this.accessKey,
            selectionsJson
          })
        : await addPortalExtras({
            bookingId: booking,
            selectionsJson,
            context: this.ctx
          });
      this.replaceBooking(updated);
      this.qty = { ...this.qty, [extra]: 1 };
      this.notice = format(
        this.labels.extrasAddedNotice,
        formatMoney(updated.addedGross, updated.currencyCode)
      );
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busyId = undefined;
    }
  }

  async handleRemove(event) {
    const { booking, extra } = event.currentTarget.dataset;
    if (this.busyId) return;
    this.busyId = booking + extra;
    this.actionError = undefined;
    this.notice = undefined;
    try {
      const updated = this.isGuestLink
        ? await removeGuestExtra({
            bookingId: booking,
            key: this.accessKey,
            extraId: extra
          })
        : await removePortalExtra({
            bookingId: booking,
            extraId: extra,
            context: this.ctx
          });
      this.replaceBooking(updated);
      this.notice = this.labels.extrasRemovedNotice;
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busyId = undefined;
    }
  }
}
