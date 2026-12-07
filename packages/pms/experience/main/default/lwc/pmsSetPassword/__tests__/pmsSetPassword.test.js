import { createElement } from "lwc";
import PmsSetPassword from "c/pmsSetPassword";
import setPassword from "@salesforce/apex/PMS_SiteLoginController.setPassword";
import { LABELS } from "c/pmsUiLabels";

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
  "@salesforce/apex/PMS_SiteLoginController.setPassword",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const realLocation = window.location;

const type = (el, sel, value) => {
  const i = q(el, sel);
  i.value = value;
  i.dispatchEvent(new CustomEvent("input"));
};
const mount = (props = {}) => {
  const el = createElement("c-pms-set-password", { is: PmsSetPassword });
  Object.assign(el, props);
  document.body.appendChild(el);
  return el;
};
const submit = async (el, nw, verify, old = "oldpw") => {
  if (old !== null) type(el, "[id^=pms-old]", old);
  type(el, "[id^=pms-new]", nw);
  type(el, "[id^=pms-verify]", verify);
  await flush();
  q(el, "form").dispatchEvent(new CustomEvent("submit", { cancelable: true }));
  await flush();
};

beforeEach(() => {
  delete window.location;
  window.location = { href: "" };
});
afterEach(() => {
  window.location = realLocation;
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-set-password", () => {
  it("rejects a password shorter than 8 characters without calling Apex", async () => {
    const el = mount();
    await submit(el, "short12", "short12");
    expect(setPassword).not.toHaveBeenCalled();
    expect(q(el, ".alert").textContent).toBe(LABELS.setPwShort);
  });

  it("accepts exactly 8 characters", async () => {
    setPassword.mockResolvedValue({ success: false });
    const el = mount();
    await submit(el, "12345678", "12345678");
    expect(setPassword).toHaveBeenCalledTimes(1);
  });

  it("rejects mismatching passwords without calling Apex", async () => {
    const el = mount();
    await submit(el, "longenough1", "longenough2");
    expect(setPassword).not.toHaveBeenCalled();
    expect(q(el, ".alert").textContent).toBe(LABELS.setPwMismatch);
  });

  it("always shows the current password field and sends it", async () => {
    setPassword.mockResolvedValue({ success: true, url: "/s/home" });
    const el = mount();
    expect(q(el, "[id^=pms-old]")).not.toBeNull();
    await submit(el, "longenough1", "longenough1", "oldpw");
    expect(setPassword).toHaveBeenCalledWith({
      newPassword: "longenough1",
      verifyNewPassword: "longenough1",
      oldPassword: "oldpw"
    });
    expect(window.location.href).toBe("/s/home");
  });

  it("does not call Apex without the current password", async () => {
    const el = mount();
    await submit(el, "longenough1", "longenough1", null);
    expect(setPassword).not.toHaveBeenCalled();
    expect(q(el, ".alert").textContent).toBe(LABELS.setPwFailed);
  });

  it("shows a generic failure when Apex fails or throws", async () => {
    setPassword.mockResolvedValueOnce({
      success: false,
      message: "policy detail"
    });
    const el = mount();
    await submit(el, "longenough1", "longenough1");
    expect(q(el, ".alert").textContent).toBe(LABELS.setPwFailed);
    setPassword.mockRejectedValueOnce({ body: { message: "internal detail" } });
    q(el, "form").dispatchEvent(
      new CustomEvent("submit", { cancelable: true })
    );
    await flush();
    expect(q(el, ".alert").textContent).toBe(LABELS.setPwFailed);
    expect(q(el, "button.submit").disabled).toBe(false);
  });

  it("ignores an unsafe result url and uses the home url", async () => {
    setPassword.mockResolvedValue({ success: true, url: "//evil.com" });
    const el = mount({ successUrl: "/s/start" });
    await submit(el, "longenough1", "longenough1");
    expect(window.location.href).toBe("/s/start");
  });

  it("ignores a second submit while the first is running", async () => {
    let resolve;
    setPassword.mockReturnValue(new Promise((r) => (resolve = r)));
    const el = mount();
    await submit(el, "longenough1", "longenough1");
    expect(q(el, "button.submit").disabled).toBe(true);
    q(el, "form").dispatchEvent(
      new CustomEvent("submit", { cancelable: true })
    );
    await flush();
    expect(setPassword).toHaveBeenCalledTimes(1);
    resolve({ success: false });
    await flush();
  });

  it("exposes labelled inputs and an assertive error region", () => {
    const el = mount();
    ["pms-old", "pms-new", "pms-verify"].forEach((id) => {
      expect(q(el, `label[for^=${id}]`)).not.toBeNull();
    });
    expect(q(el, "[role=alert]").getAttribute("aria-live")).toBe("assertive");
  });
});
