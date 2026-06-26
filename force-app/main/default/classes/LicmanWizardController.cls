/**
 * @description Controller for the Licman Setup Wizard LWC.
 *              Reads and writes License_Settings__c org-defaults, manages
 *              License_Assignment__c enrollment, and queries User / UserLicense data.
 */
public with sharing class LicmanWizardController {

    // ─────────────────────────────────────────────────────────────
    // Settings
    // ─────────────────────────────────────────────────────────────

    /**
     * @description Returns the org-default License_Settings__c record.
     *              Seeds default values when no record exists yet.
     */
    @AuraEnabled(cacheable=true)
    public static License_Settings__c getSettings() {
        License_Settings__c cfg = License_Settings__c.getOrgDefaults();
        if (cfg == null || cfg.Id == null) {
            cfg = new License_Settings__c(
                Is_Enabled__c                 = true,
                Dry_Run__c                    = false,
                Inactivity_Threshold_Hours__c = 6,
                Min_Available_Licenses__c     = 1,
                Managed_License_Name__c       = 'Salesforce',
                Process_Mode__c               = 'SSO_And_KeepWarm',
                Require_Prior_Login__c        = true,
                Frequent_Login_Window_Days__c = 2,
                Frequency_Lookback_Days__c    = 14,
                Run_Async__c                  = true,
                Daily_Job_Cron__c             = '0 0 2 * * ?',
                Notify_On_Deactivation__c     = true,
                Reactivation_Grace_Minutes__c = 0,
                Out_Of_Band_Enabled__c        = false
            );
            insert cfg;
        }
        return cfg;
    }

    /**
     * @description Upserts the org-default License_Settings__c record.
     */
    @AuraEnabled
    public static void saveSettings(License_Settings__c settings) {
        try {
            upsert settings;
        } catch (Exception e) {
            throw new AuraHandledException('Failed to save settings: ' + e.getMessage());
        }
    }



    /**
     * @description Returns all managed License_Assignment__c records with related
     *              User fields for the enrollment step display.
     */
    @AuraEnabled(cacheable=false)
    public static List<License_Assignment__c> getManagedUsers() {
        return [
            SELECT Id, Name, User__c, User__r.Name, User__r.Email, User__r.IsActive,
                   User__r.Profile.Name, Is_Managed__c, Status__c, Is_Excluded__c,
                   Last_Activity__c, Deactivated_At__c, Reactivated_At__c,
                   Is_Frequent_User__c, Has_Active_Session__c
            FROM   License_Assignment__c
            WHERE  Is_Managed__c = true
            ORDER BY CreatedDate DESC
            LIMIT  200
        ];
    }

    // ─────────────────────────────────────────────────────────────
    // License capacity
    // ─────────────────────────────────────────────────────────────

    /**
     * @description Returns live UserLicense capacity for the managed license type.
     */
    @AuraEnabled(cacheable=false)
    public static Map<String, Object> getLicenseCapacity() {
        License_Settings__c cfg = License_Settings__c.getOrgDefaults();
        String licName = (cfg != null && String.isNotBlank(cfg.Managed_License_Name__c))
            ? cfg.Managed_License_Name__c : 'Salesforce';

        List<UserLicense> licenses = [
            SELECT TotalLicenses, UsedLicenses
            FROM   UserLicense
            WHERE  Name = :licName
            LIMIT  1
        ];

        Map<String, Object> result = new Map<String, Object>{ 'licenseType' => licName };
        if (!licenses.isEmpty()) {
            Integer total = (Integer) licenses[0].TotalLicenses;
            Integer used  = (Integer) licenses[0].UsedLicenses;
            result.put('totalLicenses',     total);
            result.put('usedLicenses',      used);
            result.put('availableLicenses', total - used);
        } else {
            result.put('totalLicenses',     0);
            result.put('usedLicenses',      0);
            result.put('availableLicenses', 0);
        }
        return result;
    }

    // ─────────────────────────────────────────────────────────────
    // Scheduling stub
    // ─────────────────────────────────────────────────────────────

    /**
     * @description Stub: schedules the nightly Licman deactivation job.
     * TODO: Wire to LicenseDailyJobSchedulable once that class is deployed.
     */
    @AuraEnabled
    public static String scheduleJob(String cronExpression) {
        // Remove existing job if any
        List<CronTrigger> existing = [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'Licman Daily Job' LIMIT 1];
        if (!existing.isEmpty()) {
            System.abortJob(existing[0].Id);
        }
        return System.schedule('Licman Daily Job', cronExpression, new LicenseDailyJobSchedulable());
    }
}
