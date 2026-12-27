import { LightningElement, api } from "lwc";
import { NavigationMixin } from "lightning/navigation";
import LightningConfirm from "lightning/confirm";
import getManagedUserDetails from "@salesforce/apex/LicenseFlowDashboardController.getManagedUserDetails";
import searchUsers from "@salesforce/apex/LicenseFlowWizardController.searchUsers";
import enrollUsers from "@salesforce/apex/LicenseFlowWizardController.enrollUsers";
import unenrollUser from "@salesforce/apex/LicenseFlowWizardController.unenrollUser";
import setExcluded from "@salesforce/apex/LicenseFlowWizardController.setExcluded";
import reactivateUser from "@salesforce/apex/LicenseFlowWizardController.reactivateUser";
import {
  STATUS_LABEL,
  errorMessage,
  plural,
  toast,
  toastError
} from "c/licenseFlowUtils";

const SEARCH_LIMIT = 100;
const LIST_LIMIT = 200;

export default class LicenseFlowUsers extends NavigationMixin(
  LightningElement
) {
  @api canManage = false;

  managedUsers = [];
  isLoading = true;
  isBusy = false;
  error;
  filter = "";
  sortedBy = "lastSeen";
  sortDirection = "asc";

  isEnrolling = false;
  isSearching = false;
  searchTerm = "";
  searchResults = [];
  selectedIds = [];
  _searchTimer;
  _searchId = 0;

  searchColumns = [
    { label: "Name", fieldName: "Name" },
    { label: "Email", fieldName: "Email", type: "email" },
    { label: "Department", fieldName: "Department" },
    { label: "Last login", fieldName: "LastLoginDate", type: "date" }
  ];

  connectedCallback() {
    this.refresh();
  }

  disconnectedCallback() {
    clearTimeout(this._searchTimer);
  }

  @api
  async refresh() {
    try {
      const users = await getManagedUserDetails();
      this.managedUsers = users.map((u) => ({
        ...u,
        userName: u.User__r?.Name,
        userEmail: u.User__r?.Email,
        userUrl: `/${u.User__c}`,
        isInactive: u.User__r?.IsActive === false,
        lastSeen: [u.Last_Activity__c, u.Last_Login_Date__c]
          .filter(Boolean)
          .sort()
          .pop(),
        statusLabel: STATUS_LABEL[u.Status__c] || u.Status__c,
        protection: this.protectionOf(u)
      }));
      this.error = undefined;
      if (this.canManage && !users.length && !this.isEnrolling)
        this.openEnroll();
    } catch (e) {
      this.error = errorMessage(e);
    } finally {
      this.isLoading = false;
    }
  }

  protectionOf(u) {
    if (u.Is_Excluded__c) return "Always kept active";
    if (u.Has_Active_Session__c) return "Logged in";
    if (u.Is_Frequent_User__c) return "Logs in often";
    return "";
  }

  // ─── Enrolled users ───────────────────────────────────────────

  get title() {
    const n = this.managedUsers.length;
    return n && n < LIST_LIMIT ? `Managed Users (${n})` : "Managed Users";
  }

  get isCapped() {
    return this.managedUsers.length >= LIST_LIMIT;
  }

  get showEnrollButton() {
    return this.canManage && !this.isEnrolling;
  }

  get userColumns() {
    const columns = [
      {
        label: "User",
        fieldName: "userUrl",
        type: "url",
        sortable: true,
        typeAttributes: { label: { fieldName: "userName" } }
      },
      { label: "Email", fieldName: "userEmail", type: "email" },
      { label: "Status", fieldName: "statusLabel", sortable: true },
      {
        label: "Last seen",
        fieldName: "lastSeen",
        type: "date",
        sortable: true
      },
      { label: "Protection", fieldName: "protection", sortable: true }
    ];
    if (this.canManage) {
      columns.push({
        type: "action",
        typeAttributes: { rowActions: this.rowActions }
      });
    }
    return columns;
  }

  rowActions(row, done) {
    const actions = [
      row.Is_Excluded__c
        ? { label: "Stop always keeping active", name: "include" }
        : { label: "Always keep active", name: "exclude" }
    ];
    if (row.isInactive)
      actions.push({ label: "Reactivate now", name: "reactivate" });
    actions.push({ label: "Remove from LicenseFlow", name: "remove" });
    done(actions);
  }

  get visibleUsers() {
    const term = this.filter.trim().toLowerCase();
    // The User column is a URL, so sort it by the name people see.
    const key = this.sortedBy === "userUrl" ? "userName" : this.sortedBy;
    const direction = this.sortDirection === "asc" ? 1 : -1;
    return this.managedUsers
      .filter(
        (u) =>
          !term ||
          [u.userName, u.userEmail, u.statusLabel, u.protection].some((v) =>
            (v || "").toLowerCase().includes(term)
          )
      )
      .sort((a, b) => (a[key] || "").localeCompare(b[key] || "") * direction);
  }

  get hasNoMatches() {
    return !this.visibleUsers.length;
  }

  handleFilter(event) {
    this.filter = event.detail.value;
  }

  handleSort(event) {
    this.sortedBy = event.detail.fieldName;
    this.sortDirection = event.detail.sortDirection;
  }

  async handleRowAction(event) {
    const row = event.detail.row;
    const assignmentId = row.Id;
    const name = row.userName;

    switch (event.detail.action.name) {
      case "exclude":
        await this.change(
          () => setExcluded({ assignmentId, excluded: true }),
          `${name} will never be deactivated automatically.`
        );
        break;
      case "include":
        await this.change(
          () => setExcluded({ assignmentId, excluded: false }),
          `${name} can be deactivated when idle.`
        );
        break;
      case "reactivate":
        await this.change(
          () => reactivateUser({ assignmentId }),
          `${name} can log in again.`
        );
        break;
      case "remove": {
        const confirmed = await LightningConfirm.open({
          label: `Remove ${name} from LicenseFlow?`,
          message: row.isInactive
            ? `${name} is deactivated now, and removing them won't change that. To let them back in, cancel and choose Reactivate now first.`
            : `${name} keeps their access and will no longer be deactivated when idle.`,
          theme: "warning"
        });
        if (confirmed) {
          await this.change(
            () => unenrollUser({ assignmentId }),
            `${name} was removed from LicenseFlow.`
          );
        }
        break;
      }
      default:
    }
  }

  async change(action, message) {
    this.isBusy = true;
    try {
      await action();
      toast(this, "Saved", message);
      await this.refresh();
      this.dispatchEvent(new CustomEvent("changed"));
      return true;
    } catch (e) {
      toastError(this, "That didn't work", e);
      return false;
    } finally {
      this.isBusy = false;
    }
  }

  openListView() {
    this[NavigationMixin.Navigate]({
      type: "standard__objectPage",
      attributes: { objectApiName: "License_Assignment__c", actionName: "list" }
    });
  }

  // ─── Enrollment ───────────────────────────────────────────────

  openEnroll() {
    this.isEnrolling = true;
    this.searchTerm = "";
    this.selectedIds = [];
    this.search();
  }

  closeEnroll() {
    this.isEnrolling = false;
  }

  handleSearch(event) {
    this.searchTerm = event.detail.value;
    clearTimeout(this._searchTimer);
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    this._searchTimer = setTimeout(() => this.search(), 300);
  }

  async search() {
    const id = ++this._searchId;
    this.isSearching = true;
    try {
      const results = await searchUsers({ searchTerm: this.searchTerm });
      if (id !== this._searchId) return; // a newer search is on its way
      // Keep ticked users in view, so searching again doesn't lose them.
      const ticked = this.searchResults.filter((u) =>
        this.selectedIds.includes(u.Id)
      );
      const tickedIds = ticked.map((u) => u.Id);
      this.searchResults = [
        ...ticked,
        ...results.filter((u) => !tickedIds.includes(u.Id))
      ];
      this.isSearchCapped = results.length >= SEARCH_LIMIT;
    } catch (e) {
      toastError(this, "Search failed", e);
    } finally {
      if (id === this._searchId) this.isSearching = false;
    }
  }

  isSearchCapped = false;

  get searchEmptyMessage() {
    if (this.isSearching) return "Searching…";
    return this.searchTerm
      ? `Nobody matches "${this.searchTerm}".`
      : "Everyone on this license type is enrolled.";
  }

  handleSelection(event) {
    this.selectedIds = event.detail.selectedRows.map((r) => r.Id);
  }

  get enrollLabel() {
    return this.selectedIds.length
      ? `Enroll ${plural(this.selectedIds.length, "User")}`
      : "Enroll Users";
  }

  async handleEnroll() {
    if (!this.selectedIds.length) {
      toast(
        this,
        "Nobody selected",
        "Tick the users you want to enroll.",
        "warning"
      );
      return;
    }
    const count = this.selectedIds.length;
    const ok = await this.change(
      () => enrollUsers({ userIds: this.selectedIds }),
      `${plural(count, "user")} enrolled.`
    );
    if (ok) {
      this.searchResults = [];
      this.closeEnroll();
    }
  }
}
