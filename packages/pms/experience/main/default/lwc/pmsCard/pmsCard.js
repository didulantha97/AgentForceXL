import { LightningElement, api } from "lwc";
import { isTrue } from "c/pmsUiUtils";

/** Branded container with an optional heading and an actions slot. Use inside a .pms-root element. */
export default class PmsCard extends LightningElement {
  /** Text of the heading; leave blank for no heading. */
  @api heading;
  /** Reserve the header row for the actions slot even without a heading. */
  @api withActions;

  get hasHeader() {
    return !!this.heading || isTrue(this.withActions);
  }
}
