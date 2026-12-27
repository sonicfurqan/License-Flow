import { LightningElement } from "lwc";
import getDashboardStats from "@salesforce/apex/LicenseFlowDashboardController.getDashboardStats";
import { errorMessage } from "c/licenseFlowUtils";

export default class LicenseFlowApp extends LightningElement {
  stats;
  error;
  activeTab;

  connectedCallback() {
    this.load();
  }

  async load() {
    this.error = undefined;
    try {
      this.stats = await getDashboardStats();
      this.activeTab =
        this.activeTab || (this.showSetup ? "setup" : "overview");
    } catch (e) {
      this.error = errorMessage(e);
    }
  }

  get isFirstLoad() {
    return !this.stats && !this.error;
  }

  get showSetup() {
    return this.stats.canManage && !this.stats.setupComplete;
  }

  get mode() {
    if (!this.stats) return null;
    if (!this.stats.setupComplete)
      return { label: "Not set up", badgeClass: "slds-badge" };
    if (!this.stats.isEnabled)
      return { label: "Off", badgeClass: "slds-badge" };
    if (this.stats.isDryRun)
      return { label: "Dry run", badgeClass: "slds-badge slds-theme_warning" };
    return { label: "Live", badgeClass: "slds-badge slds-theme_success" };
  }

  // Tracked so that setting activeTab later is always a real change.
  handleTabActive(event) {
    this.activeTab = event.target.value;
  }

  handleNavigate(event) {
    this.activeTab = event.detail;
  }

  /** Something changed in one tab: reload the shared numbers and every other open tab. */
  async handleChanged(event) {
    await this.load();
    if (event.detail?.setupFinished) this.activeTab = "overview";
    this.template
      .querySelectorAll(
        "c-license-flow-dashboard, c-license-flow-users, c-license-flow-settings"
      )
      .forEach((tab) => {
        if (tab !== event.target) tab.refresh();
      });
  }
}
