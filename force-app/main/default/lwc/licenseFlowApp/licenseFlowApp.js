import { LightningElement, track } from 'lwc';
import getDashboardStats from '@salesforce/apex/LicenseFlowDashboardController.getDashboardStats';

export default class LicenseFlowApp extends LightningElement {
    @track activeTab  = 'dashboard';
    @track isEnabled  = true;
    @track isDryRun   = false;

    connectedCallback() {
        this.loadSystemStatus();
    }

    /** Populate the header status badges from live config. */
    async loadSystemStatus() {
        try {
            const stats    = await getDashboardStats();
            this.isEnabled = !!stats.isEnabled;
            this.isDryRun  = !!stats.isDryRun;
        } catch (_) {
            // Status badges are informational — fail silently
        }
    }

    /** Switch back to Dashboard and refresh status when wizard saves. */
    handleSettingsSaved() {
        this.loadSystemStatus();
        this.activeTab = 'dashboard';
        
    }
}