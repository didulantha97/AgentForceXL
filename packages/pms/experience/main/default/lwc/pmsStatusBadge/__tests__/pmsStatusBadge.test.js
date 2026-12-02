import { createElement } from "lwc";
import PmsStatusBadge from "c/pmsStatusBadge";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });

describe("c-pms-status-badge", () => {
  afterEach(() => {
    while (document.body.firstChild)
      document.body.removeChild(document.body.firstChild);
  });

  it("shows the status text with a tone class", () => {
    const el = createElement("c-pms-status-badge", { is: PmsStatusBadge });
    el.status = "Paid";
    document.body.appendChild(el);
    const span = el.shadowRoot.querySelector("span");
    expect(span.textContent).toBe("Paid");
    expect(span.classList.contains("badge_success")).toBe(true);
  });

  it("prefers an explicit label and tone", () => {
    const el = createElement("c-pms-status-badge", { is: PmsStatusBadge });
    el.status = "Sent";
    el.label = "Overdue 3 d";
    el.tone = "error";
    document.body.appendChild(el);
    const span = el.shadowRoot.querySelector("span");
    expect(span.textContent).toBe("Overdue 3 d");
    expect(span.classList.contains("badge_error")).toBe(true);
  });
});
