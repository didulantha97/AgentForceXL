import { createElement } from "lwc";
import PmsPublicBooking from "c/pmsPublicBooking";
import getCatalog from "@salesforce/apex/PMS_PublicBookingController.getCatalog";
import searchStays from "@salesforce/apex/PMS_PublicBookingController.searchStays";
import bookStay from "@salesforce/apex/PMS_PublicBookingController.bookStay";
import getAppointmentSlots from "@salesforce/apex/PMS_PublicBookingController.getAppointmentSlots";
import bookAppointment from "@salesforce/apex/PMS_PublicBookingController.bookAppointment";
import getPayLink from "@salesforce/apex/PMS_PublicBookingController.getPayLink";

const STAY_TEXT = "Mock label: that room was just booked";
const APPT_TEXT = "Mock label: that time was just taken";

// Mock the labels so the assertions do not depend on the real label values.
jest.mock("c/pmsUiLabels", () => ({
  LABELS: new Proxy(
    {
      slotTakenStay: "Mock label: that room was just booked",
      slotTakenAppointment: "Mock label: that time was just taken"
    },
    { get: (t, k) => (k in t ? t[k] : "L:" + String(k)) }
  )
}));
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getCatalog",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.searchStays",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.bookStay",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getAppointmentSlots",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.bookAppointment",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getPayLink",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.addExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.submitEnquiry",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

const SLOT_TAKEN = (text = "whatever the server said") => ({
  body: { message: "PMS_SLOT_TAKEN|" + text }
});
const stayCatalog = () => ({
  today: "2027-01-10",
  hotels: [{ id: "h1", name: "Seaside", checkIn: "15:00", checkOut: "11:00" }],
  services: [],
  practitioners: [],
  listings: [],
  clinicCurrency: "SEK"
});
const apptCatalog = () => ({
  ...stayCatalog(),
  hotels: [],
  services: [{ id: "s1", name: "Massage", minutes: 30 }]
});
const option = (id) => ({
  spaceTypeId: id,
  name: "Room " + id,
  available: 5,
  nights: 2,
  maxGuests: 2,
  gross: 1250,
  net: 1000,
  tax: 250,
  perNight: 625,
  currencyCode: "SEK"
});
const slot = {
  startAt: "2027-01-11T09:00:00.000Z",
  label: "09:00",
  practitionerId: "p1",
  practitionerName: "Dr A"
};
const mount = async (props, data) => {
  const el = createElement("c-pms-public-booking", { is: PmsPublicBooking });
  Object.assign(el, props);
  document.body.appendChild(el);
  getCatalog.emit(data);
  await flush();
  return el;
};
const btn = (el, label) =>
  Array.from(all(el, "lightning-button")).find((b) => b.label === label);
const markValid = (el) =>
  all(el, "lightning-input, lightning-combobox, lightning-textarea").forEach(
    (f) =>
      Object.defineProperty(f, "reportValidity", {
        value: () => true,
        configurable: true
      })
  );
const submitDetails = async (el) => {
  markValid(el);
  Array.from(all(el, "lightning-button"))
    .find((b) => b.variant === "brand")
    .click();
  await flush();
};
const toStayDetails = async (props = { showExtras: false }) => {
  searchStays.mockResolvedValue([option("t1")]);
  const el = await mount(props, stayCatalog());
  markValid(el);
  btn(el, "Check availability").click();
  await flush();
  btn(el, "Book").click();
  await flush();
  expect(q(el, ".pms-stay-search")).toBeNull();
  return el;
};
const toApptDetails = async () => {
  getAppointmentSlots.mockResolvedValue([slot]);
  const el = await mount({ showExtras: false }, apptCatalog());
  markValid(el);
  btn(el, "Show times").click();
  await flush();
  q(el, "button.pms-slot").click();
  await flush();
  expect(q(el, ".pms-appt-search")).toBeNull();
  return el;
};

describe("c-pms-public-booking: slot taken", () => {
  it("bookStay rejected with PMS_SLOT_TAKEN returns to the search, re-runs it and shows the stay label", async () => {
    bookStay.mockRejectedValue(SLOT_TAKEN());
    const el = await toStayDetails();
    expect(searchStays).toHaveBeenCalledTimes(1);
    await submitDetails(el);
    expect(bookStay).toHaveBeenCalledTimes(1);
    expect(searchStays).toHaveBeenCalledTimes(2); // search re-run
    expect(q(el, ".pms-stay-search")).not.toBeNull(); // back on the browse step
    expect(q(el, ".pms-details")).toBeNull();
    expect(all(el, "article.pms-option")).toHaveLength(1); // fresh results
    expect(q(el, ".pms-alert").textContent).toBe(STAY_TEXT);
    expect(getPayLink).not.toHaveBeenCalled();
  });

  it("the server text after the prefix is replaced by the label", async () => {
    bookStay.mockRejectedValue(SLOT_TAKEN("Raw server wording"));
    const el = await toStayDetails();
    await submitDetails(el);
    expect(q(el, ".pms-alert").textContent).toBe(STAY_TEXT);
    expect(q(el, ".pms-alert").textContent).not.toContain("Raw server");
  });

  it("getPayLink rejected with PMS_SLOT_TAKEN returns to the search and shows the stay label", async () => {
    bookStay.mockResolvedValue({ bookingId: "b1", accessKey: "k".repeat(64) });
    getPayLink.mockRejectedValue(SLOT_TAKEN());
    const el = await toStayDetails();
    await submitDetails(el);
    expect(getPayLink).toHaveBeenCalledWith({
      bookingId: "b1",
      accessKey: "k".repeat(64)
    });
    expect(searchStays).toHaveBeenCalledTimes(2);
    expect(q(el, ".pms-stay-search")).not.toBeNull();
    expect(q(el, ".pms-alert").textContent).toBe(STAY_TEXT);
    expect(btn(el, "Check availability").disabled).toBe(false);
  });

  it("bookAppointment rejected with PMS_SLOT_TAKEN reloads the slots and shows the appointment label", async () => {
    bookAppointment.mockRejectedValue(SLOT_TAKEN());
    const el = await toApptDetails();
    expect(getAppointmentSlots).toHaveBeenCalledTimes(1);
    await submitDetails(el);
    expect(bookAppointment).toHaveBeenCalledTimes(1);
    expect(getAppointmentSlots).toHaveBeenCalledTimes(2); // slots re-run
    expect(q(el, ".pms-appt-search")).not.toBeNull();
    expect(q(el, ".pms-details")).toBeNull();
    expect(q(el, ".pms-alert").textContent).toBe(APPT_TEXT);
  });

  it("getPayLink rejected with PMS_SLOT_TAKEN for an appointment shows the appointment label", async () => {
    bookAppointment.mockResolvedValue({
      bookingId: "b2",
      accessKey: "k".repeat(64)
    });
    getPayLink.mockRejectedValue(SLOT_TAKEN());
    const el = await toApptDetails();
    await submitDetails(el);
    expect(getAppointmentSlots).toHaveBeenCalledTimes(2);
    expect(q(el, ".pms-appt-search")).not.toBeNull();
    expect(q(el, ".pms-alert").textContent).toBe(APPT_TEXT);
  });

  it("any other error keeps the guest on the details step with the server message", async () => {
    bookStay.mockRejectedValue({ body: { message: "Something else broke" } });
    const el = await toStayDetails();
    await submitDetails(el);
    expect(searchStays).toHaveBeenCalledTimes(1);
    expect(q(el, ".pms-details")).not.toBeNull();
    expect(q(el, ".pms-alert").textContent).toBe("Something else broke");
  });
});
