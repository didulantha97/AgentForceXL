import {
  errorText,
  flag,
  format,
  isSafeLink,
  normalizeVariant,
  safeColor,
  toInt,
  toneFor
} from "c/pmsUiUtils";

describe("pmsUiUtils", () => {
  it("extracts error text from Apex, array and JS errors", () => {
    expect(errorText({ body: { message: "A" } })).toBe("A");
    expect(errorText({ body: [{ message: "B" }] })).toBe("B");
    expect(errorText(new Error("C"))).toBe("C");
    expect(errorText(null, "D")).toBe("D");
  });

  it("formats labels with placeholders", () => {
    expect(format("{0} of {1}", 1, 2)).toBe("1 of 2");
    expect(format("Hi {0}", undefined)).toBe("Hi ");
  });

  it("treats an unset toggle as on", () => {
    expect(flag(undefined)).toBe(true);
    expect(flag(true)).toBe(true);
    expect(flag(false)).toBe(false);
    expect(flag("false")).toBe(false);
  });

  it("clamps integers and falls back", () => {
    expect(toInt("5", 1, 0, 3)).toBe(3);
    expect(toInt("x", 2, 0, 3)).toBe(2);
    expect(toInt(-4, 2, 0, 3)).toBe(0);
  });

  it("accepts only known variants", () => {
    expect(normalizeVariant("list")).toBe("list");
    expect(normalizeVariant("weird")).toBe("card");
  });

  it("accepts only plain colour values", () => {
    expect(safeColor("#0b5cab")).toBe("#0b5cab");
    expect(safeColor("rgb(1, 2, 3)")).toBe("rgb(1, 2, 3)");
    expect(safeColor("red")).toBe("red");
    expect(safeColor("red;background:url(x)")).toBeUndefined();
    expect(safeColor("url(javascript:x)")).toBeUndefined();
    expect(safeColor("")).toBeUndefined();
  });

  it("limits links to https and same-site paths", () => {
    expect(isSafeLink("https://a.com/x", false)).toBe(true);
    expect(isSafeLink("http://a.com", true)).toBe(false);
    expect(isSafeLink("/page", true)).toBe(true);
    expect(isSafeLink("/page", false)).toBe(false);
    expect(isSafeLink("//evil.com", true)).toBe(false);
    expect(isSafeLink("/\\evil.com", true)).toBe(false);
    expect(isSafeLink("/a\\b", true)).toBe(false);
    expect(isSafeLink(["java", "script:alert(1)"].join(""), true)).toBe(false);
  });

  it("maps statuses to tones", () => {
    expect(toneFor("Paid")).toBe("success");
    expect(toneFor("Overdue")).toBe("error");
    expect(toneFor("Quoted")).toBe("warning");
    expect(toneFor("Void")).toBe("neutral");
    expect(toneFor("Whatever")).toBe("info");
  });
});
