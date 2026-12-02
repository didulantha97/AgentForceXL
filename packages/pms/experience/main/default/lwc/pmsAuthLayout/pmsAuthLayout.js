import { LightningElement, api } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import { loadPortalFonts } from "c/pmsPortalFonts";
import { isSafeLink, safeColor } from "c/pmsUiUtils";

/** Split sign-in layout: photo/brand panel on the left, paper panel with the form (slot) on the right. */
export default class PmsAuthLayout extends LightningElement {
  @api brandName;
  @api subtitle;
  @api headline;
  @api text;
  @api imageUrl;
  @api imageAlt;
  @api formEyebrow;
  @api formTitle;
  @api formIntro;
  @api accentColor;

  connectedCallback() {
    loadPortalFonts(this);
  }

  get rootStyle() {
    const c = safeColor(this.accentColor);
    return c ? `--pms-accent-override:${c};` : "";
  }
  get brandLine() {
    const brand = this.brandName || LABELS.siteBrandDefault;
    return this.subtitle ? `${brand} / ${this.subtitle}` : brand;
  }
  get headlineText() {
    return this.headline || LABELS.authHeadline;
  }
  get bodyText() {
    return this.text || LABELS.authText;
  }
  get eyebrowText() {
    return this.formEyebrow || LABELS.authEyebrow;
  }
  get visualStyle() {
    return isSafeLink(this.imageUrl, false) && !/["')\\]/.test(this.imageUrl)
      ? `background-image:url("${this.imageUrl}");`
      : "";
  }
  get hasImageAlt() {
    return !!this.imageAlt;
  }
}
