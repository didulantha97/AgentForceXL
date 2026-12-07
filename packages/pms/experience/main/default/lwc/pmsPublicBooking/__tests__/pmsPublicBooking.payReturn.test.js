import { createElement } from "lwc";
import PmsPublicBooking from "c/pmsPublicBooking";
import getCatalog from "@salesforce/apex/PMS_PublicBookingController.getCatalog";
import retryPayment from "@salesforce/apex/PMS_PublicBookingController.retryPayment";
import getPaymentOutcome from "@salesforce/apex/PMS_PublicBookingController.getPaymentOutcome";

jest.mock("c/pmsUiLabels", () => ({
  LABELS: new Proxy(
    {
      paySuccess: "Paid",
      payDeclined: "Declined",
      payExpired: "Expired",
      payPending: "Confirming",
      payTryAgain: "Try again",
      payRetryFailed: "Could not restart"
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
  "@salesforce/apex/PMS_PublicBookingController.retryPayment",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getPaymentOutcome",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const flush = () =>
  Array.from({ length: 10 }).reduce((p) => p.then(() => {}), Promise.resolve());
const q = (el, s) => el.shadowRoot.querySelector(s);
const originalLocation = window.location;

function mount(search) {
  window.history.replaceState({}, "", "/book" + search);
  const assign = jest.fn();
  Object.defineProperty(window, "location", {
    configurable: true,
    value: {
      search,
      href: "http://localhost/book" + search,
      assign
    }
  });
  const el = createElement("c-pms-public-booking", { is: PmsPublicBooking });
  document.body.appendChild(el);
  return { el, assign };
}

describe("c-pms-public-booking: payment return and retry", () => {
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
    Object.defineProperty(window, "location", {
      configurable: true,
      value: originalLocation
    });
    jest.clearAllMocks();
  });

  it("shows the success banner from the server outcome, not the URL", async () => {
    getPaymentOutcome.mockResolvedValue("success");
    const { el } = mount("?pay=success&s=cs_1");
    await flush();
    expect(getPaymentOutcome).toHaveBeenCalledWith({ sessionId: "cs_1" });
    expect(q(el, '[data-id="pay-banner-text"]').textContent).toBe("Paid");
    expect(q(el, '[data-id="pay-try-again"]')).toBeNull();
  });

  it("shows the declined banner and Try again retries with the token and redirects", async () => {
    getPaymentOutcome.mockResolvedValue("declined");
    retryPayment.mockResolvedValue("https://checkout.stripe.com/c/pay/cs_2");
    const { el, assign } = mount("?pay=declined&s=cs_1&retry=tok9");
    await flush();
    expect(q(el, '[data-id="pay-banner-text"]').textContent).toBe("Declined");
    expect(retryPayment).not.toHaveBeenCalled();
    q(el, '[data-id="pay-try-again"]').click();
    await flush();
    expect(retryPayment).toHaveBeenCalledWith({ token: "tok9" });
    expect(assign).toHaveBeenCalledWith(
      "https://checkout.stripe.com/c/pay/cs_2"
    );
  });

  it("shows the expired banner, with no Try again when there is no retry token", async () => {
    getPaymentOutcome.mockResolvedValue("expired");
    const { el } = mount("?pay=expired&s=cs_1");
    await flush();
    expect(q(el, '[data-id="pay-banner-text"]').textContent).toBe("Expired");
    expect(q(el, '[data-id="pay-try-again"]')).toBeNull();
  });

  it("shows the expired banner with Try again when a retry token is present", async () => {
    getPaymentOutcome.mockResolvedValue("expired");
    const { el } = mount("?pay=expired&s=cs_1&retry=tok9");
    await flush();
    expect(q(el, '[data-id="pay-banner-text"]').textContent).toBe("Expired");
    expect(q(el, '[data-id="pay-try-again"]')).not.toBeNull();
  });

  it("falls back to the pending banner when the outcome call fails", async () => {
    getPaymentOutcome.mockRejectedValue({ body: { message: "x" } });
    const { el } = mount("?pay=success&s=cs_1");
    await flush();
    expect(q(el, '[data-id="pay-banner-text"]').textContent).toBe("Confirming");
  });

  it("redirects to Checkout when a retry link is opened and removes the token from the URL", async () => {
    retryPayment.mockResolvedValue("https://checkout.stripe.com/c/pay/cs_9");
    const replace = jest.spyOn(window.history, "replaceState");
    const { assign } = mount("?retry=tok123");
    await flush();
    expect(retryPayment).toHaveBeenCalledWith({ token: "tok123" });
    expect(assign).toHaveBeenCalledWith(
      "https://checkout.stripe.com/c/pay/cs_9"
    );
    const cleaned = replace.mock.calls[replace.mock.calls.length - 1][2];
    expect(cleaned).not.toContain("tok123");
    replace.mockRestore();
  });

  it("shows the error and does not redirect when the retry is refused", async () => {
    retryPayment.mockRejectedValue({
      body: { message: "This payment link is no longer valid." }
    });
    const { el, assign } = mount("?retry=tok123");
    await flush();
    expect(assign).not.toHaveBeenCalled();
    expect(q(el, ".pms-alert").textContent).toContain("no longer valid");
  });

  it("shows the slot-taken message without the code prefix", async () => {
    retryPayment.mockRejectedValue({
      body: { message: "PMS_SLOT_TAKEN|Sorry, that room was just booked." }
    });
    const { el } = mount("?retry=tok123");
    await flush();
    expect(q(el, ".pms-alert").textContent).toBe(
      "Sorry, that room was just booked."
    );
  });

  it("does nothing special without return parameters", async () => {
    const { el } = mount("");
    getCatalog.emit({
      today: "2027-01-10",
      hotels: [],
      services: [],
      practitioners: [],
      listings: []
    });
    await flush();
    expect(getPaymentOutcome).not.toHaveBeenCalled();
    expect(retryPayment).not.toHaveBeenCalled();
    expect(q(el, '[data-id="pay-banner"]')).toBeNull();
  });
});
