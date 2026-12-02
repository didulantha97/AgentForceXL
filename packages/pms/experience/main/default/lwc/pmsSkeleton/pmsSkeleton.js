import { LightningElement, api } from "lwc";
import { LABELS } from "c/pmsUiLabels";
import { toInt } from "c/pmsUiUtils";

/** Loading placeholder: shimmering bars announced to screen readers as "Loading". */
export default class PmsSkeleton extends LightningElement {
  @api rows = 3;

  get loadingLabel() {
    return LABELS.loading;
  }
  get lines() {
    const n = toInt(this.rows, 3, 1, 12);
    return Array.from({ length: n }, (_, i) => ({ key: "r" + i }));
  }
}
