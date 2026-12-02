import { LightningElement, api } from "lwc";
import { toneFor } from "c/pmsUiUtils";

/** Status pill. The text always carries the meaning; the colour is only reinforcement. */
export default class PmsStatusBadge extends LightningElement {
  @api status;
  /** Optional display text when it should differ from the status value. */
  @api label;
  /** Optional tone override: success | error | warning | neutral | info. */
  @api tone;

  get text() {
    return this.label || this.status || "";
  }
  get badgeClass() {
    return "badge badge_" + (this.tone || toneFor(this.status));
  }
}
