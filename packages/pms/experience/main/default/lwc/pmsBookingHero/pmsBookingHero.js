import { LightningElement, api } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import { loadPortalFonts } from "c/pmsPortalFonts";
import { isSafeLink, safeColor } from "c/pmsUiUtils";

/** Booking page hero: location row with shortcut buttons above an image hero with overlaid text. */
export default class PmsBookingHero extends LightningElement {
  @api locationEyebrow;
  @api manageUrl;
  @api checkinUrl;
  /** https image URL; an accent gradient shows when empty. */
  @api imageUrl;
  @api eyebrow;
  @api headline;
  @api subtitle;
  @api accentColor;

  labels = LABELS;

  connectedCallback() {
    loadPortalFonts(this);
  }

  get rootStyle() {
    const c = safeColor(this.accentColor);
    return c ? `--pms-accent-override:${c};` : "";
  }
  get manageHref() {
    return isSafeLink(this.manageUrl, true) ? this.manageUrl : undefined;
  }
  get checkinHref() {
    return isSafeLink(this.checkinUrl, true) ? this.checkinUrl : undefined;
  }
  get hasTopRow() {
    return !!(this.locationEyebrow || this.manageHref || this.checkinHref);
  }
  get headlineText() {
    return this.headline || LABELS.heroHeadline;
  }
  get subtitleText() {
    return this.subtitle || LABELS.heroSubtitle;
  }
  get heroStyle() {
    return isSafeLink(this.imageUrl, false) && !/["')\\]/.test(this.imageUrl)
      ? `background-image:url("${this.imageUrl}");`
      : "";
  }
}
