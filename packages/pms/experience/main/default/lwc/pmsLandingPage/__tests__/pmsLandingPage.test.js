import { createElement } from "lwc";
import PmsLandingPage from "c/pmsLandingPage";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPortalFonts", () => ({ loadPortalFonts: jest.fn() }), {
  virtual: true
});
jest.mock(
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  {
    virtual: true
  }
);

const q = (el, s) => el.shadowRoot.querySelector(s);
const mount = (props = {}) => {
  const el = createElement("c-pms-landing-page", { is: PmsLandingPage });
  Object.assign(el, props);
  document.body.appendChild(el);
  return el;
};
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
});

describe("c-pms-landing-page", () => {
  it("shows the placeholder when imageUrl is empty", () => {
    const el = mount();
    expect(q(el, "img.photo")).toBeNull();
    expect(q(el, ".placeholder")).not.toBeNull();
  });

  it("shows the placeholder for a non-https image", () => {
    const el = mount({ imageUrl: "http://example.com/a.jpg" });
    expect(q(el, "img.photo")).toBeNull();
    expect(q(el, ".placeholder")).not.toBeNull();
  });

  it("shows an https image with alt text", () => {
    const el = mount({
      imageUrl: "https://example.com/a.jpg",
      imageAlt: "Lobby"
    });
    expect(q(el, "img.photo").getAttribute("src")).toBe(
      "https://example.com/a.jpg"
    );
    expect(q(el, "img.photo").getAttribute("alt")).toBe("Lobby");
    expect(q(el, ".placeholder")).toBeNull();
  });

  it("renders the secondary button only with a safe secondaryUrl", () => {
    expect(q(mount(), ".btn-secondary")).toBeNull();
    expect(
      q(mount({ secondaryUrl: "javascript:alert(1)" }), ".btn-secondary") // eslint-disable-line no-script-url
    ).toBeNull();
    const el = mount({ secondaryUrl: "/book", secondaryLabel: "Book" });
    expect(q(el, ".btn-secondary").getAttribute("href")).toBe("/book");
    expect(q(el, ".btn-secondary").textContent).toBe("Book");
  });

  it("hides the feature section when all features are empty", () => {
    expect(q(mount({ sectionTitle: "Why us" }), ".features")).toBeNull();
  });

  it("shows only the features that have content", () => {
    const el = mount({ feature2Title: "Fast", sectionTitle: "Why us" });
    expect(q(el, ".features")).not.toBeNull();
    expect(el.shadowRoot.querySelectorAll(".cards li")).toHaveLength(1);
  });

  it("primary button defaults to basePath/login and rejects unsafe urls", () => {
    expect(q(mount(), ".btn-primary").getAttribute("href")).toBe("/s/login");
    expect(
      q(mount({ primaryUrl: "//evil.com" }), ".btn-primary").getAttribute(
        "href"
      )
    ).toBe("/s/login");
    expect(
      q(mount({ primaryUrl: "/customers" }), ".btn-primary").getAttribute(
        "href"
      )
    ).toBe("/customers");
  });

  it("contains no demo or registration wording", () => {
    const text = q(mount(), ".land").textContent;
    expect(text).not.toMatch(/Create an account/i);
    expect(text).not.toMatch(/Interactive demonstration/i);
  });
});
