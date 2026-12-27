import { createElement } from "lwc";
import LicenseFlowApp from "c/licenseFlowApp";
import getDashboardStats from "@salesforce/apex/LicenseFlowDashboardController.getDashboardStats";
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getDashboardStats",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

// The real child tabs render here; give them just enough to do so.
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes",
  () => ({ default: jest.fn(() => Promise.resolve([])) }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getSchedulerStatus",
  () => ({ default: jest.fn(() => Promise.resolve({})) }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getRecentSwapLogs",
  () => ({ default: jest.fn(() => Promise.resolve([])) }),
  { virtual: true }
);

const flush = () => new Promise((resolve) => setTimeout(resolve, 0)); // eslint-disable-line @lwc/lwc/no-async-operation
const LIVE = {
  canManage: true,
  setupComplete: true,
  isEnabled: true,
  isDryRun: false
};

async function render(stats) {
  getDashboardStats.mockResolvedValue(stats);
  const el = createElement("c-license-flow-app", { is: LicenseFlowApp });
  document.body.appendChild(el);
  await flush();
  return el;
}
const q = (el, s) => el.shadowRoot.querySelector(s);
const activeTab = (el) => q(el, "lightning-tabset").activeTabValue;

describe("c-license-flow-app", () => {
  afterEach(() => {
    document.body.replaceChildren();
    jest.clearAllMocks();
  });

  it("opens on setup until setup is finished, then on overview", async () => {
    const el = await render({ ...LIVE, setupComplete: false });
    expect(activeTab(el)).toBe("setup");

    getDashboardStats.mockResolvedValue(LIVE);
    q(el, "c-license-flow-setup-wizard").dispatchEvent(
      new CustomEvent("changed", { detail: { setupFinished: true } })
    );
    await flush();
    expect(q(el, "c-license-flow-setup-wizard")).toBeNull();
    expect(activeTab(el)).toBe("overview");
  });

  it("can send the user back to a tab they left by clicking", async () => {
    const el = await render(LIVE);
    expect(activeTab(el)).toBe("overview");
    const settings = [...el.shadowRoot.querySelectorAll("lightning-tab")].find(
      (t) => t.value === "settings"
    );
    settings.dispatchEvent(new CustomEvent("active"));
    await flush();
    expect(activeTab(el)).toBe("settings");
    q(el, "c-license-flow-dashboard").dispatchEvent(
      new CustomEvent("navigate", { detail: "overview" })
    );
    await flush();
    expect(activeTab(el)).toBe("overview");
  });

  it("hides admin tabs from viewers", async () => {
    const el = await render({
      ...LIVE,
      canManage: false,
      setupComplete: false
    });
    const tabs = [...el.shadowRoot.querySelectorAll("lightning-tab")].map(
      (t) => t.value
    );
    expect(tabs).toEqual(["overview", "users", "help"]);
  });

  it("never claims to be live when status could not be loaded", async () => {
    getDashboardStats.mockRejectedValue({ body: { message: "No access" } });
    const el = createElement("c-license-flow-app", { is: LicenseFlowApp });
    document.body.appendChild(el);
    await flush();
    expect(q(el, ".slds-badge")).toBeNull();
    expect(q(el, '[role="alert"]').textContent).toContain("No access");
  });
});
