import { LightningElement, api } from "lwc";
import basePath from "@salesforce/community/basePath";
import forgotPassword from "@salesforce/apex/PMS_SiteLoginController.forgotPassword";
import { LABELS } from "c/pmsUiLabels";
import { isSafeLink } from "c/pmsUiUtils";

/** Forgot password page content. Always shows the same confirmation so accounts cannot be probed. */
export default class PmsForgotPassword extends LightningElement {
  @api brandName;
  @api subtitle;
  @api eyebrow;
  @api headline;
  @api text;
  @api imageUrl;
  @api imageAlt;
  @api accentColor;
  @api formTitle;
  @api formIntro;
  /** Defaults to the site login page. */
  @api loginUrl;
  /** Page shown after the request. Defaults to the site's Check Password page. */
  @api checkEmailUrl;

  labels = LABELS;
  username = "";
  busy = false;
  sent = false;
  invalid = false;

  get titleText() {
    return this.formTitle || LABELS.forgotTitle;
  }
  get introText() {
    return this.formIntro || LABELS.forgotIntro;
  }
  get backHref() {
    return isSafeLink(this.loginUrl, true)
      ? this.loginUrl
      : `${basePath}/login`;
  }
  get invalidAttr() {
    return this.invalid ? "true" : "false";
  }
  get checkHref() {
    const u = String(this.checkEmailUrl || "").trim();
    if (isSafeLink(u, true)) {
      return u.startsWith("/") && !u.startsWith(`${basePath}/`)
        ? `${basePath}${u}`
        : u;
    }
    return `${basePath}/CheckPasswordResetEmail`;
  }
  get submitText() {
    return this.busy ? LABELS.forgotSending : LABELS.forgotSubmit;
  }

  handleUsername(event) {
    this.username = event.target.value;
  }

  async handleSubmit(event) {
    event.preventDefault();
    if (this.busy) return;
    this.invalid = !this.username.trim();
    if (this.invalid) return;
    this.busy = true;
    try {
      await forgotPassword({ username: this.username.trim() });
    } catch {
      // Same confirmation whatever happened.
    }
    this.busy = false;
    this.sent = true;
    // Same destination whether or not the account exists. The inline notice stays as a fallback.
    window.location.href = this.checkHref;
  }
}
