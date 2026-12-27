import { createElement } from "lwc";
import LicenseFlowSetupWizard from "c/licenseFlowSetupWizard";
import getSettings from "@salesforce/apex/LicenseFlowWizardController.getSettings";
import getLicenseTypes from "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes";
import saveSettings from "@salesforce/apex/LicenseFlowWizardController.saveSettings";
import finishSetup from "@salesforce/apex/LicenseFlowWizardController.finishSetup";
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.getSettings",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.saveSettings",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.finishSetup",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const flush = () => new Promise((resolve) => setTimeout(resolve, 0)); // eslint-disable-line @lwc/lwc/no-async-operation
const FRESH = {
  canManage: true,
  ssoConfirmed: true,
  isConfigured: true,
  setupComplete: false,
  totalManaged: 0,
  minAvailable: 1,
  licenseType: "Salesforce"
};

async function render(stats) {
  getSettings.mockResolvedValue({
    Managed_License_Name__c: "Salesforce",
    Min_Available_Licenses__c: 1,
    Inactivity_Threshold_Hours__c: 6,
    SSO_Confirmed__c: stats.ssoConfirmed
  });
  getLicenseTypes.mockResolvedValue([
    { name: "Salesforce", total: 10, used: 8 }
  ]);
  const el = createElement("c-license-flow-setup-wizard", {
    is: LicenseFlowSetupWizard
  });
  el.stats = stats;
  document.body.appendChild(el);
  await flush();
  el.shadowRoot.querySelectorAll("[data-field]").forEach((i) => {
    i.reportValidity = () => true;
  });
  return el;
}
const button = (el, label) =>
  [...el.shadowRoot.querySelectorAll("lightning-button")].find(
    (b) => b.label === label
  );

describe("c-license-flow-setup-wizard", () => {
  afterEach(() => {
    document.body.replaceChildren();
    jest.clearAllMocks();
  });

  it("stays on the step and reports the reason when saving fails", async () => {
    const el = await render(FRESH);
    const toast = jest.fn();
    const changed = jest.fn();
    el.addEventListener("lightning__showtoast", toast);
    el.addEventListener("changed", changed);
    saveSettings.mockRejectedValue({ body: { message: "Too many" } });

    button(el, "Save and Continue").click();
    await flush();

    expect(toast.mock.calls[0][0].detail).toMatchObject({
      variant: "error",
      message: "Too many"
    });
    expect(changed).not.toHaveBeenCalled();
    expect(button(el, "Save and Continue")).toBeTruthy();
  });

  it("moves on to enrolling users once the target is saved", async () => {
    const el = await render(FRESH);
    saveSettings.mockResolvedValue();
    button(el, "Save and Continue").click();
    await flush();
    const users = el.shadowRoot.querySelector("c-license-flow-users");
    expect(users).toBeTruthy();
    expect(users.canManage).toBe(true);
  });

  it("finishes as a dry run when asked to", async () => {
    const el = await render({ ...FRESH, totalManaged: 3 });
    const changed = jest.fn();
    el.addEventListener("changed", changed);
    finishSetup.mockResolvedValue();
    button(el, "Start With a Dry Run").click();
    await flush();
    expect(finishSetup).toHaveBeenCalledWith({ goLive: false });
    expect(changed.mock.calls[0][0].detail.setupFinished).toBe(true);
  });
});
