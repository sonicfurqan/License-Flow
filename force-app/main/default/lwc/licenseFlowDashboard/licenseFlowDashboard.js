import { LightningElement, track } from 'lwc';
import getDashboardStats     from '@salesforce/apex/LicenseFlowDashboardController.getDashboardStats';
import getRecentSwapLogs     from '@salesforce/apex/LicenseFlowDashboardController.getRecentSwapLogs';
import getManagedUserDetails from '@salesforce/apex/LicenseFlowDashboardController.getManagedUserDetails';
import getSchedulerStatus    from '@salesforce/apex/LicenseFlowDashboardController.getSchedulerStatus';
import scheduleJob           from '@salesforce/apex/LicenseFlowDashboardController.scheduleJob';
import abortJob              from '@salesforce/apex/LicenseFlowDashboardController.abortJob';
import runJobNow             from '@salesforce/apex/LicenseFlowDashboardController.runJobNow';
import syncAllUsers          from '@salesforce/apex/LicenseFlowDashboardController.syncAllUsers';

// Donut geometry (r = 75, circumference ≈ 471.24)
const R             = 75;
const CIRCUMFERENCE = 2 * Math.PI * R;

const STATUS_LABEL = {
    Active                : 'Active',
    Deactivated_By_System : 'Deactivated',
    Deactivated_Manual    : 'Deactivated (Manual)',
    Pending_First_Login   : 'Pending Login',
    Excluded              : 'Excluded'
};

export default class LicenseFlowDashboard extends LightningElement {

    // ─── lightning-datatable column definitions ────────────────────
    swapLogColumns = [
        { label: 'Action',      fieldName: 'Action__c',          type: 'text', wrapText: false, fixedWidth: 110 },
        { label: 'User',        fieldName: 'userName',           type: 'text' },
        { label: 'Source',      fieldName: 'Trigger_Source__c',  type: 'text' },
        { label: 'Pool',        fieldName: 'poolChange',         type: 'text', fixedWidth: 90  },
        { label: 'When',        fieldName: 'timeAgo',            type: 'text', fixedWidth: 100 }
    ];

    userDetailColumns = [
        { label: 'User',        fieldName: 'userName',    type: 'text' },
        { label: 'Email',       fieldName: 'userEmail',   type: 'text' },
        { label: 'Status',      fieldName: 'statusLabel', type: 'text' },
        { label: 'Last Seen',   fieldName: 'lastSeenLabel', type: 'text', fixedWidth: 110 },
        { label: 'Session',     fieldName: 'sessionLabel',  type: 'text', fixedWidth: 80  },
        { label: 'Frequent',    fieldName: 'frequentLabel', type: 'text', fixedWidth: 80  }
    ];

    // ─── State ────────────────────────────────────────────────────
    @track stats        = {};
    @track swapLogs     = [];
    @track managedUsers = [];
    @track schedulerStatus = {};
    @track isLoading    = true;
    @track hasError     = false;
    @track errorMessage = '';
    lastRefreshed       = null;

    // ─── Lifecycle ────────────────────────────────────────────────
    connectedCallback() { this.refreshData(); }

    // ─── Data ─────────────────────────────────────────────────────
    async refreshData() {
        this.isLoading = true;
        this.hasError  = false;
        try {
            const [stats, logs, users, sched] = await Promise.all([
                getDashboardStats(),
                getRecentSwapLogs({ limitN: 25 }),
                getManagedUserDetails(),
                getSchedulerStatus()
            ]);
            this.stats        = stats || {};
            this.swapLogs     = this.enrichLogs(logs   || []);
            this.managedUsers = this.enrichUsers(users  || []);
            this.schedulerStatus = sched || {};
            this.lastRefreshed = new Date();
        } catch (e) {
            this.hasError     = true;
            this.errorMessage = (e.body && e.body.message) || e.message || 'Failed to load dashboard data.';
        } finally {
            this.isLoading = false;
        }
    }

    async syncUsers() {
        this.isLoading = true;
        this.hasError = false;
        try {
            await syncAllUsers();
            await this.refreshData();
        } catch (e) {
            this.hasError = true;
            this.errorMessage = (e.body && e.body.message) || e.message || 'Failed to sync users.';
            this.isLoading = false;
        }
    }

    // ─── Enrichment ───────────────────────────────────────────────
    enrichLogs(logs) {
        return logs.map(l => ({
            ...l,
            userName  : l.Affected_User__r ? l.Affected_User__r.Name : '—',
            poolChange: (l.Active_Count_Before__c != null && l.Active_Count_After__c != null)
                ? `${l.Active_Count_Before__c} → ${l.Active_Count_After__c}` : '—',
            timeAgo   : this.relativeTime(l.CreatedDate)
        }));
    }

    enrichUsers(users) {
        return users.map(u => ({
            ...u,
            userName     : u.User__r ? u.User__r.Name  : '—',
            userEmail    : u.User__r ? u.User__r.Email : '—',
            statusLabel  : STATUS_LABEL[u.Status__c] || u.Status__c || '—',
            lastSeenLabel: this.bestLastSeen(u),
            sessionLabel : u.Has_Active_Session__c ? 'Live' : '—',
            frequentLabel: u.Is_Frequent_User__c   ? 'Yes'  : '—'
        }));
    }

    bestLastSeen(u) {
        const candidates = [u.Last_Activity__c, u.Last_Login_Date__c].filter(Boolean);
        if (!candidates.length) return 'Never';
        const best = candidates.reduce((a, b) => new Date(a) > new Date(b) ? a : b);
        return this.relativeTime(best);
    }

    relativeTime(iso) {
        if (!iso) return '—';
        const ms    = Date.now() - new Date(iso).getTime();
        const mins  = Math.floor(ms / 60000);
        const hours = Math.floor(ms / 3600000);
        const days  = Math.floor(ms / 86400000);
        if (mins  < 1)  return 'Just now';
        if (mins  < 60) return `${mins}m ago`;
        if (hours < 24) return `${hours}h ago`;
        if (days  <  7) return `${days}d ago`;
        return new Date(iso).toLocaleDateString();
    }

    // ─── Display getters ──────────────────────────────────────────
    get lastRefreshedLabel() {
        return this.lastRefreshed
            ? `Last updated: ${this.lastRefreshed.toLocaleTimeString()}`
            : '';
    }
    get hasNoLogs()  { return !this.isLoading && !this.swapLogs.length; }
    get hasNoUsers() { return !this.isLoading && !this.managedUsers.length; }

    // Available-license KPI highlighting
    get availKpiClass() {
        const alert = !this.stats.isHealthy ? ' slds-theme_error-alt' : '';
        return `slds-box slds-box_x-small slds-text-align_center${alert}`;
    }
    get availKpiValueClass() {
        return `slds-text-heading_large${!this.stats.isHealthy ? ' kpi-text-error' : ' kpi-text-success'}`;
    }

    // Config card
    get systemStatusLabel() {
        if (!this.stats.isEnabled) return 'Disabled';
        if (this.stats.isDryRun)   return 'Dry Run';
        return 'Active';
    }
    get systemStatusClass() {
        if (!this.stats.isEnabled) return 'slds-badge';
        if (this.stats.isDryRun)   return 'slds-badge slds-badge_warning';
        return 'slds-badge slds-badge_success';
    }
    get processModeLabel() {
        const map = { SSO_Only: 'SSO Only', Keep_Warm: 'Keep Warm', SSO_And_KeepWarm: 'SSO + Keep Warm' };
        return map[this.stats.processMode] || (this.stats.processMode || '—');
    }

    // ─── Scheduler ────────────────────────────────────────────────
    get schedulerStateLabel() {
        if (!this.schedulerStatus.isScheduled) return 'Not Scheduled';
        return this.schedulerStatus.state || 'Scheduled';
    }
    
    get schedulerStatusClass() {
        if (!this.schedulerStatus.isScheduled) return 'slds-badge';
        if (this.schedulerStatus.state === 'ERROR') return 'slds-badge slds-badge_inverse slds-theme_error';
        return 'slds-badge slds-badge_success';
    }

    get formattedNextRun() {
        return this.schedulerStatus.nextRun ? new Date(this.schedulerStatus.nextRun).toLocaleString() : '—';
    }
    
    get formattedLastRun() {
        return this.schedulerStatus.lastRun ? new Date(this.schedulerStatus.lastRun).toLocaleString() : '—';
    }

    async handleScheduleJob() {
        this.isLoading = true;
        try {
            await scheduleJob();
            await this.refreshData();
        } catch (e) {
            this.hasError = true;
            this.errorMessage = (e.body && e.body.message) || e.message || 'Failed to schedule job.';
            this.isLoading = false;
        }
    }

    async handleAbortJob() {
        this.isLoading = true;
        try {
            await abortJob();
            await this.refreshData();
        } catch (e) {
            this.hasError = true;
            this.errorMessage = (e.body && e.body.message) || e.message || 'Failed to abort job.';
            this.isLoading = false;
        }
    }

    async handleRunNow() {
        this.isLoading = true;
        try {
            await runJobNow();
            // Show a toast or just refresh data
            await this.refreshData();
        } catch (e) {
            this.hasError = true;
            this.errorMessage = (e.body && e.body.message) || e.message || 'Failed to run job.';
            this.isLoading = false;
        }
    }

    // ─── Donut gauge ──────────────────────────────────────────────
    get gaugeUsedStyle() {
        const total = this.stats.totalLicenses || 1;
        const used  = Math.min(this.stats.usedLicenses || 0, total);
        const arc   = (used / total) * CIRCUMFERENCE;
        return `stroke-dasharray:${arc} ${CIRCUMFERENCE};transform:rotate(-90deg);transform-origin:50% 50%`;
    }
    get gaugeAvailStyle() {
        const total    = this.stats.totalLicenses || 1;
        const used     = Math.min(this.stats.usedLicenses  || 0, total);
        const avail    = Math.max(this.stats.availableLicenses || 0, 0);
        const arcUsed  = (used  / total) * CIRCUMFERENCE;
        const arcAvail = (avail / total) * CIRCUMFERENCE;
        return `stroke-dasharray:${arcAvail} ${CIRCUMFERENCE};stroke-dashoffset:${-arcUsed};transform:rotate(-90deg);transform-origin:50% 50%`;
    }

    // ─── Activity bars ────────────────────────────────────────────
    get _maxActivity() {
        return Math.max(
            this.stats.recentDeactivations || 0,
            this.stats.recentReactivations || 0,
            this.stats.recentErrors        || 0,
            this.stats.recentSkips         || 0,
            1
        );
    }
    _bar(n) { return `width:${((n || 0) / this._maxActivity) * 100}%`; }
    get deactivateBarStyle()  { return this._bar(this.stats.recentDeactivations); }
    get reactivateBarStyle()  { return this._bar(this.stats.recentReactivations); }
    get errorBarStyle()       { return this._bar(this.stats.recentErrors);        }
    get skipBarStyle()        { return this._bar(this.stats.recentSkips);         }
}
