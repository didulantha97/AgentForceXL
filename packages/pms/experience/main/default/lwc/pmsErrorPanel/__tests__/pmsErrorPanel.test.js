import { createElement } from "lwc";
import PmsErrorPanel from "c/pmsErrorPanel";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });

const q = (el, s) => el.shadowRoot.querySelector(s);

describe("c-pms-error-panel", () => {
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
  });

  it("is an alert region with the message", () => {
    const el = createElement("c-pms-error-panel", { is: PmsErrorPanel });
    el.message = "Broken";
    document.body.appendChild(el);
    expect(q(el, "[role=alert]").textContent).toContain("Broken");
    expect(q(el, "button")).toBeNull();
  });

  it("fires retry from the button", () => {
    const el = createElement("c-pms-error-panel", { is: PmsErrorPanel });
    el.message = "Broken";
    el.retryable = true;
    const handler = jest.fn();
    el.addEventListener("retry", handler);
    document.body.appendChild(el);
    q(el, "button").click();
    expect(handler).toHaveBeenCalledTimes(1);
  });
});
