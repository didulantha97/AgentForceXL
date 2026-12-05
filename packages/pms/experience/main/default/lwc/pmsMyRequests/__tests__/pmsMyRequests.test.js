import { createElement } from "lwc";
import PmsMyRequests from "c/pmsMyRequests";
import getRequests from "@salesforce/apex/PMS_PortalController.getRequests";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";
import createRequest from "@salesforce/apex/PMS_PortalController.createRequest";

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
  "@salesforce/apex/PMS_PortalController.getRequests",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.getBookings",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalController.createRequest",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-requests", { is: PmsMyRequests });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const requests = [
  {
    id: "r1",
    caseNumber: "0001",
    subject: "Leak",
    status: "New",
    createdDate: "2026-11-01T10:00:00Z",
    isOpen: true
  },
  {
    id: "r2",
    caseNumber: "0002",
    subject: "Key",
    status: "Closed",
    createdDate: "2026-10-01T10:00:00Z",
    isOpen: false
  }
];
const submitBtn = (el) =>
  Array.from(all(el, "lightning-button")).find((b) => b.type === "submit");
const openForm = async (el) => {
  q(el, 'lightning-button[slot="actions"]').click();
  await flush();
};

describe("c-pms-my-requests", () => {
  beforeEach(() => {
    getBookings.mockResolvedValue([
      { id: "b1", kind: "Lease", label: "Flat 1" }
    ]);
  });

  it("lists requests and can hide closed ones", async () => {
    getRequests.mockResolvedValue(requests);
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(2);
    el.showClosed = false;
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("hides the new-request button when creation is off", async () => {
    getRequests.mockResolvedValue(requests);
    const el = await mount({ showNewRequest: false });
    expect(q(el, 'lightning-button[slot="actions"]')).toBeNull();
  });

  it("keeps submit disabled until there is a subject", async () => {
    getRequests.mockResolvedValue(requests);
    const el = await mount();
    await openForm(el);
    const submit = submitBtn(el);
    expect(submit.disabled).toBe(true);
    q(el, "lightning-input").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Broken door" } })
    );
    await flush();
    expect(submitBtn(el).disabled).toBe(false);
  });

  it("creates a request once, refreshes the list and shows a notice", async () => {
    getRequests.mockResolvedValue(requests);
    createRequest.mockResolvedValue("0003");
    const el = await mount();
    await openForm(el);
    q(el, "lightning-input").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Broken door" } })
    );
    await flush();
    const form = q(el, "form");
    form.dispatchEvent(new CustomEvent("submit"));
    form.dispatchEvent(new CustomEvent("submit")); // second click while saving must be ignored
    await flush();
    expect(createRequest).toHaveBeenCalledTimes(1);
    expect(createRequest).toHaveBeenCalledWith({
      subject: "Broken door",
      description: "",
      bookingId: null,
      entryPermission: false,
      category: "General"
    });
    expect(getRequests).toHaveBeenCalledTimes(2);
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(q(el, "form")).toBeNull();
  });

  it("keeps the form and shows the error when saving fails", async () => {
    getRequests.mockResolvedValue(requests);
    createRequest.mockRejectedValue({ body: { message: "Nope" } });
    const el = await mount();
    await openForm(el);
    q(el, "lightning-input").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Broken door" } })
    );
    await flush();
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(q(el, "form")).not.toBeNull();
    expect(q(el, "form c-pms-error-panel").message).toBe("Nope");
  });

  it("sends the chosen category", async () => {
    getRequests.mockResolvedValue(requests);
    createRequest.mockResolvedValue("0004");
    const el = await mount();
    await openForm(el);
    q(el, "lightning-input").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Dripping tap" } })
    );
    const cat = Array.from(all(el, "lightning-combobox")).find((c) =>
      (c.options || []).some((o) => o.value === "Maintenance")
    );
    expect(cat).toBeDefined();
    expect(cat.value).toBe("General");
    cat.dispatchEvent(
      new CustomEvent("change", { detail: { value: "Maintenance" } })
    );
    await flush();
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(createRequest).toHaveBeenCalledWith(
      expect.objectContaining({
        subject: "Dripping tap",
        category: "Maintenance"
      })
    );
  });

  it("shows the customer status, falling back to the case status", async () => {
    getRequests.mockResolvedValue([
      { ...requests[0], customerStatus: "Work in progress" },
      { ...requests[1], isOpen: true }
    ]);
    const el = await mount();
    const badges = Array.from(all(el, "c-pms-status-badge"));
    expect(badges).toHaveLength(2);
    expect(badges[0].label).toBe("Work in progress");
    expect(badges[0].status).toBe("New");
    expect(badges[1].label).toBeFalsy(); // badge then shows the case status
    expect(badges[1].status).toBe("Closed");
  });

  it("shows the scheduled-date line only when a date is set", async () => {
    getRequests.mockResolvedValue([
      { ...requests[0], scheduledDate: "2026-12-10" },
      { ...requests[1], isOpen: true }
    ]);
    const el = await mount();
    const items = all(el, "li.pms-item");
    expect(items[0].querySelectorAll(".pms-item-side .pms-small")).toHaveLength(
      1
    );
    expect(items[1].querySelectorAll(".pms-item-side .pms-small")).toHaveLength(
      0
    );
  });
});
