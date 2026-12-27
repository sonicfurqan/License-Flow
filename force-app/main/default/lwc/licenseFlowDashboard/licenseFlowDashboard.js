import { LightningElement, api } from "lwc";
import { NavigationMixin } from "lightning/navigation";
import LightningConfirm from "lightning/confirm";
import getRecentSwapLogs from "@salesforce/apex/LicenseFlowDashboardController.getRecentSwapLogs";
import getSchedulerStatus from "@salesforce/apex/LicenseFlowDashboardController.getSchedulerStatus";
import getPreview from "@salesforce/apex/LicenseFlowDashboardController.getPreview";
import scheduleJob from "@salesforce/apex/LicenseFlowWizardController.scheduleJob";
import abortJob from "@salesforce/apex/LicenseFlowWizardController.abortJob";
import runJobNow from "@salesforce/apex/LicenseFlowWizardController.runJobNow";
import syncAllUsers from "@salesforce/apex/LicenseFlowWizardController.syncAllUsers";
import getJobStatus from "@salesforce/apex/LicenseFlowWizardController.getJobStatus";
import {
  SOURCE_LABEL,
  errorMessage,
  plural,
  toast,
  toastError
} from "c/licenseFlowUtils";

const ACTION_LABEL = {
  Deactivate: "Deactivated",
  Reactivate: "Reactivated",
  Skip: "No change needed",
  Error: "Error"
};
const DRY_RUN_LABEL = {
  Deactivate: "Would deactivate (dry run)",
  Reactivate: "Would reactivate (dry run)"
};
const THEME = {
  success: {
    icon: "utility:success",
    iconText: "Success",
    className: "slds-theme_success"
  },
  warning: {
    icon: "utility:warning",
    iconText: "Warning",
    className: "slds-theme_warning"
  },
  error: {
    icon: "utility:error",
    iconText: "Error",
    className: "slds-theme_error"
  },
  info: {
    icon: "utility:info",
    iconText: "Information",
    className: "slds-theme_info"
  }
};
const POLL_MS = 3000;
const MAX_POLLS = 40; // two minutes, then stop waiting and say so

export default class LicenseFlowDashboard extends NavigationMixin(
  LightningElement
) {
  @api stats;

  scheduler = {};
  logs = [];
  error;
  isBusy = false;
  isSyncing = false;
  isLoaded = false;
  _pollTimer;

  logColumns = [
    {
      label: "When",
      fieldName: "CreatedDate",
      type: "date",
      typeAttributes: {
        month: "short",
        day: "numeric",
        hour: "numeric",
        minute: "2-digit"
      },
      initialWidth: 150
    },
    { label: "What happened", fieldName: "actionLabel", initialWidth: 200 },
    { label: "User", fieldName: "userName", initialWidth: 160 },
    { label: "Why", fieldName: "Details__c", wrapText: true },
    { label: "Started by", fieldName: "sourceLabel", initialWidth: 130 }
  ];

  connectedCallback() {
    this.refresh();
  }

  disconnectedCallback() {
    clearTimeout(this._pollTimer);
  }

  @api
  async refresh() {
    this.template.querySelector("c-license-flow-preview")?.refresh();
    try {
      const [scheduler, logs] = await Promise.all([
        getSchedulerStatus(),
        getRecentSwapLogs({ limitN: 10 })
      ]);
      this.scheduler = scheduler;
      this.logs = logs.map((l) => ({
        ...l,
        userName: l.Affected_User__r?.Name,
        actionLabel:
          (l.Dry_Run__c && DRY_RUN_LABEL[l.Action__c]) ||
          ACTION_LABEL[l.Action__c] ||
          l.Action__c,
        sourceLabel: SOURCE_LABEL[l.Trigger_Source__c] || l.Trigger_Source__c
      }));
      this.error = undefined;
      this.isLoaded = true;
    } catch (e) {
      this.error = errorMessage(e);
    }
  }

  // ─── Status banner ────────────────────────────────────────────

  get status() {
    const s = this.stats;
    const short = s.minAvailable - s.availableLicenses;
    const free = `${plural(s.availableLicenses, "license")} free, target ${s.minAvailable}.`;

    if (!s.setupComplete) {
      return {
        theme: "warning",
        message: "Setup isn't finished, so no users are being managed yet.",
        actionLabel: "Finish Setup",
        action: "setup"
      };
    }
    if (!s.isEnabled) {
      return {
        theme: "warning",
        message: "LicenseFlow is off. Nobody will be deactivated.",
        actionLabel: "Open Settings",
        action: "settings"
      };
    }
    if (!s.totalLicenses) {
      return {
        theme: "error",
        message: `This org has no "${s.licenseType}" licenses.`,
        actionLabel: "Choose a License Type",
        action: "settings"
      };
    }
    if (this.isLoaded && !this.scheduler.isScheduled) {
      return {
        theme: "warning",
        message: `${free} The nightly job is off.`,
        actionLabel: "Turn On Nightly Job",
        action: "schedule"
      };
    }
    if (s.isDryRun) {
      return {
        theme: "info",
        message: `${free} Dry run is on: decisions are logged, but nobody is deactivated.`,
        actionLabel: "Go Live in Settings",
        action: "settings"
      };
    }
    if (short > 0) {
      return {
        theme: "warning",
        message: `${free} ${short} short.`,
        actionLabel: "Run Now",
        action: "run"
      };
    }
    return { theme: "success", message: `On target: ${free}` };
  }

  get banner() {
    const status = this.status;
    const theme = THEME[status.theme];
    return {
      ...theme,
      message: status.message,
      // Viewers see the state but have nothing to click.
      actionLabel: this.stats.canManage ? status.actionLabel : undefined,
      iconVariant: status.theme === "warning" ? "" : "inverse",
      className: `slds-scoped-notification slds-media slds-media_center ${theme.className}`
    };
  }

  handleBannerAction() {
    const action = this.status.action;
    if (action === "run") this.handleRunNow();
    else if (action === "schedule") this.handleTurnOn();
    else this.dispatchEvent(new CustomEvent("navigate", { detail: action }));
  }

  // ─── Tiles ────────────────────────────────────────────────────

  get tiles() {
    const s = this.stats;
    const dryRuns = s.recentDryRuns ? `, ${s.recentDryRuns} simulated` : "";
    const pending = s.pendingCount ? `, ${s.pendingCount} never logged in` : "";
    return [
      {
        label: "Licenses free",
        value: s.availableLicenses,
        detail: `of ${s.totalLicenses} ${s.licenseType}, target ${s.minAvailable}`
      },
      {
        label: "Managed users",
        value: s.totalManaged,
        detail: `${s.activeCount} active, ${s.inactiveCount} deactivated${pending}`
      },
      {
        label: "Logged in now",
        value: s.sessionCount,
        detail: `${s.frequentCount} log in often, ${s.excludedCount} always kept`
      },
      {
        label: "Deactivated in 7 days",
        value: s.recentDeactivations,
        detail: `${s.recentReactivations} reactivated, ${plural(s.recentErrors, "error")}${dryRuns}`
      }
    ];
  }

  // ─── Actions ──────────────────────────────────────────────────

  async handleRunNow() {
    this.isBusy = true;
    try {
      const plan = await getPreview();
      if (!this.stats.isDryRun && plan.deactivateCount) {
        const names = plan.candidates
          .filter((c) => c.willDeactivate)
          .map((c) => c.userName);
        const more = names.length > 5 ? ` and ${names.length - 5} more` : "";
        const confirmed = await LightningConfirm.open({
          label: `Deactivate ${plural(names.length, "user")} now?`,
          message: `${names.slice(0, 5).join(", ")}${more} will lose access until they sign in through SSO.`,
          theme: "warning"
        });
        if (!confirmed) return;
      }
      const result = await runJobNow();
      if (result.isError) toastError(this, "The job could not run", result);
      else if (!result.deactivateCount)
        toast(this, "Nothing to do", result.message, "info");
      else if (result.isDryRun)
        toast(this, "Dry run finished", result.message, "info");
      else {
        toast(
          this,
          "Deactivation started",
          `${plural(result.deactivateCount, "user")} being deactivated. This can take a minute to show.`
        );
      }
      await this.reloadEverything();
    } catch (e) {
      toastError(this, "The job could not run", e);
    } finally {
      this.isBusy = false;
    }
  }

  handleTurnOn() {
    return this.run(
      scheduleJob,
      "Nightly job turned on",
      "It will run at the time chosen in Settings."
    );
  }

  async handleTurnOff() {
    const confirmed = await LightningConfirm.open({
      label: "Turn off the nightly job?",
      message:
        "Idle users will only be checked when someone comes back. You can turn it on again at any time.",
      theme: "warning"
    });
    if (confirmed)
      await this.run(
        abortJob,
        "Nightly job turned off",
        "Idle users are no longer checked overnight."
      );
  }

  async run(action, title, message) {
    this.isBusy = true;
    try {
      await action();
      toast(this, title, message);
      await this.reloadEverything();
    } catch (e) {
      toastError(this, "That didn't work", e);
    } finally {
      this.isBusy = false;
    }
  }

  get syncLabel() {
    return this.isSyncing ? "Syncing users…" : "Sync users now";
  }

  async handleSync() {
    this.isSyncing = true;
    try {
      const jobId = await syncAllUsers();
      this.pollSync(jobId, MAX_POLLS);
    } catch (e) {
      this.isSyncing = false;
      toastError(this, "Sync could not start", e);
    }
  }

  async pollSync(jobId, pollsLeft) {
    try {
      const job = await getJobStatus({ jobId });
      if (!job.isDone && pollsLeft > 0) {
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._pollTimer = setTimeout(
          () => this.pollSync(jobId, pollsLeft - 1),
          POLL_MS
        );
        return;
      }
      this.isSyncing = false;
      if (!job.isDone)
        toast(
          this,
          "Still syncing",
          "This is taking a while. Reload the page later.",
          "info"
        );
      else if (job.isSuccess)
        toast(
          this,
          "Users synced",
          "Sessions, logins and statuses are up to date."
        );
      else
        toast(
          this,
          "Sync finished with errors",
          "Check Apex Jobs in Setup for details.",
          "warning"
        );
      await this.reloadEverything();
    } catch (e) {
      this.isSyncing = false;
      toastError(this, "Could not check the sync", e);
    }
  }

  async reloadEverything() {
    this.dispatchEvent(new CustomEvent("changed"));
    await this.refresh();
  }

  openLog() {
    this[NavigationMixin.Navigate]({
      type: "standard__objectPage",
      attributes: { objectApiName: "License_Swap_Log__c", actionName: "list" }
    });
  }
}
