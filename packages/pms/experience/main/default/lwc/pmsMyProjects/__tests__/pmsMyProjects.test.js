import { createElement } from "lwc";
import PmsMyProjects from "c/pmsMyProjects";
import getProjects from "@salesforce/apex/PMS_PortalV2Controller.getProjects";
import acceptMilestone from "@salesforce/apex/PMS_PortalV2Controller.acceptMilestone";
import queryMilestone from "@salesforce/apex/PMS_PortalV2Controller.queryMilestone";
import decideApproval from "@salesforce/apex/PMS_PortalV2Controller.decideApproval";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.getProjects",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.acceptMilestone",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.queryMilestone",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalV2Controller.decideApproval",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const mount = async (props = {}) => {
  const el = createElement("c-pms-my-projects", { is: PmsMyProjects });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const projects = () => [
  {
    id: "p1",
    name: "Office fit-out",
    status: "Active",
    percentComplete: 40,
    startDate: "2026-10-01",
    endDate: "2027-02-01",
    milestones: [
      {
        id: "m1",
        name: "Framing",
        status: "Completed",
        dueDate: "2026-11-30",
        canAccept: true
      },
      { id: "m2", name: "Paint", status: "In Progress", canAccept: false }
    ],
    approvals: [
      {
        id: "a1",
        title: "Oak flooring",
        status: "Pending",
        canDecide: true
      },
      { id: "a2", title: "Extra socket", status: "Approved", canDecide: false }
    ]
  }
];
const type = async (el, value) => {
  q(el, "lightning-textarea").dispatchEvent(
    new CustomEvent("change", { detail: { value } })
  );
  await flush();
};

describe("c-pms-my-projects", () => {
  it("shows projects, milestones and approvals", async () => {
    getProjects.mockResolvedValue(projects());
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(5); // 1 project, 2 milestones, 2 approvals
    expect(all(el, "ul.approvals li.pms-item")).toHaveLength(2);
    expect(all(el, '[data-mode="approve"]')).toHaveLength(1); // only the pending one
    expect(all(el, '[data-mode="accept"]')).toHaveLength(1);
  });

  it("hides sections through the toggles", async () => {
    getProjects.mockResolvedValue(projects());
    const el = await mount({ showMilestones: false, showApprovals: false });
    expect(all(el, '[data-mode="accept"]')).toHaveLength(0);
    expect(q(el, "ul.approvals")).toBeNull();
  });

  it("shows the empty state and the error panel", async () => {
    getProjects.mockResolvedValue([]);
    let el = await mount({ emptyText: "None" });
    expect(q(el, "c-pms-empty-state").message).toBe("None");
    getProjects.mockRejectedValue({ body: { message: "Boom" } });
    el = await mount();
    expect(q(el, "c-pms-error-panel").message).toBe("Boom");
  });

  it("accepts a completed milestone with a comment and refreshes", async () => {
    getProjects.mockResolvedValue(projects());
    const refreshed = projects();
    refreshed[0].milestones[0] = {
      ...refreshed[0].milestones[0],
      status: "Accepted",
      canAccept: false
    };
    acceptMilestone.mockResolvedValue(refreshed);
    const el = await mount();
    q(el, '[data-mode="accept"]').click();
    await flush();
    await type(el, "Looks great");
    const form = q(el, "form");
    form.dispatchEvent(new CustomEvent("submit"));
    form.dispatchEvent(new CustomEvent("submit")); // double submit is ignored
    await flush();
    expect(acceptMilestone).toHaveBeenCalledTimes(1);
    expect(acceptMilestone).toHaveBeenCalledWith({
      milestoneId: "m1",
      comment: "Looks great"
    });
    expect(q(el, ".pms-notice")).not.toBeNull();
    expect(q(el, "form")).toBeNull();
    expect(all(el, '[data-mode="accept"]')).toHaveLength(0);
  });

  it("requires a reason to query a milestone", async () => {
    getProjects.mockResolvedValue(projects());
    queryMilestone.mockResolvedValue(projects());
    const el = await mount();
    q(el, '[data-mode="query"]').click();
    await flush();
    const submit = () =>
      Array.from(all(el, "form lightning-button")).find(
        (b) => b.type === "submit"
      );
    expect(submit().disabled).toBe(true);
    await type(el, "Door missing");
    expect(submit().disabled).toBe(false);
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(queryMilestone).toHaveBeenCalledWith({
      milestoneId: "m1",
      comment: "Door missing"
    });
  });

  it("approves a request", async () => {
    getProjects.mockResolvedValue(projects());
    decideApproval.mockResolvedValue(projects());
    const el = await mount();
    q(el, '[data-mode="approve"]').click();
    await flush();
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(decideApproval).toHaveBeenCalledWith({
      requestId: "a1",
      approve: true,
      comment: null
    });
  });

  it("will not reject without a reason, then rejects with one", async () => {
    getProjects.mockResolvedValue(projects());
    decideApproval.mockResolvedValue(projects());
    const el = await mount();
    q(el, '[data-mode="reject"]').click();
    await flush();
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(decideApproval).not.toHaveBeenCalled();
    await type(el, "Too expensive");
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(decideApproval).toHaveBeenCalledWith({
      requestId: "a1",
      approve: false,
      comment: "Too expensive"
    });
  });

  it("keeps the form open and shows the server error on failure", async () => {
    getProjects.mockResolvedValue(projects());
    acceptMilestone.mockRejectedValue({ body: { message: "Nope" } });
    const el = await mount();
    q(el, '[data-mode="accept"]').click();
    await flush();
    q(el, "form").dispatchEvent(new CustomEvent("submit"));
    await flush();
    expect(q(el, "form c-pms-error-panel").message).toBe("Nope");
  });

  it("limits projects with max items", async () => {
    const two = projects().concat([{ ...projects()[0], id: "p2" }]);
    getProjects.mockResolvedValue(two);
    const el = await mount({ maxItems: 1, showApprovals: false });
    expect(all(el, '[data-mode="accept"]')).toHaveLength(1);
  });
});
