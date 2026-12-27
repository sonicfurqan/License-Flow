import { LightningElement, api } from "lwc";
import LightningConfirm from "lightning/confirm";
import getSettings from "@salesforce/apex/LicenseFlowWizardController.getSettings";
import getLicenseTypes from "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes";
import saveSettings from "@salesforce/apex/LicenseFlowWizardController.saveSettings";
import {
  cronToTime,
  errorMessage,
  timeToCron,
  toast,
  toastError
} from "c/licenseFlowUtils";

const PROCESS_MODES = [
  {
    value: "SSO_And_KeepWarm",
    label: "Take them last (recommended)",
    description: "They are only deactivated when nobody else is idle."
  },
  {
    value: "Keep_Warm",
    label: "Take them last, and only at night",
    description:
      "Fewest interruptions. The target can be missed during the day."
  },
  {
    value: "SSO_Only",
    label: "Treat everyone the same",
    description: "Whoever has been idle longest goes first."
  }
];

const MODES = {
  off: { Is_Enabled__c: false },
  dryRun: { Is_Enabled__c: true, Dry_Run__c: true },
  live: { Is_Enabled__c: true, Dry_Run__c: false }
};

export default class LicenseFlowSettings extends LightningElement {
  @api stats;

  settings = {};
  changes = {}; // only what was edited; that's all we send
  licenseTypes = [];
  isLoading = true;
  isSaving = false;
  error;

  modeOptions = [
    {
      label: "Live: deactivate idle users when licenses run short",
      value: "live"
    },
    { label: "Dry run: log what would happen, change nobody", value: "dryRun" },
    { label: "Off", value: "off" }
  ];

  sampleBody =
    '{ "identifier": "jdoe@example.com", "identifierType": "Email", "reason": "Slack button" }';

  connectedCallback() {
    this.refresh();
  }

  /** Reload from the server. Called by the parent too, so keep any edits in progress. */
  @api
  async refresh() {
    try {
      const [settings, licenseTypes] = await Promise.all([
        getSettings(),
        getLicenseTypes()
      ]);
      this.licenseTypes = licenseTypes;
      this.settings = { ...settings, ...this.changes };
      this.error = undefined;
    } catch (e) {
      this.error = errorMessage(e);
    } finally {
      this.isLoading = false;
    }
  }

  handleDiscard() {
    this.changes = {};
    return this.refresh();
  }

  get isDirty() {
    return Object.keys(this.changes).length > 0;
  }

  get saveLabel() {
    return this.isSaving ? "Saving…" : "Save";
  }

  get mode() {
    if (!this.settings.Is_Enabled__c) return "off";
    return this.settings.Dry_Run__c ? "dryRun" : "live";
  }

  get processModes() {
    return PROCESS_MODES.map((m) => ({
      ...m,
      checked: m.value === this.settings.Process_Mode__c
    }));
  }

  get licenseOptions() {
    return this.licenseTypes.map((l) => ({
      label: `${l.name} (${l.total - l.used} of ${l.total} free)`,
      value: l.name
    }));
  }

  get isDailySchedule() {
    // Judge the saved value, so the input doesn't swap while someone is typing.
    return "Daily_Job_Cron__c" in this.changes
      ? this._wasDaily
      : this.jobTime !== null;
  }

  get jobTime() {
    return cronToTime(this.settings.Daily_Job_Cron__c);
  }

  get endpoint() {
    return `${this.stats.orgUrl}/services/apexrest/licenseflow/v1/reactivate`;
  }

  edit(values) {
    this._wasDaily = this.isDailySchedule;
    this.changes = { ...this.changes, ...values };
    this.settings = { ...this.settings, ...values };
  }

  handleModeChange(event) {
    this.edit(MODES[event.detail.value]);
  }

  handleTimeChange(event) {
    this.edit({ Daily_Job_Cron__c: timeToCron(event.detail.value) });
  }

  handleChange(event) {
    const { type, value, checked, dataset } = event.target;
    let next = value;
    if (type === "toggle" || type === "checkbox") next = checked;
    else if (type === "number") next = value === "" ? null : Number(value);
    this.edit({ [dataset.field]: next });
  }

  async handleSave() {
    const inputs = [
      ...this.template.querySelectorAll("lightning-input, lightning-combobox")
    ];
    const invalid = inputs.filter((input) => !input.reportValidity());
    if (invalid.length) {
      invalid[0].focus();
      return;
    }
    if (!this.isDirty) {
      toast(this, "Nothing to save", "You haven't changed anything.", "info");
      return;
    }
    if (this.mode === "live" && "Dry_Run__c" in this.changes) {
      const confirmed = await LightningConfirm.open({
        label: "Go live?",
        message:
          "Idle users will be deactivated whenever free licenses fall below your target.",
        theme: "warning"
      });
      if (!confirmed) return;
    }
    this.isSaving = true;
    try {
      await saveSettings({ settings: this.changes });
      this.changes = {};
      toast(this, "Settings saved", "They apply from the next check.");
      this.dispatchEvent(new CustomEvent("changed"));
      await this.refresh();
    } catch (e) {
      toastError(this, "Settings not saved", e); // edits stay on screen
    } finally {
      this.isSaving = false;
    }
  }

  async copyEndpoint() {
    try {
      await navigator.clipboard.writeText(this.endpoint);
      toast(this, "Copied", this.endpoint);
    } catch {
      toast(
        this,
        "Couldn't copy",
        "Select the endpoint and copy it by hand.",
        "warning"
      );
    }
  }
}
