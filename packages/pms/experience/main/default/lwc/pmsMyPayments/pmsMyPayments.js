import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getMyPayments from "@salesforce/apex/PMS_PortalPaymentsController.getMyPayments";
import { flag, format, formatDate, formatMoney } from "c/pmsUiUtils";

/** The customer's payments, refunds and credits. Read-only. */
export default class PmsMyPayments extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showRefunds;

  payments = [];

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.payments = (await getMyPayments()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.paymentsTitle;
  }
  get defaultEmpty() {
    return this.labels.paymentsEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get visible() {
    return flag(this.showRefunds)
      ? this.payments
      : this.payments.filter((p) => p.kind !== "Refund");
  }
  get isEmpty() {
    return this.visible.length === 0;
  }

  stateLabel(state) {
    const l = this.labels;
    return (
      {
        Paid: l.paymentStatePaid,
        Pending: l.paymentStatePending,
        Refunded: l.paymentStateRefunded,
        "Refund Due": l.paymentStateRefundDue,
        Credit: l.paymentStateCredit
      }[state] || state
    );
  }
  kindLabel(kind) {
    const l = this.labels;
    return (
      {
        Payment: l.paymentKindPayment,
        Deposit: l.paymentKindDeposit,
        Refund: l.paymentKindRefund,
        Credit: l.paymentKindCredit
      }[kind] || kind
    );
  }

  get rows() {
    return this.limit(this.visible).map((p) => {
      const outgoing = p.kind === "Refund";
      const money = formatMoney(p.amount, p.currencyCode);
      return {
        ...p,
        title: this.kindLabel(p.kind),
        dateLabel: p.paymentDate ? formatDate(p.paymentDate) : "",
        methodLabel: p.method || "",
        invoiceLabel: p.invoiceName
          ? format(this.labels.paymentInvoice, p.invoiceName)
          : "",
        amountLabel: outgoing ? "−" + money : money,
        badgeStatus: p.state === "Refund Due" ? "Pending" : p.state,
        statusLabel: this.stateLabel(p.state)
      };
    });
  }
}
