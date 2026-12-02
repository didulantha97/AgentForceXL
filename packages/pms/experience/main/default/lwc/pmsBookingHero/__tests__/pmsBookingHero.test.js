import { createElement } from "lwc";
import PmsBookingHero from "c/pmsBookingHero";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});

const q = (el, s) => el.shadowRoot.querySelector(s);
const mount = (props = {}) => {
  const el = createElement("c-pms-booking-hero", { is: PmsBookingHero });
  Object.assign(el, props);
  document.body.appendChild(el);
  return el;
};
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
});

describe("c-pms-booking-hero", () => {
  it("renders no top row without location or urls", () => {
    expect(q(mount(), ".top")).toBeNull();
  });

  it("renders buttons only for urls that are set", () => {
    const el = mount({ manageUrl: "/manage" });
    expect(el.shadowRoot.querySelectorAll(".links a")).toHaveLength(1);
    expect(q(el, ".links a").getAttribute("href")).toBe("/manage");
    const both = mount({ manageUrl: "/manage", checkinUrl: "https://x.io/ci" });
    expect(both.shadowRoot.querySelectorAll(".links a")).toHaveLength(2);
  });

  it("drops unsafe urls", () => {
    const el = mount({
      locationEyebrow: "Stockholm",
      manageUrl: "javascript:alert(1)", // eslint-disable-line no-script-url
      checkinUrl: "//evil.com"
    });
    expect(q(el, ".top")).not.toBeNull();
    expect(el.shadowRoot.querySelectorAll(".links a")).toHaveLength(0);
  });

  it("has no background image without a safe image url", () => {
    expect(q(mount(), ".hero").getAttribute("style") || "").toBe("");
    expect(
      q(mount({ imageUrl: "http://x.io/a.jpg" }), ".hero").getAttribute(
        "style"
      ) || ""
    ).toBe("");
    expect(
      q(mount({ imageUrl: 'https://x.io/a".jpg' }), ".hero").getAttribute(
        "style"
      ) || ""
    ).toBe("");
  });

  it("uses a safe https image as background", () => {
    const el = mount({ imageUrl: "https://x.io/a.jpg" });
    expect(q(el, ".hero").getAttribute("style")).toContain(
      "https://x.io/a.jpg"
    );
  });

  it("shows the headline and optional eyebrow", () => {
    const el = mount({ headline: "Stay with us", eyebrow: "Welcome" });
    expect(q(el, ".headline").textContent).toBe("Stay with us");
    expect(q(el, ".eyebrow").textContent).toBe("Welcome");
    expect(q(mount(), ".eyebrow")).toBeNull();
  });
});
