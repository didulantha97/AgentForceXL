import { LABELS } from "c/pmsUiLabels";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});
jest.mock(
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  { virtual: true }
);
// The compiler reads @salesforce/user/isGuest once at module load, so re-require per scenario.
jest.mock(
  "@salesforce/user/isGuest",
  () => ({ __esModule: true, default: global.__pmsGuest }),
  { virtual: true }
);

let seq = 0;
const mount = (guest, props = {}) => {
  global.__pmsGuest = guest;
  let createElement;
  let Landing;
  jest.isolateModules(() => {
    createElement = require("lwc").createElement;
    Landing = require("c/pmsLandingPage").default;
  });
  const el = createElement("c-pms-landing-page-" + ++seq, { is: Landing });
  Object.assign(el, props);
  document.body.appendChild(el);
  return el;
};
const q = (el, s) => el.shadowRoot.querySelector(s);
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
});

describe("c-pms-landing-page signed-in account link", () => {
  it("signed-in user sees Open my account pointing at signedInUrl", () => {
    const el = mount(false, { signedInUrl: "/s/overview" });
    const a = q(el, ".btn-primary");
    expect(a.textContent).toBe(LABELS.landingOpenAccount);
    expect(a.getAttribute("href")).toBe("/s/overview");
  });

  it("guest keeps the sign in button even when signedInUrl is set", () => {
    const a = q(mount(true, { signedInUrl: "/s/overview" }), ".btn-primary");
    expect(a.textContent).toBe(LABELS.siteSignIn);
    expect(a.getAttribute("href")).toBe("/s/login");
  });

  it("signed-in user without a safe signedInUrl keeps the default button", () => {
    const a = q(mount(false, { signedInUrl: "//evil.com" }), ".btn-primary");
    expect(a.textContent).toBe(LABELS.siteSignIn);
    expect(a.getAttribute("href")).toBe("/s/login");
  });

  it("numbers features 01 to 03", () => {
    const el = mount(true, {
      feature1Title: "A",
      feature2Title: "B",
      feature3Title: "C"
    });
    expect(
      Array.from(el.shadowRoot.querySelectorAll(".num")).map((n) =>
        n.textContent.trim()
      )
    ).toEqual(["01", "02", "03"]);
  });
});
