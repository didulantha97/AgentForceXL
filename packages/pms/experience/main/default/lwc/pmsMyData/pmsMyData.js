import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getMyData from "@salesforce/apex/PMS_PortalPrivacyController.getMyData";
import requestErasure from "@salesforce/apex/PMS_PortalPrivacyController.requestErasure";
import { errorText, flag, format } from "c/pmsUiUtils";

/** Spreadsheets run text that starts with = + - @ as a formula: neutralise it, then quote. */
function csvCell(value) {
  let s = value === null || value === undefined ? "" : String(value);
  if (/^[=+\-@\t\r]/.test(s)) s = "'" + s;
  return '"' + s.replace(/"/g, '""') + '"';
}

function csvSection(title, rows) {
  const lines = [csvCell(title)];
  if (rows.length) {
    const keys = Object.keys(rows[0]);
    lines.push(keys.map(csvCell).join(","));
    rows.forEach((r) => lines.push(keys.map((k) => csvCell(r[k])).join(",")));
  }
  return lines.join("\n");
}

/** The portal user's own data: view, download (JSON or CSV) and ask for erasure. */
export default class PmsMyData extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api allowExport;
  @api allowErasureRequest;
  @api emptyText;
  @api accentColor;

  data;
  reason = "";
  confirming = false;
  busy = false;
  actionError;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  renderedCallback() {
    if (this.confirming && !this._focused) {
      const first = this.template.querySelector("[data-first]");
      if (first) {
        first.focus();
        this._focused = true;
      }
    }
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.data = await getMyData();
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.dataTitle;
  }
  get defaultEmpty() {
    return this.labels.dataEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get exportVisible() {
    return flag(this.allowExport) && !!this.data && !this.data.anonymised;
  }
  get erasureVisible() {
    return (
      flag(this.allowErasureRequest) && !!this.data && !this.data.anonymised
    );
  }
  get isAnonymised() {
    return !!this.data && this.data.anonymised;
  }
  get contactRows() {
    const c = (this.data && this.data.contact) || {};
    return Object.keys(c)
      .filter((k) => c[k])
      .map((k) => ({ key: k, value: c[k] }));
  }
  get hasData() {
    return (
      this.contactRows.length > 0 ||
      this.bookingCount > 0 ||
      this.invoiceCount > 0
    );
  }
  get bookingCount() {
    return this.data ? this.data.bookings.length : 0;
  }
  get invoiceCount() {
    return this.data ? this.data.invoices.length : 0;
  }
  get bookingsHeading() {
    return this.labels.dataBookings + " (" + this.bookingCount + ")";
  }
  get invoicesHeading() {
    return this.labels.dataInvoices + " (" + this.invoiceCount + ")";
  }
  get truncatedText() {
    return this.data && this.data.truncated
      ? format(this.labels.dataTruncated, 100)
      : "";
  }
  get openText() {
    return this.data && this.data.openRequest
      ? format(this.labels.dataOpen, this.data.openRequest.status)
      : "";
  }
  get canRequest() {
    return this.erasureVisible && !this.data.openRequest;
  }
  get confirmLabel() {
    return this.busy ? this.labels.loading : this.labels.dataConfirm;
  }

  // ---- export
  exportPayload() {
    return {
      exportedAt: this.data.exportedAt,
      contact: this.data.contact,
      bookings: this.data.bookings,
      invoices: this.data.invoices,
      truncated: this.data.truncated
    };
  }

  download(filename, mime, text) {
    const url = URL.createObjectURL(new Blob([text], { type: mime }));
    const a = document.createElement("a");
    a.href = url;
    a.download = filename;
    a.rel = "noopener";
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }

  downloadJson() {
    this.download(
      "my-data.json",
      "application/json",
      JSON.stringify(this.exportPayload(), null, 2)
    );
  }

  downloadCsv() {
    const p = this.exportPayload();
    const text = [
      csvSection("contact", [p.contact]),
      csvSection("bookings", p.bookings),
      csvSection("invoices", p.invoices)
    ].join("\n\n");
    this.download("my-data.csv", "text/csv;charset=utf-8", text);
  }

  // ---- erasure request
  handleReason(e) {
    this.reason = e.detail.value;
  }
  openConfirm() {
    this._focused = false;
    this.confirming = true;
    this.actionError = undefined;
  }
  closeConfirm() {
    if (this.busy) return;
    this.confirming = false;
    this._focused = false;
  }
  handleKeydown(e) {
    if (e.key === "Escape") this.closeConfirm();
  }

  async send() {
    this.busy = true;
    this.actionError = undefined;
    try {
      await requestErasure({ reason: this.reason });
      this.notice = this.labels.dataRequested;
      this.confirming = false;
      this.reason = "";
      await this.load();
    } catch (e) {
      this.confirming = false;
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }
}
