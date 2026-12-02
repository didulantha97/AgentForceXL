import { createElement } from "lwc";
import PmsOwnerStatements from "c/pmsOwnerStatements";
import getHome from "@salesforce/apex/PMS_PartnerPortalController.getHome";
import getStatement from "@salesforce/apex/PMS_PartnerPortalController.getStatement";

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
  "@salesforce/apex/PMS_PartnerPortalController.getHome",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.getStatement",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-owner-statements", {
    is: PmsOwnerStatements
  });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const stmt = (id) => ({
  id,
  name: "S-" + id,
  siteName: "Villa",
  currencyCode: "EUR",
  periodStart: "2026-10-01",
  gross: 1000,
  expenses: 200,
  fee: 100,
  net: 700,
  occupancyPct: 80,
  status: "Published",
  arrears: 0
});
const home = (extra = {}) => ({
  isOwner: true,
  isVendor: false,
  sites: [],
  workOrders: [],
  statements: [stmt("s1"), stmt("s2")],
  ...extra
});

describe("c-pms-owner-statements", () => {
  it("lists statements and respects max items", async () => {
    getHome.mockResolvedValue(home());
    const el = await mount({ maxItems: 1 });
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("renders nothing for non-owners by default but can show an empty state", async () => {
    getHome.mockResolvedValue(home({ isOwner: false, statements: [] }));
    const el = await mount();
    expect(q(el, "c-pms-card")).toBeNull();
    el.hideIfNotOwner = false;
    await flush();
    expect(q(el, "c-pms-empty-state")).not.toBeNull();
  });

  it("opens a statement detail and goes back", async () => {
    getHome.mockResolvedValue(home());
    getStatement.mockResolvedValue({
      statement: stmt("s1"),
      feePercent: 10,
      income: [{ lineDate: "2026-10-02", description: "Rent", amount: 1000 }],
      costs: []
    });
    const el = await mount();
    all(el, "li.pms-item lightning-button")[0].click();
    await flush();
    expect(getStatement).toHaveBeenCalledWith({ statementId: "s1" });
    expect(q(el, ".pms-dl")).not.toBeNull();
    expect(all(el, "li.pms-item")).toHaveLength(1);
    q(el, "lightning-button").click(); // back
    await flush();
    expect(q(el, ".pms-dl")).toBeNull();
  });

  it("shows the error panel when the load fails", async () => {
    getHome.mockRejectedValue({ body: { message: "Denied" } });
    const el = await mount();
    expect(q(el, "c-pms-error-panel").message).toBe("Denied");
  });
});
