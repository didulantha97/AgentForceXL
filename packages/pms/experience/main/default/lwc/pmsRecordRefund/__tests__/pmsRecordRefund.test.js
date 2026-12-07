import { createElement } from "lwc";
import PmsRecordRefund from "c/pmsRecordRefund";
import getDue from "@salesforce/apex/PMS_RefundController.getDue";
import recordRefund from "@salesforce/apex/PMS_RefundController.recordRefund";

jest.mock(
  "@salesforce/apex/PMS_RefundController.getDue",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_RefundController.recordRefund",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/customPermission/PMS_Record_Manual_Refund",
  () => ({ default: true }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const button = (el) =>
  Array.from(el.shadowRoot.querySelectorAll("lightning-button")).find(
    (b) => b.label === "Record refund"
  );

const mount = async () => {
  const el = createElement("c-pms-record-refund", { is: PmsRecordRefund });
  el.recordId = "a01000000000001AAA";
  document.body.appendChild(el);
  await flush();
  return el;
};

afterEach(() => {
  while (document.body.firstChild) {
    document.body.removeChild(document.body.firstChild);
  }
  jest.clearAllMocks();
});

describe("c-pms-record-refund", () => {
  it("shows the refund due and prefills the amount", async () => {
    getDue.mockResolvedValue({
      amount: 500,
      currencyCode: "SEK",
      status: "Manual"
    });
    const el = await mount();
    expect(getDue).toHaveBeenCalledWith({ bookingId: "a01000000000001AAA" });
    expect(el.shadowRoot.textContent).toContain("500.00 SEK");
    expect(q(el, 'lightning-input[data-id="amount"]').value).toBe(500);
    expect(button(el)).not.toBeNull();
  });

  it("records the refund with amount, method and reference", async () => {
    getDue.mockResolvedValueOnce({ amount: 500, currencyCode: "SEK" });
    getDue.mockResolvedValueOnce({ amount: 300, currencyCode: "SEK" });
    recordRefund.mockResolvedValue();
    const el = await mount();
    q(el, 'lightning-input[data-id="amount"]').dispatchEvent(
      new CustomEvent("change", { detail: { value: "200" } })
    );
    q(el, "lightning-combobox").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Bank Transfer" } })
    );
    q(el, 'lightning-input[data-id="reference"]').dispatchEvent(
      new CustomEvent("change", { detail: { value: "BG-77" } })
    );
    await flush();
    button(el).click();
    await flush();
    expect(recordRefund).toHaveBeenCalledWith({
      bookingId: "a01000000000001AAA",
      amount: 200,
      method: "Bank Transfer",
      reference: "BG-77"
    });
    expect(getDue).toHaveBeenCalledTimes(2); // reloaded after saving
    expect(el.shadowRoot.textContent).toContain("300.00 SEK");
  });

  it("refuses an amount above what is due without calling Apex", async () => {
    getDue.mockResolvedValue({ amount: 100, currencyCode: "SEK" });
    const el = await mount();
    q(el, 'lightning-input[data-id="amount"]').dispatchEvent(
      new CustomEvent("change", { detail: { value: "150" } })
    );
    await flush();
    button(el).click();
    await flush();
    expect(recordRefund).not.toHaveBeenCalled();
    expect(q(el, '[role="alert"]').textContent).toContain(
      "cannot be more than"
    );
  });

  it("shows the Apex error and keeps the form", async () => {
    getDue.mockResolvedValue({ amount: 100, currencyCode: "SEK" });
    recordRefund.mockRejectedValue({
      body: { message: "The method must be Cash or Bank Transfer." }
    });
    const el = await mount();
    button(el).click();
    await flush();
    expect(q(el, '[role="alert"]').textContent).toContain(
      "must be Cash or Bank Transfer"
    );
    expect(button(el)).not.toBeNull();
  });

  it("says nothing is due when the booking has no manual refund", async () => {
    getDue.mockResolvedValue({ amount: 0, currencyCode: "SEK" });
    const el = await mount();
    expect(button(el)).toBeUndefined();
    expect(el.shadowRoot.textContent).toContain("No manual refund is due");
  });

  it("renders nothing without the custom permission and never calls Apex", async () => {
    jest.resetModules();
    jest.doMock(
      "@salesforce/customPermission/PMS_Record_Manual_Refund",
      () => ({ default: false }),
      { virtual: true }
    );
    jest.doMock(
      "@salesforce/apex/PMS_RefundController.getDue",
      () => ({ default: jest.fn() }),
      { virtual: true }
    );
    const { createElement: ce } = require("lwc");
    const Cmp = require("c/pmsRecordRefund").default;
    const apex =
      require("@salesforce/apex/PMS_RefundController.getDue").default;
    const el = ce("c-pms-record-refund-denied", { is: Cmp });
    el.recordId = "a01000000000001AAA";
    document.body.appendChild(el);
    await flush();
    expect(el.shadowRoot.querySelector("lightning-card")).toBeNull();
    expect(apex).not.toHaveBeenCalled();
    jest.dontMock("@salesforce/customPermission/PMS_Record_Manual_Refund");
  });
});
