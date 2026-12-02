import { createElement } from "lwc";
import PmsPartnerPortal from "c/pmsPartnerPortal";
import getHome from "@salesforce/apex/PMS_PartnerPortalController.getHome";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.getHome",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.getStatement",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.acceptWorkOrder",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.submitQuote",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.startWork",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.completeWork",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.submitBill",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.uploadFile",
  () => ({ default: jest.fn() }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  {
    virtual: true
  }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => Array.from(el.shadowRoot.querySelectorAll(s));

const home = (extra) => ({
  userName: "Pat",
  isOwner: false,
  isVendor: false,
  sites: [{ id: "s1", name: "Villa Sol", currencyCode: "SEK" }],
  statements: [],
  workOrders: [],
  ...extra
});
const mount = async (data) => {
  getHome.mockResolvedValue(data);
  const el = createElement("c-pms-partner-portal", { is: PmsPartnerPortal });
  document.body.appendChild(el);
  await flush();
  return el;
};
const labels = (el) => all(el, "nav button").map((b) => b.textContent.trim());
const current = (el) =>
  all(el, "nav button").filter(
    (b) => b.getAttribute("aria-current") === "page"
  );

afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-partner-portal tabs", () => {
  it("owner only: properties and statements, properties first", async () => {
    const el = await mount(home({ isOwner: true }));
    expect(labels(el)).toEqual(["My properties", "Statements"]);
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("properties");
    expect(q(el, ".filters")).toBeNull();
    expect(q(el, ".card h2").textContent).toBe("Villa Sol");
  });

  it("vendor only: work orders tab, active by default", async () => {
    const el = await mount(home({ isVendor: true }));
    expect(labels(el)).toEqual(["Work orders"]);
    expect(current(el)[0].dataset.tab).toBe("orders");
    expect(q(el, ".filters")).not.toBeNull();
    expect(q(el, ".card h2")).toBeNull();
  });

  it("owner and vendor: three tabs, first available is default", async () => {
    const el = await mount(home({ isOwner: true, isVendor: true }));
    expect(labels(el)).toEqual(["My properties", "Statements", "Work orders"]);
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("properties");
  });

  it("switching sets aria-current on the chosen button only", async () => {
    const el = await mount(home({ isOwner: true, isVendor: true }));
    q(el, 'nav button[data-tab="orders"]').click();
    await flush();
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("orders");
    expect(q(el, ".filters")).not.toBeNull();
    expect(q(el, ".card h2")).toBeNull();

    q(el, 'nav button[data-tab="statements"]').click();
    await flush();
    expect(current(el)).toHaveLength(1);
    expect(current(el)[0].dataset.tab).toBe("statements");
    expect(q(el, ".filters")).toBeNull();
  });

  it("neither role: no nav buttons are rendered", async () => {
    const el = await mount(home());
    expect(all(el, "nav button")).toHaveLength(0);
  });

  it("neither role: no sidebar shell, still shows Nothing here yet", async () => {
    const el = await mount(home());
    expect(q(el, ".shell")).toBeNull();
    expect(q(el, "aside")).toBeNull();
    expect(q(el, "nav")).toBeNull();
    expect(q(el, ".card h2").textContent).toBe("Nothing here yet");
  });

  describe("open forms and tab switching", () => {
    const wo = {
      id: "w1",
      name: "WO-1",
      subject: "Leaking tap",
      location: "Villa Sol",
      status: "Assigned",
      priority: "Normal",
      created: "2027-01-05",
      canQuote: true,
      quotes: [],
      bills: [],
      files: []
    };
    const both = () =>
      home({ isOwner: true, isVendor: true, workOrders: [{ ...wo }] });
    const goTab = async (el, tab) => {
      q(el, `nav button[data-tab="${tab}"]`).click();
      await flush();
    };
    const sendQuoteBtn = (el) =>
      all(el, "lightning-button").find((b) => b.label === "Send quote");
    const openQuoteForm = async (el) => {
      q(el, ".card-head.clickable").click();
      await flush();
      sendQuoteBtn(el).click();
      await flush();
    };
    const amount = (el) => q(el, 'lightning-input[data-field="amount"]');

    it("closes an open quote form and clears its fields when switching tab and back", async () => {
      const el = await mount(both());
      await goTab(el, "orders");
      await openQuoteForm(el);
      expect(amount(el)).not.toBeNull();
      amount(el).value = "123";
      amount(el).dispatchEvent(new CustomEvent("change"));
      await flush();
      expect(amount(el).value).toBe("123");

      await goTab(el, "statements");
      await goTab(el, "orders");
      expect(amount(el)).toBeNull();
      expect(q(el, "h3")).toBeNull();

      // reopening starts blank (the work order stays expanded)
      sendQuoteBtn(el).click();
      await flush();
      expect(amount(el)).not.toBeNull();
      expect(amount(el).value).toBeFalsy();
    });

    it("clicking the current tab does not reset an open form", async () => {
      const el = await mount(both());
      await goTab(el, "orders");
      await openQuoteForm(el);
      amount(el).value = "99";
      amount(el).dispatchEvent(new CustomEvent("change"));
      await flush();

      await goTab(el, "orders");
      expect(amount(el)).not.toBeNull();
      expect(amount(el).value).toBe("99");
    });
  });
});
