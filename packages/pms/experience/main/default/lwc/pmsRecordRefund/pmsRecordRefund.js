import { LightningElement, api } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import { notifyRecordUpdateAvailable } from "lightning/uiRecordApi";
import canRecord from "@salesforce/customPermission/PMS_Record_Manual_Refund";
import getDue from "@salesforce/apex/PMS_RefundController.getDue";
import recordRefund from "@salesforce/apex/PMS_RefundController.recordRefund";

const METHODS = [
  { label: "Cash", value: "Cash" },
  { label: "Bank Transfer", value: "Bank Transfer" }
];

/**
 * Records a manual (cash / bank) refund against a booking's Refund Due. Rendered only for users with the
 * PMS_Record_Manual_Refund custom permission; the Apex service checks the permission and the amount again.
 */
export default class PmsRecordRefund extends LightningElement {
  @api recordId;
  due = 0;
  currencyCode = "";
  amount;
  method = "Cash";
  reference = "";
  error;
  busy = false;

  get canRecord() {
    return canRecord === true;
  }

  get methods() {
    return METHODS;
  }

  get hasDue() {
    return this.due > 0;
  }

  get dueLabel() {
    return `${Number(this.due).toFixed(2)} ${this.currencyCode || ""}`.trim();
  }

  get saveDisabled() {
    return this.busy || !(Number(this.amount) > 0);
  }

  connectedCallback() {
    if (this.canRecord) {
      this.load();
    }
  }

  async load() {
    try {
      const d = await getDue({ bookingId: this.recordId });
      this.due = d.amount || 0;
      this.currencyCode = d.currencyCode;
      this.amount = this.due > 0 ? this.due : undefined;
      this.error = undefined;
    } catch (e) {
      this.error = this.message(e);
    }
  }

  handleAmount(event) {
    this.amount = event.detail.value;
  }

  handleMethod(event) {
    this.method = event.detail.value;
  }

  handleReference(event) {
    this.reference = event.detail.value;
  }

  async handleSave() {
    if (this.saveDisabled) {
      return;
    }
    if (Number(this.amount) > this.due + 0.005) {
      this.error = `The amount cannot be more than the refund due (${this.dueLabel}).`;
      return;
    }
    this.busy = true;
    this.error = undefined;
    try {
      await recordRefund({
        bookingId: this.recordId,
        amount: Number(this.amount),
        method: this.method,
        reference: this.reference
      });
      this.dispatchEvent(
        new ShowToastEvent({
          title: "Refund recorded",
          message: `${Number(this.amount).toFixed(2)} ${this.currencyCode || ""} paid back by ${this.method}.`,
          variant: "success"
        })
      );
      this.reference = "";
      await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
      await this.load();
    } catch (e) {
      this.error = this.message(e);
    } finally {
      this.busy = false;
    }
  }

  message(e) {
    return e?.body?.message || e?.message || "Something went wrong.";
  }
}
