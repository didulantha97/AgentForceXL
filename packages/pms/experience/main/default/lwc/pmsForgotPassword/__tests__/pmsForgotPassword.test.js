import { createElement } from "lwc";
import PmsForgotPassword from "c/pmsForgotPassword";
import forgotPassword from "@salesforce/apex/PMS_SiteLoginController.forgotPassword";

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
  "@salesforce/apex/PMS_SiteLoginController.forgotPassword",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);

const run = async (apexResult) => {
  if (apexResult === "error") {
    forgotPassword.mockRejectedValue({ body: { message: "No such user" } });
  } else {
    forgotPassword.mockResolvedValue(apexResult);
  }
  const el = createElement("c-pms-forgot-password", { is: PmsForgotPassword });
  document.body.appendChild(el);
  const u = q(el, "[id^=pms-username]");
  u.value = " who@x.com ";
  u.dispatchEvent(new CustomEvent("input"));
  await flush();
  q(el, "form").dispatchEvent(new CustomEvent("submit", { cancelable: true }));
  await flush();
  return el;
};
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-forgot-password", () => {
  it("shows the confirmation after success", async () => {
    const el = await run(undefined);
    expect(forgotPassword).toHaveBeenCalledWith({ username: "who@x.com" });
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(q(el, "form")).toBeNull();
  });

  it("shows the identical confirmation when Apex fails", async () => {
    const ok = await run(undefined);
    const okText = q(ok, "[role=status]").textContent;
    const el = await run("error");
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(q(el, "[role=status]").textContent).toBe(okText);
    expect(el.shadowRoot.textContent).not.toContain("No such user");
  });

  it("does not call Apex for an empty username", async () => {
    const el = createElement("c-pms-forgot-password", {
      is: PmsForgotPassword
    });
    document.body.appendChild(el);
    q(el, "form").dispatchEvent(
      new CustomEvent("submit", { cancelable: true })
    );
    await flush();
    expect(forgotPassword).not.toHaveBeenCalled();
    expect(q(el, ".pms-notice")).toBeNull();
  });

  it("links back to login", async () => {
    const el = createElement("c-pms-forgot-password", {
      is: PmsForgotPassword
    });
    document.body.appendChild(el);
    expect(q(el, ".back a").getAttribute("href")).toBe("/s/login");
  });
});
