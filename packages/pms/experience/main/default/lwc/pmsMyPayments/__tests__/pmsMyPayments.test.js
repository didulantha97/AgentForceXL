import { createElement } from "lwc";
import PmsMyPayments from "c/pmsMyPayments";
import getMyPayments from "@salesforce/apex/PMS_PortalPaymentsController.getMyPayments";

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
  "@salesforce/apex/PMS_PortalPaymentsController.getMyPayments",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-payments", { is: PmsMyPayments });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const payments = [
  {
    id: "p1",
    paymentDate: "2026-11-10",
    amount: 100,
    currencyCode: "SEK",
    method: "Card",
    kind: "Payment",
    state: "Paid",
    invoiceName: "INV-1"
  },
  {
    id: "p2",
    paymentDate: "2026-11-12",
    amount: 30,
    currencyCode: "SEK",
    method: "Card",
    kind: "Refund",
    state: "Refund Due"
  }
];

describe("c-pms-my-payments", () => {
  it("renders payments and refunds with status and invoice", async () => {
    getMyPayments.mockResolvedValue(payments);
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(el.shadowRoot.textContent).toContain("PMS_Payment_Invoice");
    expect(el.shadowRoot.textContent).toContain("Card");
    expect(all(el, "c-pms-status-badge")).toHaveLength(2);
    expect(el.shadowRoot.textContent).toContain("−");
  });
  it("hides refunds when showRefunds is off", async () => {
    getMyPayments.mockResolvedValue(payments);
    const el = await mount({ showRefunds: false });
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });
  it("applies max items", async () => {
    getMyPayments.mockResolvedValue(payments);
    const el = await mount({ maxItems: 1 });
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });
  it("shows the empty state with custom text", async () => {
    getMyPayments.mockResolvedValue([]);
    const el = await mount({ emptyText: "Nothing yet" });
    expect(q(el, "c-pms-empty-state").message).toBe("Nothing yet");
  });
  it("shows an error panel that can retry", async () => {
    getMyPayments.mockRejectedValueOnce({ body: { message: "boom" } });
    const el = await mount();
    const panel = q(el, "c-pms-error-panel");
    expect(panel).not.toBeNull();
    getMyPayments.mockResolvedValue(payments);
    panel.dispatchEvent(new CustomEvent("retry"));
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(2);
  });
  it("hides the title when asked", async () => {
    getMyPayments.mockResolvedValue(payments);
    const el = await mount({ showHeading: false });
    expect(q(el, "c-pms-card").heading).toBe("");
  });
});
