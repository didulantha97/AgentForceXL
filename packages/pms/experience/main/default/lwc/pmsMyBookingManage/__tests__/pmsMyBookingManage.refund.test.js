import { createElement } from "lwc";
import PmsMyBookingManage from "c/pmsMyBookingManage";
import getBooking from "@salesforce/apex/PMS_BookingManageController.getBooking";
import quoteChange from "@salesforce/apex/PMS_BookingManageController.quoteChange";
import changeDates from "@salesforce/apex/PMS_BookingManageController.changeDates";

// Mock the labels, including the new manageRefundProcessing, so the text is asserted exactly.
jest.mock("c/pmsUiLabels", () => ({
  LABELS: new Proxy(
    {
      manageChanged: "Your dates have been changed.",
      manageRefundProcessing: "Your refund of {0} is being processed.",
      managePayExtra: "Please pay {0}.",
      manageChangeDates: "Change dates",
      manageCheckPrice: "Check price",
      manageConfirmChange: "Confirm change"
    },
    { get: (t, k) => (k in t ? t[k] : "L:" + String(k)) }
  )
}));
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
const buttons = (el) =>
  Array.from(el.shadowRoot.querySelectorAll("lightning-button"));
const byLabel = (el, label) => buttons(el).find((b) => b.label === label);
const lastByLabel = (el, label) =>
  buttons(el)
    .filter((b) => b.label === label)
    .pop();

const VIEW = {
  bookingId: "a01000000000001",
  name: "B-0001",
  siteName: "Hotel",
  roomName: "101",
  startDate: "2030-01-10",
  endDate: "2030-01-13",
  status: "Confirmed",
  currencyCode: "SEK",
  total: 3600,
  paid: 3600,
  canCancel: true,
  canChange: true,
  guestTerms: "Terms.",
  nonRefundable: false
};

const changeDatesFlow = async (quote, result) => {
  getBooking.mockResolvedValue(VIEW);
  quoteChange.mockResolvedValue({
    allowed: true,
    currencyCode: "SEK",
    newTotal: 2400,
    additionalDue: 0,
    refund: 1200,
    ...quote
  });
  changeDates.mockResolvedValue({ success: true, ...result });
  window.history.pushState(
    {},
    "",
    "/s/manage?bookingId=a01000000000001&key=abc"
  );
  const el = createElement("c-pms-my-booking-manage", {
    is: PmsMyBookingManage
  });
  document.body.appendChild(el);
  await flush();
  byLabel(el, "Change dates").click();
  await flush();
  const inputs = el.shadowRoot.querySelectorAll("lightning-input");
  inputs[0].dispatchEvent(
    new CustomEvent("change", { detail: { value: "2030-01-10" } })
  );
  inputs[1].dispatchEvent(
    new CustomEvent("change", { detail: { value: "2030-01-12" } })
  );
  await flush();
  byLabel(el, "Check price").click();
  await flush();
  byLabel(el, "Confirm change").click(); // opens the dialog
  await flush();
  lastByLabel(el, "Confirm change").click(); // confirms in the dialog
  await flush();
  return el;
};
const notice = (el) => q(el, ".pms-notice span").textContent.trim();

describe("c-pms-my-booking-manage: refund notice after a date change", () => {
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
    jest.clearAllMocks();
  });

  it("says the refund is being processed when it is Pending", async () => {
    const el = await changeDatesFlow(
      {},
      { refund: 1200, refundStatus: "Pending" }
    );
    expect(changeDates).toHaveBeenCalledTimes(1);
    const text = notice(el);
    expect(text).toContain("Your dates have been changed.");
    expect(text).toMatch(/Your refund of .*1.?200.* is being processed\./);
  });

  it("shows no refund notice when the refund needs staff (Manual)", async () => {
    const el = await changeDatesFlow(
      {},
      { refund: 1200, refundStatus: "Manual" }
    );
    expect(notice(el)).toBe("Your dates have been changed.");
  });

  it("shows no refund notice when the status is None or the refund is zero", async () => {
    let el = await changeDatesFlow({}, { refund: 0, refundStatus: "Pending" });
    expect(notice(el)).not.toContain("being processed");
    document.body.removeChild(el);
    el = await changeDatesFlow({}, { refund: 0, refundStatus: "None" });
    expect(notice(el)).toBe("Your dates have been changed.");
  });

  it("shows the pay-extra text for a price increase and no refund text", async () => {
    const el = await changeDatesFlow(
      { refund: 0, additionalDue: 600 },
      { refund: 0, refundStatus: "None", additionalDue: 600 }
    );
    expect(notice(el)).toMatch(
      /^Your dates have been changed\. Please pay .*600/
    );
    expect(notice(el)).not.toContain("refund");
  });
});
