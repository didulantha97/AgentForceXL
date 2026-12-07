import { createElement } from "lwc";
import PmsLoginForm from "c/pmsLoginForm";
import login from "@salesforce/apex/PMS_SiteLoginController.login";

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
jest.mock(
  "@salesforce/apex/PMS_SiteLoginController.login",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);

const realLocation = window.location;
const setLocation = (search = "") => {
  delete window.location;
  window.location = {
    href: "",
    search,
    pathname: "/s/login",
    hostname: "x.test"
  };
};
const mount = (props = {}) => {
  const el = createElement("c-pms-login-form", { is: PmsLoginForm });
  Object.assign(el, props);
  document.body.appendChild(el);
  return el;
};
const fill = async (el, user = "a@b.com", pw = "secret") => {
  const u = q(el, "[id^=pms-username]");
  u.value = user;
  u.dispatchEvent(new CustomEvent("input"));
  const p = q(el, "[id^=pms-password]");
  p.value = pw;
  p.dispatchEvent(new CustomEvent("input"));
  await flush();
};
const submit = async (el) => {
  q(el, "form").dispatchEvent(new CustomEvent("submit", { cancelable: true }));
  await flush();
};

beforeEach(() => setLocation());
afterEach(() => {
  window.location = realLocation;
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-login-form", () => {
  it("navigates to the returned url on success", async () => {
    login.mockResolvedValue({ success: true, url: "/s/home" });
    const el = mount();
    await fill(el);
    await submit(el);
    expect(login).toHaveBeenCalledWith({
      username: "a@b.com",
      password: "secret",
      startUrl: ""
    });
    expect(window.location.href).toBe("/s/home");
  });

  it("shows only a generic error on failure and on exception, and does not navigate", async () => {
    login.mockResolvedValueOnce({ success: false, message: "User locked out" });
    const el = mount();
    await fill(el);
    await submit(el);
    expect(q(el, ".alert")).not.toBeNull();
    expect(q(el, ".alert-region").textContent).not.toContain("locked");
    expect(window.location.href).toBe("");

    login.mockRejectedValueOnce({
      body: { message: "INVALID_LOGIN secret detail" }
    });
    await submit(el);
    expect(q(el, ".alert-region").textContent).not.toContain("secret detail");
    expect(q(el, ".alert")).not.toBeNull();
    expect(q(el, "button.submit").disabled).toBe(false);
  });

  it("shows the generic error and skips Apex when fields are empty", async () => {
    const el = mount();
    await submit(el);
    expect(login).not.toHaveBeenCalled();
    expect(q(el, ".alert")).not.toBeNull();
  });

  it("disables the button while submitting and ignores a second submit", async () => {
    let resolve;
    login.mockReturnValue(new Promise((r) => (resolve = r)));
    const el = mount();
    await fill(el);
    await submit(el);
    expect(q(el, "button.submit").disabled).toBe(true);
    await submit(el);
    expect(login).toHaveBeenCalledTimes(1);
    resolve({ success: false });
    await flush();
    expect(q(el, "button.submit").disabled).toBe(false);
  });

  describe("startURL validation", () => {
    const run = async (search) => {
      setLocation(search);
      login.mockResolvedValue({ success: false });
      const el = mount();
      await fill(el);
      await submit(el);
      return login.mock.calls[0][0].startUrl;
    };
    it.each([
      ["?startURL=%2F%2Fevil.com", ""],
      ["?startURL=https%3A%2F%2Fx", ""],
      ["?startURL=%5Cx", ""],
      ["?startURL=%2Fa%5Cb", ""],
      ["?startURL=javascript%3Aalert(1)", ""],
      ["?startURL=%2Fcustomers%2Fbookings", "/customers/bookings"],
      ["?startUrl=%2Fcustomers%2Fbookings", "/customers/bookings"],
      ["", ""]
    ])("%s -> %j", async (search, expected) => {
      expect(await run(search)).toBe(expected);
    });
  });

  describe("defaultStartUrl", () => {
    const run = async (search, defaultStartUrl) => {
      setLocation(search);
      login.mockResolvedValue({ success: false });
      const el = mount({ defaultStartUrl });
      await fill(el);
      await submit(el);
      return login.mock.calls[0][0].startUrl;
    };
    it("is used when the page has no startURL", async () => {
      expect(await run("", "/overview")).toBe("/s/overview");
    });
    it("resolves / against the base path", async () => {
      expect(await run("", "/")).toBe("/s/");
    });
    it("does not double the base path", async () => {
      expect(await run("", "/s/overview")).toBe("/s/overview");
    });
    it("is overridden by a valid startURL query param", async () => {
      expect(await run("?startURL=%2Fcustomers", "/overview")).toBe(
        "/customers"
      );
    });
    it.each([
      "//evil.com",
      "https://x",
      "\\x",
      ["java", "script:alert(1)"].join("")
    ])("rejects unsafe default %s", async (bad) => {
      expect(await run("", bad)).toBe("");
    });
  });

  it("shows the guest link only when guestUrl is set and safe", () => {
    expect(q(mount(), ".guest")).toBeNull();
    expect(q(mount({ guestUrl: "javascript:x" }), ".guest")).toBeNull(); // eslint-disable-line no-script-url
    expect(
      q(mount({ guestUrl: "/book" }), ".guest a").getAttribute("href")
    ).toBe("/s/book");
  });

  it("has labelled inputs and an assertive error region", () => {
    const el = mount();
    expect(q(el, "label[for^=pms-username]")).not.toBeNull();
    expect(q(el, "label[for^=pms-password]")).not.toBeNull();
    expect(q(el, "[role=alert]").getAttribute("aria-live")).toBe("assertive");
  });

  it("toggles password visibility with type and aria-label", async () => {
    const el = mount();
    const toggle = q(el, "button.toggle");
    const before = toggle.getAttribute("aria-label");
    expect(q(el, "[id^=pms-password]").type).toBe("password");
    toggle.click();
    await flush();
    expect(q(el, "[id^=pms-password]").type).toBe("text");
    expect(q(el, "button.toggle").getAttribute("aria-label")).not.toBe(before);
    q(el, "button.toggle").click();
    await flush();
    expect(q(el, "[id^=pms-password]").type).toBe("password");
    expect(q(el, "button.toggle").getAttribute("aria-label")).toBe(before);
  });

  it("offers forgot password (default and custom) but no registration link", () => {
    const el = mount();
    expect(q(el, ".label-row a").getAttribute("href")).toBe(
      "/s/ForgotPassword"
    );
    expect(
      q(mount({ forgotPasswordUrl: "/s/reset" }), ".label-row a").getAttribute(
        "href"
      )
    ).toBe("/s/reset");
    expect(el.shadowRoot.textContent).not.toMatch(
      /register|sign up|create (an )?account/i
    );
  });
});
