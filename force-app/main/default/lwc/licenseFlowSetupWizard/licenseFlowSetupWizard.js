import { LightningElement, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getSettings        from '@salesforce/apex/LicenseFlowWizardController.getSettings';
import saveSettings       from '@salesforce/apex/LicenseFlowWizardController.saveSettings';
 
import getManagedUsers    from '@salesforce/apex/LicenseFlowWizardController.getManagedUsers';
import getLicenseCapacity from '@salesforce/apex/LicenseFlowWizardController.getLicenseCapacity';

// ─── Constants ─────────────────────────────────────────────────────────────

const PROCESS_MODES = [
    {
        value       : 'SSO_Only',
        label       : 'SSO Only',
        description : 'Force SSO for all managed users. Reactivation always works on-the-fly via the JIT handler.',
        iconName    : 'utility:lock',
        recommended : false
    },
    {
        value       : 'Keep_Warm',
        label       : 'Keep Warm',
        description : 'Protect frequent-login users from swaps. Deeper reclamation is deferred to the nightly job.',
        iconName    : 'utility:favorite',
        recommended : false
    },
    {
        value       : 'SSO_And_KeepWarm',
        label       : 'SSO + Keep Warm',
        description : 'SSO guarantees on-the-fly reactivation AND keep-warm minimises unnecessary churn.',
        iconName    : 'utility:zoomin',
        recommended : true
    }
];

export default class LicenseFlowSetupWizard extends LightningElement {

    // ─── Datatable column definitions ──────────────────────────────────────
    searchResultColumns = [
        { label: 'Name',       fieldName: 'Name',       type: 'text' },
        { label: 'Email',      fieldName: 'Email',      type: 'text' },
        { label: 'Title',      fieldName: 'Title',      type: 'text' },
        { label: 'Department', fieldName: 'Department', type: 'text' }
    ];

    enrolledUserColumns = [
        { label: 'Name',   fieldName: 'userName',  type: 'text' },
        { label: 'Status', fieldName: 'Status__c',  type: 'text' },
        {
            type            : 'button-icon',
            fixedWidth      : 60,
            typeAttributes  : {
                iconName    : 'utility:delete',
                name        : 'remove',
                variant     : 'border-filled',
                title       : 'Unenroll',
                alternativeText: 'Unenroll user'
            }
        }
    ];

    // ─── State ─────────────────────────────────────────────────────────────
    @track currentStep    = 1;
    @track settings       = {};
    @track isLoading      = true;
    @track isSaving       = false;
    @track licenseCapacity = {};

    // Step 5 — user enrollment
    @track searchTerm       = '';
    @track searchResults    = [];
    @track selectedUserIds  = [];
    @track managedUsers     = [];
    @track isSearching      = false;
    @track isEnrolling      = false;

    _searchTimer;

    // ─── Lifecycle ─────────────────────────────────────────────────────────
    connectedCallback() {
        this.loadInitialData();
    }

    async loadInitialData() {
        this.isLoading = true;
        try {
            const [settings, capacity, managed] = await Promise.all([
                getSettings(),
                getLicenseCapacity(),
                getManagedUsers()
            ]);
            this.settings        = { ...settings };
            this.licenseCapacity = capacity || {};
            this.managedUsers    = managed  || [];
        } catch (e) {
            this.toast('Error', 'Failed to load settings: ' + this.errMsg(e), 'error');
        } finally {
            this.isLoading = false;
        }
    }

    // ─── Step navigation ───────────────────────────────────────────────────

    get currentStepStr() { return String(this.currentStep); }

    get isStep1() { return this.currentStep === 1; }
    get isStep2() { return this.currentStep === 2; }
    get isStep3() { return this.currentStep === 3; }
    get isStep4() { return this.currentStep === 4; }
    get isStep5() { return this.currentStep === 5; }

    get showBack()   { return this.currentStep > 1; }
    get showNext()   { return this.currentStep < 5; }
    get showFinish() { return this.currentStep === 5; }

    async goNext() {
        await this.saveCurrentStep();
        this.currentStep++;
        if (this.currentStep === 5) {
            await this.reloadManagedUsers();
        }
    }
   
    goBack() {
        if (this.currentStep > 1) this.currentStep--;
    }

    async saveCurrentStep() {
        this.isSaving = true;
        try {
            await saveSettings({ settings: this.settings });
        } catch (e) {
            this.toast('Save Failed', this.errMsg(e), 'error');
        } finally {
            this.isSaving = false;
        }
    }

    async finish() {
        await this.saveCurrentStep();
        this.toast('Setup Complete', 'License Manager configuration saved!', 'success');
        this.dispatchEvent(new CustomEvent('settingssaved'));
        this.currentStep = 1;
    }

    // ─── Step 1: Process mode tiles ────────────────────────────────────────

    get processModes() {
        return PROCESS_MODES.map(m => ({
            ...m,
            isSelected    : this.settings.Process_Mode__c === m.value,
            isSelectedStr : String(this.settings.Process_Mode__c === m.value),
            tileClass     : `slds-box slds-box_x-small slds-text-align_center mode-tile${
                             this.settings.Process_Mode__c === m.value ? ' mode-tile--selected' : ''}`
        }));
    }

    handleModeSelect(evt) {
        const mode = evt.currentTarget.dataset.mode;
        this.settings = { ...this.settings, Process_Mode__c: mode };
    }

    // ─── Step 2 / 3: Field change handlers ─────────────────────────────────

    handleTextChange(evt) {
        const field = evt.target.dataset.field;
        this.settings = { ...this.settings, [field]: evt.target.value };
    }

    handleNumberChange(evt) {
        const field = evt.target.dataset.field;
        const val   = parseFloat(evt.target.value);
        this.settings = { ...this.settings, [field]: isNaN(val) ? null : val };
    }

    handleToggleChange(evt) {
        const field = evt.target.dataset.field;
        this.settings = { ...this.settings, [field]: evt.target.checked };
    }

    // ─── Step 2: License capacity display ─────────────────────────────────
    get hasCapacity() { return !!this.licenseCapacity.totalLicenses; }
    get capacityDisplay() {
        const c = this.licenseCapacity;
        return `${c.availableLicenses} of ${c.totalLicenses} licenses currently available`;
    }

    // ─── Step 5: Review ────────────────────────────────────────────────────

    get reviewItems() {
        const s = this.settings;
        return [
            { label: 'Process Mode',              value: s.Process_Mode__c                || '—'        },
            { label: 'Inactivity Threshold',      value: `${s.Inactivity_Threshold_Hours__c || 6}h`     },
            { label: 'Min Available Licenses',    value: s.Min_Available_Licenses__c      || 1          },
            { label: 'License Type',              value: s.Managed_License_Name__c        || 'Salesforce'},
            { label: 'Require Prior Login',       value: s.Require_Prior_Login__c        ? 'Yes' : 'No' },
            { label: 'Notify on Deactivation',    value: s.Notify_On_Deactivation__c     ? 'Yes' : 'No' },
            { label: 'Dry Run',                   value: s.Dry_Run__c                    ? 'Yes' : 'No' },
            { label: 'Async Mode',                value: s.Run_Async__c                  ? 'Yes' : 'No' },
            { label: 'Frequent Login Window',     value: `${s.Frequent_Login_Window_Days__c || 2} days` },
            { label: 'Frequency Lookback',        value: `${s.Frequency_Lookback_Days__c   || 14} days` },
            { label: 'Reactivation Grace',        value: `${s.Reactivation_Grace_Minutes__c || 0} min`  },
            { label: 'Daily Job Cron',            value: s.Daily_Job_Cron__c             || '0 0 2 * * ?'},
            { label: 'Out-of-Band Endpoint',      value: s.Out_Of_Band_Enabled__c        ? 'Enabled' : 'Disabled'},
            { label: 'Enrolled Users',            value: this.managedUsers.length                       }
        ];
    }

    // ─── Helpers ───────────────────────────────────────────────────────────
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
    errMsg(e) {
        return (e && e.body && e.body.message) ? e.body.message : (e && e.message ? e.message : 'Unknown error');
    }
}
