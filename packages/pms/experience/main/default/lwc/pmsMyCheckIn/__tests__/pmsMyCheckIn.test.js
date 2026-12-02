import { createElement } from "lwc";
import PmsMyCheckIn from "c/pmsMyCheckIn";
import getCheckIns from "@salesforce/apex/PMS_PortalCheckInController.getCheckIns";
import submitCheckIn from "@salesforce/apex/PMS_PortalCheckInController.submitCheckIn";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PortalCheckInController.getCheckIns",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalCheckInController.submitCheckIn",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
// The extras child (own tests) is rendered for real; its Apex calls are stubbed.
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.getMyExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.getBookingExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.addExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.removeExtra",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.getExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.addExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.removeExtra",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const mount = async (props = {}) => {
  const el = createElement("c-pms-my-check-in", { is: PmsMyCheckIn });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);

const hotel = (id, extra = {}) => ({
  bookingId: id,
  bookingNumber: "B-" + id,
  kind: "hotel",
  title: "Your stay at Seaside",
  subtitle: "Mon 1 Feb – Wed 3 Feb 2027",
  done: false,
  termsVersion: "2027-01",
  ...extra
});

afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-my-check-in", () => {
  it("shows the skeleton, then one form per open check-in", async () => {
    getCheckIns.mockResolvedValue([hotel("1"), hotel("2", { done: true })]);
    const el = await mount();
    expect(all(el, "c-pms-check-in-form")).toHaveLength(1);
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(q(el, "c-pms-status-badge")).not.toBeNull();
  });

  it("passes requireId and requireSignature to the form", async () => {
    getCheckIns.mockResolvedValue([hotel("1")]);
    const el = await mount({ requireId: true, requireSignature: "true" });
    const form = q(el, "c-pms-check-in-form");
    expect(form.requireId).toBe(true);
    expect(form.requireSignature).toBe(true);
    el.requireId = false;
    await flush();
    expect(q(el, "c-pms-check-in-form").requireId).toBe(false);
  });

  it("shows extras for hotel stays unless switched off", async () => {
    getCheckIns.mockResolvedValue([hotel("1"), hotel("2", { kind: "clinic" })]);
    const el = await mount();
    expect(all(el, "c-pms-my-extras")).toHaveLength(1);
    expect(q(el, "c-pms-my-extras").context).toBe("checkin");
    el.showExtras = false;
    await flush();
    expect(all(el, "c-pms-my-extras")).toHaveLength(0);
  });

  it("submits the form JSON for that booking and shows the thank-you", async () => {
    getCheckIns.mockResolvedValue([hotel("1")]);
    submitCheckIn.mockResolvedValue([hotel("1", { done: true })]);
    const el = await mount();
    q(el, "c-pms-check-in-form").dispatchEvent(
      new CustomEvent("checkinsubmit", {
        detail: { bookingId: "1", formJson: '{"fullName":"Ada"}' }
      })
    );
    await flush();
    expect(submitCheckIn).toHaveBeenCalledWith({
      bookingId: "1",
      formJson: '{"fullName":"Ada"}'
    });
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(all(el, "c-pms-check-in-form")).toHaveLength(0);
  });

  it("keeps the form and shows the server error when the check-in is refused", async () => {
    getCheckIns.mockResolvedValue([hotel("1")]);
    submitCheckIn.mockRejectedValue({ body: { message: "ID too large" } });
    const el = await mount();
    q(el, "c-pms-check-in-form").dispatchEvent(
      new CustomEvent("checkinsubmit", {
        detail: { bookingId: "1", formJson: "{}" }
      })
    );
    await flush();
    const form = q(el, "c-pms-check-in-form");
    expect(form.error).toBe("ID too large");
    expect(form.busy).toBe(false);
  });

  it("gives the form a stable check-in object so typed input is not reset on re-render", async () => {
    getCheckIns.mockResolvedValue([hotel("1")]);
    submitCheckIn.mockRejectedValue({ body: { message: "No" } });
    const el = await mount();
    const before = q(el, "c-pms-check-in-form").checkIn;
    q(el, "c-pms-check-in-form").dispatchEvent(
      new CustomEvent("checkinsubmit", {
        detail: { bookingId: "1", formJson: "{}" }
      })
    );
    await flush();
    expect(q(el, "c-pms-check-in-form").checkIn).toBe(before);
  });

  it("shows empty state, custom heading and an error panel", async () => {
    getCheckIns.mockResolvedValueOnce([]);
    const el = await mount({ heading: "Arrival" });
    expect(q(el, "c-pms-card").heading).toBe("Arrival");
    expect(q(el, "c-pms-empty-state")).not.toBeNull();
    getCheckIns.mockRejectedValueOnce({ body: { message: "Down" } });
    const el2 = await mount();
    expect(q(el2, "c-pms-error-panel").message).toBe("Down");
  });
});
