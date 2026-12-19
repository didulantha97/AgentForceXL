import { createElement } from "lwc";
import PmsMyBookings from "c/pmsMyBookings";
import getBookings from "@salesforce/apex/PMS_PortalController.getBookings";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PortalController.getBookings",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const mount = async (props = {}) => {
  const el = createElement("c-pms-my-bookings", { is: PmsMyBookings });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);

const FUTURE = new Date(Date.now() + 864e5 * 10).toISOString();
const PAST = new Date(Date.now() - 864e5 * 10).toISOString();
const rows = [
  {
    id: "1",
    kind: "Stay",
    spaceName: "Room 1",
    siteName: "Hotel",
    startAt: PAST,
    endAt: PAST,
    status: "Confirmed",
    balance: 0
  },
  {
    id: "2",
    kind: "Stay",
    spaceName: "Room 2",
    siteName: "Hotel",
    startAt: FUTURE,
    endAt: FUTURE,
    status: "Confirmed",
    balance: 500
  },
  {
    id: "3",
    kind: "Lease",
    spaceName: "Flat 3",
    siteName: "House",
    startAt: FUTURE,
    endAt: FUTURE,
    status: "Active",
    balance: 0
  }
];

afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-my-bookings", () => {
  it("shows a skeleton while loading", async () => {
    getBookings.mockReturnValue(new Promise(() => {}));
    const el = await mount();
    expect(q(el, "c-pms-skeleton")).not.toBeNull();
  });

  it("renders one item per booking", async () => {
    getBookings.mockResolvedValue(rows);
    const el = await mount();
    expect(all(el, "li.pms-item")).toHaveLength(3);
    expect(q(el, "c-pms-skeleton")).toBeNull();
  });

  it("applies max items and upcoming only", async () => {
    getBookings.mockResolvedValue(rows);
    const el = await mount({ maxItems: 1 });
    expect(all(el, "li.pms-item")).toHaveLength(1);
    el.maxItems = 0;
    el.upcomingOnly = true;
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(2);
  });

  it("shows the custom empty text", async () => {
    getBookings.mockResolvedValue([]);
    const el = await mount({ emptyText: "Nothing booked" });
    const empty = q(el, "c-pms-empty-state");
    expect(empty.message).toBe("Nothing booked");
  });

  it("shows an error panel with retry that reloads", async () => {
    getBookings.mockRejectedValueOnce({ body: { message: "Boom" } });
    const el = await mount();
    const panel = q(el, "c-pms-error-panel");
    expect(panel.message).toBe("Boom");
    expect(panel.retryable).toBe(true);
    getBookings.mockResolvedValue(rows);
    panel.dispatchEvent(new CustomEvent("retry"));
    await flush();
    expect(getBookings).toHaveBeenCalledTimes(2);
    expect(all(el, "li.pms-item")).toHaveLength(3);
  });

  it("applies variant class, columns and a safe accent only", async () => {
    getBookings.mockResolvedValue(rows);
    const el = await mount({
      variant: "compact",
      columns: "3",
      accentColor: "#ff0000"
    });
    const root = q(el, ".pms-root");
    expect(root.classList.contains("pms-v-compact")).toBe(true);
    expect(root.getAttribute("style")).toContain("--pms-cols:3");
    expect(root.getAttribute("style")).toContain(
      "--pms-accent-override:#ff0000"
    );
    el.accentColor = "red;background:url(x)";
    await flush();
    expect(q(el, ".pms-root").getAttribute("style")).not.toContain(
      "accent-override"
    );
  });

  it("hides the heading when switched off", async () => {
    getBookings.mockResolvedValue(rows);
    const el = await mount({ showHeading: false });
    expect(q(el, "c-pms-card").heading).toBe("");
  });
  it("shows an appointment as service, practitioner and time range", async () => {
    getBookings.mockResolvedValue([
      {
        id: "9",
        kind: "Appointment",
        serviceName: "Physio",
        practitionerName: "Dr Lee",
        siteName: "Clinic",
        timeZone: "Pacific/Auckland",
        startAt: "2030-01-05T20:00:00.000Z",
        endAt: "2030-01-05T21:00:00.000Z",
        status: "Confirmed",
        balance: 0
      }
    ]);
    const el = await mount();
    expect(q(el, ".pms-item-title").textContent).toBe("Physio · Dr Lee");
    // labels are stubbed by name in Jest, so only check the dates line is rendered
    expect(q(el, ".pms-small:not(.pms-extra)")).not.toBeNull();
  });
});
