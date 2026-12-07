import { createElement } from "lwc";
import PmsCreateWorkOrder from "c/pmsCreateWorkOrder";
import getContext from "@salesforce/apex/PMS_CaseWorkOrderController.getContext";
import create from "@salesforce/apex/PMS_CaseWorkOrderController.create";
const ShowToastEventName = "lightning__showtoast";

// sfdx-lwc-jest has no stub for lightning/actions, so provide one.
const CloseActionScreenEventName = "lightning__actionsclosescreen";
jest.mock(
  "lightning/actions",
  () => ({
    CloseActionScreenEvent: class extends CustomEvent {
      constructor() {
        super("lightning__actionsclosescreen", {
          bubbles: true,
          composed: true
        });
      }
    }
  }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_CaseWorkOrderController.getContext",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_CaseWorkOrderController.create",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const createBtn = (el) =>
  Array.from(el.shadowRoot.querySelectorAll("lightning-button")).find(
    (b) => b.label === "Create"
  );

const ctx = {
  caseId: "500000000000001",
  subject: "Leaking tap",
  siteId: "a00000000000001",
  siteName: "Test Building",
  description: "Kitchen tap drips",
  vendors: [
    { label: "Pipe Fixers AB", value: "001000000000001" },
    { label: "Sparks AB", value: "001000000000002" }
  ]
};

const mount = async () => {
  const el = createElement("c-pms-create-work-order", {
    is: PmsCreateWorkOrder
  });
  el.recordId = "500000000000001";
  document.body.appendChild(el);
  await flush();
  return el;
};
const pickVendor = async (el, value) => {
  q(el, "lightning-combobox").dispatchEvent(
    new CustomEvent("change", { detail: { value } })
  );
  await flush();
};

afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-create-work-order", () => {
  it("loads the context and fills the vendor picker", async () => {
    getContext.mockResolvedValue(ctx);
    const el = await mount();
    expect(getContext).toHaveBeenCalledWith({ caseId: "500000000000001" });
    const picker = q(el, "lightning-combobox");
    expect(picker.options).toEqual(ctx.vendors);
    expect(q(el, "lightning-textarea").value).toBe("Kitchen tap drips");
    expect(q(el, '[role="alert"]')).toBeNull();
  });

  it("filters the vendor list from the search box", async () => {
    getContext.mockResolvedValue(ctx);
    const el = await mount();
    const search = q(el, "lightning-input");
    search.value = "spark";
    search.dispatchEvent(new CustomEvent("change"));
    await flush();
    expect(q(el, "lightning-combobox").options).toEqual([ctx.vendors[1]]);
    search.value = "";
    search.dispatchEvent(new CustomEvent("change"));
    await flush();
    expect(q(el, "lightning-combobox").options).toEqual(ctx.vendors);
  });

  it("keeps Create disabled until a vendor is chosen", async () => {
    getContext.mockResolvedValue(ctx);
    const el = await mount();
    expect(createBtn(el).disabled).toBe(true);
    await pickVendor(el, "001000000000002");
    expect(createBtn(el).disabled).toBe(false);
  });

  it("requires a description and keeps Create disabled while it is blank", async () => {
    getContext.mockResolvedValue({ ...ctx, description: "" });
    const el = await mount();
    expect(q(el, "lightning-textarea").required).toBe(true);
    await pickVendor(el, "001000000000002");
    expect(createBtn(el).disabled).toBe(true);
    const ta = q(el, "lightning-textarea");
    ta.value = "   ";
    ta.dispatchEvent(new CustomEvent("change"));
    await flush();
    expect(createBtn(el).disabled).toBe(true);
    ta.value = "Fix the tap";
    ta.dispatchEvent(new CustomEvent("change"));
    await flush();
    expect(createBtn(el).disabled).toBe(false);
  });

  it("does not call Apex when Create is clicked while disabled", async () => {
    getContext.mockResolvedValue(ctx);
    const el = await mount();
    createBtn(el).click();
    await flush();
    expect(create).not.toHaveBeenCalled();
  });

  it("creates the work order, shows a toast and closes the action", async () => {
    getContext.mockResolvedValue(ctx);
    create.mockResolvedValue("a01000000000001");
    const el = await mount();
    const toast = jest.fn();
    const close = jest.fn();
    el.addEventListener(ShowToastEventName, toast);
    el.addEventListener(CloseActionScreenEventName, close);
    await pickVendor(el, "001000000000001");
    const ta = q(el, "lightning-textarea");
    ta.value = "Edited text"; // the component reads event.target.value
    ta.dispatchEvent(new CustomEvent("change"));
    createBtn(el).click();
    await flush();
    expect(create).toHaveBeenCalledTimes(1);
    expect(create).toHaveBeenCalledWith({
      caseId: "500000000000001",
      vendorId: "001000000000001",
      description: "Edited text"
    });
    expect(toast).toHaveBeenCalledTimes(1);
    expect(toast.mock.calls[0][0].detail.variant).toBe("success");
    expect(close).toHaveBeenCalledTimes(1);
  });

  it("shows an Apex error inline and stays open", async () => {
    getContext.mockResolvedValue(ctx);
    create.mockRejectedValue({
      body: { message: "Work order WO-1 is already open for this case." }
    });
    const el = await mount();
    const close = jest.fn();
    el.addEventListener(CloseActionScreenEventName, close);
    await pickVendor(el, "001000000000001");
    createBtn(el).click();
    await flush();
    expect(q(el, '[role="alert"]').textContent).toContain("already open");
    expect(close).not.toHaveBeenCalled();
    expect(createBtn(el).disabled).toBe(false); // can retry
  });

  it("shows the no-site error and no form when the case has no site", async () => {
    getContext.mockResolvedValue({ ...ctx, siteId: null, siteName: null });
    const el = await mount();
    expect(q(el, '[role="alert"]').textContent).toContain("Add a site");
    expect(q(el, "lightning-combobox")).toBeNull();
    expect(createBtn(el).disabled).toBe(true);
  });

  it("shows a message when there are no vendors", async () => {
    getContext.mockResolvedValue({ ...ctx, vendors: [] });
    const el = await mount();
    expect(q(el, '[role="alert"]').textContent).toContain("No vendors");
  });

  it("shows the error when the context cannot be loaded", async () => {
    getContext.mockRejectedValue({ body: { message: "Case not found" } });
    const el = await mount();
    expect(q(el, '[role="alert"]').textContent).toContain("Case not found");
  });
});
