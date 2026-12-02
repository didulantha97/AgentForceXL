import { createElement } from "lwc";
import PmsMyDocuments from "c/pmsMyDocuments";
import getDocuments from "@salesforce/apex/PMS_PortalV2Controller.getDocuments";
import declineDocument from "@salesforce/apex/PMS_PortalV2Controller.declineDocument";
import getDocument from "@salesforce/apex/PMS_PortalV2Controller.getDocument";
import signDocument from "@salesforce/apex/PMS_PortalV2Controller.signDocument";
import attachSignedPdf from "@salesforce/apex/PMS_PortalV2Controller.attachSignedPdf";
import { loadScript } from "lightning/platformResourceLoader";
import { buildSignedPdf } from "c/pmsPdfStamp";
import { LABELS } from "c/pmsUiLabels";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock("c/pmsPdfStamp", () => ({ buildSignedPdf: jest.fn() }));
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
  "@salesforce/apex/PMS_PortalV2Controller.getDocuments",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.getDocument",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.getSignedDocument",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.signDocument",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.attachSignedPdf",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.declineDocument",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-documents", { is: PmsMyDocuments });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const docs = [
  {
    id: "d1",
    title: "Lease",
    status: "Sent",
    canSign: true,
    hasFile: true,
    hasSignedCopy: false
  },
  {
    id: "d2",
    title: "Rules",
    status: "Signed",
    canSign: false,
    hasFile: true,
    hasSignedCopy: true,
    signerName: "Ann",
    signedAt: "2026-11-01T10:00:00Z"
  }
];
HTMLCanvasElement.prototype.getContext = jest.fn(() => ({
  scale: jest.fn(),
  beginPath: jest.fn(),
  moveTo: jest.fn(),
  lineTo: jest.fn(),
  stroke: jest.fn(),
  clearRect: jest.fn(),
  fillText: jest.fn(),
  measureText: jest.fn(() => ({ width: 50 }))
}));
const PNG = "data:image/png;base64,iVBORw0KGgo=";
HTMLCanvasElement.prototype.toDataURL = jest.fn(() => PNG);
const byVariant = (el, variant) =>
  Array.from(all(el, "lightning-button")).filter((b) => b.variant === variant);
const byLabel = (el, label) =>
  Array.from(all(el, "lightning-button")).find((b) => b.label === label);

describe("c-pms-my-documents", () => {
  beforeEach(() => getDocuments.mockResolvedValue(docs));

  it("lists documents with sign and decline only on signable ones", async () => {
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(byVariant(el, "brand")).toHaveLength(1);
  });

  it("hides signed documents on request", async () => {
    const el = await mount({ showSigned: false });
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("hides the decline button when declining is off", async () => {
    const el = await mount({ allowDecline: false });
    expect(byVariant(el, "destructive-text")).toHaveLength(0);
  });

  it("opens the signing pad with sign disabled until name, ink and consent", async () => {
    const el = await mount();
    byVariant(el, "brand")[0].click();
    await flush();
    expect(q(el, "canvas.pms-pad")).not.toBeNull();
    const sign = byVariant(el, "brand")[0];
    expect(sign.disabled).toBe(true);
  });

  it("declines with a reason and marks the document", async () => {
    declineDocument.mockResolvedValue();
    const el = await mount();
    byVariant(el, "destructive-text")[0].click();
    await flush();
    expect(byVariant(el, "destructive")[0].disabled).toBe(true);
    q(el, "lightning-textarea").dispatchEvent(
      new CustomEvent("change", { detail: { value: "Wrong terms" } })
    );
    await flush();
    byVariant(el, "destructive")[0].click();
    await flush();
    expect(declineDocument).toHaveBeenCalledWith({
      requestId: "d1",
      reason: "Wrong terms"
    });
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(byLabel(el, "c.PMS_Doc_Decline")).toBeUndefined();
  });

  it("shows an error panel when loading fails", async () => {
    getDocuments.mockRejectedValue({ body: { message: "No access" } });
    const el = await mount();
    expect(q(el, "c-pms-error-panel").message).toBe("No access");
  });

  describe("signing", () => {
    const signResult = {
      signerName: "Ann Guest",
      signedAtLabel: "2 Dec 2026",
      documentHash: "abc"
    };
    // Opens the pad on the first document and fills in name, consent and a drawn stroke.
    const prepare = async (
      el,
      { name = "Ann Guest", consent = true, ink = true } = {}
    ) => {
      byVariant(el, "brand")[0].click();
      await flush();
      const nameInput = all(el, "lightning-input")[0];
      nameInput.dispatchEvent(
        new CustomEvent("change", { detail: { value: name } })
      );
      if (consent) {
        all(el, "lightning-input")[1].dispatchEvent(
          new CustomEvent("change", { detail: { checked: true } })
        );
      }
      if (ink) {
        const pad = q(el, "canvas.pms-pad");
        pad.dispatchEvent(new CustomEvent("pointerdown"));
        pad.dispatchEvent(new CustomEvent("pointermove"));
        pad.dispatchEvent(new CustomEvent("pointerup"));
      }
      await flush();
    };
    const signButton = (el) => byLabel(el, LABELS.docConfirmSign);

    beforeEach(() => {
      signDocument.mockResolvedValue(signResult);
      getDocument.mockResolvedValue({
        extension: "pdf",
        base64: "JVBERg==",
        fileName: "lease.pdf"
      });
      buildSignedPdf.mockResolvedValue("U0lHTkVE");
      attachSignedPdf.mockResolvedValue({ id: "d1", hasSignedCopy: true });
      window.PDFLib = { marker: true };
    });
    afterEach(() => {
      delete window.PDFLib;
      buildSignedPdf.mockReset();
    });

    it("signs with typed name, consent and drawn signature, then files the stamped PDF", async () => {
      const el = await mount();
      await prepare(el);
      expect(signButton(el).disabled).toBe(false);
      signButton(el).click();
      await flush();
      expect(signDocument).toHaveBeenCalledTimes(1);
      expect(signDocument).toHaveBeenCalledWith({
        requestId: "d1",
        signerName: "Ann Guest",
        signaturePng: PNG,
        userAgent: navigator.userAgent,
        consent: true
      });
      expect(loadScript).toHaveBeenCalled();
      expect(getDocument).toHaveBeenCalledWith({ requestId: "d1" });
      expect(buildSignedPdf).toHaveBeenCalledWith(
        window.PDFLib,
        "JVBERg==",
        signResult,
        PNG
      );
      expect(attachSignedPdf).toHaveBeenCalledWith({
        requestId: "d1",
        base64Data: "U0lHTkVE"
      });
      expect(q(el, ".pms-notice").textContent).toContain(
        LABELS.docSignedCopyReady
      );
      expect(q(el, "canvas.pms-pad")).toBeNull();
      expect(q(el, "c-pms-error-panel")).toBeNull();
      // the document is now shown as signed, so the Sign button is gone
      expect(byVariant(el, "brand")).toHaveLength(0);
    });

    it("keeps the signature and says the copy comes later when stamping fails", async () => {
      buildSignedPdf.mockRejectedValue(new Error("bad pdf"));
      const el = await mount();
      await prepare(el);
      signButton(el).click();
      await flush();
      expect(signDocument).toHaveBeenCalledTimes(1);
      expect(attachSignedPdf).not.toHaveBeenCalled();
      expect(q(el, ".pms-notice").textContent).toContain(
        LABELS.docSignedCopyLater
      );
      expect(q(el, "c-pms-error-panel")).toBeNull();
    });

    it("does not stamp a document that is not a PDF", async () => {
      getDocument.mockResolvedValue({ extension: "docx", base64: "AAAA" });
      const el = await mount();
      await prepare(el);
      signButton(el).click();
      await flush();
      expect(signDocument).toHaveBeenCalledTimes(1);
      expect(buildSignedPdf).not.toHaveBeenCalled();
      expect(attachSignedPdf).not.toHaveBeenCalled();
    });

    it("shows the Apex error, records nothing and keeps the pad open", async () => {
      signDocument.mockRejectedValue({ body: { message: "Already signed" } });
      const el = await mount();
      await prepare(el);
      signButton(el).click();
      await flush();
      expect(q(el, "c-pms-error-panel").message).toBe("Already signed");
      expect(getDocument).not.toHaveBeenCalled();
      expect(attachSignedPdf).not.toHaveBeenCalled();
      expect(q(el, "canvas.pms-pad")).not.toBeNull();
      expect(signButton(el).disabled).toBe(false);
    });

    it("keeps Sign disabled until a name of 3+ characters, consent and ink are all given", async () => {
      let el = await mount();
      await prepare(el, { name: "Al" });
      expect(signButton(el).disabled).toBe(true);
      document.body.removeChild(el);

      el = await mount();
      await prepare(el, { consent: false });
      expect(signButton(el).disabled).toBe(true);
      document.body.removeChild(el);

      el = await mount();
      await prepare(el, { ink: false });
      expect(signButton(el).disabled).toBe(true);
      signButton(el).click();
      await flush();
      expect(signDocument).not.toHaveBeenCalled();
    });

    it("typed signature renders the name on the pad and counts as the signature", async () => {
      const el = await mount();
      await prepare(el, { ink: false });
      expect(signButton(el).disabled).toBe(true);
      byLabel(el, LABELS.docTypedSignature).click();
      await flush();
      const ctx =
        HTMLCanvasElement.prototype.getContext.mock.results.slice(-1)[0].value;
      expect(ctx.fillText).toHaveBeenCalledWith(
        expect.any(String),
        8,
        expect.any(Number)
      );
      expect(signButton(el).disabled).toBe(false);
    });

    it("typed signature is unavailable until the name has 3 characters", async () => {
      const el = await mount();
      await prepare(el, { name: "Al", ink: false });
      expect(byLabel(el, LABELS.docTypedSignature).disabled).toBe(true);
    });

    it("clearing the pad disables Sign again", async () => {
      const el = await mount();
      await prepare(el);
      expect(signButton(el).disabled).toBe(false);
      byLabel(el, LABELS.docClear).click();
      await flush();
      expect(signButton(el).disabled).toBe(true);
    });

    it("cancel closes the pad without calling Apex", async () => {
      const el = await mount();
      await prepare(el);
      byLabel(el, LABELS.cancel).click();
      await flush();
      expect(q(el, "canvas.pms-pad")).toBeNull();
      expect(signDocument).not.toHaveBeenCalled();
    });

    it("blocks a double submit while signing is in progress", async () => {
      let resolveSign;
      signDocument.mockReturnValue(
        new Promise((r) => {
          resolveSign = r;
        })
      );
      const el = await mount();
      await prepare(el);
      signButton(el).click();
      signButton(el).click();
      await flush();
      expect(signDocument).toHaveBeenCalledTimes(1);
      expect(signButton(el).disabled).toBe(true);
      resolveSign(signResult);
      await flush();
      expect(signDocument).toHaveBeenCalledTimes(1);
    });
  });

  describe("declining", () => {
    const openDecline = async (el) => {
      byVariant(el, "destructive-text")[0].click();
      await flush();
    };

    it("shows the Apex error and keeps the document signable", async () => {
      declineDocument.mockRejectedValue({ body: { message: "Too late" } });
      const el = await mount();
      await openDecline(el);
      q(el, "lightning-textarea").dispatchEvent(
        new CustomEvent("change", { detail: { value: "No thanks" } })
      );
      await flush();
      byVariant(el, "destructive")[0].click();
      await flush();
      expect(q(el, "c-pms-error-panel").message).toBe("Too late");
      expect(q(el, ".pms-notice")).toBeNull();
      expect(q(el, "lightning-textarea")).not.toBeNull();
    });

    it("refuses a blank reason", async () => {
      const el = await mount();
      await openDecline(el);
      q(el, "lightning-textarea").dispatchEvent(
        new CustomEvent("change", { detail: { value: "   " } })
      );
      await flush();
      expect(byVariant(el, "destructive")[0].disabled).toBe(true);
      byVariant(el, "destructive")[0].click();
      await flush();
      expect(declineDocument).not.toHaveBeenCalled();
    });

    it("cancel closes the decline form without calling Apex", async () => {
      const el = await mount();
      await openDecline(el);
      byLabel(el, LABELS.cancel).click();
      await flush();
      expect(q(el, "lightning-textarea")).toBeNull();
      expect(declineDocument).not.toHaveBeenCalled();
    });
  });
});
