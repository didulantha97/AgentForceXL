// Uses the sfdx-lwc-jest stub of lightning/platformResourceLoader (no explicit mock), so the
// spy is always the same module instance that pmsPortalFonts imports.
jest.mock(
  "@salesforce/resourceUrl/pmsPortalFonts",
  () => ({ default: "/resource/pmsPortalFonts" }),
  { virtual: true }
);

describe("loadPortalFonts", () => {
  let loadPortalFonts;
  let loadStyle;

  const setup = (impl) => {
    jest.resetModules();
    loadStyle = require("lightning/platformResourceLoader").loadStyle;
    loadStyle.mockReset();
    loadStyle.mockImplementation(impl);
    loadPortalFonts = require("c/pmsPortalFonts").loadPortalFonts;
  };

  it("calls loadStyle once even when several components ask", async () => {
    setup(() => Promise.resolve());
    await Promise.all([
      loadPortalFonts({}),
      loadPortalFonts({}),
      loadPortalFonts({})
    ]);
    await loadPortalFonts({});
    expect(loadStyle).toHaveBeenCalledTimes(1);
    expect(loadStyle.mock.calls[0][1]).toBe(
      "/resource/pmsPortalFonts/fonts.css"
    );
  });

  it("never rejects when loadStyle rejects", async () => {
    setup(() => Promise.reject(new Error("blocked")));
    await expect(loadPortalFonts({})).resolves.toBeUndefined();
    await expect(loadPortalFonts({})).resolves.toBeUndefined();
    expect(loadStyle).toHaveBeenCalledTimes(1);
  });

  it("never throws when loadStyle throws synchronously", async () => {
    setup(() => {
      throw new Error("sync");
    });
    await expect(loadPortalFonts({})).resolves.toBeUndefined();
  });
});
