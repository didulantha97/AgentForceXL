import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getRequests from "@salesforce/apex/PMS_PortalController.getRequests";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import createRequest from "@salesforce/apex/PMS_PortalController.createRequest";
import { errorText, flag, format, formatDate } from "c/pmsUiUtils";

/** The customer's service requests (cases) with an optional "new request" form. */
export default class PmsMyRequests extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showNewRequest;
  @api showClosed;
  @api showBookingPicker;

  requests = [];
  bookings = [];
  bookingsLoaded = false;

  formOpen = false;
  saving = false;
  formError;
  subject = "";
  description = "";
  bookingId = "";
  entryPermission = false;
  category = "General";

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.requests = (await getRequests()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.requestsTitle;
  }
  get defaultEmpty() {
    return this.labels.requestsEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get canCreate() {
    return flag(this.showNewRequest);
  }
  get showNewButton() {
    return !this.formOpen;
  }
  get pickerVisible() {
    return flag(this.showBookingPicker) && this.bookings.length > 0;
  }
  get visible() {
    return flag(this.showClosed)
      ? this.requests
      : this.requests.filter((r) => r.isOpen);
  }
  get isEmpty() {
    return this.visible.length === 0;
  }
  get rows() {
    return this.limit(this.visible).map((r) => ({
      ...r,
      metaLabel: [
        r.caseNumber,
        format(this.labels.requestOpened, formatDate(r.createdDate))
      ]
        .filter(Boolean)
        .join(" - "),
      scheduledLabel: r.scheduledDate
        ? format(this.labels.requestScheduled, formatDate(r.scheduledDate))
        : "",
      placeLabel: [r.siteName, r.spaceName].filter(Boolean).join(", ")
    }));
  }
  get categoryOptions() {
    return [
      { label: this.labels.requestCatMaintenance, value: "Maintenance" },
      { label: this.labels.requestCatBilling, value: "Billing" },
      { label: this.labels.requestCatGeneral, value: "General" }
    ];
  }
  get bookingOptions() {
    return [{ label: this.labels.requestNoBooking, value: "" }].concat(
      this.bookings.map((b) => ({ label: b.label, value: b.id }))
    );
  }
  get selectedIsLease() {
    const b = this.bookings.find((x) => x.id === this.bookingId);
    return !!b && b.kind === "Lease";
  }
  get submitDisabled() {
    return this.saving || !this.subject || !this.subject.trim();
  }
  get submitLabel() {
    return this.saving ? this.labels.requestSending : this.labels.requestSubmit;
  }

  async openForm() {
    this.formOpen = true;
    this.formError = undefined;
    this.notice = undefined;
    if (flag(this.showBookingPicker) && !this.bookingsLoaded) {
      try {
        this.bookings = (await getBookings()) || [];
        this.bookingsLoaded = true;
      } catch {
        // the picker is optional: the request can still be sent without a booking
        this.bookings = [];
      }
    }
  }
  cancelForm() {
    this.formOpen = false;
    this.resetForm();
  }
  resetForm() {
    this.subject = "";
    this.description = "";
    this.bookingId = "";
    this.entryPermission = false;
    this.category = "General";
    this.formError = undefined;
  }
  handleSubject(e) {
    this.subject = e.detail.value;
  }
  handleDescription(e) {
    this.description = e.detail.value;
  }
  handleCategory(e) {
    this.category = e.detail.value;
  }
  handleBooking(e) {
    this.bookingId = e.detail.value;
    if (!this.selectedIsLease) this.entryPermission = false;
  }
  handleEntry(e) {
    this.entryPermission = e.detail.checked;
  }

  async handleSubmit(event) {
    event.preventDefault();
    if (this.submitDisabled) return; // blocks double submit while a request is in flight
    this.saving = true;
    this.formError = undefined;
    try {
      const caseNumber = await createRequest({
        subject: this.subject,
        description: this.description,
        bookingId: this.bookingId || null,
        entryPermission: this.entryPermission,
        category: this.category
      });
      this.notice = format(this.labels.requestThanks, caseNumber);
      this.formOpen = false;
      this.resetForm();
      try {
        this.requests = (await getRequests()) || [];
      } catch {
        // the request is saved; the list refreshes on the next load
      }
    } catch (e) {
      this.formError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.saving = false;
    }
  }
}
