import { LightningElement, api } from "lwc";
import isGuestUser from "@salesforce/user/isGuest";
import basePath from "@salesforce/community/basePath";
import { LABELS } from "c/pmsUiLabels";
import { loadPortalFonts } from "c/pmsPortalFonts";
import { isSafeLink, safeColor } from "c/pmsUiUtils";

/** Public home of a portal: split hero (text + image) and an optional three-card feature section. */
export default class PmsLandingPage extends LightningElement {
  @api eyebrow;
  @api headline;
  @api text;
  @api primaryLabel;
  /** Defaults to the site login page. */
  @api primaryUrl;
  /** Where signed-in visitors go: the primary button becomes "Open my account" and points here. */
  @api signedInUrl;
  @api secondaryLabel;
  /** The secondary button only shows when this is set. */
  @api secondaryUrl;
  /** https image URL; a styled placeholder panel shows when empty. */
  @api imageUrl;
  @api imageAlt;
  @api sectionEyebrow;
  @api sectionTitle;
  @api feature1Title;
  @api feature1Text;
  @api feature2Title;
  @api feature2Text;
  @api feature3Title;
  @api feature3Text;
  @api accentColor;

  labels = LABELS;

  connectedCallback() {
    loadPortalFonts(this);
  }

  get rootStyle() {
    const c = safeColor(this.accentColor);
    return c ? `--pms-accent-override:${c};` : "";
  }
  get eyebrowText() {
    return this.eyebrow || LABELS.landingEyebrow;
  }
  get headlineText() {
    return this.headline || LABELS.landingHeadline;
  }
  get bodyText() {
    return this.text || LABELS.landingText;
  }
  get signedInTarget() {
    return !isGuestUser && isSafeLink(this.signedInUrl, true);
  }
  get primaryText() {
    if (this.signedInTarget) return LABELS.landingOpenAccount;
    return this.primaryLabel || LABELS.siteSignIn;
  }
  get primaryHref() {
    if (this.signedInTarget) return this.signedInUrl;
    return isSafeLink(this.primaryUrl, true)
      ? this.primaryUrl
      : `${basePath}/login`;
  }
  get hasSecondary() {
    return !!this.secondaryUrl && isSafeLink(this.secondaryUrl, true);
  }
  get secondaryText() {
    return this.secondaryLabel || this.secondaryUrl;
  }
  get image() {
    return isSafeLink(this.imageUrl, false) ? this.imageUrl : undefined;
  }
  get imageDescription() {
    return this.imageAlt || "";
  }
  get features() {
    return [
      [this.feature1Title, this.feature1Text],
      [this.feature2Title, this.feature2Text],
      [this.feature3Title, this.feature3Text]
    ]
      .map(([title, text], i) => ({ title, text, n: i + 1 }))
      .filter((f) => f.title || f.text)
      .map((f) => ({ ...f, key: `f${f.n}`, number: `0${f.n}` }));
  }
  get hasFeatures() {
    return this.features.length > 0;
  }
}
