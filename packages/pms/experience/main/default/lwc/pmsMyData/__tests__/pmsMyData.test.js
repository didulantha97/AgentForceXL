import { createElement } from "lwc";
import PmsMyData from "c/pmsMyData";
import getMyData from "@salesforce/apex/PMS_PortalPrivacyController.getMyData";
import requestErasure from "@salesforce/apex/PMS_PortalPrivacyController.requestErasure";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PortalPrivacyController.getMyData",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalPrivacyController.requestErasure",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const text = (el) => el.shadowRoot.textContent;
const byLabel = (el, label) =>
  Array.from(el.shadowRoot.querySelectorAll("lightning-button")).find(
    (b) => b.label === label
  );

const DATA = {
  contact: { firstName: "Anna", lastName: "Guest", email: "=cmd@example.com" },
  bookings: [{ number: "B-1", total: 100 }],
  invoices: [],
  truncated: false,
  anonymised: false,
  exportedAt: "2030-01-01T00:00:00.000Z"
};

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-data", { is: PmsMyData });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};

describe("c-pms-my-data", () => {
  beforeEach(() => {
    global.URL.createObjectURL = jest.fn(() => "blob:x");
    global.URL.revokeObjectURL = jest.fn();
    jest
      .spyOn(HTMLAnchorElement.prototype, "click")
      .mockImplementation(() => {});
  });
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
    jest.clearAllMocks();
  });

  it("shows the user's own data and the legal text", async () => {
    getMyData.mockResolvedValue(DATA);
    const el = await mount();
    expect(text(el)).toContain("Anna");
    expect(text(el)).toContain("c.PMS_Data_Erasure_Text");
  });

  it("shows an empty state when there is nothing", async () => {
    getMyData.mockResolvedValue({
      ...DATA,
      contact: {},
      bookings: [],
      invoices: []
    });
    const el = await mount({ emptyText: "Nothing held." });
    expect(q(el, "c-pms-empty-state").message).toBe("Nothing held.");
  });

  it("downloads JSON and a CSV that neutralises formulas", async () => {
    getMyData.mockResolvedValue(DATA);
    const blobs = [];
    global.URL.createObjectURL = jest.fn((b) => {
      blobs.push(b);
      return "blob:x";
    });
    const el = await mount();
    byLabel(el, "c.PMS_Data_Export_Json").click();
    byLabel(el, "c.PMS_Data_Export_Csv").click();
    expect(blobs).toHaveLength(2);
    const csv = await new Promise((resolve) => {
      const r = new FileReader();
      r.onload = () => resolve(r.result);
      r.readAsText(blobs[1]);
    });
    expect(csv).toContain('"\'=cmd@example.com"');
  });

  it("hides export when allowExport is off", async () => {
    getMyData.mockResolvedValue(DATA);
    const el = await mount({ allowExport: false });
    expect(byLabel(el, "c.PMS_Data_Export_Json")).toBeUndefined();
  });

  it("asks for confirmation before sending an erasure request", async () => {
    getMyData.mockResolvedValue(DATA);
    requestErasure.mockResolvedValue({ id: "x", status: "Requested" });
    const el = await mount();
    byLabel(el, "c.PMS_Data_Request").click();
    await flush();
    expect(q(el, '[role="dialog"]')).not.toBeNull();
    expect(requestErasure).not.toHaveBeenCalled();
    getMyData.mockResolvedValue({
      ...DATA,
      openRequest: { status: "Requested" }
    });
    byLabel(el, "c.PMS_Data_Confirm").click();
    await flush();
    expect(requestErasure).toHaveBeenCalledTimes(1);
    expect(text(el)).toContain("c.PMS_Data_Requested");
    expect(byLabel(el, "c.PMS_Data_Request")).toBeUndefined(); // one open request only
  });

  it("hides the erasure form when allowErasureRequest is off", async () => {
    getMyData.mockResolvedValue(DATA);
    const el = await mount({ allowErasureRequest: false });
    expect(byLabel(el, "c.PMS_Data_Request")).toBeUndefined();
  });

  it("shows the anonymised message", async () => {
    getMyData.mockResolvedValue({ ...DATA, anonymised: true, contact: {} });
    const el = await mount();
    expect(q(el, "c-pms-empty-state").message).toBe("c.PMS_Data_Anonymised");
  });
});
