const fs = require("fs");
const path = require("path");

const LWC_DIR = path.resolve(__dirname, "../..");
const HEX = /#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b/g;

function cssFiles(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) {
      return e.name === "pmsUiStyles" || e.name === "__tests__"
        ? []
        : cssFiles(p);
    }
    return e.name.endsWith(".css") ? [p] : [];
  });
}

describe("portal CSS uses design tokens, not hex colours", () => {
  const files = cssFiles(LWC_DIR);

  it("finds component stylesheets to check", () => {
    expect(files.length).toBeGreaterThan(5);
    expect(files.some((f) => f.includes("pmsUiStyles"))).toBe(false);
  });

  it("contains no hex colour literals outside pmsUiStyles", () => {
    const offenders = [];
    files.forEach((f) => {
      const css = fs.readFileSync(f, "utf8").replace(/\/\*[\s\S]*?\*\//g, "");
      css.split("\n").forEach((line, i) => {
        const m = line.match(HEX);
        if (m) {
          offenders.push(
            `${path.relative(LWC_DIR, f)}:${i + 1} ${m.join(", ")}`
          );
        }
      });
    });
    expect(offenders).toEqual([]);
  });
});

describe("no demo wording in components or labels", () => {
  const BANNED = /Interactive demonstration|Use fictional information/i;
  function sources(dir) {
    return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) {
        return e.name === "__tests__" ? [] : sources(p);
      }
      return /\.(html|js)$/.test(e.name) ? [p] : [];
    });
  }

  it("has none in component html/js (incl. pmsUiLabels)", () => {
    const files = sources(LWC_DIR);
    expect(files.length).toBeGreaterThan(10);
    const offenders = files.filter((f) =>
      BANNED.test(fs.readFileSync(f, "utf8"))
    );
    expect(offenders.map((f) => path.relative(LWC_DIR, f))).toEqual([]);
  });

  it("has none in the custom labels metadata", () => {
    const labels = path.resolve(
      LWC_DIR,
      "../labels/CustomLabels.labels-meta.xml"
    );
    expect(fs.existsSync(labels)).toBe(true);
    expect(fs.readFileSync(labels, "utf8")).not.toMatch(BANNED);
  });
});
