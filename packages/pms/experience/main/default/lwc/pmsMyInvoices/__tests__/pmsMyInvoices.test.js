import { createElement } from "lwc";
import PmsMyInvoices from "c/pmsMyInvoices";
import getInvoices from "@salesforce/apex/PMS_PortalController.getInvoices";
import payInvoice from "@salesforce/apex/PMS_PortalController.payInvoice";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});
jest.mock(
  "@salesforce/apex/PMS_PortalController.getInvoices",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.payInvoice",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-invoices", { is: PmsMyInvoices });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const invoices = [
  {
    id: "i1",
    name: "INV-1",
    dueDate: "2027-01-10",
    total: 100,
    balance: 100,
    status: "Sent",
    currencyCode: "SEK",
    daysOverdue: 3,
    payable: true
  },
  {
    id: "i2",
    name: "INV-2",
    dueDate: "2026-11-10",
    total: 50,
    balance: 0,
    status: "Paid",
    currencyCode: "SEK",
    daysOverdue: 0,
    payable: false
  }
];

describe("c-pms-my-invoices", () => {
  it("lists invoices and only offers Pay now on payable ones", async () => {
    getInvoices.mockResolvedValue(invoices);
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(all(el, "lightning-button")).toHaveLength(1);
  });

  it("hides paid invoices and the pay button on request", async () => {
    getInvoices.mockResolvedValue(invoices);
    const el = await mount({ showPaid: false });
    expect(all(el, "li.pms-item")).toHaveLength(1);
    el.showPayButton = false;
    await flush();
    expect(all(el, "lightning-button")).toHaveLength(0);
  });

  it("shows the empty text", async () => {
    getInvoices.mockResolvedValue([]);
    const el = await mount({ emptyText: "All paid" });
    expect(q(el, "c-pms-empty-state").message).toBe("All paid");
  });

  it("redirects to the https payment link", async () => {
    getInvoices.mockResolvedValue(invoices);
    payInvoice.mockResolvedValue({ url: "https://pay.example.com/x" });
    const original = window.location;
    delete window.location;
    window.location = { assign: jest.fn() };
    try {
      const el = await mount();
      q(el, "lightning-button").click();
      await flush();
      expect(payInvoice).toHaveBeenCalledWith({ invoiceId: "i1" });
      expect(window.location.assign).toHaveBeenCalledWith(
        "https://pay.example.com/x"
      );
    } finally {
      window.location = original;
    }
  });

  it("refuses a non-https link and shows an alert", async () => {
    getInvoices.mockResolvedValue(invoices);
    payInvoice.mockResolvedValue({ url: ["java", "script:alert(1)"].join("") });
    const el = await mount();
    q(el, "lightning-button").click();
    await flush();
    expect(q(el, "c-pms-error-panel")).not.toBeNull();
  });

  it("shows server errors from payInvoice and stays usable", async () => {
    getInvoices.mockResolvedValue(invoices);
    payInvoice.mockRejectedValue({ body: { message: "Stripe down" } });
    const el = await mount();
    q(el, "lightning-button").click();
    await flush();
    expect(q(el, "c-pms-error-panel").message).toBe("Stripe down");
    expect(q(el, "lightning-button").disabled).toBe(false);
  });

  it.each([
    ["http", "http://pay.example.com/x"],
    ["protocol-relative", "//pay.example.com/x"],
    ["relative", "/pay/x"],
    ["data", "data:text/html,hi"],
    ["empty", ""]
  ])("never redirects to a %s URL", async (_name, url) => {
    getInvoices.mockResolvedValue(invoices);
    payInvoice.mockResolvedValue({ url });
    const original = window.location;
    delete window.location;
    window.location = { assign: jest.fn() };
    try {
      const el = await mount();
      q(el, "lightning-button").click();
      await flush();
      expect(window.location.assign).not.toHaveBeenCalled();
      expect(q(el, "c-pms-error-panel")).not.toBeNull();
      expect(q(el, "lightning-button").disabled).toBe(false);
    } finally {
      window.location = original;
    }
  });

  it("shows an error when no payment link is returned", async () => {
    getInvoices.mockResolvedValue(invoices);
    payInvoice.mockResolvedValue(null);
    const el = await mount();
    q(el, "lightning-button").click();
    await flush();
    expect(q(el, "c-pms-error-panel")).not.toBeNull();
  });

  it("blocks a second payment while one is in flight", async () => {
    const second = { ...invoices[0], id: "i3", name: "INV-3" };
    getInvoices.mockResolvedValue([invoices[0], second]);
    let resolvePay;
    payInvoice.mockReturnValue(
      new Promise((resolve) => {
        resolvePay = resolve;
      })
    );
    const original = window.location;
    delete window.location;
    window.location = { assign: jest.fn() };
    try {
      const el = await mount();
      const buttons = all(el, "lightning-button");
      buttons[0].click();
      await flush();
      // every Pay now button is disabled while the request runs
      Array.from(all(el, "lightning-button")).forEach((b) =>
        expect(b.disabled).toBe(true)
      );
      buttons[1].click();
      buttons[0].click();
      await flush();
      expect(payInvoice).toHaveBeenCalledTimes(1);
      expect(payInvoice).toHaveBeenCalledWith({ invoiceId: "i1" });

      resolvePay({ url: "https://pay.example.com/x" });
      await flush();
      expect(window.location.assign).toHaveBeenCalledTimes(1);
      // after a successful redirect the buttons stay disabled: the page is leaving
      Array.from(all(el, "lightning-button")).forEach((b) =>
        expect(b.disabled).toBe(true)
      );
    } finally {
      window.location = original;
    }
  });
});
