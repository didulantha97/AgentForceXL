import { createElement } from "lwc";
import PmsMyBookingManage from "c/pmsMyBookingManage";
import getBooking from "@salesforce/apex/PMS_BookingManageController.getBooking";
import quoteCancel from "@salesforce/apex/PMS_BookingManageController.quoteCancel";
import cancelBooking from "@salesforce/apex/PMS_BookingManageController.cancelBooking";
import quoteChange from "@salesforce/apex/PMS_BookingManageController.quoteChange";
import changeDates from "@salesforce/apex/PMS_BookingManageController.changeDates";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_BookingManageController.getBooking",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_BookingManageController.quoteCancel",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_BookingManageController.cancelBooking",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_BookingManageController.quoteChange",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_BookingManageController.changeDates",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getBookings",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const text = (el) => el.shadowRoot.textContent;

const VIEW = {
  bookingId: "a01000000000001",
  name: "B-0001",
  siteName: "Hotel",
  roomName: "101",
  startDate: "2030-01-10",
  endDate: "2030-01-12",
  status: "Confirmed",
  currencyCode: "SEK",
  total: 2400,
  paid: 1000,
  canCancel: true,
  canChange: true,
  guestTerms: "Free cancellation up to 24 hours before arrival.",
  nonRefundable: false
};

const mount = async (
  props = {},
  search = "?bookingId=a01000000000001&key=abc"
) => {
  window.history.pushState({}, "", "/s/manage" + search);
  const el = createElement("c-pms-my-booking-manage", {
    is: PmsMyBookingManage
  });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};

const buttons = (el) =>
  Array.from(el.shadowRoot.querySelectorAll("lightning-button"));
const lastByLabel = (el, label) =>
  buttons(el)
    .filter((b) => b.label === label)
    .pop();
const byLabel = (el, label) => buttons(el).find((b) => b.label === label);

describe("c-pms-my-booking-manage", () => {
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
    jest.clearAllMocks();
  });

  it("loads the booking from the URL key and shows the terms", async () => {
    getBooking.mockResolvedValue(VIEW);
    const el = await mount();
    expect(getBooking).toHaveBeenCalledWith({
      bookingId: "a01000000000001",
      accessKey: "abc"
    });
    expect(text(el)).toContain("B-0001");
    expect(text(el)).toContain("Free cancellation up to 24 hours");
    expect(text(el)).not.toContain("abc"); // the key is never shown
  });

  it("hides the terms when showPolicy is off", async () => {
    getBooking.mockResolvedValue(VIEW);
    const el = await mount({ showPolicy: false });
    expect(text(el)).not.toContain("Free cancellation up to 24 hours");
  });

  it("shows a not-found state when the server refuses", async () => {
    getBooking.mockRejectedValue({ body: { message: "Booking not found." } });
    const el = await mount();
    expect(q(el, "c-pms-empty-state").message).toBe("c.PMS_Manage_Not_Found");
  });

  it("shows the blocked reason instead of the cancel button", async () => {
    getBooking.mockResolvedValue({
      ...VIEW,
      canCancel: false,
      cancelBlockedReason: "The stay has started."
    });
    const el = await mount();
    expect(text(el)).toContain("The stay has started.");
    expect(byLabel(el, "c.PMS_Manage_Cancel_Booking")).toBeUndefined();
  });

  it("respects allowCancel and allowDateChange being off", async () => {
    getBooking.mockResolvedValue(VIEW);
    const el = await mount({ allowCancel: false, allowDateChange: false });
    expect(buttons(el)).toHaveLength(0);
  });

  it("shows the outcome in an accessible dialog before cancelling, then cancels", async () => {
    getBooking.mockResolvedValue(VIEW);
    quoteCancel.mockResolvedValue({
      allowed: true,
      currencyCode: "SEK",
      fee: 500,
      refund: 500,
      owed: 0,
      refundManual: false
    });
    cancelBooking.mockResolvedValue({ success: true });
    const el = await mount();
    byLabel(el, "c.PMS_Manage_Cancel_Booking").click();
    await flush();
    const dialog = q(el, '[role="dialog"]');
    expect(dialog).not.toBeNull();
    expect(dialog.getAttribute("aria-modal")).toBe("true");
    expect(dialog.getAttribute("aria-labelledby")).toMatch(/^dialog-title/);
    expect(dialog.textContent).toMatch(/PMS_Manage_Fee/);
    expect(cancelBooking).not.toHaveBeenCalled();
    byLabel(el, "c.PMS_Manage_Confirm_Cancel").click();
    await flush();
    expect(cancelBooking).toHaveBeenCalledTimes(1);
    expect(cancelBooking.mock.calls[0][0].bookingId).toBe("a01000000000001");
    expect(q(el, '[role="dialog"]')).toBeNull();
    expect(text(el)).toContain("c.PMS_Manage_Cancelled");
  });

  it("closes the dialog with Escape without cancelling", async () => {
    getBooking.mockResolvedValue(VIEW);
    quoteCancel.mockResolvedValue({
      allowed: true,
      currencyCode: "SEK",
      fee: 0,
      refund: 0,
      owed: 0
    });
    const el = await mount();
    byLabel(el, "c.PMS_Manage_Cancel_Booking").click();
    await flush();
    q(el, '[role="dialog"]').dispatchEvent(
      new KeyboardEvent("keydown", { key: "Escape", bubbles: true })
    );
    await flush();
    expect(q(el, '[role="dialog"]')).toBeNull();
    expect(cancelBooking).not.toHaveBeenCalled();
  });

  it("previews a date change before confirming it", async () => {
    getBooking.mockResolvedValue(VIEW);
    quoteChange.mockResolvedValue({
      allowed: true,
      currencyCode: "SEK",
      newTotal: 3000,
      additionalDue: 600,
      refund: 0
    });
    changeDates.mockResolvedValue({ success: true, additionalDue: 600 });
    const el = await mount();
    byLabel(el, "c.PMS_Manage_Change_Dates").click();
    await flush();
    const inputs = el.shadowRoot.querySelectorAll("lightning-input");
    inputs[0].dispatchEvent(
      new CustomEvent("change", { detail: { value: "2030-02-01" } })
    );
    inputs[1].dispatchEvent(
      new CustomEvent("change", { detail: { value: "2030-02-04" } })
    );
    await flush();
    byLabel(el, "c.PMS_Manage_Check_Price").click();
    await flush();
    expect(quoteChange).toHaveBeenCalledWith({
      bookingId: "a01000000000001",
      accessKey: "abc",
      newStart: "2030-02-01",
      newEnd: "2030-02-04"
    });
    expect(text(el)).toContain("PMS_Manage_Additional_Due");
    byLabel(el, "c.PMS_Manage_Confirm_Change").click();
    await flush();
    expect(changeDates).not.toHaveBeenCalled();
    lastByLabel(el, "c.PMS_Manage_Confirm_Change").click(); // the dialog button shares the label
    await flush();
    expect(changeDates).toHaveBeenCalledTimes(1);
  });

  it("shows why a change is not possible", async () => {
    getBooking.mockResolvedValue(VIEW);
    quoteChange.mockResolvedValue({
      allowed: false,
      blockedReason: "We have no availability for one or more of those nights."
    });
    const el = await mount();
    byLabel(el, "c.PMS_Manage_Change_Dates").click();
    await flush();
    const inputs = el.shadowRoot.querySelectorAll("lightning-input");
    inputs[0].dispatchEvent(
      new CustomEvent("change", { detail: { value: "2030-02-01" } })
    );
    inputs[1].dispatchEvent(
      new CustomEvent("change", { detail: { value: "2030-02-04" } })
    );
    await flush();
    byLabel(el, "c.PMS_Manage_Check_Price").click();
    await flush();
    expect(text(el)).toContain("no availability");
    expect(byLabel(el, "c.PMS_Manage_Confirm_Change")).toBeUndefined();
  });

  it("lists upcoming stays for a signed-in user without a booking in the URL", async () => {
    const future = new Date(Date.now() + 864e5 * 10).toISOString();
    getBookings.mockResolvedValue([
      {
        id: "1",
        kind: "Stay",
        spaceName: "Room 1",
        status: "Confirmed",
        startAt: future,
        endAt: future
      },
      {
        id: "2",
        kind: "Lease",
        spaceName: "Flat",
        status: "Active",
        startAt: future,
        endAt: future
      },
      {
        id: "3",
        kind: "Stay",
        spaceName: "Room 3",
        status: "Confirmed",
        startAt: future,
        endAt: future
      }
    ]);
    getBooking.mockResolvedValue(VIEW);
    const el = await mount({}, "");
    expect(el.shadowRoot.querySelectorAll("li")).toHaveLength(2);
    el.shadowRoot.querySelector("button[data-id]").click();
    await flush();
    expect(getBooking).toHaveBeenCalledWith({
      bookingId: "1",
      accessKey: undefined
    });
  });
});
