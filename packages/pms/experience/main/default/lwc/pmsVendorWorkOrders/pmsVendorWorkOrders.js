import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import basePath from "@salesforce/community/basePath";
import PmsPortalBase from "c/pmsPortalBase";
import getHome from "@salesforce/apex/PMS_PartnerPortalController.getHome";
import acceptWorkOrder from "@salesforce/apex/PMS_PartnerPortalController.acceptWorkOrder";
import submitQuote from "@salesforce/apex/PMS_PartnerPortalController.submitQuote";
import startWork from "@salesforce/apex/PMS_PartnerPortalController.startWork";
import completeWork from "@salesforce/apex/PMS_PartnerPortalController.completeWork";
import submitBill from "@salesforce/apex/PMS_PartnerPortalController.submitBill";
import uploadFile from "@salesforce/apex/PMS_PartnerPortalController.uploadFile";
import { errorText, flag, format, formatDate, formatMoney } from "c/pmsUiUtils";

const MAX_BYTES = 3500000;
const MAX_IMAGE_EDGE = 1800;
const OPEN = [
  "Assigned",
  "Accepted",
  "Quote Requested",
  "Quoted",
  "Approved",
  "In Progress"
];
const FILTERS = ["open", "done", "all"];

function readAsDataUrl(file) {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result);
    r.onerror = () => reject(new Error("read"));
    r.readAsDataURL(file);
  });
}

/** Phone photos are often 4-8 MB: shrink to a sensible size as JPEG before upload. */
async function prepareFile(file, labels) {
  try {
    if (/^image\/(jpeg|png|webp|gif)$/i.test(file.type)) {
      const url = await readAsDataUrl(file);
      const img = await new Promise((resolve, reject) => {
        const i = new Image();
        i.onload = () => resolve(i);
        i.onerror = () => reject(new Error("open"));
        i.src = url;
      });
      const scale = Math.min(
        1,
        MAX_IMAGE_EDGE / Math.max(img.width, img.height)
      );
      const canvas = document.createElement("canvas");
      canvas.width = Math.round(img.width * scale);
      canvas.height = Math.round(img.height * scale);
      canvas.getContext("2d").drawImage(img, 0, 0, canvas.width, canvas.height);
      const data = canvas.toDataURL("image/jpeg", 0.82);
      return {
        name: file.name.replace(/\.[^.]+$/, "") + ".jpg",
        data,
        size: Math.round((data.length * 3) / 4)
      };
    }
    return {
      name: file.name,
      data: await readAsDataUrl(file),
      size: file.size
    };
  } catch {
    throw new Error(labels.woFileUnreadable);
  }
}

/**
 * Vendor work orders: accept, quote, start, complete, invoice and add photos.
 * Same server methods as the Partner Portal; the server decides which actions are allowed.
 */
export default class PmsVendorWorkOrders extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  /** open | done | all: the list shown first. */
  @api defaultFilter = "open";
  @api showFilters;
  @api showFinancials;
  @api showFiles;
  /** false makes the list read-only (no accept/quote/start/complete/invoice/upload buttons). */
  @api allowActions;
  @api hideIfNotVendor;

  home;
  busy = false;
  actionError;
  filter;
  openWoId;
  activeForm; // { woId, type: 'quote' | 'bill' | 'complete' | 'photo' }
  form = {};
  pendingFile;

  connectedCallback() {
    loadPortalFonts(this);
    this.filter = FILTERS.includes(this.defaultFilter)
      ? this.defaultFilter
      : "open";
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.home = await getHome();
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  // ---- view models

  get defaultHeading() {
    return this.labels.woTitle;
  }
  get defaultEmpty() {
    return this.labels.woEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get visibleToUser() {
    if (this.loading || this.error || !this.home) return true;
    return this.home.isVendor || !flag(this.hideIfNotVendor);
  }
  get filtersVisible() {
    return flag(this.showFilters);
  }
  get financialsVisible() {
    return flag(this.showFinancials);
  }
  get filesVisible() {
    return flag(this.showFiles);
  }
  get all() {
    return (this.home && this.home.workOrders) || [];
  }
  get filterOptions() {
    const open = this.all.filter((w) => OPEN.includes(w.status)).length;
    return [
      { value: "open", label: format(this.labels.woFilterOpen, open) },
      {
        value: "done",
        label: format(this.labels.woFilterDone, this.all.length - open)
      },
      { value: "all", label: format(this.labels.woFilterAll, this.all.length) }
    ].map((o) => ({
      ...o,
      pressed: o.value === this.filter ? "true" : "false"
    }));
  }
  get visible() {
    return this.all.filter(
      (w) =>
        this.filter === "all" ||
        (this.filter === "open") === OPEN.includes(w.status)
    );
  }
  get isEmpty() {
    return this.visible.length === 0;
  }
  get fileLabel() {
    return this.pendingFile
      ? this.pendingFile.name +
          " (" +
          Math.round(this.pendingFile.size / 1024) +
          " KB)"
      : this.labels.woNoFile;
  }
  get rows() {
    const actions = flag(this.allowActions);
    return this.limit(this.visible).map((w) => {
      const c = w.currencyCode;
      const type =
        this.activeForm && this.activeForm.woId === w.id
          ? this.activeForm.type
          : null;
      const expanded = this.openWoId === w.id;
      return {
        ...w,
        expanded,
        expandedAttr: expanded ? "true" : "false",
        toggleLabel: expanded ? this.labels.hide : this.labels.show,
        urgent: w.priority === "Urgent" || w.priority === "High",
        metaLabel: [
          w.name,
          w.scheduledDate
            ? format(this.labels.woScheduled, formatDate(w.scheduledDate))
            : "",
          w.notToExceed
            ? format(this.labels.woNte, formatMoney(w.notToExceed, c))
            : ""
        ]
          .filter(Boolean)
          .join(" - "),
        canAccept: actions && w.canAccept,
        canQuote: actions && w.canQuote,
        canStart: actions && w.canStart,
        canComplete: actions && w.canComplete,
        canBill: actions && w.canBill,
        canUpload: actions && w.canUpload,
        noForm: !type,
        formOpen: !!type,
        showQuoteForm: type === "quote",
        showBillForm: type === "bill",
        showCompleteForm: type === "complete",
        showMoney: type === "quote" || type === "bill",
        showFile: type === "quote" || type === "bill" || type === "photo",
        hasQuotes: w.quotes.length > 0,
        hasBills: w.bills.length > 0,
        hasFiles: w.files.length > 0,
        quotes: w.quotes.map((q) => ({
          ...q,
          totalLabel: formatMoney(q.total, c),
          validLabel: q.validUntil ? formatDate(q.validUntil) : ""
        })),
        bills: w.bills.map((b) => ({
          ...b,
          totalLabel: formatMoney(b.total, c),
          dateLabel: formatDate(b.billDate)
        })),
        files: w.files.map((f) => ({
          ...f,
          url:
            (basePath || "") +
            "/sfc/servlet.shepherd/version/download/" +
            f.versionId,
          label:
            f.kind + ": " + f.title + (f.extension ? "." + f.extension : "")
        }))
      };
    });
  }

  // ---- handlers

  setFilter(event) {
    this.filter = event.currentTarget.dataset.value;
  }

  toggleWorkOrder(event) {
    const id = event.currentTarget.dataset.id;
    this.openWoId = this.openWoId === id ? undefined : id;
    this.cancelForm();
  }

  showForm(event) {
    const { id, type } = event.currentTarget.dataset;
    this.activeForm = { woId: id, type };
    this.form =
      type === "bill"
        ? { billDate: new Date().toISOString().slice(0, 10) }
        : {};
    this.pendingFile = undefined;
    this.notice = undefined;
    this.actionError = undefined;
  }

  cancelForm() {
    this.activeForm = undefined;
    this.form = {};
    this.pendingFile = undefined;
  }

  handleField(event) {
    this.form = {
      ...this.form,
      [event.target.dataset.field]: event.detail.value
    };
  }

  async handleFile(event) {
    const file = event.target.files && event.target.files[0];
    this.pendingFile = undefined;
    if (!file) return;
    this.busy = true;
    this.actionError = undefined;
    try {
      const prepared = await prepareFile(file, this.labels);
      if (prepared.size > MAX_BYTES) throw new Error(this.labels.woFileTooBig);
      this.pendingFile = prepared;
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  accept(event) {
    const id = event.currentTarget.dataset.id;
    return this.run(
      () => acceptWorkOrder({ workOrderId: id }),
      this.labels.woAccepted
    );
  }

  start(event) {
    const id = event.currentTarget.dataset.id;
    return this.run(
      () => startWork({ workOrderId: id }),
      this.labels.woStarted
    );
  }

  submitForm() {
    const { woId, type } = this.activeForm || {};
    const f = this.form;
    const file = this.pendingFile;
    const fileName = file ? file.name : null;
    const base64Data = file ? file.data : null;
    if (type === "quote") {
      return this.run(
        () =>
          submitQuote({
            workOrderId: woId,
            formJson: JSON.stringify({
              amount: f.amount ? Number(f.amount) : null,
              tax: f.tax ? Number(f.tax) : 0,
              description: f.description,
              validUntil: f.validUntil
            }),
            fileName,
            base64Data
          }),
        this.labels.woQuoted
      );
    }
    if (type === "bill") {
      return this.run(
        () =>
          submitBill({
            workOrderId: woId,
            formJson: JSON.stringify({
              amount: f.amount ? Number(f.amount) : null,
              tax: f.tax ? Number(f.tax) : 0,
              invoiceNumber: f.invoiceNumber,
              billDate: f.billDate,
              dueDate: f.dueDate,
              description: f.notes
            }),
            fileName,
            base64Data
          }),
        this.labels.woBilled
      );
    }
    if (type === "complete") {
      return this.run(
        () => completeWork({ workOrderId: woId, notes: f.notes }),
        this.labels.woCompleted
      );
    }
    if (type === "photo") {
      if (!file) {
        this.actionError = this.labels.woChooseFirst;
        return undefined;
      }
      return this.run(
        () =>
          uploadFile({
            workOrderId: woId,
            kind: file.name.toLowerCase().endsWith(".pdf")
              ? "Document"
              : "Photo",
            fileName: file.name,
            base64Data: file.data
          }),
        this.labels.woFileAdded
      );
    }
    return undefined;
  }

  /** Runs one vendor action at a time, swaps in the refreshed work order and closes the form. */
  async run(action, message) {
    if (this.busy) return;
    this.busy = true;
    this.actionError = undefined;
    this.notice = undefined;
    try {
      const updated = await action();
      if (updated) {
        this.home = {
          ...this.home,
          workOrders: this.home.workOrders.map((w) => {
            return w.id === updated.id ? updated : w;
          })
        };
        this.openWoId = updated.id;
      }
      this.cancelForm();
      this.notice = message;
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }
}
