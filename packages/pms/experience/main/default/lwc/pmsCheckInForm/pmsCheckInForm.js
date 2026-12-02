import { LightningElement, api } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import { format } from "c/pmsUiUtils";

// Same limits as PMS_IdDocumentService (the server re-checks type by content and size).
const MAX_ID_BYTES = 1500000;
const ID_EXTENSIONS = ["jpg", "jpeg", "png", "pdf"];

const ID_TYPES = [
  { label: "Passport", value: "Passport" },
  { label: "National ID card", value: "National ID Card" },
  { label: "Driving licence", value: "Driving Licence" }
];

/**
 * Online check-in form for one booking (hotel stay, clinic questionnaire or move-in).
 * Used by pmsCustomerPortalV2 and pmsGuestCheckIn. Fires "checkinsubmit" with { bookingId, formJson };
 * the parent calls Apex and passes errors back through the error property.
 *
 * Hotel stays also collect an ID image (jpg, png or pdf, base64 in the form JSON) and a signature on the registration
 * card: the typed name is the signature (works with a keyboard and screen reader), a drawn one is optional.
 * requireId / requireSignature come from the parent's settings and are also sent to the server, which checks them.
 */
export default class PmsCheckInForm extends LightningElement {
  @api busy = false;
  @api error;
  /** true makes the ID upload mandatory. */
  @api requireId;
  /** true makes the typed signature and consent mandatory. */
  @api requireSignature;
  labels = LABELS;
  idFile;
  idError;
  reading = false;
  signedName = "";
  signConsent = false;
  signError;
  hasInk = false;
  drawing = false;
  padReady = false;
  values = {};
  readings = {};
  _checkIn;

  @api
  get checkIn() {
    return this._checkIn;
  }
  set checkIn(value) {
    this._checkIn = value;
    if (value) {
      this.values = {
        fullName: value.fullName || "",
        phone: value.phone || "",
        guests: value.guests || 1,
        moveInDate: value.startDate || "",
        answers: {}
      };
      this.readings = {};
      this.idFile = undefined;
      this.idError = undefined;
      this.signedName = "";
      this.signConsent = false;
      this.signError = undefined;
      this.hasInk = false;
      this.padReady = false;
    }
  }

  renderedCallback() {
    if (this.isHotel && !this.padReady) this.setupPad();
  }

  get idRequired() {
    return this.requireId === true || this.requireId === "true";
  }
  get signatureRequired() {
    return this.requireSignature === true || this.requireSignature === "true";
  }
  get idLabel() {
    return this.labels.checkinIdLabel;
  }
  get idSelected() {
    return this.idFile
      ? format(this.labels.checkinIdSelected, this.idFile.name)
      : "";
  }
  get consentLabel() {
    return format(
      this.labels.checkinSignConsent,
      (this._checkIn && this._checkIn.termsVersion) || ""
    );
  }
  get submitDisabled() {
    return this.busy || this.reading;
  }

  // ---- ID image

  handleIdFile(event) {
    const file = event.target.files && event.target.files[0];
    this.idFile = undefined;
    this.idError = undefined;
    if (!file) return;
    const ext = (file.name.split(".").pop() || "").toLowerCase();
    if (!ID_EXTENSIONS.includes(ext)) {
      this.idError = this.labels.checkinIdTypeError;
      return;
    }
    if (file.size > MAX_ID_BYTES) {
      this.idError = this.labels.checkinIdSizeError;
      return;
    }
    this.reading = true;
    const reader = new FileReader();
    reader.onload = () => {
      const result = String(reader.result || "");
      this.idFile = {
        name: file.name,
        base64: result.substring(result.indexOf(",") + 1)
      };
      this.reading = false;
    };
    reader.onerror = () => {
      this.idError = this.labels.checkinIdReadError;
      this.reading = false;
    };
    reader.readAsDataURL(file);
  }

  // ---- signature

  handleSignedName(event) {
    this.signedName = event.detail.value || "";
  }

  handleSignConsent(event) {
    this.signConsent = event.target.checked;
  }

  get pad() {
    return this.template.querySelector("canvas.pad");
  }

  setupPad() {
    const canvas = this.pad;
    if (!canvas || !canvas.getContext) return;
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const ratio = window.devicePixelRatio || 1;
    const rect = canvas.getBoundingClientRect();
    canvas.width = Math.max(1, rect.width * ratio);
    canvas.height = Math.max(1, rect.height * ratio);
    ctx.scale(ratio, ratio);
    ctx.lineWidth = 2.2;
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.strokeStyle = "#102a43";
    this.padReady = true;
  }

  padPoint(e) {
    const r = this.pad.getBoundingClientRect();
    return { x: e.clientX - r.left, y: e.clientY - r.top };
  }

  padDown(e) {
    const canvas = this.pad;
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
    const ctx = this.pad.getContext("2d");
    ctx.lineTo(p.x, p.y);
    ctx.stroke();
    this.hasInk = true;
  }

  padUp() {
    this.drawing = false;
  }

  clearPad() {
    const canvas = this.pad;
    if (canvas)
      canvas.getContext("2d").clearRect(0, 0, canvas.width, canvas.height);
    this.hasInk = false;
  }

  get isHotel() {
    return this._checkIn && this._checkIn.kind === "hotel";
  }
  get isClinic() {
    return this._checkIn && this._checkIn.kind === "clinic";
  }
  get isMoveIn() {
    return this._checkIn && this._checkIn.kind === "movein";
  }
  get idTypes() {
    return ID_TYPES;
  }
  get submitLabel() {
    if (this.isClinic) return "Send questionnaire";
    if (this.isMoveIn) return "Send move-in details";
    return "Check in";
  }
  get hasMeters() {
    return (
      this.isMoveIn && this._checkIn.meters && this._checkIn.meters.length > 0
    );
  }
  get meters() {
    return (this._checkIn.meters || []).map((m) => ({
      ...m,
      label: m.name + (m.meterType ? " (" + m.meterType + ")" : ""),
      help:
        m.lastReading !== null && m.lastReading !== undefined
          ? "Last reading: " + m.lastReading
          : ""
    }));
  }
  get questions() {
    return (this._checkIn.questions || []).map((q) => ({
      ...q,
      isText: q.type === "text",
      isTextarea: q.type === "textarea",
      isSelect: q.type === "select",
      options: (q.options || []).map((o) => ({ label: o, value: o }))
    }));
  }

  handleValue(event) {
    const field = event.target.dataset.field;
    const value =
      event.target.type === "checkbox" || event.target.type === "toggle"
        ? event.target.checked
        : event.detail.value;
    this.values = { ...this.values, [field]: value };
  }

  handleAnswer(event) {
    const key = event.target.dataset.key;
    this.values = {
      ...this.values,
      answers: { ...this.values.answers, [key]: event.detail.value }
    };
  }

  handleReading(event) {
    this.readings = {
      ...this.readings,
      [event.target.dataset.id]: event.detail.value
    };
  }

  submit() {
    const inputs = [
      ...this.template.querySelectorAll(
        "lightning-input, lightning-textarea, lightning-combobox"
      )
    ];
    const valid = inputs.reduce((ok, el) => el.reportValidity() && ok, true);
    if (!valid || this.reading) return;
    const v = this.values;
    const signing =
      this.isHotel &&
      (this.signatureRequired || this.signedName.trim().length > 0);
    this.signError = undefined;
    if (this.isHotel && this.idRequired && !this.idFile) {
      this.idError = this.labels.checkinIdRequired;
      return;
    }
    if (signing && (this.signedName.trim().length < 3 || !this.signConsent)) {
      this.signError = this.labels.checkinSignRequired;
      return;
    }
    let form;
    if (this.isClinic) {
      form = {
        answers: v.answers,
        consentTreatment: v.consentTreatment === true,
        consentData: v.consentData === true
      };
    } else {
      form = {
        fullName: v.fullName,
        phone: v.phone,
        arrivalTime: v.arrivalTime ? String(v.arrivalTime).slice(0, 5) : null,
        guests: v.guests ? Number(v.guests) : null,
        nationality: v.nationality,
        dateOfBirth: v.dateOfBirth,
        address: v.address,
        idType: v.idType,
        idNumber: v.idNumber,
        vehicle: v.vehicle,
        requests: v.requests,
        terms: v.terms === true,
        moveInDate: v.moveInDate,
        occupants: v.occupants ? Number(v.occupants) : null,
        emergencyContact: v.emergencyContact,
        requireId: this.idRequired,
        requireSignature: this.signatureRequired,
        idFileName: this.isHotel && this.idFile ? this.idFile.name : null,
        idFileBase64: this.isHotel && this.idFile ? this.idFile.base64 : null,
        signatureTyped: signing ? this.signedName.trim() : null,
        signatureConsent: signing ? this.signConsent : null,
        termsVersion:
          signing && this._checkIn ? this._checkIn.termsVersion : null,
        signaturePng:
          signing && this.hasInk && this.pad
            ? this.pad.toDataURL("image/png")
            : null,
        readings: Object.keys(this.readings)
          .filter(
            (id) => this.readings[id] !== "" && this.readings[id] !== null
          )
          .map((id) => ({ meterId: id, value: Number(this.readings[id]) }))
      };
    }
    this.dispatchEvent(
      new CustomEvent("checkinsubmit", {
        detail: {
          bookingId: this._checkIn.bookingId,
          formJson: JSON.stringify(form)
        }
      })
    );
  }
}
