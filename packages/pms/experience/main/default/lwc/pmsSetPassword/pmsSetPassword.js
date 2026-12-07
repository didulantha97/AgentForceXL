import { LightningElement, api } from "lwc";
import basePath from "@salesforce/community/basePath";
import setPassword from "@salesforce/apex/PMS_SiteLoginController.setPassword";
import { LABELS } from "c/pmsUiLabels";
import { isSafeLink } from "c/pmsUiUtils";

const MIN_LENGTH = 8;

/** Set or change password: first login after an invitation / forced reset, or a signed-in change. */
export default class PmsSetPassword extends LightningElement {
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
  /** Where to go after saving when Salesforce gives no URL. Defaults to the site home. */
  @api successUrl;
  /**
   * Deprecated and ignored: the current password is always required. Kept because Salesforce
   * does not allow removing a Builder property from a component already placed on a site
   * (or released in a managed package).
   */
  @api requireCurrentPassword;

  labels = LABELS;
  oldPassword = "";
  newPassword = "";
  verifyPassword = "";
  busy = false;
  error;
  done = false;

  get titleText() {
    return this.formTitle || LABELS.setPwTitle;
  }
  get introText() {
    return this.formIntro || LABELS.setPwIntro;
  }
  get invalidAttr() {
    return this.error ? "true" : "false";
  }
  get submitText() {
    return this.busy ? LABELS.setPwSaving : LABELS.setPwSubmit;
  }
  get homeUrl() {
    return isSafeLink(this.successUrl, true)
      ? this.successUrl
      : basePath || "/";
  }

  handleOld(event) {
    this.oldPassword = event.target.value;
  }
  handleNew(event) {
    this.newPassword = event.target.value;
  }
  handleVerify(event) {
    this.verifyPassword = event.target.value;
  }

  async handleSubmit(event) {
    event.preventDefault();
    if (this.busy) return;
    this.error = undefined;
    if (!this.oldPassword) {
      this.error = LABELS.setPwFailed;
      return;
    }
    if (this.newPassword.length < MIN_LENGTH) {
      this.error = LABELS.setPwShort;
      return;
    }
    if (this.newPassword !== this.verifyPassword) {
      this.error = LABELS.setPwMismatch;
      return;
    }
    this.busy = true;
    try {
      const result = await setPassword({
        newPassword: this.newPassword,
        verifyNewPassword: this.verifyPassword,
        oldPassword: this.oldPassword
      });
      if (result && result.success) {
        this.done = true;
        const target = isSafeLink(result.url, true) ? result.url : this.homeUrl;
        window.location.href = target;
        return;
      }
      this.error = LABELS.setPwFailed;
    } catch {
      this.error = LABELS.setPwFailed;
    }
    this.busy = false;
  }
}
