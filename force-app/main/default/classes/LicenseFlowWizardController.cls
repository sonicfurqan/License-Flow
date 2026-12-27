/**
 * @description Controller for the LicenseFlow Setup Wizard LWC.
 *              Reads and writes License_Settings__c org-defaults, manages
 *              License_Assignment__c enrollment, and queries User / UserLicense data.
 */
public with sharing class LicenseFlowWizardController {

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

    @AuraEnabled
    public static Integer enrollUsers(List<Id> userIds) {
        if (userIds == null || userIds.isEmpty()) return 0;

        Set<Id> existingIds = new Set<Id>();
        for (License_Assignment__c assignment : [
            SELECT User__c FROM License_Assignment__c WHERE User__c IN :userIds
        ]) {
            existingIds.add(assignment.User__c);
        }

        List<License_Assignment__c> assignments = new List<License_Assignment__c>();
        for (Id userId : userIds) {
            if (!existingIds.contains(userId)) {
                assignments.add(new License_Assignment__c(
                    User__c = userId,
                    Is_Managed__c = true,
                    Status__c = 'Pending_First_Login'
                ));
            }
        }

        if (!assignments.isEmpty()) insert assignments;
        return assignments.size();
    }

    @AuraEnabled
    public static void unenrollUser(Id assignmentId) {
        if (assignmentId == null) return;
        List<License_Assignment__c> assignments = [
            SELECT Id FROM License_Assignment__c WHERE Id = :assignmentId LIMIT 1
        ];
        if (!assignments.isEmpty()) delete assignments;
    }

    @AuraEnabled(cacheable=false)
    public static List<User> searchUsers(String searchTerm) {
        if (String.isBlank(searchTerm)) return new List<User>();

        Set<Id> managedIds = new Set<Id>();
        for (License_Assignment__c assignment : [
            SELECT User__c FROM License_Assignment__c
            WHERE Is_Managed__c = true
        ]) {
            managedIds.add(assignment.User__c);
        }

        String term = '%' + String.escapeSingleQuotes(searchTerm.trim()) + '%';
        List<User> matches = [
            SELECT Id, Name, Email, Title, Department
            FROM User
            WHERE IsActive = true
              AND (Name LIKE :term OR Email LIKE :term OR Username LIKE :term)
            ORDER BY Name
            LIMIT 50
        ];

        List<User> unmanaged = new List<User>();
        for (User candidate : matches) {
            if (!managedIds.contains(candidate.Id)) unmanaged.add(candidate);
        }
        return unmanaged;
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
    // Scheduling
    // ─────────────────────────────────────────────────────────────

    /**
     * @description Schedules the nightly LicenseFlow deactivation job.
     */
    @AuraEnabled
    public static String scheduleJob(String cronExpression) {
        // Remove existing job if any
        List<CronTrigger> existing = [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = 'LicenseFlow Daily Job' LIMIT 1];
        if (!existing.isEmpty()) {
            System.abortJob(existing[0].Id);
        }
        return System.schedule('LicenseFlow Daily Job', cronExpression, new LicenseDailyJobSchedulable());
    }
}
