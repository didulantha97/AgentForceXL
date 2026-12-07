import { createElement } from "lwc";
import PmsPublicBooking from "c/pmsPublicBooking";
import getCatalog from "@salesforce/apex/PMS_PublicBookingController.getCatalog";
import searchStays from "@salesforce/apex/PMS_PublicBookingController.searchStays";
import bookStay from "@salesforce/apex/PMS_PublicBookingController.bookStay";
import getPayLink from "@salesforce/apex/PMS_PublicBookingController.getPayLink";

// Mock the labels so the assertions do not depend on the real label values.
jest.mock("c/pmsUiLabels", () => ({
  LABELS: new Proxy(
    {
      holdCountdown: "Room held for {0}",
      holdExpired: "Your hold has expired. Search again to check availability."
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

// Microtask flush: fake timers are on, so setTimeout-based flushing would hang.
const flush = () =>
  Array.from({ length: 10 }).reduce((p) => p.then(() => {}), Promise.resolve());
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);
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
const catalog = {
  today: "2027-01-10",
  hotels: [{ id: "h1", name: "Seaside", checkIn: "15:00", checkOut: "11:00" }],
  services: [],
  practitioners: [],
  listings: [],
  clinicCurrency: "SEK"
};
const option = {
  spaceTypeId: "t1",
  name: "Room t1",
  available: 5,
  nights: 2,
  maxGuests: 2,
  gross: 1250,
  net: 1000,
  tax: 250,
  perNight: 625,
  currencyCode: "SEK"
};

// Places a hold; the pay link call fails so the guest stays on the paying screen.
const placeHold = async (booking) => {
  searchStays.mockResolvedValue([option]);
  bookStay.mockResolvedValue({
    bookingId: "b1",
    bookingNumber: "BK-1",
    accessKey: "k".repeat(64),
    amount: 1250,
    currencyCode: "SEK",
    summary: "Room",
    ...booking
  });
  getPayLink.mockRejectedValue({ body: { message: "offline" } });
  const el = createElement("c-pms-public-booking", { is: PmsPublicBooking });
  el.showExtras = false;
  document.body.appendChild(el);
  getCatalog.emit(catalog);
  await flush();
  markValid(el);
  btn(el, "Check availability").click();
  await flush();
  btn(el, "Book").click();
  await flush();
  markValid(el);
  Array.from(all(el, "lightning-button"))
    .find((b) => b.variant === "brand")
    .click();
  await flush();
  return el;
};
const text = (el, id) => {
  const n = q(el, `[data-id="${id}"]`);
  return n ? n.textContent.trim() : null;
};

describe("c-pms-public-booking: hold countdown", () => {
  beforeEach(() => {
    jest.useFakeTimers();
    jest.setSystemTime(new Date("2027-01-10T10:00:00Z"));
  });
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
    jest.clearAllMocks();
    jest.useRealTimers();
  });

  it("counts down from holdMinutes", async () => {
    const el = await placeHold({ holdMinutes: 15 });
    expect(text(el, "hold-countdown")).toBe("Room held for 15:00");
    jest.advanceTimersByTime(65000);
    await flush();
    expect(text(el, "hold-countdown")).toBe("Room held for 13:55");
    expect(btn(el, "Pay now").disabled).toBe(false);
  });

  it("uses the server expiry when one is returned", async () => {
    const el = await placeHold({
      holdMinutes: 15,
      holdExpiresAt: "2027-01-10T10:02:30Z"
    });
    expect(text(el, "hold-countdown")).toBe("Room held for 02:30");
  });

  it("shows the expired message and disables Pay now at 0", async () => {
    const el = await placeHold({ holdMinutes: 1 });
    jest.advanceTimersByTime(60000);
    await flush();
    expect(text(el, "hold-countdown")).toBeNull();
    expect(text(el, "hold-expired")).toContain(
      "Your hold has expired. Search again to check availability."
    );
    expect(btn(el, "Pay now").disabled).toBe(true);
    getPayLink.mockClear();
    jest.advanceTimersByTime(5000);
    expect(getPayLink).not.toHaveBeenCalled();
  });

  it("Search again returns to the search and clears the countdown", async () => {
    const el = await placeHold({ holdMinutes: 1 });
    jest.advanceTimersByTime(60000);
    await flush();
    q(el, '[data-id="hold-search-again"]').click();
    await flush();
    expect(q(el, ".pms-stay-search")).not.toBeNull();
    expect(text(el, "hold-expired")).toBeNull();
  });

  it("clears the interval when removed from the page", async () => {
    const clearSpy = jest.spyOn(global, "clearInterval");
    const el = await placeHold({ holdMinutes: 15 });
    const before = jest.getTimerCount();
    document.body.removeChild(el);
    expect(clearSpy).toHaveBeenCalled();
    expect(jest.getTimerCount()).toBe(before - 1);
    clearSpy.mockRestore();
  });

  it("shows no countdown when the server sends no hold time", async () => {
    const el = await placeHold({ holdMinutes: undefined });
    expect(text(el, "hold-countdown")).toBeNull();
    expect(btn(el, "Pay now").disabled).toBe(false);
  });
});
