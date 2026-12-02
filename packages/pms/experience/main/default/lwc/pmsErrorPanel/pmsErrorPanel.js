import { LightningElement, api } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import { isTrue } from "c/pmsUiUtils";

/** Error message in an alert region. Fires "retry" when the retry button is used. */
export default class PmsErrorPanel extends LightningElement {
  @api message;
  /** Set to true to show the retry button. */
  @api retryable;
  @api retryText;

  get showRetry() {
    return isTrue(this.retryable);
  }
  get retryLabel() {
    return this.retryText || LABELS.retry;
  }
  handleRetry() {
    this.dispatchEvent(new CustomEvent("retry"));
  }
}
