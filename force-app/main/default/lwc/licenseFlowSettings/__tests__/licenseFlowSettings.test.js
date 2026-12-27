import { createElement } from "lwc";
import LightningConfirm from "lightning/confirm";
import LicenseFlowSettings from "c/licenseFlowSettings";
import getSettings from "@salesforce/apex/LicenseFlowWizardController.getSettings";
import getLicenseTypes from "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes";
import saveSettings from "@salesforce/apex/LicenseFlowWizardController.saveSettings";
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

const flush = () => new Promise((resolve) => setTimeout(resolve, 0)); // eslint-disable-line @lwc/lwc/no-async-operation
async function render() {
  getSettings.mockResolvedValue({
    Id: "a00",
    Is_Enabled__c: true,
    Dry_Run__c: true,
    Process_Mode__c: "SSO_And_KeepWarm",
    Daily_Job_Cron__c: "0 0 2 * * ?",
    Min_Available_Licenses__c: 1
  });
  getLicenseTypes.mockResolvedValue([]);
  const el = createElement("c-license-flow-settings", {
    is: LicenseFlowSettings
  });
  el.stats = { orgUrl: "https://x.my.salesforce.com" };
  document.body.appendChild(el);
  await flush();
  el.shadowRoot
    .querySelectorAll("lightning-input, lightning-combobox")
    .forEach((i) => {
      i.reportValidity = () => true;
    });
  return el;
}
const save = async (el) => {
  [...el.shadowRoot.querySelectorAll("lightning-button")]
    .find((b) => b.label === "Save")
    .click();
  await flush();
};
const setMode = (el, value) =>
  el.shadowRoot
    .querySelector("lightning-radio-group")
    .dispatchEvent(new CustomEvent("change", { detail: { value } }));

describe("c-license-flow-settings", () => {
  afterEach(() => {
    document.body.replaceChildren();
    jest.restoreAllMocks();
    saveSettings.mockReset();
  });

  it("sends only what changed, with the time as cron", async () => {
    const el = await render();
    saveSettings.mockResolvedValue();
    const time =
      el.shadowRoot.querySelector('lightning-input[type="time"]') ||
      [...el.shadowRoot.querySelectorAll("lightning-input")].find(
        (i) => i.type === "time"
      );
    time.dispatchEvent(
      new CustomEvent("change", { detail: { value: "03:15:00.000" } })
    );
    const radio = el.shadowRoot.querySelector('input[value="SSO_Only"]');
    radio.checked = true;
    radio.dispatchEvent(new CustomEvent("change"));
    await save(el);
    expect(saveSettings).toHaveBeenCalledWith({
      settings: {
        Daily_Job_Cron__c: "0 15 3 * * ?",
        Process_Mode__c: "SSO_Only"
      }
    });
  });

  it("asks before going live, and does nothing if declined", async () => {
    const el = await render();
    const open = jest.spyOn(LightningConfirm, "open").mockResolvedValue(false);
    setMode(el, "live");
    await save(el);
    expect(open).toHaveBeenCalled();
    expect(saveSettings).not.toHaveBeenCalled();
  });

  it("keeps edits on screen when saving fails", async () => {
    const el = await render();
    saveSettings.mockRejectedValue({ body: { message: "Confirm SSO first" } });
    setMode(el, "off");
    await save(el);
    expect(el.shadowRoot.querySelector("lightning-radio-group").value).toBe(
      "off"
    );
    expect(
      el.shadowRoot.querySelector('[role="status"]').textContent
    ).toContain("unsaved");
  });
});
