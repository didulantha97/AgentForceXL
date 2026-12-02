import { buildSignedPdf } from "c/pmsPdfStamp";

const summary = {
  signerName: "Ann Guest",
  signerEmail: "ann@example.com",
  signedAtLabel: "2 Dec 2026",
  requestName: "SR-001",
  title: "Lease",
  ip: "203.0.113.5",
  companyName: "Seaside",
  documentHash: "a".repeat(64)
};
const PNG = "data:image/png;base64,iVBORw0KGgo=";

function fakePdfLib(pageCount = 2) {
  const drawn = [];
  const page = () => ({
    drawText: jest.fn((t) => drawn.push(t)),
    drawImage: jest.fn()
  });
  const pages = Array.from({ length: pageCount }, page);
  const added = page();
  const font = { widthOfTextAtSize: (t) => t.length * 5 };
  const doc = {
    embedFont: jest.fn().mockResolvedValue(font),
    getPages: () => pages,
    addPage: jest.fn(() => added),
    embedPng: jest.fn().mockResolvedValue({ width: 520, height: 110 }),
    saveAsBase64: jest.fn().mockResolvedValue("SIGNED")
  };
  return {
    lib: {
      PDFDocument: { load: jest.fn().mockResolvedValue(doc) },
      StandardFonts: { Helvetica: "H", HelveticaBold: "HB" },
      rgb: jest.fn()
    },
    doc,
    pages,
    added,
    drawn
  };
}

describe("buildSignedPdf", () => {
  it("stamps every page, appends a signature page and returns base64", async () => {
    const f = fakePdfLib(2);
    const out = await buildSignedPdf(f.lib, "JVBERg==", summary, PNG);
    expect(out).toBe("SIGNED");
    expect(f.lib.PDFDocument.load).toHaveBeenCalledWith(expect.anything(), {
      ignoreEncryption: true
    });
    f.pages.forEach((p, i) => {
      const text = p.drawText.mock.calls[0][0];
      expect(text).toContain("Signed electronically by Ann Guest");
      expect(text).toContain(`page ${i + 1} of 3`);
    });
    expect(f.doc.addPage).toHaveBeenCalledTimes(1);
    expect(f.added.drawImage).toHaveBeenCalledTimes(1);
    // the signature is scaled down to fit and never enlarged
    const img = f.added.drawImage.mock.calls[0][1];
    expect(img.width).toBeLessThanOrEqual(260);
    expect(img.height).toBeLessThanOrEqual(110);
    expect(f.drawn).toEqual(expect.arrayContaining(["Signature page"]));
    expect(f.drawn).toContain("a".repeat(32));
  });

  it("strips characters the standard fonts cannot encode", async () => {
    const f = fakePdfLib(1);
    await buildSignedPdf(
      f.lib,
      "JVBERg==",
      { ...summary, signerName: "Zoë – 中" },
      PNG
    );
    const footer = f.pages[0].drawText.mock.calls[0][0];
    expect(footer).toContain("Zoë - ");
    expect(footer).not.toContain("中");
  });

  it("falls back when the IP is unknown", async () => {
    const f = fakePdfLib(1);
    await buildSignedPdf(f.lib, "JVBERg==", { ...summary, ip: "" }, PNG);
    expect(f.drawn).toContain("not available");
  });

  it("propagates a PDF library failure so the caller can fall back", async () => {
    const f = fakePdfLib(1);
    f.lib.PDFDocument.load.mockRejectedValue(new Error("encrypted"));
    await expect(
      buildSignedPdf(f.lib, "JVBERg==", summary, PNG)
    ).rejects.toThrow("encrypted");
  });
});
