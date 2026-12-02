import { LightningElement } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import {
  errorText,
  flag,
  normalizeVariant,
  safeColor,
  toInt
} from "c/pmsUiUtils";

/**
 * Base class of the composable PMS portal components. It carries the logic and loading/error
 * state for the Experience Builder properties every section shares. The properties themselves
 * (heading, showHeading, variant, maxItems, columns, emptyText, accentColor) must be declared
 * with @api in each subclass: deploy validation of js-meta.xml does not follow inheritance. Subclasses override defaultHeading / defaultEmpty.
 * Boolean toggles are declared as undefined and read through flag(), because LWC does not allow
 * a public boolean to default to true and an unset toggle must behave as "on".
 */
export default class PmsPortalBase extends LightningElement {
  labels = LABELS;
  loading = true;
  error;
  notice;

  // ---- hooks for subclasses
  get defaultHeading() {
    return "";
  }
  get defaultEmpty() {
    return "";
  }

  // ---- shared view state
  get headingText() {
    return this.heading || this.defaultHeading;
  }
  get headingVisible() {
    return flag(this.showHeading);
  }
  get emptyMessage() {
    return this.emptyText || this.defaultEmpty;
  }
  get variantName() {
    return normalizeVariant(this.variant);
  }
  get isCompact() {
    return this.variantName === "compact";
  }
  get rootClass() {
    return "pms-root pms-v-" + this.variantName;
  }
  get rootStyle() {
    const accent = safeColor(this.accentColor);
    return (
      "--pms-cols:" +
      toInt(this.columns, 2, 1, 4) +
      ";" +
      (accent ? "--pms-accent-override:" + accent + ";" : "")
    );
  }
  get ready() {
    return !this.loading && !this.error;
  }

  /** Applies the Builder "max items" limit; 0 or blank means all. */
  limit(list) {
    const n = toInt(this.maxItems, 0, 0, 200);
    return n > 0 ? list.slice(0, n) : list;
  }

  setError(e) {
    this.error = errorText(e, this.labels.errorGeneric);
  }

  dismissNotice() {
    this.notice = undefined;
  }
}
