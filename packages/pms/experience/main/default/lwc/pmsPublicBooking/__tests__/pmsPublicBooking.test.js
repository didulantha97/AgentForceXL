import { LABELS } from "c/pmsUiLabels";
import { createElement } from "lwc";
import PmsPublicBooking from "c/pmsPublicBooking";
import getCatalog from "@salesforce/apex/PMS_PublicBookingController.getCatalog";
import submitEnquiry from "@salesforce/apex/PMS_PublicBookingController.submitEnquiry";
import searchStays from "@salesforce/apex/PMS_PublicBookingController.searchStays";

// The shared stylesheet module is CSS-only, which the Jest resolver cannot load.
jest.mock("c/pmsUiStyles", () => [], { virtual: true });
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getCatalog",
  () => {
    const { createApexTestWireAdapter } = require("@salesforce/sfdx-lwc-jest");
    return { default: createApexTestWireAdapter(jest.fn()) };
  },
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.searchStays",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.bookStay",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getAppointmentSlots",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.bookAppointment",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.submitEnquiry",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/PMS_PublicBookingController.getPayLink",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// eslint-disable-next-line @lwc/lwc/no-async-operation
const flush = () => new Promise((r) => setTimeout(r, 0));
const q = (el, s) => el.shadowRoot.querySelector(s);
const all = (el, s) => el.shadowRoot.querySelectorAll(s);
afterEach(() => {
  while (document.body.firstChild)
    document.body.removeChild(document.body.firstChild);
  jest.clearAllMocks();
});

const catalog = (extra = {}) => ({
  today: "2027-01-10",
  hotels: [{ id: "h1", name: "Seaside", checkIn: "15:00", checkOut: "11:00" }],
  services: [],
  practitioners: [],
  listings: [],
  clinicCurrency: "SEK",
  ...extra
});
const option = (id, extra = {}) => ({
  spaceTypeId: id,
  name: "Room " + id,
  available: 5,
  nights: 2,
  maxGuests: 2,
  gross: 1250,
  net: 1000,
  tax: 250,
  perNight: 625,
  currencyCode: "SEK",
  ...extra
});
const mount = async (props = {}, data = catalog()) => {
  const el = createElement("c-pms-public-booking", { is: PmsPublicBooking });
  Object.assign(el, props);
  document.body.appendChild(el);
  if (data) getCatalog.emit(data);
  await flush();
  return el;
};
const btn = (el, label) =>
  Array.from(all(el, "lightning-button")).find((b) => b.label === label);
// The Jest stubs return undefined from reportValidity(); a real valid field returns true.
const markValid = (el) =>
  all(el, "lightning-input, lightning-combobox, lightning-textarea").forEach(
    (f) =>
      Object.defineProperty(f, "reportValidity", {
        value: () => true,
        configurable: true
      })
  );
const search = async (el) => {
  markValid(el);
  btn(el, "Check availability").click();
  await flush();
};

describe("c-pms-public-booking", () => {
  it("renders the default heading, intro and card variant before the catalog loads", async () => {
    const el = await mount({}, null);
    expect(q(el, ".pms-title").textContent).toBe("Book online");
    expect(q(el, ".pms-intro").textContent).toContain("Pay securely by card");
    expect(q(el, ".pms").classList.contains("pms-v-card")).toBe(true);
    expect(q(el, "lightning-spinner")).not.toBeNull();
  });

  it("shows the stay search once the catalog loads", async () => {
    const el = await mount();
    expect(q(el, "lightning-spinner")).toBeNull();
    expect(q(el, ".pms-stay-search")).not.toBeNull();
    // a single mode and a single hotel need no tabs or hotel picker
    expect(q(el, ".pms-tabs")).toBeNull();
    expect(q(el, 'lightning-combobox[label="Hotel"]')).toBeNull();
  });

  it("shows a message when nothing is bookable", async () => {
    const el = await mount({}, catalog({ hotels: [] }));
    expect(q(el, ".pms-card").textContent).toContain("not open right now");
  });

  it("shows an alert when the catalog fails to load", async () => {
    const el = await mount({}, null);
    getCatalog.error({ message: "Site disabled" });
    await flush();
    expect(q(el, ".pms-alert").textContent).toBe("Site disabled");
    expect(q(el, "lightning-spinner")).toBeNull();
  });

  it("offers tabs when several booking modes exist", async () => {
    const el = await mount(
      {},
      catalog({ services: [{ id: "s1", name: "Massage", minutes: 30 }] })
    );
    expect(all(el, "button.pms-tab")).toHaveLength(2);
  });

  it("applies the variant class and falls back to card for unknown values", async () => {
    const el = await mount({ variant: "list" });
    expect(q(el, ".pms").classList.contains("pms-v-list")).toBe(true);
    el.variant = "bogus";
    await flush();
    expect(q(el, ".pms").classList.contains("pms-v-card")).toBe(true);
  });

  it("sets a valid accent colour and drops an unsafe one", async () => {
    const el = await mount({ accentColor: "#12ab34" });
    expect(q(el, ".pms").getAttribute("style")).toContain(
      "--pms-accent:#12ab34"
    );
    el.accentColor = "red; background:url(x)";
    await flush();
    expect(q(el, ".pms").getAttribute("style") || "").not.toContain(
      "--pms-accent"
    );
    el.accentColor = "rgb(10, 20, 30)";
    await flush();
    expect(q(el, ".pms").getAttribute("style")).toContain(
      "--pms-accent:rgb(10, 20, 30)"
    );
  });

  it("searches stays and lists the results with totals", async () => {
    searchStays.mockResolvedValue([
      option("t1"),
      option("t2", { available: 0 }),
      option("t3", { available: 1 })
    ]);
    const el = await mount();
    await search(el);
    expect(searchStays).toHaveBeenCalledWith({
      siteId: "h1",
      checkIn: "2027-01-10",
      checkOut: "2027-01-11",
      guests: 2
    });
    expect(all(el, "article.pms-option")).toHaveLength(3);
    expect(
      Array.from(all(el, "lightning-button")).filter((b) => b.label === "Book")
    ).toHaveLength(2);
    expect(q(el, ".pms-badge").textContent).toBe("Sold out");
    expect(q(el, ".pms-few").textContent).toContain("Only 1 left");
  });

  it("tells the guest when every option is sold out", async () => {
    searchStays.mockResolvedValue([option("t1", { available: 0 })]);
    const el = await mount();
    await search(el);
    expect(q(el, ".pms-muted").textContent).toContain("Nothing is free");
  });

  it("shows the error state when the search fails and allows a retry", async () => {
    searchStays.mockRejectedValueOnce({ body: { message: "Channel down" } });
    const el = await mount();
    await search(el);
    expect(q(el, ".pms-alert").textContent).toBe("Channel down");
    expect(all(el, "article.pms-option")).toHaveLength(0);
    expect(btn(el, "Check availability").disabled).toBe(false);
    searchStays.mockResolvedValueOnce([option("t1")]);
    await search(el);
    expect(q(el, ".pms-alert")).toBeNull();
    expect(all(el, "article.pms-option")).toHaveLength(1);
  });

  it("moves to the details step when a stay is chosen", async () => {
    searchStays.mockResolvedValue([option("t1")]);
    const el = await mount();
    await search(el);
    btn(el, "Book").click();
    await flush();
    expect(q(el, ".pms-stay-search")).toBeNull();
    expect(q(el, 'lightning-input[data-field="firstName"]')).not.toBeNull();
  });

  describe("step indicator", () => {
    const steps = (el) => Array.from(all(el, ".pms-steps li"));
    const active = (el) =>
      steps(el).filter((li) => li.getAttribute("aria-current") === "step");

    it("renders Search, Details, Extras, Payment, Confirmed with Search active", async () => {
      const el = await mount();
      expect(steps(el).map((li) => li.textContent.trim())).toEqual([
        LABELS.stepSearch,
        LABELS.stepDetails,
        LABELS.stepExtras,
        LABELS.stepPayment,
        LABELS.stepConfirmed
      ]);
      expect(active(el)).toHaveLength(1);
      expect(active(el)[0].textContent.trim()).toBe(LABELS.stepSearch);
      expect(active(el)[0].classList.contains("pms-step_on")).toBe(true);
    });

    it("advances to Details when a stay is chosen", async () => {
      searchStays.mockResolvedValue([option("t1")]);
      const el = await mount();
      await search(el);
      btn(el, "Book").click();
      await flush();
      expect(active(el)).toHaveLength(1);
      expect(active(el)[0].textContent.trim()).toBe(LABELS.stepDetails);
    });

    const labelsOf = (el) => steps(el).map((li) => li.textContent.trim());
    const home1 = {
      id: "u1",
      name: "Flat 1",
      rent: 9000,
      currencyCode: "SEK"
    };

    it("stay with showExtras off has no Extras step", async () => {
      const el = await mount({ showExtras: false });
      expect(labelsOf(el)).toEqual([
        LABELS.stepSearch,
        LABELS.stepDetails,
        LABELS.stepPayment,
        LABELS.stepConfirmed
      ]);
    });

    it("stay with showExtras on (or unset, the default) includes Extras before Payment", async () => {
      const el = await mount({ showExtras: true });
      expect(labelsOf(await mount())).toEqual(labelsOf(el));
      expect(labelsOf(el)).toEqual([
        LABELS.stepSearch,
        LABELS.stepDetails,
        LABELS.stepExtras,
        LABELS.stepPayment,
        LABELS.stepConfirmed
      ]);
    });

    it("homes have no Payment step and Confirmed is last", async () => {
      const el = await mount(
        { showExtras: true },
        catalog({ hotels: [], listings: [home1] })
      );
      expect(labelsOf(el)).toEqual([
        LABELS.stepSearch,
        LABELS.stepDetails,
        LABELS.stepConfirmed
      ]);
    });

    it("Confirmed is the last step and current when the booking is done", async () => {
      submitEnquiry.mockResolvedValue("00001");
      const el = await mount({}, catalog({ hotels: [], listings: [home1] }));
      btn(el, "Request a viewing").click();
      await flush();
      markValid(el);
      const submit = Array.from(all(el, "lightning-button")).find(
        (b) => b.variant === "brand"
      );
      submit.click();
      await flush();
      expect(submitEnquiry).toHaveBeenCalledTimes(1);
      const labels = labelsOf(el);
      expect(labels[labels.length - 1]).toBe(LABELS.stepConfirmed);
      expect(active(el)).toHaveLength(1);
      expect(active(el)[0].textContent.trim()).toBe(LABELS.stepConfirmed);
    });

    it("is hidden while the catalog is loading", async () => {
      const el = await mount({}, null);
      expect(q(el, ".pms-steps")).toBeNull();
    });
  });

  describe("hero options", () => {
    it("hideHero removes the hero header but keeps the steps bar", async () => {
      const el = await mount({ hideHero: true });
      expect(q(el, ".pms-header")).toBeNull();
      expect(q(el, ".pms-title")).toBeNull();
      expect(q(el, ".pms-steps-bar .pms-steps")).not.toBeNull();
      expect(all(el, ".pms-steps li").length).toBeGreaterThanOrEqual(4);
    });

    it("shows the hero by default", async () => {
      const el = await mount();
      expect(q(el, ".pms-header .pms-title")).not.toBeNull();
    });

    it("overlapHero adds pms-overlap to the root", async () => {
      expect(
        (await mount({ overlapHero: true })).shadowRoot
          .querySelector(".pms")
          .classList.contains("pms-overlap")
      ).toBe(true);
      expect(
        (await mount()).shadowRoot
          .querySelector(".pms")
          .classList.contains("pms-overlap")
      ).toBe(false);
    });
  });

  describe("showPhotos", () => {
    const run = async (props) => {
      searchStays.mockResolvedValue([
        option("t1", { photoUrl: "https://cdn.example.com/a.jpg" }),
        option("t2", { photoUrl: "http://cdn.example.com/b.jpg" }),
        option("t3", { photoUrl: "javascript:alert(1)" }), // eslint-disable-line no-script-url
        option("t4", { photoUrl: "//cdn.example.com/c.jpg" }),
        option("t5")
      ]);
      const el = await mount(props);
      await search(el);
      return el;
    };

    it("renders no photos by default", async () => {
      expect(all(await run({}), "img.pms-photo")).toHaveLength(0);
    });

    it("renders only https photo URLs when switched on", async () => {
      const el = await run({ showPhotos: true });
      const imgs = all(el, "img.pms-photo");
      expect(imgs).toHaveLength(1);
      expect(imgs[0].getAttribute("src")).toBe("https://cdn.example.com/a.jpg");
    });

    it("accepts the string true and treats false as off", async () => {
      expect(
        all(await run({ showPhotos: "true" }), "img.pms-photo")
      ).toHaveLength(1);
      expect(
        all(await run({ showPhotos: false }), "img.pms-photo")
      ).toHaveLength(0);
      expect(
        all(await run({ showPhotos: "false" }), "img.pms-photo")
      ).toHaveLength(0);
    });
  });

  describe("showPriceBreakdown", () => {
    it("hides net and tax by default", async () => {
      searchStays.mockResolvedValue([option("t1")]);
      const el = await mount();
      await search(el);
      expect(q(el, ".pms-small")).toBeNull();
    });

    it("accepts the string true", async () => {
      searchStays.mockResolvedValue([option("t1")]);
      const el = await mount({ showPriceBreakdown: "true" });
      await search(el);
      expect(all(el, ".pms-small")).toHaveLength(1);
    });

    it("shows net and tax for available options only when on", async () => {
      searchStays.mockResolvedValue([
        option("t1"),
        option("t2", { available: 0 })
      ]);
      const el = await mount({ showPriceBreakdown: true });
      await search(el);
      const lines = all(el, ".pms-small");
      expect(lines).toHaveLength(1);
      expect(lines[0].textContent).toContain("tax");
    });
  });
});
