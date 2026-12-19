import { api } from "lwc";
import { loadPortalFonts } from "c/pmsPortalFonts";
import PmsPortalBase from "c/pmsPortalBase";
import getProjects from "@salesforce/apex/PMS_PortalV2Controller.getProjects";
import acceptMilestone from "@salesforce/apex/PMS_PortalV2Controller.acceptMilestone";
import queryMilestone from "@salesforce/apex/PMS_PortalV2Controller.queryMilestone";
import decideApproval from "@salesforce/apex/PMS_PortalV2Controller.decideApproval";
import { errorText, flag, format, formatDate } from "c/pmsUiUtils";

/**
 * The customer's projects with their milestones and approval requests. A completed milestone can be
 * accepted or queried (opens a case); a pending approval can be approved or rejected (reason required).
 * Uses the same server methods as Customer Portal v2: the server pins every record to the user's account
 * and enforces the rules (completed only, reason on reject, decided once). The checks here only guide the UI.
 */
export default class PmsMyProjects extends PmsPortalBase {
  @api heading;
  @api showHeading;
  @api variant = "card";
  @api maxItems = 0;
  @api columns = 2;
  @api emptyText;
  @api accentColor;
  @api showMilestones;
  @api showApprovals;

  projects = [];
  busy = false;
  actionError;
  /** The row with an open form: its id, and what the form does (accept | query | reject). */
  activeId;
  activeMode;
  comment = "";

  connectedCallback() {
    loadPortalFonts(this);
    this.load();
  }

  async load() {
    this.loading = true;
    this.error = undefined;
    try {
      this.projects = (await getProjects()) || [];
    } catch (e) {
      this.setError(e);
    } finally {
      this.loading = false;
    }
  }

  get defaultHeading() {
    return this.labels.projTitle;
  }
  get defaultEmpty() {
    return this.labels.projEmpty;
  }
  get headingForCard() {
    return this.headingVisible ? this.headingText : "";
  }
  get milestonesOn() {
    return flag(this.showMilestones);
  }
  get approvalsOn() {
    return flag(this.showApprovals);
  }
  get isEmpty() {
    return this.projects.length === 0;
  }

  decorateMilestone(m) {
    const active = this.activeId === m.id;
    return {
      ...m,
      dueLabel: m.dueDate
        ? format(this.labels.projDue, formatDate(m.dueDate))
        : "",
      acceptedLabel: m.acceptedAt
        ? format(this.labels.projAcceptedOn, formatDate(m.acceptedAt))
        : "",
      showForm: active,
      accepting: active && this.activeMode === "accept",
      querying: active && this.activeMode === "query",
      showActions: !!m.canAccept && !active
    };
  }
  decorateApproval(a) {
    const active = this.activeId === a.id;
    return {
      ...a,
      dueLabel: a.dueDate
        ? format(this.labels.projDue, formatDate(a.dueDate))
        : "",
      decidedLabel: a.decidedAt
        ? format(this.labels.projDecidedOn, formatDate(a.decidedAt))
        : "",
      showForm: active,
      showActions: !!a.canDecide && !active
    };
  }

  get rows() {
    return this.limit(this.projects).map((p) => {
      const pct =
        p.percentComplete === null || p.percentComplete === undefined
          ? null
          : Math.round(p.percentComplete);
      const milestones = (p.milestones || []).map((m) =>
        this.decorateMilestone(m)
      );
      return {
        ...p,
        datesLabel:
          p.startDate || p.endDate
            ? format(
                this.labels.dateRange,
                formatDate(p.startDate),
                formatDate(p.endDate)
              )
            : "",
        progressLabel:
          pct === null ? "" : format(this.labels.projProgress, pct),
        milestones,
        hasMilestones: milestones.length > 0
      };
    });
  }
  get approvalRows() {
    const all = [];
    this.projects.forEach((p) =>
      (p.approvals || []).forEach((a) =>
        all.push({ ...this.decorateApproval(a), projectName: p.name })
      )
    );
    // pending first, then the rest as the server sent them
    const pending = all.filter((a) => a.canDecide);
    return this.limit(pending.concat(all.filter((a) => !a.canDecide)));
  }
  get hasApprovals() {
    return this.approvalRows.length > 0;
  }

  get needsReason() {
    return this.activeMode === "query" || this.activeMode === "reject";
  }
  get commentLabel() {
    if (this.activeMode === "query") return this.labels.projQueryReason;
    if (this.activeMode === "reject") return this.labels.projRejectReason;
    return this.labels.projComment;
  }
  get submitDisabled() {
    return this.busy || (this.needsReason && !this.comment.trim());
  }
  get confirmLabel() {
    return {
      accept: this.labels.projConfirmAccept,
      query: this.labels.projSendQuery,
      approve: this.labels.projApprove,
      reject: this.labels.projSendReject
    }[this.activeMode];
  }
  get confirmVariant() {
    return this.activeMode === "reject" ? "destructive" : "brand";
  }

  openForm(event) {
    this.activeId = event.currentTarget.dataset.id;
    this.activeMode = event.currentTarget.dataset.mode;
    this.comment = "";
    this.actionError = undefined;
    this.notice = undefined;
  }
  closeForm() {
    this.activeId = undefined;
    this.activeMode = undefined;
    this.comment = "";
    this.actionError = undefined;
  }
  handleComment(event) {
    this.comment = event.detail.value;
  }

  async submit(event) {
    event.preventDefault();
    if (!this.activeId || this.submitDisabled) return; // blocks double submit
    const id = this.activeId;
    const comment = this.comment.trim() || null;
    const calls = {
      accept: () => acceptMilestone({ milestoneId: id, comment }),
      query: () => queryMilestone({ milestoneId: id, comment }),
      approve: () => decideApproval({ requestId: id, approve: true, comment }),
      reject: () => decideApproval({ requestId: id, approve: false, comment })
    };
    const done = {
      accept: this.labels.projMilestoneAccepted,
      query: this.labels.projMilestoneQueried,
      approve: this.labels.projApproved,
      reject: this.labels.projRejected
    };
    const mode = this.activeMode;
    this.busy = true;
    this.actionError = undefined;
    try {
      // every action returns the refreshed project list
      this.projects = (await calls[mode]()) || [];
      this.notice = done[mode];
      this.closeForm();
    } catch (e) {
      this.actionError = errorText(e, this.labels.errorGeneric);
    } finally {
      this.busy = false;
    }
  }
}
