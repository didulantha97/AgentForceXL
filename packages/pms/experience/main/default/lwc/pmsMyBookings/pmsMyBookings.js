import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import { flag, format, formatDate, formatMoney, isTrue } from "c/pmsUiUtils";

/** The customer's bookings (stays, appointments, leases) as cards, a list or a compact list. */
export default class PmsMyBookings extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showStatus;
  @api showDates;
  @api showBalance;
  /** true hides bookings that have already ended. */
  @api upcomingOnly;

  bookings = [];

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.bookings = (await getBookings()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.bookingsTitle;
  }
  get defaultEmpty() {
    return this.labels.bookingsEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get statusVisible() {
    return flag(this.showStatus);
  }
  get visible() {
    const now = Date.now();
    return isTrue(this.upcomingOnly)
      ? this.bookings.filter(
          (b) => !b.endAt || new Date(b.endAt).getTime() >= now
        )
      : this.bookings;
  }
  get isEmpty() {
    return this.visible.length === 0;
  }
  get rows() {
    const dates = flag(this.showDates);
    const balance = flag(this.showBalance);
    return this.limit(this.visible).map((b) => ({
      ...b,
      title: [b.kind, b.spaceName || b.name].filter(Boolean).join(": "),
      datesLabel:
        dates && b.startAt
          ? format(
              this.labels.dateRange,
              formatDate(b.startAt),
              formatDate(b.endAt)
            )
          : "",
      showBalance: balance && b.balance > 0,
      balanceLabel: balance
        ? this.labels.balance + " " + formatMoney(b.balance, b.currencyCode)
        : ""
    }));
  }
}
