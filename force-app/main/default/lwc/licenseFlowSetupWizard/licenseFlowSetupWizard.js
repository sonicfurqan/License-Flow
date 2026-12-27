import { LightningElement, api } from "lwc";
import { NavigationMixin } from "lightning/navigation";
import LightningConfirm from "lightning/confirm";
import getSettings from "@salesforce/apex/LicenseFlowWizardController.getSettings";
import getLicenseTypes from "@salesforce/apex/LicenseFlowWizardController.getLicenseTypes";
import saveSettings from "@salesforce/apex/LicenseFlowWizardController.saveSettings";
import finishSetup from "@salesforce/apex/LicenseFlowWizardController.finishSetup";
import { plural, toast, toastError } from "c/licenseFlowUtils";

const STEPS = ["sso", "target", "users", "launch"];

export default class LicenseFlowSetupWizard extends NavigationMixin(
  LightningElement
) {
  @api stats;

  settings = {};
  licenseTypes = [];
  openStep;
  isBusy = false;

  connectedCallback() {
    this.openStep = this.firstUnfinished;
    this.loadSettings();
  }

  async loadSettings() {
    try {
      const [settings, licenseTypes] = await Promise.all([
        getSettings(),
        getLicenseTypes()
      ]);
      this.settings = { ...settings };
      this.licenseTypes = licenseTypes;
    } catch (e) {
      toastError(this, "Settings could not be loaded", e);
    }
  }

  // ─── Checklist ────────────────────────────────────────────────

  get done() {
    return {
      sso: this.stats.ssoConfirmed || this.stats.restEnabled,
      target: this.stats.isConfigured && !!this.targetSaved,
      users: this.stats.totalManaged > 0,
      launch: this.stats.setupComplete
    };
  }

  // The settings row also appears when only SSO was ticked, but by then the target
  // still holds safe defaults, so an enrolled user or an explicit save counts as chosen.
  get targetSaved() {
    return this._targetSaved || this.stats.totalManaged > 0;
  }
  _targetSaved = false;

  get firstUnfinished() {
    return STEPS.find((name) => !this.done[name]);
  }

  get finishedCount() {
    return STEPS.filter((name) => this.done[name]).length;
  }

  get progress() {
    return (this.finishedCount / STEPS.length) * 100;
  }

  get progressLabel() {
    return `${this.finishedCount} of ${STEPS.length} steps done.`;
  }

  get steps() {
    const s = this.stats;
    const text = {
      sso: [
        "Make sure users can get back in",
        "Connect single sign-on so returning users are reactivated."
      ],
      target: [
        "Choose your license target",
        this.done.target
          ? `Keep ${s.minAvailable} ${s.licenseType} free. Users qualify after ${this.settings.Inactivity_Threshold_Hours__c} idle hours.`
          : "Three questions. Everything else has a sensible default."
      ],
      users: [
        "Enroll users",
        this.done.users
          ? `${plural(s.totalManaged, "user")} enrolled.`
          : "Pick who LicenseFlow may deactivate."
      ],
      launch: ["Preview and start", "See who would be affected, then start."]
    };
    return STEPS.map((name) => {
      const [title, summary] = text[name];
      const isOpen = name === this.openStep;
      const isDone = this.done[name];
      return {
        name,
        title,
        summary,
        isOpen,
        expanded: String(isOpen),
        toggleLabel: isOpen ? "Close" : (isDone && "Review") || "Start",
        toggleText: `${isOpen ? "Close" : "Open"} step: ${title}`,
        icon: isDone ? "utility:success" : "utility:routing_offline",
        iconVariant: isDone ? "success" : "",
        iconText: isDone ? "Done" : "Not done",
        isSso: name === "sso",
        isTarget: name === "target",
        isUsers: name === "users",
        isLaunch: name === "launch"
      };
    });
  }

  handleToggle(event) {
    const name = event.currentTarget.dataset.step;
    this.openStep = this.openStep === name ? undefined : name;
  }

  // ─── Step actions ─────────────────────────────────────────────

  /** Runs a step. Moves on only if it worked; otherwise stays put and says why. */
  async complete(step, action, title, message) {
    this.isBusy = true;
    try {
      await action();
      toast(this, title, message);
      this.openStep = STEPS[STEPS.indexOf(step) + 1];
      this.dispatchEvent(
        new CustomEvent("changed", {
          detail: { setupFinished: step === "launch" }
        })
      );
      return true;
    } catch (e) {
      toastError(this, "That didn't work", e);
      return false;
    } finally {
      this.isBusy = false;
    }
  }

  async handleSso(event) {
    const input = event.target;
    const confirmed = input.checked;
    this.settings = { ...this.settings, SSO_Confirmed__c: confirmed };
    const save = () =>
      saveSettings({ settings: { SSO_Confirmed__c: confirmed } });
    if (confirmed) {
      if (
        await this.complete(
          "sso",
          save,
          "Saved",
          "Users can get back in through SSO."
        )
      )
        return;
    } else {
      try {
        await save();
        this.dispatchEvent(new CustomEvent("changed"));
        return;
      } catch (e) {
        toastError(this, "That didn't work", e);
      }
    }
    this.settings = { ...this.settings, SSO_Confirmed__c: !confirmed };
    input.checked = !confirmed;
  }

  get licenseOptions() {
    return this.licenseTypes.map((l) => ({
      label: `${l.name} (${l.total - l.used} of ${l.total} free)`,
      value: l.name
    }));
  }

  handleChange(event) {
    const { type, value, dataset } = event.target;
    const next =
      type === "number" ? (value === "" ? null : Number(value)) : value;
    this.settings = { ...this.settings, [dataset.field]: next };
  }

  async handleSaveTarget() {
    const inputs = [...this.template.querySelectorAll("[data-field]")];
    const invalid = inputs.filter((input) => !input.reportValidity());
    if (invalid.length) {
      invalid[0].focus();
      return;
    }
    const {
      Managed_License_Name__c,
      Min_Available_Licenses__c,
      Inactivity_Threshold_Hours__c
    } = this.settings;
    const settings = {
      Managed_License_Name__c,
      Min_Available_Licenses__c,
      Inactivity_Threshold_Hours__c
    };
    this._targetSaved = await this.complete(
      "target",
      () => saveSettings({ settings }),
      "Target saved",
      "You can change it later in Settings."
    );
  }

  /** The users component already showed its own message; just refresh the checklist. */
  handleUsersChanged() {
    this.dispatchEvent(new CustomEvent("changed"));
    this.openStep = "launch";
  }

  handleDryRun() {
    return this.complete(
      "launch",
      () => finishSetup({ goLive: false }),
      "Dry run started",
      "The nightly job will log its decisions without changing anyone."
    );
  }

  async handleGoLive() {
    const confirmed = await LightningConfirm.open({
      label: "Go live?",
      message:
        "Idle users will be deactivated whenever free licenses fall below your target.",
      theme: "warning"
    });
    if (!confirmed) return;
    await this.complete(
      "launch",
      () => finishSetup({ goLive: true }),
      "You're live",
      "The nightly job is on."
    );
  }

  openSetupPage(path) {
    this[NavigationMixin.Navigate]({
      type: "standard__webPage",
      attributes: { url: `/lightning/setup/${path}/home` }
    });
  }

  openSso() {
    this.openSetupPage("SingleSignOn");
  }
}
