import { createElement } from "lwc";
import LightningConfirm from "lightning/confirm";
import LicenseFlowDashboard from "c/licenseFlowDashboard";
import getRecentSwapLogs from "@salesforce/apex/LicenseFlowDashboardController.getRecentSwapLogs";
import getSchedulerStatus from "@salesforce/apex/LicenseFlowDashboardController.getSchedulerStatus";
import getPreview from "@salesforce/apex/LicenseFlowDashboardController.getPreview";
import runJobNow from "@salesforce/apex/LicenseFlowWizardController.runJobNow";
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getRecentSwapLogs",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getSchedulerStatus",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getPreview",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.scheduleJob",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.abortJob",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.runJobNow",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.syncAllUsers",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.getJobStatus",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const flush = () => new Promise((resolve) => setTimeout(resolve, 0)); // eslint-disable-line @lwc/lwc/no-async-operation
const SHORT = {
  canManage: true,
  setupComplete: true,
  isEnabled: true,
  isDryRun: false,
  availableLicenses: 0,
  totalLicenses: 10,
  minAvailable: 2
};

async function render(stats, isScheduled = true) {
  getRecentSwapLogs.mockResolvedValue([
    { Id: "1", Action__c: "Deactivate", Dry_Run__c: true }
  ]);
  getSchedulerStatus.mockResolvedValue({ isScheduled });
  getPreview.mockResolvedValue({
    deactivateCount: 1,
    candidates: [{ userName: "Ann", willDeactivate: true }]
  });
  runJobNow.mockResolvedValue({ deactivateCount: 1 });
  const el = createElement("c-license-flow-dashboard", {
    is: LicenseFlowDashboard
  });
  el.stats = stats;
  document.body.appendChild(el);
  await flush();
  return el;
}
const runNow = async (el) => {
  [...el.shadowRoot.querySelectorAll("lightning-button")]
    .find((b) => b.label === "Run Now")
    .click();
  await flush();
};
const banner = (el) =>
  el.shadowRoot.querySelector(".slds-scoped-notification").textContent;

describe("c-license-flow-dashboard", () => {
  afterEach(() => {
    document.body.replaceChildren();
    jest.restoreAllMocks();
  });

  it("names who will be deactivated and stops if declined", async () => {
    const el = await render(SHORT);
    const open = jest.spyOn(LightningConfirm, "open").mockResolvedValue(false);
    runJobNow.mockClear();
    await runNow(el);
    expect(open.mock.calls[0][0].message).toContain("Ann");
    expect(runJobNow).not.toHaveBeenCalled();
  });

  it("needs no confirmation in dry run", async () => {
    const el = await render({ ...SHORT, isDryRun: true });
    const open = jest.spyOn(LightningConfirm, "open");
    await runNow(el);
    expect(open).not.toHaveBeenCalled();
    expect(runJobNow).toHaveBeenCalled();
  });

  it("labels dry-run decisions as such", async () => {
    const el = await render(SHORT);
    expect(
      el.shadowRoot.querySelector("lightning-datatable").data[0].actionLabel
    ).toBe("Would deactivate (dry run)");
  });

  it("says the most important thing in the banner", async () => {
    expect(banner(await render(SHORT))).toContain("2 short");
    expect(banner(await render(SHORT, false))).toContain("nightly job is off");
    expect(banner(await render({ ...SHORT, isEnabled: false }))).toContain(
      "is off"
    );
    expect(banner(await render({ ...SHORT, availableLicenses: 3 }))).toContain(
      "On target"
    );
  });
});
