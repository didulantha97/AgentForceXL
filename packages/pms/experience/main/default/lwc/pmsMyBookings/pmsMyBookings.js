import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import { flag, format, formatDate, formatMoney, isTrue } from "c/pmsUiUtils";

/** An appointment's start and end in the site's time zone: "Jan 5, 2026, 9:00 AM – 10:00 AM". */
function appointmentRange(b, template) {
  const start = new Date(b.startAt);
  if (Number.isNaN(start.getTime())) return "";
  const zone = b.timeZone || undefined;
  let dateTime;
  let time;
  try {
    dateTime = new Intl.DateTimeFormat(undefined, {
      dateStyle: "medium",
      timeStyle: "short",
      timeZone: zone
    });
    time = new Intl.DateTimeFormat(undefined, {
      timeStyle: "short",
      timeZone: zone
    });
  } catch {
    // an unknown zone id: fall back to the browser's zone
    dateTime = new Intl.DateTimeFormat(undefined, {
      dateStyle: "medium",
      timeStyle: "short"
    });
    time = new Intl.DateTimeFormat(undefined, { timeStyle: "short" });
  }
  const end = b.endAt ? new Date(b.endAt) : null;
  return format(
    template,
    dateTime.format(start),
    end && !Number.isNaN(end.getTime()) ? time.format(end) : ""
  );
}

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
    return this.limit(this.visible).map((b) => {
      const appointment = b.kind === "Appointment";
      return {
        ...b,
        title: appointment
          ? [b.serviceName || b.kind, b.practitionerName]
              .filter(Boolean)
              .join(" · ")
          : [b.kind, b.spaceName || b.name].filter(Boolean).join(": "),
        datesLabel:
          dates && b.startAt
            ? appointment
              ? appointmentRange(b, this.labels.dateRange)
              : format(
                  this.labels.dateRange,
                  formatDate(b.startAt),
                  formatDate(b.endAt)
                )
            : "",
        showBalance: balance && b.balance > 0,
        balanceLabel: balance
          ? this.labels.balance + " " + formatMoney(b.balance, b.currencyCode)
          : ""
      };
    });
  }
}
