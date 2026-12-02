import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getInvoices from "@salesforce/apex/PMS_PortalController.getInvoices";
import payInvoice from "@salesforce/apex/PMS_PortalController.payInvoice";
import {
  errorText,
  flag,
  format,
  formatDate,
  formatMoney,
  isSafeLink
} from "c/pmsUiUtils";

/** The customer's invoices with a pay-now button that opens the secure payment page. */
export default class PmsMyInvoices extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showPaid;
  @api showPayButton;
  @api showDueDate;
  @api showBooking;

  invoices = [];
  payingId;
  actionError;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.invoices = (await getInvoices()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.invoicesTitle;
  }
  get defaultEmpty() {
    return this.labels.invoicesEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get visible() {
    return flag(this.showPaid)
      ? this.invoices
      : this.invoices.filter((i) => i.payable);
  }
  get isEmpty() {
    return this.visible.length === 0;
  }
  get rows() {
    const pay = flag(this.showPayButton);
    const due = flag(this.showDueDate);
    const booking = flag(this.showBooking);
    return this.limit(this.visible).map((i) => {
      const overdue = i.daysOverdue > 0 && i.payable;
      return {
        ...i,
        title: format(this.labels.invoiceNumber, i.name),
        dueLabel:
          due && i.dueDate
            ? format(this.labels.invoiceDue, formatDate(i.dueDate))
            : "",
        bookingLabel: booking ? i.bookingName : "",
        amountLabel: formatMoney(
          i.payable ? i.balance : i.total,
          i.currencyCode
        ),
        badgeStatus: overdue ? "Overdue" : i.status,
        statusLabel: overdue
          ? format(this.labels.invoiceOverdue, i.daysOverdue)
          : i.status,
        canPay: pay && i.payable,
        payDisabled: !!this.payingId
      };
    });
  }

  async handlePay(event) {
    const id = event.currentTarget.dataset.id;
    if (this.payingId) return; // one payment request at a time
    this.payingId = id;
    this.actionError = undefined;
    try {
      const link = await payInvoice({ invoiceId: id });
      if (!link || !isSafeLink(link.url, false)) {
        throw new Error(this.labels.payFailed);
      }
      window.location.assign(link.url); // payingId stays set: the page is leaving, so no second click
    } catch (e) {
      this.actionError = errorText(e, this.labels.payFailed);
      this.payingId = undefined;
    }
  }
}
