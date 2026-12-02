import { createElement } from "lwc";
import PmsVendorWorkOrders from "c/pmsVendorWorkOrders";
import getHome from "@salesforce/apex/PMS_PartnerPortalController.getHome";
import acceptWorkOrder from "@salesforce/apex/PMS_PartnerPortalController.acceptWorkOrder";
import submitQuote from "@salesforce/apex/PMS_PartnerPortalController.submitQuote";
import startWork from "@salesforce/apex/PMS_PartnerPortalController.startWork";
import completeWork from "@salesforce/apex/PMS_PartnerPortalController.completeWork";
import submitBill from "@salesforce/apex/PMS_PartnerPortalController.submitBill";
import uploadFile from "@salesforce/apex/PMS_PartnerPortalController.uploadFile";
import { LABELS } from "c/pmsUiLabels";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock(
  "@salesforce/community/basePath",
  () => ({ __esModule: true, default: "/s" }),
  {
    virtual: true
  }
);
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
  "@salesforce/apex/PMS_PartnerPortalController.getHome",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.acceptWorkOrder",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.submitQuote",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.startWork",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.completeWork",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.submitBill",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PartnerPortalController.uploadFile",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-vendor-work-orders", {
    is: PmsVendorWorkOrders
  });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const wo = (id, status, extra = {}) => ({
  id,
  name: "WO-" + id,
  subject: "Fix " + id,
  status,
  priority: "Normal",
  currencyCode: "EUR",
  canAccept: false,
  canQuote: false,
  canStart: false,
  canComplete: false,
  canBill: false,
  canUpload: false,
  quotes: [],
  bills: [],
  files: [],
  ...extra
});
const home = (orders, extra = {}) => ({
  isOwner: false,
  isVendor: true,
  sites: [],
  statements: [],
  workOrders: orders,
  ...extra
});
const toggle = (el, i = 0) => all(el, "button.pms-link")[i];

describe("c-pms-vendor-work-orders", () => {
  it("shows open jobs first and switches filters", async () => {
    getHome.mockResolvedValue(home([wo("1", "Assigned"), wo("2", "Closed")]));
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(1);
    all(el, "button.pms-chip")[1].click();
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(1);
    all(el, "button.pms-chip")[2].click();
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(2);
  });

  it("honours the default filter and hides the filter bar", async () => {
    getHome.mockResolvedValue(home([wo("1", "Assigned"), wo("2", "Closed")]));
    const el = await mount({ defaultFilter: "all", showFilters: false });
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(all(el, "button.pms-chip")).toHaveLength(0);
  });

  it("offers the accept action when allowed and runs it once", async () => {
    getHome.mockResolvedValue(home([wo("1", "Assigned", { canAccept: true })]));
    acceptWorkOrder.mockResolvedValue(wo("1", "Accepted", { canStart: true }));
    const el = await mount();
    toggle(el).click();
    await flush();
    const accept = all(el, "lightning-button")[0];
    expect(accept.disabled).toBe(false);
    accept.click();
    await flush();
    expect(acceptWorkOrder).toHaveBeenCalledTimes(1);
    expect(acceptWorkOrder).toHaveBeenCalledWith({ workOrderId: "1" });
    expect(q(el, ".pms-notice")).not.toBeNull();
  });

  it("is read-only when actions are off", async () => {
    getHome.mockResolvedValue(home([wo("1", "Assigned", { canAccept: true })]));
    const el = await mount({ allowActions: false });
    toggle(el).click();
    await flush();
    expect(all(el, "lightning-button")).toHaveLength(0);
  });

  it("shows the action error and keeps the order", async () => {
    getHome.mockResolvedValue(home([wo("1", "Assigned", { canAccept: true })]));
    acceptWorkOrder.mockRejectedValue({ body: { message: "Already taken" } });
    const el = await mount();
    toggle(el).click();
    await flush();
    all(el, "lightning-button")[0].click();
    await flush();
    expect(q(el, "c-pms-error-panel").message).toBe("Already taken");
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("renders nothing for non-vendors by default", async () => {
    getHome.mockResolvedValue(home([], { isVendor: false }));
    const el = await mount();
    expect(q(el, "c-pms-card")).toBeNull();
  });

  describe("actions", () => {
    const buttons = (el) => Array.from(all(el, "lightning-button"));
    const byLabel = (el, label) => buttons(el).find((b) => b.label === label);
    const field = (el, name, value) =>
      el.shadowRoot
        .querySelector(`[data-field="${name}"]`)
        .dispatchEvent(new CustomEvent("change", { detail: { value } }));
    const fileInput = (el) =>
      Array.from(all(el, "lightning-input")).find((i) => i.type === "file");
    const choose = async (el, file) => {
      const input = fileInput(el);
      Object.defineProperty(input, "files", { value: [file] });
      input.dispatchEvent(new CustomEvent("change"));
      // FileReader and Image callbacks are asynchronous
      await flush();
      await flush();
      await flush();
    };
    const open = async (props, label) => {
      getHome.mockResolvedValue(home([wo("1", "Assigned", props)]));
      const el = await mount();
      toggle(el).click();
      await flush();
      if (label) {
        byLabel(el, label).click();
        await flush();
      }
      return el;
    };
    const pdf = (name = "quote.pdf", size = 4) =>
      new File([new Uint8Array(size)], name, { type: "application/pdf" });
    const updated = (status) => wo("1", status);

    const OriginalImage = global.Image;
    const originalToDataURL = HTMLCanvasElement.prototype.toDataURL;
    const originalGetContext = HTMLCanvasElement.prototype.getContext;
    beforeEach(() => {
      // jsdom cannot decode images or draw on a canvas
      global.Image = class {
        constructor() {
          this.width = 4000;
          this.height = 2000;
        }
        set src(v) {
          this._src = v;
          // eslint-disable-next-line @lwc/lwc/no-async-operation
          setTimeout(() => this.onload && this.onload(), 0);
        }
      };
      HTMLCanvasElement.prototype.getContext = jest.fn(() => ({
        drawImage: jest.fn()
      }));
      HTMLCanvasElement.prototype.toDataURL = jest.fn(
        () => "data:image/jpeg;base64,QUJDREVGR0hJSktMTU5P"
      );
    });
    afterEach(() => {
      global.Image = OriginalImage;
      HTMLCanvasElement.prototype.toDataURL = originalToDataURL;
      HTMLCanvasElement.prototype.getContext = originalGetContext;
    });

    it("starts work through startWork", async () => {
      startWork.mockResolvedValue(updated("In Progress"));
      const el = await open({ canStart: true }, undefined);
      byLabel(el, LABELS.woStart).click();
      await flush();
      expect(startWork).toHaveBeenCalledWith({ workOrderId: "1" });
      expect(acceptWorkOrder).not.toHaveBeenCalled();
      expect(q(el, ".pms-notice").textContent).toContain(LABELS.woStarted);
    });

    it("completes work with notes through completeWork", async () => {
      completeWork.mockResolvedValue(updated("Completed"));
      const el = await open({ canComplete: true }, LABELS.woComplete);
      field(el, "notes", "All done");
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(completeWork).toHaveBeenCalledWith({
        workOrderId: "1",
        notes: "All done"
      });
      expect(q(el, ".pms-notice").textContent).toContain(LABELS.woCompleted);
      expect(byLabel(el, LABELS.woSubmit)).toBeUndefined();
    });

    it("submits a quote with a PDF attachment", async () => {
      submitQuote.mockResolvedValue(updated("Quoted"));
      const el = await open({ canQuote: true }, LABELS.woQuote);
      field(el, "amount", "1200.5");
      field(el, "tax", "300");
      field(el, "description", "Replace boiler");
      field(el, "validUntil", "2027-02-01");
      await choose(el, pdf());
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(submitQuote).toHaveBeenCalledTimes(1);
      const args = submitQuote.mock.calls[0][0];
      expect(args.workOrderId).toBe("1");
      expect(JSON.parse(args.formJson)).toEqual({
        amount: 1200.5,
        tax: 300,
        description: "Replace boiler",
        validUntil: "2027-02-01"
      });
      expect(args.fileName).toBe("quote.pdf");
      expect(args.base64Data).toMatch(/^data:application\/pdf;base64,/);
      expect(q(el, ".pms-notice").textContent).toContain(LABELS.woQuoted);
    });

    it("submits a quote without a file and defaults tax to 0", async () => {
      submitQuote.mockResolvedValue(updated("Quoted"));
      const el = await open({ canQuote: true }, LABELS.woQuote);
      field(el, "amount", "99");
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      const args = submitQuote.mock.calls[0][0];
      expect(JSON.parse(args.formJson).tax).toBe(0);
      expect(args.fileName).toBeNull();
      expect(args.base64Data).toBeNull();
    });

    it("submits a bill with invoice number, dates and notes", async () => {
      submitBill.mockResolvedValue(updated("Invoiced"));
      const el = await open({ canBill: true }, LABELS.woBill);
      field(el, "amount", "800");
      field(el, "invoiceNumber", "V-77");
      field(el, "billDate", "2026-12-01");
      field(el, "dueDate", "2026-12-31");
      field(el, "notes", "Parts and labour");
      await choose(el, pdf("bill.pdf"));
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(submitBill).toHaveBeenCalledTimes(1);
      const args = submitBill.mock.calls[0][0];
      expect(args.workOrderId).toBe("1");
      expect(JSON.parse(args.formJson)).toEqual({
        amount: 800,
        tax: 0,
        invoiceNumber: "V-77",
        billDate: "2026-12-01",
        dueDate: "2026-12-31",
        description: "Parts and labour"
      });
      expect(args.fileName).toBe("bill.pdf");
      expect(q(el, ".pms-notice").textContent).toContain(LABELS.woBilled);
    });

    it("defaults the bill date to today", async () => {
      submitBill.mockResolvedValue(updated("Invoiced"));
      const el = await open({ canBill: true }, LABELS.woBill);
      field(el, "amount", "10");
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(JSON.parse(submitBill.mock.calls[0][0].formJson).billDate).toBe(
        new Date().toISOString().slice(0, 10)
      );
    });

    it("uploads a photo, shrunk to a JPEG", async () => {
      uploadFile.mockResolvedValue(updated("Assigned"));
      const el = await open({ canUpload: true }, LABELS.woFile);
      await choose(
        el,
        new File([new Uint8Array(8)], "leak.PNG", { type: "image/png" })
      );
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(uploadFile).toHaveBeenCalledWith({
        workOrderId: "1",
        kind: "Photo",
        fileName: "leak.jpg",
        base64Data: "data:image/jpeg;base64,QUJDREVGR0hJSktMTU5P"
      });
      // 4000x2000 is scaled to fit 1800 px on the long edge
      const canvas = HTMLCanvasElement.prototype.getContext.mock.instances[0];
      expect(canvas.width).toBe(1800);
      expect(canvas.height).toBe(900);
      expect(q(el, ".pms-notice").textContent).toContain(LABELS.woFileAdded);
    });

    it("uploads a PDF as a Document without re-encoding", async () => {
      uploadFile.mockResolvedValue(updated("Assigned"));
      const el = await open({ canUpload: true }, LABELS.woFile);
      await choose(el, pdf("report.pdf"));
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(uploadFile.mock.calls[0][0].kind).toBe("Document");
      expect(uploadFile.mock.calls[0][0].fileName).toBe("report.pdf");
      expect(HTMLCanvasElement.prototype.toDataURL).not.toHaveBeenCalled();
    });

    it("refuses to upload when no file was chosen", async () => {
      const el = await open({ canUpload: true }, LABELS.woFile);
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(uploadFile).not.toHaveBeenCalled();
      expect(q(el, "c-pms-error-panel").message).toBe(LABELS.woChooseFirst);
    });

    it("rejects a file over the size limit and does not submit it", async () => {
      const el = await open({ canQuote: true }, LABELS.woQuote);
      await choose(el, pdf("huge.pdf", 3600000));
      expect(q(el, "c-pms-error-panel").message).toBe(LABELS.woFileTooBig);
      field(el, "amount", "5");
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(submitQuote.mock.calls[0][0].base64Data).toBeNull();
    });

    it("shows the Apex error from a quote and keeps the form open", async () => {
      submitQuote.mockRejectedValue({ body: { message: "Over NTE" } });
      const el = await open({ canQuote: true }, LABELS.woQuote);
      field(el, "amount", "5");
      byLabel(el, LABELS.woSubmit).click();
      await flush();
      expect(q(el, "c-pms-error-panel").message).toBe("Over NTE");
      expect(byLabel(el, LABELS.woSubmit)).toBeDefined();
    });

    it("cancel closes the form without calling Apex", async () => {
      const el = await open({ canQuote: true }, LABELS.woQuote);
      byLabel(el, LABELS.cancel).click();
      await flush();
      expect(byLabel(el, LABELS.woSubmit)).toBeUndefined();
      expect(submitQuote).not.toHaveBeenCalled();
    });

    it("ignores a second action while one is running", async () => {
      let resolveStart;
      startWork.mockReturnValue(
        new Promise((r) => {
          resolveStart = r;
        })
      );
      const el = await open({ canStart: true }, undefined);
      const start = byLabel(el, LABELS.woStart);
      start.click();
      start.click();
      await flush();
      expect(startWork).toHaveBeenCalledTimes(1);
      resolveStart(updated("In Progress"));
      await flush();
    });
  });
});
