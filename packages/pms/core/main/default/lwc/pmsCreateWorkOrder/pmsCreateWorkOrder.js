import { LightningElement, api } from "lwc";
import { CloseActionScreenEvent } from "lightning/actions";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import getContext from "@salesforce/apex/PMS_CaseWorkOrderController.getContext";
import create from "@salesforce/apex/PMS_CaseWorkOrderController.create";

/**
 * Case quick action: sends the request to a vendor as a work order. Staff can edit the description first
 * so guest personal data is not passed on. Errors from Apex are shown inline.
 */
export default class PmsCreateWorkOrder extends LightningElement {
  _recordId;
  loading = true;
  saving = false;
  error;
  subject;
  siteName;
  siteId;
  vendors = [];
  vendorId;
  vendorSearch = "";
  description = "";

  @api
  get recordId() {
    return this._recordId;
  }
  set recordId(value) {
    if (value && value !== this._recordId) {
      this._recordId = value;
      this.load();
    }
  }

  get ready() {
    return !this.loading && this.siteId;
  }

  get filteredVendors() {
    const term = (this.vendorSearch || "").trim().toLowerCase();
    if (!term) {
      return this.vendors;
    }
    return this.vendors.filter((v) =>
      (v.label || "").toLowerCase().includes(term)
    );
  }

  get createDisabled() {
    return (
      this.loading ||
      this.saving ||
      !this.siteId ||
      !this.vendorId ||
      !this.description ||
      !this.description.trim()
    );
  }

  static message(e) {
    return (
      (e && e.body && e.body.message) ||
      (e && e.message) ||
      "Something went wrong."
    );
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      const ctx = await getContext({ caseId: this._recordId });
      this.subject = ctx.subject;
      this.siteId = ctx.siteId;
      this.siteName = ctx.siteName;
      this.description = ctx.description || "";
      this.vendors = ctx.vendors || [];
      if (!this.siteId) {
        this.error = "Add a site to the case before creating a work order.";
      } else if (!this.vendors.length) {
        this.error = "No vendors found. Mark an account with the Vendor role.";
      }
    } catch (e) {
      this.error = PmsCreateWorkOrder.message(e);
    } finally {
      this.loading = false;
    }
  }

  handleVendorSearch(event) {
    this.vendorSearch = event.target.value;
    if (
      this.vendorId &&
      !this.filteredVendors.some((v) => v.value === this.vendorId)
    ) {
      this.vendorId = undefined; // the chosen vendor is no longer in the list
    }
  }

  handleVendor(event) {
    this.vendorId = event.detail.value;
  }

  handleDescription(event) {
    this.description = event.target.value;
  }

  handleCancel() {
    this.dispatchEvent(new CloseActionScreenEvent());
  }

  async handleCreate() {
    if (this.createDisabled) {
      return;
    }
    this.saving = true;
    this.error = undefined;
    try {
      const woId = await create({
        caseId: this._recordId,
        vendorId: this.vendorId,
        description: this.description
      });
      this.dispatchEvent(
        new ShowToastEvent({
          title: "Work order created",
          message: "Open {0}",
          messageData: [{ url: `/${woId}`, label: "the work order" }],
          variant: "success"
        })
      );
      this.dispatchEvent(new CloseActionScreenEvent());
    } catch (e) {
      this.error = PmsCreateWorkOrder.message(e);
    } finally {
      this.saving = false;
    }
  }
}
