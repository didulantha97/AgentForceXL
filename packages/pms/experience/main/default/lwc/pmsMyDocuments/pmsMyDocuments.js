import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import { loadScript } from "lightning/platformResourceLoader";
import PDF_LIB from "@salesforce/resourceUrl/pmsPdfLib";
import PmsPortalBase from "c/pmsPortalBase";
import { buildSignedPdf } from "c/pmsPdfStamp";
import getDocuments from "@salesforce/apex/PMS_PortalV2Controller.getDocuments";
import getDocument from "@salesforce/apex/PMS_PortalV2Controller.getDocument";
import getSignedDocument from "@salesforce/apex/PMS_PortalV2Controller.getSignedDocument";
import signDocument from "@salesforce/apex/PMS_PortalV2Controller.signDocument";
import attachSignedPdf from "@salesforce/apex/PMS_PortalV2Controller.attachSignedPdf";
import declineDocument from "@salesforce/apex/PMS_PortalV2Controller.declineDocument";
import { errorText, flag, format, formatDate, toBytes } from "c/pmsUiUtils";

/**
 * Documents waiting for the customer: view, e-sign (typed name, signature, consent) or decline.
 * Uses the same server methods and the same signed-copy stamping as Customer Portal v2.
 *
 * Notes for reviewers: the drawn or typed signature image is a UX step. The server checks the
 * signer name and consent, not the image, so it is not a security control. The signed PDF copy is
 * generated in the browser and filed afterwards; if that step fails the signature is still recorded.
 */
export default class PmsMyDocuments extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showSigned;
  @api allowView;
  @api allowDecline;

  documents = [];
  busy = false;
  actionError;

  signingId;
  decliningId;
  signerName = "";
  consent = false;
  declineReason = "";
  hasInk = false;
  typedName = "";
  drawing = false;
  padReady = false;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  renderedCallback() {
    if (this.signingId && !this.padReady) this.setupPad();
    if (!this.signingId) this.padReady = false;
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.documents = (await getDocuments()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  // ---- view models

  get defaultHeading() {
    return this.labels.docsTitle;
  }
  get defaultEmpty() {
    return this.labels.docsEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get visible() {
    return flag(this.showSigned)
      ? this.documents
      : this.documents.filter((d) => d.status !== "Signed");
  }
  get isEmpty() {
    return this.visible.length === 0;
  }
  get rows() {
    const view = flag(this.allowView);
    const decline = flag(this.allowDecline);
    return this.limit(this.visible).map((d) => {
      const open = d.id === this.signingId || d.id === this.decliningId;
      return {
        ...d,
        infoLabel: d.signedAt
          ? format(
              this.labels.docSignedBy,
              d.signerName,
              formatDate(d.signedAt)
            )
          : d.dueDate && d.canSign
            ? format(this.labels.docRespondBy, formatDate(d.dueDate))
            : "",
        idle: !open,
        signing: d.id === this.signingId,
        declining: d.id === this.decliningId,
        canView: view && d.hasFile,
        canDecline: decline && d.canSign,
        canDownloadSigned: view && d.hasSignedCopy
      };
    });
  }
  get signDisabled() {
    return (
      this.busy ||
      !this.consent ||
      !this.hasInk ||
      this.signerName.trim().length < 3
    );
  }
  get declineDisabled() {
    return this.busy || !this.declineReason || !this.declineReason.trim();
  }

  // ---- open / download

  async openDocument(event) {
    const id = event.currentTarget.dataset.id;
    await this.download(() => getDocument({ requestId: id }), true);
    this.patch(id, { status: "Viewed" }, (d) => d.status === "Sent"); // the server does the same on first open
  }

  async openSigned(event) {
    const id = event.currentTarget.dataset.id;
    await this.download(() => getSignedDocument({ requestId: id }), false);
  }

  async download(fetcher, inline) {
    this.busy = true;
    this.actionError = undefined;
    try {
      const f = await fetcher();
      const type =
        f.extension === "pdf" ? "application/pdf" : "application/octet-stream";
      const url = URL.createObjectURL(new Blob([toBytes(f.base64)], { type }));
      const a = document.createElement("a");
      a.href = url;
      if (inline && f.extension === "pdf") {
        a.target = "_blank";
        a.rel = "noopener";
      } else {
        a.download = f.fileName;
      }
      a.click();
      URL.revokeObjectURL(url);
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  patch(id, changes, when) {
    this.documents = this.documents.map((d) => {
      return d.id === id && (!when || when(d)) ? { ...d, ...changes } : d;
    });
  }

  // ---- signing

  startSigning(event) {
    this.signingId = event.currentTarget.dataset.id;
    this.decliningId = undefined;
    this.signerName = "";
    this.consent = false;
    this.hasInk = false;
    this.typedName = "";
    this.padReady = false;
    this.actionError = undefined;
    this.notice = undefined;
  }

  cancelAction() {
    this.signingId = undefined;
    this.decliningId = undefined;
  }

  handleSignerName(event) {
    this.signerName = event.detail.value || "";
  }

  handleConsent(event) {
    this.consent = event.detail.checked;
  }

  get canvas() {
    return this.template.querySelector("canvas.pms-pad");
  }

  setupPad() {
    const canvas = this.canvas;
    if (!canvas) return;
    const ratio = window.devicePixelRatio || 1;
    const rect = canvas.getBoundingClientRect();
    canvas.width = Math.max(1, rect.width * ratio);
    canvas.height = Math.max(1, rect.height * ratio);
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    ctx.scale(ratio, ratio);
    ctx.lineWidth = 2.2;
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.strokeStyle = "#102a43";
    this.padReady = true;
  }

  padPoint(e) {
    const r = this.canvas.getBoundingClientRect();
    return { x: e.clientX - r.left, y: e.clientY - r.top };
  }

  padDown(e) {
    const canvas = this.canvas;
    if (!canvas) return;
    this.drawing = true;
    if (canvas.setPointerCapture) canvas.setPointerCapture(e.pointerId);
    const p = this.padPoint(e);
    const ctx = canvas.getContext("2d");
    ctx.beginPath();
    ctx.moveTo(p.x, p.y);
  }

  padMove(e) {
    if (!this.drawing) return;
    const p = this.padPoint(e);
    const ctx = this.canvas.getContext("2d");
    ctx.lineTo(p.x, p.y);
    ctx.stroke();
    this.hasInk = true;
  }

  padUp() {
    this.drawing = false;
  }

  get padLabel() {
    return this.typedName
      ? format(this.labels.docTypedAria, this.typedName)
      : this.labels.docSignature;
  }
  get typedDisabled() {
    return this.busy || this.signerName.trim().length < 3;
  }

  /** Keyboard alternative to drawing: renders the typed name onto the pad as the signature image. */
  useTypedSignature() {
    const canvas = this.canvas;
    const name = this.signerName.trim();
    if (!canvas || name.length < 3) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const ratio = window.devicePixelRatio || 1;
    const w = canvas.width / ratio;
    const h = canvas.height / ratio;
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    let size = Math.min(44, h * 0.5);
    const family =
      '"Segoe Script", "Snell Roundhand", "Brush Script MT", "Lucida Handwriting", cursive';
    ctx.font = `italic ${size}px ${family}`;
    const measured = ctx.measureText ? ctx.measureText(name).width : 0;
    if (measured > w - 16) {
      size = Math.max(14, (size * (w - 16)) / measured);
      ctx.font = `italic ${size}px ${family}`;
    }
    ctx.fillStyle = "#102a43";
    ctx.textBaseline = "middle";
    ctx.fillText(name, 8, h / 2);
    this.typedName = name;
    this.hasInk = true;
  }

  clearPad() {
    const canvas = this.canvas;
    if (canvas)
      canvas.getContext("2d").clearRect(0, 0, canvas.width, canvas.height);
    this.hasInk = false;
    this.typedName = "";
  }

  async sign() {
    if (this.signDisabled) return; // blocks double submit
    const id = this.signingId;
    this.busy = true;
    this.actionError = undefined;
    try {
      const signaturePng = this.canvas.toDataURL("image/png");
      const result = await signDocument({
        requestId: id,
        signerName: this.signerName,
        signaturePng,
        userAgent: navigator.userAgent,
        consent: this.consent
      });
      this.patch(id, {
        status: "Signed",
        canSign: false,
        signerName: result.signerName,
        signedAt: new Date().toISOString()
      });
      this.signingId = undefined;
      this.notice = this.labels.docSignedThanks;
      await this.fileSignedCopy(id, result, signaturePng);
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  /** Stamps a signed copy in the browser and files it. The signature itself is already recorded. */
  async fileSignedCopy(id, result, signaturePng) {
    try {
      await loadScript(this, PDF_LIB);
      const original = await getDocument({ requestId: id });
      if (original.extension !== "pdf") return;
      const out = await buildSignedPdf(
        window.PDFLib,
        original.base64,
        result,
        signaturePng
      );
      const row = await attachSignedPdf({ requestId: id, base64Data: out });
      if (row) this.patch(id, row);
      this.notice = this.labels.docSignedCopyReady;
    } catch {
      // the signature is recorded; staff can prepare the copy
      this.notice = this.labels.docSignedCopyLater;
    }
  }

  // ---- decline

  startDecline(event) {
    this.decliningId = event.currentTarget.dataset.id;
    this.signingId = undefined;
    this.declineReason = "";
    this.actionError = undefined;
    this.notice = undefined;
  }

  handleDeclineReason(event) {
    this.declineReason = event.detail.value;
  }

  async sendDecline() {
    if (this.declineDisabled) return;
    const id = this.decliningId;
    this.busy = true;
    this.actionError = undefined;
    try {
      await declineDocument({ requestId: id, reason: this.declineReason });
      this.patch(id, { status: "Declined", canSign: false });
      this.decliningId = undefined;
      this.notice = this.labels.docDeclinedThanks;
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }
}
