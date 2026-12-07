import { LightningElement, api } from "lwc";
import basePath from "@salesforce/community/basePath";
import login from "@salesforce/apex/PMS_SiteLoginController.login";
import { LABELS } from "c/pmsUiLabels";
import { isSafeLink } from "c/pmsUiUtils";

/** Only a same-site relative path may be used as the start URL (no open redirect). */
function safeStartUrl(value) {
  const u = String(value || "").trim();
  return /^\/(?!\/)[^\s\\:]*$/.test(u) && u.length <= 500 ? u : "";
}

/** Relative links get the site base path ("/overview" -> "<basePath>/overview"); https links pass through. */
function withBase(url) {
  const u = String(url || "").trim();
  if (!isSafeLink(u, true)) return undefined;
  if (!u.startsWith("/")) return u;
  if (basePath && (u === basePath || u.startsWith(`${basePath}/`))) return u;
  return `${basePath}${u}`;
}

function startUrlFromPage() {
  try {
    const q = new URLSearchParams(window.location.search);
    return safeStartUrl(q.get("startURL") || q.get("startUrl"));
  } catch {
    return "";
  }
}

/** Custom sign in page content for the LWR sites (invite only: no registration link). */
export default class PmsLoginForm extends LightningElement {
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
  /** Defaults to the site's Forgot Password page. */
  @api forgotPasswordUrl;
  /** Where to go after sign in when the URL has no startURL (e.g. /overview). Relative path only. */
  @api defaultStartUrl;
  /** "Continue as guest" link shows only when this is set (booking site). */
  @api guestUrl;

  labels = LABELS;
  username = "";
  password = "";
  showPassword = false;
  busy = false;
  failed = false;

  get titleText() {
    return this.formTitle || LABELS.loginTitle;
  }
  get introText() {
    return this.formIntro || LABELS.loginIntro;
  }
  get forgotHref() {
    return withBase(this.forgotPasswordUrl) || `${basePath}/ForgotPassword`;
  }
  get guestHref() {
    return withBase(this.guestUrl);
  }
  get hasGuest() {
    return !!this.guestHref;
  }
  get usernameInvalid() {
    return this.failed ? "true" : "false";
  }
  get passwordType() {
    return this.showPassword ? "text" : "password";
  }
  get toggleText() {
    return this.showPassword ? LABELS.hide : LABELS.show;
  }
  get toggleAria() {
    return this.showPassword
      ? LABELS.loginHidePassword
      : LABELS.loginShowPassword;
  }
  get submitText() {
    return this.busy ? LABELS.loginSigningIn : LABELS.siteSignIn;
  }

  handleUsername(event) {
    this.username = event.target.value;
  }
  handlePassword(event) {
    this.password = event.target.value;
  }
  toggle() {
    this.showPassword = !this.showPassword;
  }

  async handleSubmit(event) {
    event.preventDefault();
    if (this.busy) return;
    this.failed = false;
    if (!this.username.trim() || !this.password) {
      this.failed = true;
      return;
    }
    this.busy = true;
    try {
      const result = await login({
        username: this.username.trim(),
        password: this.password,
        startUrl:
          startUrlFromPage() || safeStartUrl(withBase(this.defaultStartUrl))
      });
      if (result && result.success && result.url) {
        window.location.href = result.url;
        return;
      }
      this.failed = true;
    } catch {
      this.failed = true;
    }
    this.busy = false;
  }
}
