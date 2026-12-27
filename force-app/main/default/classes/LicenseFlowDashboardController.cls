/**
 * @description Controller for the LicenseFlow Dashboard LWC.
 *              Aggregates KPI stats from License_Assignment__c, License_Swap_Log__c,
 *              and UserLicense. Read-only, so viewers can be given access to it safely;
 *              anything that changes data belongs in LicenseFlowWizardController.
 */
public with sharing class LicenseFlowDashboardController {

    /**
     * @description Aggregated dashboard stats: pool health, license capacity,
     *              managed-user breakdown, and 7-day swap activity counters.
     */
    @AuraEnabled(cacheable=false)
    public static Map<String, Object> getDashboardStats() {
        Map<String, Object> stats = new Map<String, Object>();

        // --- Managed-user counts by Status ---
        Integer totalManaged  = 0;
        Integer activeCount   = 0;
        Integer inactiveCount = 0;
        Integer pendingCount  = 0;

        for (AggregateResult ar : [
            SELECT Status__c status, COUNT(Id) cnt
            FROM   License_Assignment__c
            WHERE  Is_Managed__c = true
            GROUP BY Status__c
        ]) {
            String s   = (String) ar.get('status');
            Integer cnt = (Integer) ar.get('cnt');
            totalManaged += cnt;
            if (s == 'Active')                   activeCount   += cnt;
            else if (s == 'Deactivated_By_System'
                  || s == 'Deactivated_Manual')  inactiveCount += cnt;
            else if (s == 'Pending_First_Login') pendingCount  += cnt;
        }

        Integer excludedCount = [
            SELECT COUNT() FROM License_Assignment__c
            WHERE  Is_Managed__c = true AND Is_Excluded__c = true
        ];
        Integer frequentCount = [
            SELECT COUNT() FROM License_Assignment__c
            WHERE  Is_Managed__c = true AND Is_Frequent_User__c = true
        ];
        Integer sessionCount = [
            SELECT COUNT() FROM License_Assignment__c
            WHERE  Is_Managed__c = true AND Has_Active_Session__c = true
        ];

        stats.put('totalManaged',   totalManaged);
        stats.put('activeCount',    activeCount);
        stats.put('inactiveCount',  inactiveCount);
        stats.put('pendingCount',   pendingCount);
        stats.put('excludedCount',  excludedCount);
        stats.put('frequentCount',  frequentCount);
        stats.put('sessionCount',   sessionCount);

        // --- Configuration ---
        License_Settings__c cfg = LicenseManagerService.getSettings();
        String  licName  = cfg.Managed_License_Name__c;
        Decimal minAvail = cfg.Min_Available_Licenses__c != null ? cfg.Min_Available_Licenses__c : 1;

        stats.put('licenseType',   licName);
        stats.put('minAvailable',  minAvail);
        stats.put('isEnabled',     cfg.Is_Enabled__c);
        stats.put('isDryRun',      cfg.Dry_Run__c);
        stats.put('isConfigured',  cfg.Id != null);
        stats.put('ssoConfirmed',  cfg.SSO_Confirmed__c);
        stats.put('restEnabled',   cfg.Out_Of_Band_Enabled__c);
        // An org that was already live before the setup guide existed counts as set up.
        stats.put('setupComplete', cfg.Setup_Completed__c || (cfg.Id != null && cfg.Is_Enabled__c && !cfg.Dry_Run__c));

        // --- What the current user can do ---
        stats.put('canManage',      Schema.sObjectType.License_Assignment__c.isUpdateable());
        stats.put('orgUrl',         URL.getOrgDomainUrl().toExternalForm());

        // --- Live license capacity ---
        List<UserLicense> licenses = [
            SELECT TotalLicenses, UsedLicenses
            FROM   UserLicense
            WHERE  Name = :licName
            LIMIT  1
        ];
        if (!licenses.isEmpty()) {
            Integer total   = (Integer) licenses[0].TotalLicenses;
            Integer used    = (Integer) licenses[0].UsedLicenses;
            Integer avail   = total - used;
            stats.put('totalLicenses',     total);
            stats.put('usedLicenses',      used);
            stats.put('availableLicenses', avail);
            stats.put('isHealthy',         avail >= (Integer) minAvail);
        } else {
            stats.put('totalLicenses',     0);
            stats.put('usedLicenses',      0);
            stats.put('availableLicenses', 0);
            stats.put('isHealthy',         false);
        }

        // --- 7-day swap activity ---
        DateTime sevenDaysAgo = DateTime.now().addDays(-7);
        Map<String, Integer> actionMap = new Map<String, Integer>();
        for (AggregateResult ar : [
            SELECT Action__c action, COUNT(Id) cnt
            FROM   License_Swap_Log__c
            WHERE  CreatedDate >= :sevenDaysAgo AND Dry_Run__c = false
            GROUP BY Action__c
        ]) {
            String a = (String) ar.get('action');
            if (a != null) actionMap.put(a, (Integer) ar.get('cnt'));
        }
        stats.put('recentDeactivations', actionMap.containsKey('Deactivate') ? actionMap.get('Deactivate') : 0);
        stats.put('recentReactivations', actionMap.containsKey('Reactivate') ? actionMap.get('Reactivate') : 0);
        stats.put('recentErrors',        actionMap.containsKey('Error')      ? actionMap.get('Error')      : 0);
        stats.put('recentDryRuns', [
            SELECT COUNT() FROM License_Swap_Log__c
            WHERE  CreatedDate >= :sevenDaysAgo AND Dry_Run__c = true AND Action__c = 'Deactivate'
        ]);

        return stats;
    }

    /**
     * @description Returns the most recent License_Swap_Log__c records.
     */
    @AuraEnabled(cacheable=false)
    public static List<License_Swap_Log__c> getRecentSwapLogs(Integer limitN) {
        if (limitN == null || limitN <= 0) limitN = 25;
        return [
            SELECT Id, Action__c, Affected_User__c, Affected_User__r.Name,
                   Trigger_Source__c, Active_Count_Before__c, Active_Count_After__c,
                   Details__c, Dry_Run__c, Run_Id__c, CreatedDate
            FROM   License_Swap_Log__c
            ORDER BY CreatedDate DESC
            LIMIT  :limitN
        ];
    }

    /**
     * @description Returns all managed License_Assignment__c records with related
     *              User fields, ordered by oldest effective last-seen first so the
     *              most idle users appear at the top (mirrors the deactivation order).
     */
    @AuraEnabled(cacheable=false)
    public static List<License_Assignment__c> getManagedUserDetails() {
        return [
            SELECT Id, Name, User__c, User__r.Name, User__r.Email, User__r.IsActive,
                   User__r.LastLoginDate, Status__c, Is_Excluded__c, Is_Frequent_User__c,
                   Last_Activity__c, Last_Login_Date__c, Last_Password_Change__c,
                   Deactivated_At__c, Has_Active_Session__c, Avg_Login_Gap_Days__c,
                   Is_Managed__c
            FROM   License_Assignment__c
            WHERE  Is_Managed__c = true
            ORDER BY Last_Activity__c ASC NULLS FIRST
            LIMIT  200
        ];
    }

    /**
     * @description Returns the status of the daily scheduled job.
     */
    @AuraEnabled(cacheable=false)
    public static Map<String, Object> getSchedulerStatus() {
        Map<String, Object> status = new Map<String, Object>{
            'isScheduled' => false,
            'jobId' => null,
            'nextRun' => null,
            'lastRun' => null,
            'state' => null
        };
        
        List<CronTrigger> jobs = [
            SELECT Id, State, NextFireTime, PreviousFireTime
            FROM CronTrigger
            WHERE CronJobDetail.Name = 'LicenseFlow Daily Job'
            LIMIT 1
        ];
        
        if (!jobs.isEmpty()) {
            CronTrigger ct = jobs[0];
            status.put('isScheduled', true);
            status.put('jobId', ct.Id);
            status.put('nextRun', ct.NextFireTime);
            status.put('lastRun', ct.PreviousFireTime);
            status.put('state', ct.State);
        }
        return status;
    }

    /**
     * @description Who the nightly job would deactivate right now, and who is next in line.
     */
    @AuraEnabled(cacheable=false)
    public static LicenseManagerService.SwapPlan getPreview() {
        return LicenseManagerService.previewSwap();
    }
}
