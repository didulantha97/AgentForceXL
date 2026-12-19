import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getBooking from "@salesforce/apex/PMS_BookingManageController.getBooking";
import quoteCancel from "@salesforce/apex/PMS_BookingManageController.quoteCancel";
import cancelBooking from "@salesforce/apex/PMS_BookingManageController.cancelBooking";
import quoteChange from "@salesforce/apex/PMS_BookingManageController.quoteChange";
import changeDates from "@salesforce/apex/PMS_BookingManageController.changeDates";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import { errorText, flag, format, formatDate, formatMoney } from "c/pmsUiUtils";

/**
 * Guest "manage my booking": terms, change dates, cancel. Works in the signed-in portal (booking picked from
 * the list or ?bookingId=) and on the guest-link page (?bookingId=...&key=...). The server decides access;
 * the key is only passed through and never displayed.
 */
export default class PmsMyBookingManage extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api allowDateChange;
  @api allowCancel;
  @api showPolicy;
  @api accentColor;

  bookingId;
  accessKey;
  view;
  choices = [];
  changing = false;
  newStart;
  newEnd;
  changeQuote;
  cancelQuote;
  reason = "";
  dialog; // "cancel" | "change"
  busy = false;
  notFound = false;
  actionError;

  connectedCallback() {
    loadPortalFonts(this);
    const p = new URLSearchParams(window.location.search || "");
    this.bookingId = p.get("bookingId") || p.get("id") || undefined;
    this.accessKey = p.get("key") || p.get("k") || undefined;
    if (this.bookingId) {
      this.load();
    } else {
      this.loadChoices();
    }
  }

  renderedCallback() {
    if (this.dialog && !this._focused) {
      const first = this.template.querySelector("[data-first]");
      if (first) {
        first.focus();
        this._focused = true;
      }
    }
  }

  async loadChoices() {
    this.loading = true;
    this.error = undefined;
    try {
      const rows = (await getBookings()) || [];
      const now = Date.now();
      this.choices = rows.filter(
        (b) =>
          (b.kind === "Hotel stay" || b.kind === "Stay") && // appointments are not manageable here
          (b.status === "Confirmed" || b.status === "Tentative") &&
          b.startAt &&
          new Date(b.startAt).getTime() > now
      );
      if (this.choices.length === 1) {
        this.pick(this.choices[0].id);
      }
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  pick(id) {
    this.bookingId = id;
    this.load();
  }

  handlePick(event) {
    this.pick(event.currentTarget.dataset.id);
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    this.notFound = false;
    try {
      this.view = await getBooking({
        bookingId: this.bookingId,
        accessKey: this.accessKey
      });
    } catch (e) {
      this.view = undefined;
      this.notFound = true;
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  // ---- display
  get defaultHeading() {
    return this.labels.manageTitle;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get showPicker() {
    return !this.bookingId && !this.loading && !this.error;
  }
  get hasChoices() {
    return this.choices.length > 0;
  }
  get pickerRows() {
    return this.choices.map((b) => ({
      id: b.id,
      label:
        (b.spaceName || b.name) +
        " (" +
        format(
          this.labels.dateRange,
          formatDate(b.startAt),
          formatDate(b.endAt)
        ) +
        ")"
    }));
  }
  get showBooking() {
    return !!this.view && !this.loading;
  }
  get arrival() {
    return formatDate(this.view.startDate);
  }
  get departure() {
    return formatDate(this.view.endDate);
  }
  get totalText() {
    return formatMoney(this.view.total, this.view.currencyCode);
  }
  get paidText() {
    return formatMoney(this.view.paid || 0, this.view.currencyCode);
  }
  get termsVisible() {
    return (
      flag(this.showPolicy) &&
      !!(
        this.view.guestTerms ||
        this.view.freeCancelUntil ||
        this.view.nonRefundable
      )
    );
  }
  get freeUntilText() {
    return this.view.freeCancelUntil && !this.view.nonRefundable
      ? format(
          this.labels.manageFreeUntil,
          this.view.freeCancelUntil
            ? new Date(this.view.freeCancelUntil).toLocaleString()
            : ""
        )
      : "";
  }
  get cancelAllowed() {
    return flag(this.allowCancel);
  }
  get changeAllowed() {
    return flag(this.allowDateChange);
  }
  get canCancel() {
    return this.cancelAllowed && this.view.canCancel;
  }
  get canChange() {
    return this.changeAllowed && this.view.canChange;
  }
  get cancelBlocked() {
    return this.cancelAllowed && !this.view.canCancel
      ? this.view.cancelBlockedReason
      : "";
  }
  get changeBlocked() {
    return this.changeAllowed && !this.view.canChange
      ? this.view.changeBlockedReason
      : "";
  }
  get changeToggleLabel() {
    return this.labels.manageChangeDates;
  }
  get checkLabel() {
    return this.busy
      ? this.labels.manageChecking
      : this.labels.manageCheckPrice;
  }
  get checkDisabled() {
    return this.busy || !this.newStart || !this.newEnd;
  }
  get minDate() {
    return new Date().toISOString().slice(0, 10);
  }

  // ---- quotes as sentences
  get changeLines() {
    const q = this.changeQuote;
    if (!q || !q.allowed) return [];
    const L = this.labels;
    const money = (v) => formatMoney(v, q.currencyCode);
    const lines = [L.manageNewTotal + ": " + money(q.newTotal)];
    if (q.additionalDue > 0)
      lines.push(format(L.manageAdditionalDue, money(q.additionalDue)));
    else if (q.refund > 0)
      lines.push(
        format(
          q.refundManual ? L.manageRefundManual : L.manageRefundDue,
          money(q.refund)
        )
      );
    else lines.push(L.manageNoPriceChange);
    if (q.roomChanged) lines.push(L.manageRoomChanged);
    return lines;
  }
  get changeBlockedText() {
    return this.changeQuote && !this.changeQuote.allowed
      ? this.changeQuote.blockedReason
      : "";
  }
  get canConfirmChange() {
    return !!this.changeQuote && this.changeQuote.allowed && !this.busy;
  }
  get cancelLines() {
    const q = this.cancelQuote;
    if (!q) return [];
    const L = this.labels;
    const money = (v) => formatMoney(v, q.currencyCode);
    const lines = [];
    if (q.fee > 0) lines.push(format(L.manageFee, money(q.fee)));
    if (q.refund > 0)
      lines.push(
        format(
          q.refundManual ? L.manageRefundManual : L.manageRefundDue,
          money(q.refund)
        )
      );
    else lines.push(L.manageNoRefund);
    if (q.owed > 0) lines.push(format(L.manageOwed, money(q.owed)));
    return lines;
  }
  get dialogOpen() {
    return !!this.dialog;
  }
  get isCancelDialog() {
    return this.dialog === "cancel";
  }
  get dialogTitle() {
    return this.isCancelDialog
      ? this.labels.manageConfirmCancelTitle
      : this.labels.manageConfirmChangeTitle;
  }
  get dialogLines() {
    return this.isCancelDialog ? this.cancelLines : this.changeLines;
  }
  get dialogConfirmLabel() {
    if (this.busy) return this.labels.manageWorking;
    return this.isCancelDialog
      ? this.labels.manageConfirmCancel
      : this.labels.manageConfirmChange;
  }
  get dialogKeepLabel() {
    return this.isCancelDialog ? this.labels.manageKeep : this.labels.cancel;
  }

  // ---- handlers
  toggleChange() {
    this.changing = !this.changing;
    this.changeQuote = undefined;
    this.actionError = undefined;
  }
  handleStart(e) {
    this.newStart = e.detail.value;
    this.changeQuote = undefined;
  }
  handleEnd(e) {
    this.newEnd = e.detail.value;
    this.changeQuote = undefined;
  }
  handleReason(e) {
    this.reason = e.detail.value;
  }

  async checkPrice() {
    this.busy = true;
    this.actionError = undefined;
    try {
      this.changeQuote = await quoteChange({
        bookingId: this.bookingId,
        accessKey: this.accessKey,
        newStart: this.newStart,
        newEnd: this.newEnd
      });
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  openChangeDialog() {
    this.openDialog("change");
  }

  async openCancelDialog() {
    this.busy = true;
    this.actionError = undefined;
    try {
      this.cancelQuote = await quoteCancel({
        bookingId: this.bookingId,
        accessKey: this.accessKey
      });
      if (this.cancelQuote.allowed) {
        this.openDialog("cancel");
      } else {
        this.actionError = this.cancelQuote.blockedReason;
      }
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  openDialog(kind) {
    this._focused = false;
    this.dialog = kind;
  }

  closeDialog() {
    if (this.busy) return;
    this.dialog = undefined;
    this._focused = false;
  }

  handleKeydown(e) {
    if (e.key === "Escape") {
      this.closeDialog();
    }
  }

  async confirm() {
    this.busy = true;
    this.actionError = undefined;
    try {
      if (this.isCancelDialog) {
        await cancelBooking({
          bookingId: this.bookingId,
          accessKey: this.accessKey,
          reason: this.reason
        });
        this.notice = this.labels.manageCancelled;
      } else {
        const r = await changeDates({
          bookingId: this.bookingId,
          accessKey: this.accessKey,
          newStart: this.newStart,
          newEnd: this.newEnd
        });
        this.notice =
          this.labels.manageChanged +
          (r && r.refund > 0 && r.refundStatus === "Pending"
            ? " " +
              format(
                this.labels.manageRefundProcessing,
                formatMoney(r.refund, this.view.currencyCode)
              )
            : "") +
          (r && r.additionalDue > 0
            ? " " +
              format(
                this.labels.managePayExtra,
                formatMoney(r.additionalDue, this.view.currencyCode)
              )
            : "");
        this.changing = false;
        this.changeQuote = undefined;
      }
      this.dialog = undefined;
      await this.load();
    } catch (e) {
      this.dialog = undefined;
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }
}
