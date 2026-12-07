import { LightningElement, api, wire } from "lwc";
import { errorText, flag, format, isTrue, safeColor } from "c/pmsUiUtils";
import { LABELS } from "c/pmsUiLabels";
import { loadPortalFonts } from "c/pmsPortalFonts";
import getCatalog from "@salesforce/apex/PMS_PublicBookingController.getCatalog";
import searchStays from "@salesforce/apex/PMS_PublicBookingController.searchStays";
import bookStay from "@salesforce/apex/PMS_PublicBookingController.bookStay";
import getAppointmentSlots from "@salesforce/apex/PMS_PublicBookingController.getAppointmentSlots";
import bookAppointment from "@salesforce/apex/PMS_PublicBookingController.bookAppointment";
import submitEnquiry from "@salesforce/apex/PMS_PublicBookingController.submitEnquiry";
import getPayLink from "@salesforce/apex/PMS_PublicBookingController.getPayLink";
import getExtras from "@salesforce/apex/PMS_PublicBookingController.getExtras";
import addExtras from "@salesforce/apex/PMS_PublicBookingController.addExtras";
import retryPayment from "@salesforce/apex/PMS_PublicBookingController.retryPayment";
import getPaymentOutcome from "@salesforce/apex/PMS_PublicBookingController.getPaymentOutcome";

const STAY = "stay";
const APPOINTMENT = "appointment";
const HOMES = "homes";
// Prefix PMS_PublicBookingController puts on the message when the room or time was taken meanwhile.
const SLOT_TAKEN = "PMS_SLOT_TAKEN";

function addDays(isoDate, days) {
  const [y, m, d] = isoDate.split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + days));
  return dt.toISOString().slice(0, 10);
}

export default class PmsPublicBooking extends LightningElement {
  @api heading = "Book online";
  @api intro = "Rooms, appointments and homes to rent. Pay securely by card.";
  /** card (default) | list | compact: how search results are laid out. */
  @api variant = "card";
  /** Shows a photo on results that carry a photoUrl (https only). Off by default; needs photo URLs. */
  @api showPhotos;
  /** true shows net, tax and total per stay option instead of only the tax-inclusive total. */
  @api showPriceBreakdown;
  /** Optional colour that replaces the site brand colour in this component. */
  @api accentColor;
  /** Offers the site's extras (upsells) between the details and the payment. Unset counts as on. */
  @api showExtras;
  /** true hides the built-in gradient hero (use with c/pmsBookingHero above). Default false. */
  @api hideHero;
  /** true pulls the first card up so it overlaps a hero placed directly above this component. */
  @api overlapHero;

  labels = LABELS;
  extras;
  extraQty = {};

  catalog;
  loadError;
  mode;

  // Stay search
  hotelId;
  checkIn;
  checkOut;
  adults = 2;
  children = 0;
  stayOptions;
  selectedStay;

  // Appointments
  serviceId;
  practitionerId = "";
  apptDate;
  slotGroups;
  selectedSlot;

  // Homes
  selectedHome;

  // Shared booking flow: browse -> details -> paying | done
  step = "browse";
  guest = { firstName: "", lastName: "", email: "", phone: "", notes: "" };
  honeypot = "";
  detailsOpenedAt = 0;
  busy = false;
  error;
  booking;
  caseNumber;

  // Hold countdown: the server returns holdMinutes (no absolute expiry), so the deadline is
  // counted from the moment the hold response arrives.
  holdSecondsLeft;
  _holdTimer;
  _holdEndsAt;

  // Return from Stripe Checkout (?pay=success|declined|expired&s=<session>) or a retry link (?retry=<token>).
  // payBanner is only ever set from the server's answer, never from the URL.
  payBanner; // success | declined | expired | pending
  retryToken;
  retrying = false;

  connectedCallback() {
    loadPortalFonts(this);
    this.readReturnParams();
  }

  readReturnParams() {
    let params;
    try {
      params = new URLSearchParams(window.location.search || "");
    } catch {
      return;
    }
    const retry = params.get("retry");
    const pay = params.get("pay");
    const session = params.get("s");
    if (!retry && !pay) return;
    this.scrubReturnParams();
    this.retryToken = retry || undefined;
    if (pay) {
      // Back from Checkout: show what the server recorded. A retry token, if still present, powers "Try again".
      if (session) this.loadOutcome(session);
    } else {
      this.startRetry(); // opened from the email link: go straight to Checkout
    }
  }

  // The token is single use: take it (and the session id) out of the address bar and history.
  scrubReturnParams() {
    try {
      const url = new URL(window.location.href);
      ["retry", "pay", "s"].forEach((k) => url.searchParams.delete(k));
      window.history.replaceState(window.history.state, "", url.toString());
    } catch {
      // not critical
    }
  }

  async loadOutcome(sessionId) {
    try {
      this.payBanner = await getPaymentOutcome({ sessionId });
    } catch {
      this.payBanner = "pending";
    }
  }

  async startRetry() {
    if (this.retrying || !this.retryToken) return;
    this.retrying = true;
    this.error = undefined;
    try {
      const url = await retryPayment({ token: this.retryToken });
      this.retryToken = undefined;
      window.location.assign(url);
    } catch (e) {
      this.retryToken = undefined; // spent or refused: a second click cannot help
      const text = errorText(e);
      this.error = text.startsWith(SLOT_TAKEN)
        ? text.substring(text.indexOf("|") + 1)
        : text || this.labels.payRetryFailed;
      this.retrying = false;
    }
  }

  get showPayBanner() {
    return !!this.payBanner;
  }
  get payBannerText() {
    const l = this.labels;
    return (
      {
        success: l.paySuccess,
        declined: l.payDeclined,
        expired: l.payExpired,
        pending: l.payPending
      }[this.payBanner] || ""
    );
  }
  get payBannerClass() {
    return this.payBanner === "success" || this.payBanner === "pending"
      ? "pms-card pms-muted"
      : "pms-alert";
  }
  get payBannerRole() {
    return this.payBanner === "success" || this.payBanner === "pending"
      ? "status"
      : "alert";
  }
  get showTryAgain() {
    return (
      (this.payBanner === "declined" || this.payBanner === "expired") &&
      !!this.retryToken
    );
  }
  get retryDisabled() {
    return this.retrying;
  }
  handleTryAgain() {
    return this.startRetry();
  }

  disconnectedCallback() {
    this.stopHoldTimer();
  }

  startHoldTimer() {
    this.stopHoldTimer();
    const b = this.booking;
    let endsAt;
    if (b && b.holdExpiresAt) endsAt = new Date(b.holdExpiresAt).getTime();
    if (!endsAt || Number.isNaN(endsAt)) {
      const mins = b ? Number(b.holdMinutes) : NaN;
      if (!(mins > 0)) {
        this.holdSecondsLeft = undefined;
        return;
      }
      endsAt = Date.now() + mins * 60000;
    }
    this._holdEndsAt = endsAt;
    this.tickHold();
    if (this.holdSecondsLeft > 0) {
      // eslint-disable-next-line @lwc/lwc/no-async-operation
      this._holdTimer = setInterval(() => this.tickHold(), 1000);
    }
  }

  tickHold() {
    this.holdSecondsLeft = Math.max(
      0,
      Math.ceil((this._holdEndsAt - Date.now()) / 1000)
    );
    if (this.holdSecondsLeft === 0) this.stopHoldTimerInterval();
  }

  stopHoldTimerInterval() {
    if (this._holdTimer) {
      clearInterval(this._holdTimer);
      this._holdTimer = undefined;
    }
  }

  stopHoldTimer() {
    this.stopHoldTimerInterval();
    this.holdSecondsLeft = undefined;
    this._holdEndsAt = undefined;
  }

  get hasHoldTimer() {
    return this.holdSecondsLeft !== undefined;
  }
  get holdExpired() {
    return this.holdSecondsLeft === 0;
  }
  get holdActive() {
    return this.hasHoldTimer && !this.holdExpired;
  }
  get holdCountdownText() {
    const s = this.holdSecondsLeft || 0;
    const mm = String(Math.floor(s / 60)).padStart(2, "0");
    const ss = String(s % 60).padStart(2, "0");
    return format(this.labels.holdCountdown, `${mm}:${ss}`);
  }
  get payDisabled() {
    return this.busy || this.holdExpired;
  }

  @wire(getCatalog)
  wiredCatalog({ data, error }) {
    if (data) {
      this.catalog = data;
      this.loadError = undefined;
      const today = data.today;
      this.checkIn = today;
      this.checkOut = addDays(today, 1);
      this.apptDate = addDays(today, 1);
      if (data.hotels.length) this.hotelId = data.hotels[0].id;
      if (data.services.length) this.serviceId = data.services[0].id;
      this.mode = data.hotels.length
        ? STAY
        : data.services.length
          ? APPOINTMENT
          : data.listings.length
            ? HOMES
            : undefined;
    } else if (error) {
      this.loadError = errorText(error);
    }
  }

  // ------------------------------------------------------------ view state

  get loading() {
    return !this.catalog && !this.loadError;
  }
  get nothingToBook() {
    return this.catalog && !this.mode;
  }
  get modes() {
    if (!this.catalog) return [];
    const list = [];
    if (this.catalog.hotels.length)
      list.push({ key: STAY, label: "Hotel stay" });
    if (this.catalog.services.length)
      list.push({ key: APPOINTMENT, label: "Appointment" });
    if (this.catalog.listings.length)
      list.push({ key: HOMES, label: "Homes to rent" });
    return list.map((m) => ({
      ...m,
      className: "pms-tab" + (m.key === this.mode ? " pms-tab_active" : ""),
      selected: m.key === this.mode ? "true" : "false"
    }));
  }
  get showSteps() {
    return !this.loading && !this.loadError && !this.nothingToBook;
  }
  get steps() {
    // Display only: Extras exists only for hotel stays, Payment not for home enquiries.
    const keys = ["browse", "details"];
    if (this.mode === STAY && flag(this.showExtras)) keys.push("extras");
    if (this.mode !== HOMES) keys.push("paying");
    keys.push("done");
    const labels = {
      browse: LABELS.stepSearch,
      details: LABELS.stepDetails,
      extras: LABELS.stepExtras,
      paying: LABELS.stepPayment,
      done: LABELS.stepConfirmed
    };
    let current = keys.indexOf(this.step);
    if (current < 0)
      current = this.step === "extras" ? keys.indexOf("paying") : 0;
    return keys.map((k, i) => ({
      key: k,
      label: labels[k],
      className: "pms-step" + (i === current ? " pms-step_on" : ""),
      current: i === current ? "step" : undefined
    }));
  }
  get showTabs() {
    return this.modes.length > 1 && this.step === "browse";
  }
  get isBrowse() {
    return this.step === "browse";
  }
  get isDetails() {
    return this.step === "details";
  }
  get isExtras() {
    return this.step === "extras";
  }
  get isPaying() {
    return this.step === "paying";
  }
  get isDone() {
    return this.step === "done";
  }
  get rootClass() {
    const v = ["card", "list", "compact"].includes(this.variant)
      ? this.variant
      : "card";
    return `pms pms-v-${v}${isTrue(this.overlapHero) ? " pms-overlap" : ""}`;
  }
  get showHero() {
    return !isTrue(this.hideHero);
  }
  get rootStyle() {
    const c = safeColor(this.accentColor);
    return c ? `--pms-accent:${c};` : "";
  }
  get photosOn() {
    return isTrue(this.showPhotos);
  }
  photoFor(url) {
    return this.photosOn && /^https:\/\/\S+$/i.test(url || "")
      ? url
      : undefined;
  }

  get isStay() {
    return this.mode === STAY;
  }
  get isAppointment() {
    return this.mode === APPOINTMENT;
  }
  get isHomes() {
    return this.mode === HOMES;
  }

  get hotelOptions() {
    return (this.catalog?.hotels || []).map((h) => ({
      label: h.name,
      value: h.id
    }));
  }
  get multipleHotels() {
    return this.hotelOptions.length > 1;
  }
  get selectedHotel() {
    return (this.catalog?.hotels || []).find((h) => h.id === this.hotelId);
  }
  get minCheckOut() {
    return this.checkIn ? addDays(this.checkIn, 1) : undefined;
  }
  get today() {
    return this.catalog?.today;
  }
  get stayResults() {
    if (!this.stayOptions) return undefined;
    return this.stayOptions.map((o) => ({
      ...o,
      soldOut: !o.available,
      fewLeft: o.available > 0 && o.available <= 2,
      totalText: this.money(o.gross, o.currencyCode),
      perNightText: this.money(o.perNight, o.currencyCode),
      nightsText: o.nights === 1 ? "1 night" : `${o.nights} nights`,
      guestsText: o.maxGuests ? `Sleeps ${o.maxGuests}` : "",
      photoUrl: this.photoFor(o.photoUrl),
      showBreakdown: isTrue(this.showPriceBreakdown) && !!o.available,
      netText: this.money(o.net, o.currencyCode),
      taxText: this.money(o.tax, o.currencyCode)
    }));
  }
  get noStayResults() {
    return this.stayOptions && this.stayOptions.every((o) => !o.available);
  }

  get serviceOptions() {
    return (this.catalog?.services || []).map((s) => ({
      label: `${s.name} · ${s.minutes} min · ${this.money(s.price, this.catalog.clinicCurrency)}`,
      value: s.id
    }));
  }
  get practitionerOptions() {
    return [{ label: "Anyone available", value: "" }].concat(
      (this.catalog?.practitioners || []).map((p) => ({
        label: p.speciality ? `${p.name} (${p.speciality})` : p.name,
        value: p.id
      }))
    );
  }
  get selectedService() {
    return (this.catalog?.services || []).find((s) => s.id === this.serviceId);
  }
  get maxApptDate() {
    return this.today ? addDays(this.today, 90) : undefined;
  }
  get noSlots() {
    return this.slotGroups && this.slotGroups.length === 0;
  }

  get homes() {
    return (this.catalog?.listings || []).map((l) => ({
      ...l,
      photoUrl: this.photoFor(l.photoUrl),
      rentText: l.rent
        ? `${this.money(l.rent, l.currencyCode)} / month`
        : "Rent on request",
      facts: [
        l.bedrooms != null
          ? `${l.bedrooms} bedroom${l.bedrooms === 1 ? "" : "s"}`
          : null,
        l.sizeSqm ? `${l.sizeSqm} m²` : null,
        l.floor ? `Floor ${l.floor}` : null
      ]
        .filter(Boolean)
        .join(" · "),
      amenityText: (l.amenities || []).join(", ")
    }));
  }

  get summaryTitle() {
    if (this.mode === STAY && this.selectedStay) return this.selectedStay.name;
    if (this.mode === APPOINTMENT && this.selectedService)
      return this.selectedService.name;
    if (this.mode === HOMES && this.selectedHome)
      return `Viewing request: ${this.selectedHome.name}`;
    return "";
  }
  get summaryLines() {
    if (this.mode === STAY && this.selectedStay) {
      const h = this.selectedHotel;
      return [
        h ? h.name : "",
        `${this.checkIn} to ${this.checkOut} (${this.selectedStay.nightsText})`,
        `${this.adults} adult${this.adults === 1 ? "" : "s"}${this.children ? `, ${this.children} child${this.children === 1 ? "" : "ren"}` : ""}`,
        h && h.checkIn
          ? `Check-in from ${h.checkIn}, check-out by ${h.checkOut}`
          : null
      ].filter(Boolean);
    }
    if (this.mode === APPOINTMENT && this.selectedSlot) {
      return [
        `${this.selectedSlot.dayText} at ${this.selectedSlot.label}`,
        `with ${this.selectedSlot.practitionerName}`,
        `${this.selectedService.minutes} minutes`
      ];
    }
    if (this.mode === HOMES && this.selectedHome) {
      return [
        this.selectedHome.siteName,
        this.selectedHome.facts,
        this.selectedHome.rentText
      ].filter(Boolean);
    }
    return [];
  }
  get summaryTotal() {
    if (this.mode === STAY && this.selectedStay)
      return this.selectedStay.totalText;
    if (this.mode === APPOINTMENT && this.selectedService)
      return this.money(
        this.selectedService.price,
        this.catalog.clinicCurrency
      );
    return null;
  }
  get cancellationPolicy() {
    return this.mode === STAY && this.selectedStay
      ? this.selectedStay.cancellationPolicy
      : null;
  }
  get isEnquiry() {
    return this.mode === HOMES;
  }
  get submitLabel() {
    return this.isEnquiry ? "Send request" : "Continue to secure payment";
  }
  get notesLabel() {
    return this.isEnquiry
      ? "Message (when would you like to view?)"
      : "Special requests (optional)";
  }
  get bookingAmountText() {
    return this.booking
      ? this.money(this.booking.amount, this.booking.currencyCode)
      : "";
  }

  // ------------------------------------------------------------ extras step

  get extraRows() {
    return ((this.extras && this.extras.offers) || []).map((o) => {
      const qty = this.extraQty[o.extraId] || 0;
      const basis = {
        "Per Stay": this.labels.extrasBasisStay,
        "Per Night": this.labels.extrasBasisNight,
        "Per Person": this.labels.extrasBasisPerson,
        "Per Person Per Night": this.labels.extrasBasisPersonNight
      }[o.pricingBasis];
      return {
        ...o,
        qty,
        canChoose: o.maxAddQty > 0 && !o.soldOut && !o.pastCutOff,
        unavailable: o.soldOut
          ? this.labels.extrasSoldOut
          : o.pastCutOff
            ? this.labels.extrasClosed
            : "",
        priceText:
          `${this.money(o.unitGross, o.currencyCode)} ${basis || ""} ${this.labels.extrasInclTax}`.trim(),
        qtyLabel: format(this.labels.extrasQtyFor, o.name),
        payAtProperty: o.payAtProperty
      };
    });
  }
  get extrasSelection() {
    return this.extraRows.filter((r) => r.canChoose && r.qty > 0);
  }
  get hasExtrasSelection() {
    return this.extrasSelection.length > 0;
  }
  /** Button text: add the chosen extras, or carry on without any. Prices always come from the server. */
  get extrasContinueLabel() {
    return this.hasExtrasSelection
      ? this.labels.extrasAddContinue
      : this.labels.extrasSkip;
  }

  handleExtraQty(event) {
    const id = event.target.dataset.id;
    const row = this.extraRows.find((r) => r.extraId === id);
    const n = parseInt(event.detail.value, 10);
    const qty = Number.isNaN(n)
      ? 0
      : Math.max(0, Math.min(n, row ? row.maxAddQty : 0));
    this.extraQty = { ...this.extraQty, [id]: qty };
  }

  /** Looks for extras after the room is held. Never blocks payment: any problem goes straight to checkout. */
  async openExtrasOrPay() {
    this.extras = undefined;
    this.extraQty = {};
    if (this.mode === STAY && flag(this.showExtras)) {
      try {
        const data = await getExtras({
          bookingId: this.booking.bookingId,
          accessKey: this.booking.accessKey
        });
        if (data && data.offers && data.offers.some((o) => o.maxAddQty > 0)) {
          this.extras = data;
          this.step = "extras";
          return;
        }
      } catch {
        // extras are optional: carry on to payment
      }
    }
    this.step = "paying";
    await this.goToPayment();
  }

  async continueFromExtras() {
    if (this.busy || this.holdExpired) return;
    if (!this.hasExtrasSelection) {
      this.step = "paying";
      await this.goToPayment();
      return;
    }
    this.error = undefined;
    this.busy = true;
    try {
      const result = await addExtras({
        bookingId: this.booking.bookingId,
        accessKey: this.booking.accessKey,
        selectionsJson: JSON.stringify(
          this.extrasSelection.map((r) => ({
            extraId: r.extraId,
            qty: r.qty
          }))
        )
      });
      if (!result.alreadyAdded && result.addedOnline) {
        this.booking = {
          ...this.booking,
          amount: (this.booking.amount || 0) + result.addedOnline
        };
      }
      this.step = "paying";
    } catch (e) {
      this.error = errorText(e);
      this.busy = false;
      return;
    }
    this.busy = false;
    await this.goToPayment();
  }

  skipExtras() {
    this.extraQty = {};
    return this.continueFromExtras();
  }

  money(amount, currencyCode) {
    if (amount === null || amount === undefined) return "";
    try {
      return new Intl.NumberFormat(undefined, {
        style: "currency",
        currency: currencyCode || "SEK",
        maximumFractionDigits: Number(amount) % 1 === 0 ? 0 : 2
      }).format(amount);
    } catch {
      return `${amount} ${currencyCode || ""}`.trim();
    }
  }

  // ------------------------------------------------------------ navigation

  handleMode(event) {
    this.mode = event.currentTarget.dataset.mode;
    this.error = undefined;
  }

  backToBrowse() {
    this.stopHoldTimer();
    this.step = "browse";
    this.error = undefined;
    this.booking = undefined;
  }

  openDetails() {
    this.step = "details";
    this.error = undefined;
    this.detailsOpenedAt = Date.now();
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    requestAnimationFrame(() => {
      const first = this.template.querySelector(
        'lightning-input[data-field="firstName"]'
      );
      if (first) first.focus();
    });
  }

  // ------------------------------------------------------------ stays

  handleStayField(event) {
    const field = event.target.dataset.field;
    let value = event.detail.value;
    if (field === "adults" || field === "children")
      value = parseInt(value, 10) || 0;
    this[field] = value;
    if (field === "checkIn" && this.checkOut <= value)
      this.checkOut = addDays(value, 1);
    this.stayOptions = undefined;
  }

  async handleSearchStays() {
    this.error = undefined;
    if (!this.validate(".pms-stay-search")) return;
    this.busy = true;
    try {
      this.stayOptions = await searchStays({
        siteId: this.hotelId,
        checkIn: this.checkIn,
        checkOut: this.checkOut,
        guests: this.adults + this.children
      });
    } catch (e) {
      this.error = errorText(e);
      this.stayOptions = undefined;
    } finally {
      this.busy = false;
    }
  }

  handleChooseStay(event) {
    const id = event.currentTarget.dataset.id;
    this.selectedStay = this.stayResults.find((o) => o.spaceTypeId === id);
    this.openDetails();
  }

  // ------------------------------------------------------------ appointments

  handleApptField(event) {
    this[event.target.dataset.field] = event.detail.value;
    this.slotGroups = undefined;
  }

  async handleFindSlots() {
    this.error = undefined;
    if (!this.validate(".pms-appt-search")) return;
    this.busy = true;
    try {
      const slots = await getAppointmentSlots({
        serviceId: this.serviceId,
        practitionerId: this.practitionerId || null,
        day: this.apptDate
      });
      const dayText = new Date(`${this.apptDate}T12:00:00`).toLocaleDateString(
        undefined,
        {
          weekday: "long",
          day: "numeric",
          month: "long"
        }
      );
      const groups = new Map();
      slots.forEach((s, i) => {
        if (!groups.has(s.practitionerId)) {
          groups.set(s.practitionerId, {
            key: s.practitionerId,
            name: s.practitionerName,
            slots: []
          });
        }
        groups.get(s.practitionerId).slots.push({
          ...s,
          key: `${s.practitionerId}-${i}`,
          index: i,
          dayText
        });
      });
      this.slotGroups = Array.from(groups.values());
    } catch (e) {
      this.error = errorText(e);
      this.slotGroups = undefined;
    } finally {
      this.busy = false;
    }
  }

  handleChooseSlot(event) {
    const key = event.currentTarget.dataset.key;
    for (const g of this.slotGroups) {
      const found = g.slots.find((s) => s.key === key);
      if (found) {
        this.selectedSlot = found;
        break;
      }
    }
    this.openDetails();
  }

  // ------------------------------------------------------------ homes

  handleChooseHome(event) {
    const id = event.currentTarget.dataset.id;
    this.selectedHome = this.homes.find((h) => h.id === id);
    this.openDetails();
  }

  // ------------------------------------------------------------ details + submit

  handleGuestField(event) {
    this.guest = {
      ...this.guest,
      [event.target.dataset.field]: event.detail.value
    };
  }

  handleHoneypot(event) {
    this.honeypot = event.target.value;
  }

  get guestJson() {
    return JSON.stringify({
      ...this.guest,
      website: this.honeypot,
      elapsedMs: Date.now() - this.detailsOpenedAt
    });
  }

  async handleSubmit() {
    this.error = undefined;
    if (!this.validate(".pms-details")) return;
    this.busy = true;
    try {
      if (this.mode === HOMES) {
        this.caseNumber = await submitEnquiry({
          unitId: this.selectedHome.id,
          guestJson: this.guestJson
        });
        this.step = "done";
        return;
      }
      if (this.mode === STAY) {
        this.booking = await bookStay({
          siteId: this.hotelId,
          spaceTypeId: this.selectedStay.spaceTypeId,
          checkIn: this.checkIn,
          checkOut: this.checkOut,
          adults: this.adults,
          children: this.children,
          guestJson: this.guestJson
        });
      } else {
        this.booking = await bookAppointment({
          serviceId: this.serviceId,
          practitionerId: this.selectedSlot.practitionerId,
          startAt: this.selectedSlot.startAt,
          guestJson: this.guestJson
        });
      }
      this.busy = false;
      this.startHoldTimer();
      await this.openExtrasOrPay();
    } catch (e) {
      if (!(await this.recoverSlotTaken(e))) {
        this.error = errorText(e);
      }
    } finally {
      this.busy = false;
    }
  }

  async goToPayment() {
    if (this.holdExpired) return;
    this.error = undefined;
    this.busy = true;
    try {
      const link = await getPayLink({
        bookingId: this.booking.bookingId,
        accessKey: this.booking.accessKey
      });
      window.location.assign(link.url);
    } catch (e) {
      if (!(await this.recoverSlotTaken(e))) {
        this.error = errorText(e);
      }
      this.busy = false;
    }
  }

  /**
   * The room or time was taken by someone else (before the booking, or before payment started, so the card
   * was not charged). Shows the message, returns the guest to the selection step and reloads availability.
   * Returns false when the error is something else.
   */
  async recoverSlotTaken(e) {
    if (!errorText(e).startsWith(SLOT_TAKEN)) return false;
    const text =
      this.mode === APPOINTMENT
        ? this.labels.slotTakenAppointment
        : this.labels.slotTakenStay;
    this.stopHoldTimer();
    this.step = "browse";
    this.booking = undefined;
    this.extras = undefined;
    this.error = undefined;
    this.busy = false;
    if (this.mode === APPOINTMENT) {
      this.selectedSlot = undefined;
      await this.handleFindSlots();
    } else {
      this.selectedStay = undefined;
      await this.handleSearchStays();
    }
    this.error = text; // after the reload, which clears the error
    return true;
  }

  validate(selector) {
    const container = this.template.querySelector(selector);
    if (!container) return true;
    const inputs = [
      ...container.querySelectorAll(
        "lightning-input, lightning-combobox, lightning-textarea"
      )
    ];
    return inputs.reduce((ok, input) => input.reportValidity() && ok, true);
  }
}
