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

  labels = LABELS;
  username = "";
  busy = false;
  sent = false;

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
  get submitText() {
    return this.busy ? LABELS.forgotSending : LABELS.forgotSubmit;
  }

  handleUsername(event) {
    this.username = event.target.value;
  }

  async handleSubmit(event) {
    event.preventDefault();
    if (this.busy || !this.username.trim()) return;
    this.busy = true;
    try {
      await forgotPassword({ username: this.username.trim() });
    } catch {
      // Same confirmation whatever happened.
    }
    this.busy = false;
    this.sent = true;
  }
}
