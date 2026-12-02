import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import basePath from "@salesforce/community/basePath";
import PmsPortalBase from "c/pmsPortalBase";
import getContext from "@salesforce/apex/PMS_PortalController.getContext";
import { flag, format, formatMoney, isSafeLink } from "c/pmsUiUtils";

/**
 * Header and summary tiles for the signed-in customer: active bookings, amount to pay and open
 * requests. Each tile can link to the page where the matching section is placed.
 */
export default class PmsPortalWelcome extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showAccountName;
  @api showBookingsTile;
  @api showBalanceTile;
  @api showRequestsTile;
  /** Optional page links, e.g. /my-invoices. Same-site paths and https links only. */
  @api bookingsLink;
  @api invoicesLink;
  @api requestsLink;

  context;

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.context = await getContext();
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    const name = this.context && this.context.firstName;
    return name ? format(this.labels.welcomeName, name) : this.labels.welcome;
  }
  get accountLine() {
    return flag(this.showAccountName) && this.context
      ? this.context.accountName
      : "";
  }
  get tiles() {
    const c = this.context;
    if (!c) return [];
    const list = [];
    if (flag(this.showBookingsTile)) {
      list.push(
        this.tile(
          "b",
          c.activeBookings,
          this.labels.tileBookings,
          "",
          this.bookingsLink
        )
      );
    }
    if (flag(this.showBalanceTile)) {
      list.push(
        this.tile(
          "i",
          formatMoney(c.openBalance, c.currencyCode),
          this.labels.tileBalance,
          format(
            this.labels.tileBalanceDetail,
            c.openInvoices,
            c.overdueInvoices
          ),
          this.invoicesLink,
          c.overdueInvoices > 0
        )
      );
    }
    if (flag(this.showRequestsTile)) {
      list.push(
        this.tile(
          "r",
          c.openRequests,
          this.labels.tileRequests,
          "",
          this.requestsLink
        )
      );
    }
    return list;
  }
  get hasTiles() {
    return this.tiles.length > 0;
  }

  /** Same-site paths are prefixed with the site base path (e.g. /s), https links stay as they are. */
  linkTo(link) {
    const l = String(link).trim();
    return l.startsWith("/") ? (basePath || "") + l : l;
  }

  tile(key, value, label, detail, link, alert) {
    return {
      key,
      value,
      label,
      detail,
      href: isSafeLink(link, true) ? this.linkTo(link) : undefined,
      className: "pms-tile" + (alert ? " pms-tile_alert" : "")
    };
  }
}
