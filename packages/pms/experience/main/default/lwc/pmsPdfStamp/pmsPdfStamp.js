import { toBytes } from "c/pmsUiUtils";

/** The standard PDF fonts only cover Latin-1. */
function latin1(s) {
  return String(s || "")
    .replace(/[–—−]/g, "-")
    .replace(/[‘’‚]/g, "'")
    .replace(/[“”„]/g, '"')
    .replace(/…/g, "...")
    .replace(/[\r\n\t]+/g, " ")
    .replace(/[^\x20-\x7E\xA0-\xFF]/g, "");
}

/**
 * Stamps a footer on every page and adds a signature page. Same output as the Customer Portal v2
 * component; pass window.PDFLib (loaded from the pmsPdfLib static resource) as the first argument.
 * Returns the signed PDF as base64.
 */
export async function buildSignedPdf(PDFLib, originalBase64, s, signaturePng) {
  const { PDFDocument, StandardFonts, rgb } = PDFLib;
  const doc = await PDFDocument.load(toBytes(originalBase64), {
    ignoreEncryption: true
  });
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const bold = await doc.embedFont(StandardFonts.HelveticaBold);
  const footer = latin1(
    "Signed electronically by " +
      s.signerName +
      " on " +
      s.signedAtLabel +
      " - " +
      s.requestName
  );
  const pages = doc.getPages();
  pages.forEach((p, i) => {
    p.drawText(footer + " - page " + (i + 1) + " of " + (pages.length + 1), {
      x: 36,
      y: 16,
      size: 7,
      font,
      color: rgb(0.35, 0.35, 0.35)
    });
  });
  const page = doc.addPage([595.28, 841.89]);
  let y = 780;
  const line = (label, value, size = 10) => {
    page.drawText(latin1(label), {
      x: 56,
      y,
      size: 9,
      font,
      color: rgb(0.4, 0.4, 0.4)
    });
    page.drawText(latin1(value), {
      x: 190,
      y,
      size,
      font: bold,
      color: rgb(0.1, 0.1, 0.1)
    });
    y -= 22;
  };
  page.drawText("Signature page", { x: 56, y, size: 20, font: bold });
  y -= 40;
  line("Document", s.title);
  line("Reference", s.requestName);
  line("Signed by", s.signerName);
  line("Email", s.signerEmail || "");
  line("Signed at", s.signedAtLabel);
  line("IP address", s.ip || "not available");
  page.drawText("SHA-256 of the signed document", {
    x: 56,
    y,
    size: 9,
    font,
    color: rgb(0.4, 0.4, 0.4)
  });
  page.drawText(s.documentHash.slice(0, 32), { x: 190, y, size: 8, font });
  page.drawText(s.documentHash.slice(32), { x: 190, y: y - 11, size: 8, font });
  y -= 50;
  page.drawText("Signature", {
    x: 56,
    y,
    size: 9,
    font,
    color: rgb(0.4, 0.4, 0.4)
  });
  const img = await doc.embedPng(toBytes(signaturePng.split(",")[1]));
  const scale = Math.min(260 / img.width, 110 / img.height, 1);
  page.drawImage(img, {
    x: 190,
    y: y - img.height * scale + 10,
    width: img.width * scale,
    height: img.height * scale
  });
  y -= 140;
  const statement = latin1(
    "The person named above signed this document electronically in the " +
      (s.companyName || "") +
      " customer portal after logging in, confirming that the typed name and drawn signature are their electronic signature."
  );
  let row = "";
  statement.split(" ").forEach((w) => {
    if (font.widthOfTextAtSize(row + w + " ", 9) > 480) {
      page.drawText(row, { x: 56, y, size: 9, font });
      y -= 13;
      row = "";
    }
    row += w + " ";
  });
  page.drawText(row, { x: 56, y, size: 9, font });
  return doc.saveAsBase64();
}
