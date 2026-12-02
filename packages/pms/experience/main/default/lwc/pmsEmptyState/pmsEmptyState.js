import { LightningElement, api } from "lwc";

/** Friendly "nothing here" message. The default slot can hold a call to action. */
export default class PmsEmptyState extends LightningElement {
  @api heading;
  @api message;
}
