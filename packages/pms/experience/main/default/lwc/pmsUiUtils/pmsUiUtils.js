// Small pure helpers shared by the PMS portal components. No Apex, no DOM.

export function errorText(error, fallback) {
  const other = fallback || "Something went wrong. Please try again.";
  if (!error) return other;
  if (error.body && error.body.message) return error.body.message;
  if (Array.isArray(error.body) && error.body.length && error.body[0].message) {
    return error.body[0].message;
  }
  return error.message || other;
}

/** Replaces {0}, {1}... in a label with the arguments. */
export function format(template, ...args) {
  return String(template || "").replace(/\{(\d+)\}/g, (m, i) => {
    const v = args[i];
    return v === undefined || v === null ? "" : String(v);
  });
}

/** Builder toggles: an unset property counts as on, so older pages keep showing everything. */
export function flag(value) {
  return value !== false && value !== "false";
}

/** For toggles that default to off: only true / "true" turn them on. */
export function isTrue(value) {
  return value === true || value === "true";
}

export function toInt(value, fallback, min, max) {
  const n = parseInt(value, 10);
  if (Number.isNaN(n)) return fallback;
  return Math.min(max, Math.max(min, n));
}

export const VARIANTS = ["card", "list", "compact"];
export function normalizeVariant(value) {
  return VARIANTS.includes(value) ? value : "card";
}

/** Accepts hex, rgb()/hsl() and plain colour names only, so a Builder value cannot inject CSS. */
export function safeColor(value) {
  const v = String(value || "").trim();
  if (!v) return undefined;
  if (/^#[0-9a-fA-F]{3,8}$/.test(v)) return v;
  if (/^(rgb|hsl)a?\(\s*[\d.\s,%/]+\)$/.test(v)) return v;
  if (/^[a-zA-Z]{3,20}$/.test(v)) return v;
  return undefined;
}

/** Only same-site paths and https links are used for tile links and payment redirects. */
export function isSafeLink(url, allowRelative) {
  const u = String(url || "").trim();
  if (/^https:\/\/[^\s]+$/i.test(u)) return true;
  return !!allowRelative && /^\/(?![/\\])[^\s\\]*$/.test(u);
}

export function parseDate(value) {
  if (!value) return null;
  const s = String(value);
  const d = new Date(s.length === 10 ? s + "T12:00:00" : s);
  return Number.isNaN(d.getTime()) ? null : d;
}

export function formatDate(value) {
  const d = parseDate(value);
  return d
    ? new Intl.DateTimeFormat(undefined, { dateStyle: "medium" }).format(d)
    : "";
}

export function formatMoney(value, currency) {
  if (value === null || value === undefined) return "";
  try {
    if (currency) {
      return new Intl.NumberFormat(undefined, {
        style: "currency",
        currency
      }).format(value);
    }
  } catch {
    // unknown currency code: plain number below
  }
  return new Intl.NumberFormat(undefined, {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2
  }).format(value);
}

export function formatPercent(value) {
  return value === null || value === undefined
    ? ""
    : Number(value).toFixed(1) + " %";
}

const TONES = {
  success: [
    "Paid",
    "Active",
    "Confirmed",
    "Checked In",
    "Signed",
    "Approved",
    "Accepted",
    "Completed",
    "Closed",
    "Let",
    "Published"
  ],
  error: [
    "Overdue",
    "Escalated",
    "Critical",
    "Declined",
    "Rejected",
    "Missed",
    "Urgent"
  ],
  warning: [
    "Quoted",
    "Submitted",
    "Vacant",
    "Pending",
    "Partially Paid",
    "Let from soon"
  ],
  neutral: ["Cancelled", "Void", "Withdrawn", "Not Started", "Draft"]
};

/** Maps a status value to a badge tone: success | error | warning | neutral | info. */
export function toneFor(status) {
  const keys = Object.keys(TONES);
  for (let i = 0; i < keys.length; i++) {
    if (TONES[keys[i]].includes(status)) return keys[i];
  }
  return "info";
}

export function toBytes(base64) {
  const bin = atob(base64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
