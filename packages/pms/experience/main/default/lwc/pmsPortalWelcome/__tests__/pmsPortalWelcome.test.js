import { createElement } from "lwc";
import PmsPortalWelcome from "c/pmsPortalWelcome";
import getContext from "@salesforce/apex/PMS_PortalController.getContext";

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
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  {
    virtual: true
  }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getContext",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-portal-welcome", { is: PmsPortalWelcome });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const ctx = {
  accountName: "Acme",
  firstName: "Ann",
  activeBookings: 2,
  openInvoices: 1,
  openBalance: 100,
  overdueInvoices: 1,
  openRequests: 3,
  currencyCode: "SEK"
};

describe("c-pms-portal-welcome", () => {
  beforeEach(() => getContext.mockResolvedValue(ctx));

  it("shows three tiles by default", async () => {
    const el = await mount();
    expect(all(el, ".pms-tile")).toHaveLength(3);
  });

  it("hides tiles per toggle", async () => {
    const el = await mount({ showBalanceTile: false, showRequestsTile: false });
    expect(all(el, ".pms-tile")).toHaveLength(1);
  });

  it("uses the custom heading", async () => {
    const el = await mount({ heading: "Hello there" });
    expect(q(el, "c-pms-card").heading).toBe("Hello there");
  });

  it("links a tile only when the link is safe", async () => {
    const el = await mount({
      bookingsLink: "/my-bookings",
      invoicesLink: ["java", "script:alert(1)"].join("")
    });
    const links = all(el, "a.pms-tile");
    expect(links).toHaveLength(1);
    expect(links[0].getAttribute("href")).toBe("/s/my-bookings");
  });

  it("shows an error panel when loading fails", async () => {
    getContext.mockRejectedValue({ body: { message: "No contact" } });
    const el = await mount();
    expect(q(el, "c-pms-error-panel").message).toBe("No contact");
  });
});
