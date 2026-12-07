import { createElement } from "lwc";
import PmsCustomerPortal from "c/pmsCustomerPortal";
import getContext from "@salesforce/apex/PMS_PortalController.getContext";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import getInvoices from "@salesforce/apex/PMS_PortalController.getInvoices";
import getRequests from "@salesforce/apex/PMS_PortalController.getRequests";
import createRequest from "@salesforce/apex/PMS_PortalController.createRequest";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});
jest.mock(
  "@salesforce/apex/PMS_PortalController.getContext",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getBookings",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getInvoices",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getRequests",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.payInvoice",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.createRequest",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => Array.from(el.shadowRoot.querySelectorAll(s));

const mount = async (props = {}) => {
  const el = createElement("c-pms-customer-portal", { is: PmsCustomerPortal });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const byLabel = (el, tag, label) => all(el, tag).find((n) => n.label === label);
const navBtn = (el, tab) => q(el, `nav button[data-tab="${tab}"]`);
const current = (el) =>
  all(el, "nav button").filter(
    (b) => b.getAttribute("aria-current") === "page"
  );

beforeEach(() => {
  getContext.mockResolvedValue({
    firstName: "Ada",
    accountName: "Acme",
    currencyCode: "SEK",
    activeBookings: 1,
    openBalance: 0,
    openInvoices: 0,
    overdueInvoices: 0,
    openRequests: 0
  });
  getBookings.mockResolvedValue([]);
  getInvoices.mockResolvedValue([]);
  getRequests.mockResolvedValue([]);
});
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-customer-portal navigation", () => {
  it("renders a sidebar nav with four buttons and no tabset", async () => {
    const el = await mount();
    expect(q(el, "lightning-tabset")).toBeNull();
    expect(all(el, "nav button").map((b) => b.textContent.trim())).toEqual([
      "Overview",
      "My bookings",
      "Invoices",
      "Requests"
    ]);
  });

  it("defaults to Overview", async () => {
    const el = await mount();
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("overview");
    expect(q(el, ".tiles")).not.toBeNull();
  });

  it("selects a valid defaultTab", async () => {
    const el = await mount({ defaultTab: "invoices" });
    expect(current(el)[0].dataset.tab).toBe("invoices");
    expect(q(el, ".tiles")).toBeNull();
    expect(q(el, ".panel .empty").textContent).toContain("No invoices");
  });

  it("falls back to Overview for an invalid defaultTab", async () => {
    const el = await mount({ defaultTab: "nonsense" });
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("overview");
  });

  it("switches panel on click and marks only the active button", async () => {
    const el = await mount();
    navBtn(el, "requests").click();
    await flush();
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("requests");
    expect(q(el, ".tiles")).toBeNull();
    expect(
      all(el, "lightning-button").some((b) => b.label === "New request")
    ).toBe(true);
    expect(navBtn(el, "overview").hasAttribute("aria-current")).toBe(false);

    navBtn(el, "bookings").click();
    await flush();
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("bookings");
    expect(q(el, ".panel .empty").textContent).toContain("no bookings");
    expect(navBtn(el, "requests").classList.contains("nav-item_on")).toBe(
      false
    );
  });

  it("shows an error message when loading fails", async () => {
    getContext.mockRejectedValue({ body: { message: "Boom" } });
    const el = await mount();
    expect(q(el, "[role=alert]").textContent).toBe("Boom");
  });
});

describe("c-pms-customer-portal new request", () => {
  it("passes the chosen category to createRequest", async () => {
    createRequest.mockResolvedValue("00001234");
    const el = await mount();
    navBtn(el, "requests").click();
    await flush();
    byLabel(el, "lightning-button", "New request").click();
    await flush();
    const cat = byLabel(el, "lightning-combobox", "Category");
    expect(cat.value).toBe("General");
    expect(cat.options.map((o) => o.value)).toEqual([
      "Maintenance",
      "Billing",
      "General"
    ]);
    cat.dispatchEvent(
      new CustomEvent("change", { detail: { value: "Billing" } })
    );
    const subject = byLabel(el, "lightning-input", "What's the problem?");
    subject.value = "Leaking tap";
    subject.dispatchEvent(new CustomEvent("change"));
    await flush();
    byLabel(el, "lightning-button", "Send request").click();
    await flush();
    expect(createRequest).toHaveBeenCalledTimes(1);
    expect(createRequest.mock.calls[0][0].category).toBe("Billing");
  });
});
