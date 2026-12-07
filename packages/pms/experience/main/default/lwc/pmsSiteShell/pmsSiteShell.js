import { LightningElement, api, wire } from "lwc";
import isGuestUser from "@salesforce/user/isGuest";
import basePath from "@salesforce/community/basePath";
import { getNavigationMenu } from "experience/navigationMenuApi";
import { LABELS } from "c/pmsUiLabels";
import { loadPortalFonts } from "c/pmsPortalFonts";
import { isSafeLink, isTrue, safeColor } from "c/pmsUiUtils";

/** Menu items come back as an array or wrapped as { menuItems }; only top-level links are used. */
function itemsOf(data) {
  if (Array.isArray(data)) return data;
  return data && Array.isArray(data.menuItems) ? data.menuItems : [];
}

/** Builder and preview hosts serve the unpublished (Draft) menu; the live site serves Live. */
function previewMode() {
  if (typeof window === "undefined" || !window.location) return false;
  return /(^|[.-])(sitepreview|livepreview|live-preview|builder)([.-]|$)/i.test(
    window.location.hostname || ""
  );
}

/** Only https: URLs or site-relative /paths (not //host or backslash tricks) are accepted. */
function safeLogo(url) {
  const u = String(url || "").trim();
  if (/^https:\/\/[^\s\\]+$/i.test(u)) return u;
  if (/^\/(?![/\\])[^\s\\]*$/.test(u)) return u;
  return undefined;
}

function trimPath(path) {
  const p = String(path || "").split(/[?#]/)[0];
  return p.length > 1 ? p.replace(/\/+$/, "") : p;
}

/**
 * Theme layout for the PMS Experience Cloud sites: branded header with the site navigation,
 * sign in / sign out, an optional signed-in sidebar (portals) and the page content in the default
 * slot. Branding text comes from Builder properties; defaults come from custom labels.
 */
export default class PmsSiteShell extends LightningElement {
  @api brandName;
  @api showAccentDot;
  @api subtitle;
  /** Optional logo: https URL or site-relative /path. Replaces the brand name text when valid. */
  @api logoUrl;
  /** Alternative text for the logo; defaults to the brand name. */
  @api logoAlt;
  /** Name (master label) of the navigation menu shown in the header. */
  @api navMenuName;
  /** Shows the sidebar for signed-in users (portals). */
  @api showSidebar;
  /** Navigation menu shown in the sidebar. */
  @api sidebarMenuName;
  @api footerText;
  @api accentColor;

  labels = LABELS;
  navData;
  sidebarData;

  publishStatus = previewMode() ? "Draft" : "Live";

  connectedCallback() {
    loadPortalFonts(this);
  }

  @wire(getNavigationMenu, {
    navigationLinkSetMasterLabel: "$navMenuName",
    publishStatus: "$publishStatus",
    addHomeMenuItem: false
  })
  wiredNav({ data }) {
    this.navData = data;
  }

  @wire(getNavigationMenu, {
    navigationLinkSetMasterLabel: "$sidebarMenuName",
    publishStatus: "$publishStatus",
    addHomeMenuItem: false
  })
  wiredSidebar({ data }) {
    this.sidebarData = data;
  }

  handleSkip(event) {
    event.preventDefault();
    const main = this.template.querySelector("main");
    if (main) main.focus();
  }

  get rootStyle() {
    const c = safeColor(this.accentColor);
    return c ? `--pms-accent-override:${c};` : "";
  }
  get brand() {
    return this.brandName || LABELS.siteBrandDefault;
  }
  get safeLogoUrl() {
    return safeLogo(this.logoUrl);
  }
  get logoAltText() {
    return this.logoAlt || this.brand;
  }
  get accentDotOn() {
    return isTrue(this.showAccentDot);
  }
  get isGuest() {
    return !!isGuestUser;
  }
  get loginUrl() {
    return `${basePath}/login`;
  }
  get logoutUrl() {
    return `${String(basePath || "").replace(/\/s$/, "")}/secur/logout.jsp`;
  }
  get homeUrl() {
    return basePath || "/";
  }
  get navLinks() {
    return this.toLinks(this.navData, "nav");
  }
  get hasNav() {
    return this.navLinks.length > 0;
  }
  get sidebarLinks() {
    return this.toLinks(this.sidebarData, "side");
  }
  get sidebarOn() {
    return (
      isTrue(this.showSidebar) && !this.isGuest && this.sidebarLinks.length > 0
    );
  }
  get bodyClass() {
    return this.sidebarOn ? "body body-side" : "body";
  }

  get currentPath() {
    return typeof window === "undefined" || !window.location
      ? ""
      : trimPath(window.location.pathname);
  }

  toLinks(data, prefix) {
    const current = this.currentPath;
    return itemsOf(data)
      .filter((i) => i && i.label && !/^(Event|Modal)$/i.test(i.actionType))
      .map((i, idx) => {
        const internal = !i.actionType || /^Internal/i.test(i.actionType);
        const value = String(i.actionValue || "");
        const href = internal
          ? `${basePath}${value.startsWith("/") ? "" : "/"}${value}`
          : value;
        const safe = isSafeLink(href, internal);
        return {
          key: `${prefix}-${i.id || idx}`,
          label: i.label,
          href: safe ? href : undefined,
          internal,
          active: internal && trimPath(href) === current
        };
      })
      .filter((l) => l.href)
      .map((l) => ({
        ...l,
        className: l.active ? "link link-active" : "link",
        ariaCurrent: l.active ? "page" : undefined
      }));
  }
}
