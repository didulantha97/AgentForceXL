import { createElement } from "lwc";
import PmsMyExtras from "c/pmsMyExtras";
import { LABELS } from "c/pmsUiLabels";
import getMyExtras from "@salesforce/apex/PMS_PortalExtrasController.getMyExtras";
import getBookingExtras from "@salesforce/apex/PMS_PortalExtrasController.getBookingExtras";
import addPortalExtras from "@salesforce/apex/PMS_PortalExtrasController.addExtras";
import removePortalExtra from "@salesforce/apex/PMS_PortalExtrasController.removeExtra";
import getGuestExtras from "@salesforce/apex/PMS_GuestCheckInController.getExtras";
import addGuestExtras from "@salesforce/apex/PMS_GuestCheckInController.addExtras";

jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.getMyExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.getBookingExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.addExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PortalExtrasController.removeExtra",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.getExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.addExtras",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_GuestCheckInController.removeExtra",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const mount = async (props = {}) => {
  const el = createElement("c-pms-my-extras", { is: PmsMyExtras });
  Object.assign(el, props);
  document.body.appendChild(el);
  await flush();
  return el;
};
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);

const offer = (id, extra = {}) => ({
  extraId: id,
  name: "Extra " + id,
  description: "Nice",
  pricingBasis: "Per Night",
  unitGross: 125,
  currencyCode: "SEK",
  payAtProperty: false,
  qtyOnBooking: 0,
  maxAddQty: 4,
  soldOut: false,
  pastCutOff: false,
  removable: false,
  ...extra
});
const booking = (offers, id = "b1") => ({
  bookingId: id,
  title: "Seaside (B-1)",
  startAt: "2027-02-01T14:00:00.000Z",
  endAt: "2027-02-03T10:00:00.000Z",
  currencyCode: "SEK",
  offers
});

afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

describe("c-pms-my-extras", () => {
  it("shows a skeleton while loading", async () => {
    getMyExtras.mockReturnValue(new Promise(() => {}));
    const el = await mount();
    expect(q(el, "c-pms-skeleton")).not.toBeNull();
  });

  it("lists the extras of each upcoming stay with a price and basis", async () => {
    getMyExtras.mockResolvedValue([booking([offer("x1"), offer("x2")])]);
    const el = await mount();
    expect(getMyExtras).toHaveBeenCalledWith({ context: "portal" });
    expect(all(el, "li.pms-item")).toHaveLength(2);
    expect(q(el, ".pms-group-title").textContent).toBe("Seaside (B-1)");
    expect(q(el, "li.pms-item").textContent).toContain("Extra x1");
  });

  it("shows the empty state, with custom text", async () => {
    getMyExtras.mockResolvedValue([]);
    const el = await mount({ emptyText: "Nothing today" });
    expect(q(el, "c-pms-empty-state").message).toBe("Nothing today");
  });

  it("shows an error panel that retries", async () => {
    getMyExtras.mockRejectedValueOnce({ body: { message: "Boom" } });
    const el = await mount();
    const panel = q(el, "c-pms-error-panel");
    expect(panel.message).toBe("Boom");
    getMyExtras.mockResolvedValue([booking([offer("x1")])]);
    panel.dispatchEvent(new CustomEvent("retry"));
    await flush();
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("applies variant, max items, hidden heading and a safe accent only", async () => {
    getMyExtras.mockResolvedValue([
      booking([offer("x1")], "b1"),
      booking([offer("x2")], "b2")
    ]);
    const el = await mount({
      variant: "list",
      maxItems: 1,
      showHeading: false,
      accentColor: "#112233"
    });
    expect(q(el, ".pms-root").classList.contains("pms-v-list")).toBe(true);
    expect(all(el, ".pms-group")).toHaveLength(1);
    expect(q(el, "c-pms-card").heading).toBe("");
    expect(q(el, ".pms-root").getAttribute("style")).toContain("#112233");
    el.accentColor = "red;background:url(x)";
    await flush();
    expect(q(el, ".pms-root").getAttribute("style")).not.toContain(
      "accent-override"
    );
  });

  it("adds an extra with the chosen quantity and no price, then shows what is on the booking", async () => {
    getMyExtras.mockResolvedValue([booking([offer("x1")])]);
    addPortalExtras.mockResolvedValue({
      ...booking([offer("x1", { qtyOnBooking: 2, removable: true })]),
      addedGross: 250
    });
    const el = await mount();
    const qty = q(el, "lightning-input.pms-qty");
    qty.dispatchEvent(new CustomEvent("change", { detail: { value: "2" } }));
    await flush();
    const add = Array.from(all(el, "lightning-button")).find(
      (b) => b.label === LABELS.extrasAdd
    );
    add.click();
    await flush();
    expect(addPortalExtras).toHaveBeenCalledTimes(1);
    const args = addPortalExtras.mock.calls[0][0];
    expect(args.bookingId).toBe("b1");
    expect(args.context).toBe("portal");
    expect(JSON.parse(args.selectionsJson)).toEqual([
      { extraId: "x1", qty: 2 }
    ]);
    expect(args.selectionsJson).not.toContain("price");
    expect(q(el, "li.pms-item").textContent).toContain(LABELS.extrasOnBooking);
    expect(q(el, ".pms-notice")).not.toBeNull();
  });

  it("clamps the quantity to what the server says is left", async () => {
    getMyExtras.mockResolvedValue([booking([offer("x1", { maxAddQty: 3 })])]);
    addPortalExtras.mockResolvedValue(booking([offer("x1")]));
    const el = await mount();
    q(el, "lightning-input.pms-qty").dispatchEvent(
      new CustomEvent("change", { detail: { value: "50" } })
    );
    await flush();
    Array.from(all(el, "lightning-button"))
      .find((b) => b.label === LABELS.extrasAdd)
      .click();
    await flush();
    expect(
      JSON.parse(addPortalExtras.mock.calls[0][0].selectionsJson)[0].qty
    ).toBe(3);
  });

  it("shows the server's refusal and keeps the list", async () => {
    getMyExtras.mockResolvedValue([booking([offer("x1")])]);
    addPortalExtras.mockRejectedValue({ body: { message: "Sold out" } });
    const el = await mount();
    Array.from(all(el, "lightning-button"))
      .find((b) => b.label === LABELS.extrasAdd)
      .click();
    await flush();
    expect(q(el, "c-pms-error-panel").message).toBe("Sold out");
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("ignores a second click while an add is running", async () => {
    getMyExtras.mockResolvedValue([booking([offer("x1")])]);
    let release;
    addPortalExtras.mockReturnValue(
      new Promise((r) => {
        release = r;
      })
    );
    const el = await mount();
    const add = Array.from(all(el, "lightning-button")).find(
      (b) => b.label === LABELS.extrasAdd
    );
    add.click();
    add.click();
    await flush();
    expect(addPortalExtras).toHaveBeenCalledTimes(1);
    release(booking([offer("x1")]));
    await flush();
  });

  it("offers Remove only when the server says it is removable, and removes", async () => {
    getMyExtras.mockResolvedValue([
      booking([
        offer("x1", { qtyOnBooking: 1, removable: true, maxAddQty: 0 }),
        offer("x2", { qtyOnBooking: 1, removable: false, maxAddQty: 0 })
      ])
    ]);
    removePortalExtra.mockResolvedValue(
      booking([offer("x1"), offer("x2", { qtyOnBooking: 1, maxAddQty: 0 })])
    );
    const el = await mount();
    const removes = Array.from(all(el, "lightning-button")).filter(
      (b) => b.label === LABELS.extrasRemove
    );
    expect(removes).toHaveLength(1);
    removes[0].click();
    await flush();
    expect(removePortalExtra).toHaveBeenCalledWith({
      bookingId: "b1",
      extraId: "x1",
      context: "portal"
    });
  });

  it("explains sold out and closed extras and offers no add button", async () => {
    getMyExtras.mockResolvedValue([
      booking([
        offer("x1", { soldOut: true, maxAddQty: 0 }),
        offer("x2", { pastCutOff: true, maxAddQty: 0 })
      ])
    ]);
    const el = await mount();
    expect(
      Array.from(all(el, "lightning-button")).filter(
        (b) => b.label === LABELS.extrasAdd
      )
    ).toHaveLength(0);
    const text = q(el, ".pms-items").textContent;
    expect(text).toContain(LABELS.extrasSoldOut);
    expect(text).toContain(LABELS.extrasClosed);
  });

  it("marks pay-at-property extras", async () => {
    getMyExtras.mockResolvedValue([
      booking([offer("x1", { payAtProperty: true })])
    ]);
    const el = await mount();
    expect(q(el, "li.pms-item").textContent).toContain(
      LABELS.extrasPayAtProperty
    );
  });

  it("loads a single stay at check-in when given a booking id", async () => {
    getBookingExtras.mockResolvedValue(booking([offer("x1")]));
    const el = await mount({ bookingId: "b9", context: "checkin" });
    expect(getBookingExtras).toHaveBeenCalledWith({
      bookingId: "b9",
      context: "checkin"
    });
    expect(getMyExtras).not.toHaveBeenCalled();
    expect(all(el, "li.pms-item")).toHaveLength(1);
  });

  it("uses the id + key guest path when an access key is given", async () => {
    getGuestExtras.mockResolvedValue(booking([offer("x1")]));
    addGuestExtras.mockResolvedValue(booking([offer("x1")]));
    const el = await mount({
      bookingId: "b9",
      accessKey: "k".repeat(64),
      context: "checkin"
    });
    expect(getGuestExtras).toHaveBeenCalledWith({
      bookingId: "b9",
      key: "k".repeat(64)
    });
    expect(getBookingExtras).not.toHaveBeenCalled();
    Array.from(all(el, "lightning-button"))
      .find((b) => b.label === LABELS.extrasAdd)
      .click();
    await flush();
    expect(addGuestExtras.mock.calls[0][0].key).toBe("k".repeat(64));
    expect(addPortalExtras).not.toHaveBeenCalled();
  });
});
