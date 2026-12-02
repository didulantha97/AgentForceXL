import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getCheckIns from "@salesforce/apex/PMS_PortalCheckInController.getCheckIns";
import submitCheckIn from "@salesforce/apex/PMS_PortalCheckInController.submitCheckIn";
import { errorText, flag, isTrue } from "c/pmsUiUtils";

/**
 * Online check-in for signed-in customers: arrival details, ID image, signed registration card (hotel stays),
 * health questionnaire (appointments) or move-in details (leases), using the same form and server rules as the
 * emailed-link page. For hotel stays the guest can also add check-in extras.
 */
export default class PmsMyCheckIn extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api requireId;
  @api requireSignature;
  @api showExtras;
  @api accentColor;

  items = [];
  busyId;
  formErrors = {};

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.items = (await getCheckIns()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.checkinTitle;
  }
  get defaultEmpty() {
    return this.labels.checkinEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get idRequired() {
    return isTrue(this.requireId);
  }
  get signatureRequired() {
    return isTrue(this.requireSignature);
  }
  get isEmpty() {
    return this.items.length === 0;
  }
  get rows() {
    const extras = flag(this.showExtras);
    return this.items.map((e) => ({
      ...e,
      key: e.bookingId,
      source: e, // stable object for the form: a new one on every render would reset what the guest typed
      open: !e.done,
      busy: this.busyId === e.bookingId,
      formError: this.formErrors[e.bookingId],
      withExtras: extras && e.kind === "hotel"
    }));
  }

  async handleSubmit(event) {
    const { bookingId, formJson } = event.detail;
    if (this.busyId) return; // blocks a double submit; the server also refuses a second check-in
    this.busyId = bookingId;
    this.formErrors = { ...this.formErrors, [bookingId]: undefined };
    this.notice = undefined;
    try {
      this.items = (await submitCheckIn({ bookingId, formJson })) || [];
      this.notice = this.labels.checkinThanks;
    } catch (e) {
      this.formErrors = {
        ...this.formErrors,
        [bookingId]: errorText(e, this.labels.errorGeneric)
      };
    } finally {
      this.busyId = undefined;
    }
  }
}
