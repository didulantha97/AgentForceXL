import { createTestWireAdapter } from "@salesforce/sfdx-lwc-jest";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});
jest.mock(
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  { virtual: true }
);
// The LWC compiler reads @salesforce/user/isGuest once at module load, so each mount re-requires
// the component with the desired value.
jest.mock(
  "@salesforce/user/isGuest",
  () => ({ __esModule: true, default: global.__pmsGuest }),
  { virtual: true }
);
jest.mock(
  "experience/navigationMenuApi",
  () => {
    const {
      createTestWireAdapter: create
    } = require("@salesforce/sfdx-lwc-jest");
    return { getNavigationMenu: create(jest.fn()) };
  },
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => Array.from(el.shadowRoot.querySelectorAll(s));

const ITEMS = [
  { id: "1", label: "Home", actionType: "InternalLink", actionValue: "/" },
  {
    id: "2",
    label: "Bookings",
    actionType: "InternalLink",
    actionValue: "/bookings"
  },
  {
    id: "3",
    label: "Docs",
    actionType: "ExternalLink",
    actionValue: "https://example.com/docs"
  },
  {
    id: "4",
    label: "Bad",
    actionType: "ExternalLink",
    actionValue: "http://example.com"
  },
  {
    id: "5",
    label: "Evil",
    actionType: "ExternalLink",
    actionValue: "javascript:alert(1)" // eslint-disable-line no-script-url
  },
  { id: "6", label: "Evt", actionType: "Event", actionValue: "x" },
  { id: "7", label: "Mod", actionType: "Modal", actionValue: "x" }
];

let mockGuest = true;
let seq = 0;
const mount = async (props = {}, items = ITEMS) => {
  global.__pmsGuest = mockGuest;
  let createElement;
  let Shell;
  let adapter;
  jest.isolateModules(() => {
    createElement = require("lwc").createElement;
    Shell = require("c/pmsSiteShell").default;
    adapter = require("experience/navigationMenuApi").getNavigationMenu;
  });
  const el = createElement("c-pms-site-shell-" + ++seq, { is: Shell });
  Object.assign(el, { navMenuName: "Main", sidebarMenuName: "Side" }, props);
  document.body.appendChild(el);
  if (items) adapter.emit({ data: items });
  await flush();
  return el;
};
const headerLinks = (el) => all(el, ".nav-list a");

beforeEach(() => {
  mockGuest = true;
  window.history.pushState({}, "", "/");
});
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
});

describe("c-pms-site-shell", () => {
  it("guest sees Sign in linking to basePath/login and no Sign out", async () => {
    const el = await mount();
    const btn = q(el, "a.btn");
    expect(btn.getAttribute("href")).toBe("/s/login");
    expect(all(el, "a").some((a) => /secur\/logout/.test(a.href))).toBe(false);
  });

  it("signed-in user sees Sign out linking to /secur/logout.jsp without /s", async () => {
    mockGuest = false;
    const el = await mount();
    expect(q(el, "a.btn").getAttribute("href")).toBe("/secur/logout.jsp");
    expect(
      all(el, "a").some((a) => a.getAttribute("href") === "/s/login")
    ).toBe(false);
  });

  it("prefixes internal links, allows https external only, skips Event and Modal", async () => {
    const el = await mount();
    const links = headerLinks(el).map((a) => [
      a.textContent.trim(),
      a.getAttribute("href")
    ]);
    expect(links).toEqual([
      ["Home", "/s/"],
      ["Bookings", "/s/bookings"],
      ["Docs", "https://example.com/docs"]
    ]);
  });

  it("accepts a { menuItems } wrapper", async () => {
    const el = await mount({}, { menuItems: [ITEMS[1]] });
    expect(headerLinks(el)).toHaveLength(1);
  });

  it("renders no nav list when the menu is empty", async () => {
    const el = await mount({}, []);
    expect(q(el, ".nav-list")).toBeNull();
  });

  describe("sidebar", () => {
    it("shows only when signed in, showSidebar is on and there are items", async () => {
      mockGuest = false;
      const el = await mount({ showSidebar: true });
      expect(q(el, "nav.sidebar")).not.toBeNull();
      expect(all(el, ".side-list a").length).toBeGreaterThan(0);
      expect(q(el, ".body").classList.contains("body-side")).toBe(true);
    });

    it("is hidden for guests", async () => {
      const el = await mount({ showSidebar: true });
      expect(q(el, "nav.sidebar")).toBeNull();
    });

    it("is hidden when showSidebar is off", async () => {
      mockGuest = false;
      const el = await mount({});
      expect(q(el, "nav.sidebar")).toBeNull();
    });

    it("is hidden when there are no items", async () => {
      mockGuest = false;
      const el = await mount({ showSidebar: true }, []);
      expect(q(el, "nav.sidebar")).toBeNull();
      expect(q(el, ".body").classList.contains("body-side")).toBe(false);
    });
  });

  it("marks only the link matching the current path with aria-current", async () => {
    window.history.pushState({}, "", "/s/bookings/");
    const el = await mount();
    const current = headerLinks(el).filter(
      (a) => a.getAttribute("aria-current") === "page"
    );
    expect(current).toHaveLength(1);
    expect(current[0].textContent.trim()).toBe("Bookings");
  });

  it("does not mark an external link current", async () => {
    window.history.pushState({}, "", "/docs");
    const el = await mount();
    expect(
      headerLinks(el).filter((a) => a.getAttribute("aria-current"))
    ).toHaveLength(0);
  });

  it("skip link moves focus to main and does not navigate", async () => {
    const el = await mount();
    const main = q(el, "main");
    const focus = jest.spyOn(main, "focus");
    const ev = new MouseEvent("click", { bubbles: true, cancelable: true });
    q(el, "a.skip").dispatchEvent(ev);
    expect(ev.defaultPrevented).toBe(true);
    expect(focus).toHaveBeenCalled();
  });

  it("shows brand, optional footer, and falls back to default brand label", async () => {
    const el = await mount({ brandName: "Acme", footerText: "(c) Acme" });
    expect(q(el, ".wordmark").textContent).toBe("Acme");
    expect(q(el, ".footer").textContent).toBe("(c) Acme");
    const plain = await mount();
    expect(q(plain, ".footer")).toBeNull();
    expect(q(plain, ".wordmark").textContent.length).toBeGreaterThan(0);
  });

  it("shows the brand text and no image when no logo is set", async () => {
    const el = await mount({ brandName: "Harbor" });
    expect(q(el, ".wordmark").textContent).toBe("Harbor");
    expect(q(el, "img.logo")).toBeNull();
  });

  it("shows the logo image with alt falling back to brand name", async () => {
    const el = await mount({
      brandName: "Harbor",
      logoUrl: "https://example.com/logo.png"
    });
    const img = q(el, "img.logo");
    expect(img.getAttribute("src")).toBe("https://example.com/logo.png");
    expect(img.getAttribute("alt")).toBe("Harbor");
    expect(q(el, ".wordmark")).toBeNull();
  });

  it("uses logoAlt and accepts site-relative paths", async () => {
    const el = await mount({
      brandName: "Harbor",
      logoUrl: "/sfsites/c/logo.svg",
      logoAlt: "Harbor Hotel"
    });
    const img = q(el, "img.logo");
    expect(img.getAttribute("src")).toBe("/sfsites/c/logo.svg");
    expect(img.getAttribute("alt")).toBe("Harbor Hotel");
  });

  it.each([
    "javascript:alert(1)", // eslint-disable-line no-script-url
    "http://example.com/logo.png",
    "//evil.com/logo.png",
    "data:image/png;base64,AAAA"
  ])("rejects unsafe logo %s and falls back to text", async (logoUrl) => {
    const el = await mount({ brandName: "Harbor", logoUrl });
    expect(q(el, "img.logo")).toBeNull();
    expect(q(el, ".wordmark").textContent).toBe("Harbor");
  });

  it("uses createTestWireAdapter from sfdx-lwc-jest", () => {
    expect(typeof createTestWireAdapter).toBe("function");
  });
});
