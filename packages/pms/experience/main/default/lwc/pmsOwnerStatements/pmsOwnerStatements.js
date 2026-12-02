import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getHome from "@salesforce/apex/PMS_PartnerPortalController.getHome";
import getStatement from "@salesforce/apex/PMS_PartnerPortalController.getStatement";
import {
  errorText,
  flag,
  format,
  formatDate,
  formatMoney,
  formatPercent
} from "c/pmsUiUtils";

function monthLabel(value) {
  const d = value ? new Date(value + "T12:00:00") : null;
  return d && !Number.isNaN(d.getTime())
    ? new Intl.DateTimeFormat(undefined, {
        month: "long",
        year: "numeric"
      }).format(d)
    : "";
}

/** Property owners: monthly statements with a detail view, plus an optional "this month so far" block. */
export default class PmsOwnerStatements extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showSites;
  @api showOccupancy;
  /** On by default: the whole component renders nothing for users who are not owners. */
  @api hideIfNotOwner;

  home;
  detail;
  busy = false;
  actionError;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.home = await getHome();
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.stmtTitle;
  }
  get defaultEmpty() {
    return this.labels.stmtEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get visibleToUser() {
    if (this.loading || this.error || !this.home) return true; // show skeleton and errors
    return this.home.isOwner || !flag(this.hideIfNotOwner);
  }
  get occupancyVisible() {
    return flag(this.showOccupancy);
  }
  get statements() {
    return (this.home && this.home.statements) || [];
  }
  get isEmpty() {
    return this.statements.length === 0;
  }
  get rows() {
    return this.limit(this.statements).map((s) => ({
      ...s,
      title: [s.siteName, monthLabel(s.periodStart)]
        .filter(Boolean)
        .join(" - "),
      netLabel: formatMoney(s.net, s.currencyCode),
      summary:
        this.labels.stmtGross +
        " " +
        formatMoney(s.gross, s.currencyCode) +
        " / " +
        this.labels.stmtExpenses +
        " " +
        formatMoney(s.expenses, s.currencyCode) +
        (this.occupancyVisible &&
        s.occupancyPct !== null &&
        s.occupancyPct !== undefined
          ? " / " +
            this.labels.stmtOccupancy +
            " " +
            formatPercent(s.occupancyPct)
          : "")
    }));
  }
  get sites() {
    if (!flag(this.showSites) || !this.home) return [];
    return (this.home.sites || [])
      .filter((s) => s.monthToDate)
      .map((s) => ({
        id: s.id,
        name: s.name,
        netLabel: formatMoney(s.monthToDate.net, s.currencyCode),
        grossLine:
          this.labels.stmtGross +
          " " +
          formatMoney(s.monthToDate.gross, s.currencyCode) +
          " (" +
          formatDate(s.monthToDate.periodStart) +
          " - " +
          formatDate(s.monthToDate.periodEnd) +
          ")"
      }));
  }
  get hasSites() {
    return this.sites.length > 0;
  }

  async openStatement(event) {
    if (this.busy) return;
    this.busy = true;
    this.actionError = undefined;
    try {
      this.detail = this.toDetail(
        await getStatement({ statementId: event.currentTarget.dataset.id })
      );
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }

  toDetail(d) {
    const s = d.statement;
    const c = s.currencyCode;
    const line = (l, i) => ({
      ...l,
      key: i,
      amountLabel: formatMoney(l.amount, c),
      meta: [formatDate(l.lineDate), l.reference].filter(Boolean).join(" - ")
    });
    return {
      title: [s.siteName, monthLabel(s.periodStart)]
        .filter(Boolean)
        .join(" - "),
      gross: formatMoney(s.gross, c),
      expenses: formatMoney(s.expenses, c),
      fee: formatMoney(s.fee, c),
      feeLabel: format(this.labels.stmtFeePct, d.feePercent || 0),
      net: formatMoney(s.net, c),
      arrears: formatMoney(s.arrears, c),
      hasArrears: s.arrears > 0,
      occupancy: formatPercent(s.occupancyPct),
      income: (d.income || []).map(line),
      costs: (d.costs || []).map(line),
      hasIncome: (d.income || []).length > 0,
      hasCosts: (d.costs || []).length > 0
    };
  }

  closeStatement() {
    this.detail = undefined;
  }

  printStatement() {
    window.print();
  }
}
