/**
 * @description Admin actions behind the LicenseFlow setup guide, settings and user management.
 *              Everything that changes data lives here: the Viewer permission set has no access
 *              to this class, only to the read-only LicenseFlowDashboardController.
 */
public with sharing class LicenseFlowWizardController {

    private static final String JOB_NAME = 'LicenseFlow Daily Job';

    // ─────────────────────────────────────────────────────────────
    // Settings
    // ─────────────────────────────────────────────────────────────

    /** Saved settings, or the defaults when nothing has been saved yet. */
    @AuraEnabled
    public static License_Settings__c getSettings() {
        return LicenseManagerService.getSettings();
    }

    /**
     * @description Applies only the fields present on `settings` to the org-default record, so the
     *              setup guide and the settings page can't overwrite each other's values.
     */
    @AuraEnabled
    public static void saveSettings(License_Settings__c settings) {
        License_Settings__c cfg = LicenseManagerService.getSettings();
        Map<String, Object> changes = settings.getPopulatedFieldsAsMap();
        for (String field : changes.keySet()) {
            if (field.endsWith('__c')) cfg.put(field, changes.get(field));
        }

        String problem = findProblem(cfg);
        if (problem != null) throw error(problem);

        if (cfg.Id == null) cfg.SetupOwnerId = UserInfo.getOrganizationId();
        try {
            upsert cfg;
            rescheduleIfChanged(cfg.Daily_Job_Cron__c);
        } catch (Exception e) {
            throw error('Settings were not saved: ' + e.getMessage());
        }
    }

    private static String findProblem(License_Settings__c cfg) {
        List<UserLicense> lic = [SELECT TotalLicenses FROM UserLicense WHERE Name = :cfg.Managed_License_Name__c LIMIT 1];
        if (lic.isEmpty()) return 'Choose a license type that exists in this org.';
        if (cfg.Min_Available_Licenses__c == null || cfg.Min_Available_Licenses__c < 1) {
            return 'Licenses to keep free must be at least 1.';
        }
        if (cfg.Min_Available_Licenses__c >= lic[0].TotalLicenses) {
            return 'Licenses to keep free must be less than the ' + lic[0].TotalLicenses + ' this org has.';
        }
        if (cfg.Inactivity_Threshold_Hours__c == null || cfg.Inactivity_Threshold_Hours__c < 0.5) {
            return 'Idle time must be at least half an hour.';
        }
        if (cfg.Frequent_Login_Window_Days__c == null || cfg.Frequent_Login_Window_Days__c < 1
            || cfg.Frequency_Lookback_Days__c == null || cfg.Frequency_Lookback_Days__c < 1) {
            return 'Frequent-user days must be at least 1.';
        }
        if (cfg.Reactivation_Grace_Minutes__c == null || cfg.Reactivation_Grace_Minutes__c < 0) {
            return 'Protection after returning can\'t be blank or negative.';
        }
        if (String.isBlank(cfg.Daily_Job_Cron__c)) return 'Choose a time for the nightly job.';
        if (cfg.Is_Enabled__c && !cfg.Dry_Run__c && !cfg.SSO_Confirmed__c && !cfg.Out_Of_Band_Enabled__c) {
            return 'Before going live, confirm that single sign-on works for your users. '
                + 'Without it, deactivated users can\'t get back in.';
        }
        return null;
    }

    /** Active license types that internal users can hold, with current usage. */
    @AuraEnabled
    public static List<Map<String, Object>> getLicenseTypes() {
        Map<String, Map<String, Object>> byName = new Map<String, Map<String, Object>>();
        for (Profile p : [
            SELECT UserLicense.Name, UserLicense.TotalLicenses, UserLicense.UsedLicenses
            FROM Profile
            WHERE UserType = 'Standard' AND UserLicense.Status = 'Active' AND UserLicense.TotalLicenses > 0
            ORDER BY UserLicense.Name
        ]) {
            byName.put(p.UserLicense.Name, new Map<String, Object>{
                'name' => p.UserLicense.Name,
                'total' => p.UserLicense.TotalLicenses,
                'used' => p.UserLicense.UsedLicenses
            });
        }
        return byName.values();
    }

    // ─────────────────────────────────────────────────────────────
    // Setup guide
    // ─────────────────────────────────────────────────────────────

    /** Last step of the guide: turns on the nightly job, live or as a dry run. */
    @AuraEnabled
    public static void finishSetup(Boolean goLive) {
        if ([SELECT COUNT() FROM License_Assignment__c WHERE Is_Managed__c = true LIMIT 1] == 0) {
            throw error('Enroll at least one user first.');
        }
        saveSettings(new License_Settings__c(
            Is_Enabled__c = true,
            Dry_Run__c = goLive != true,
            Setup_Completed__c = true
        ));
        scheduleJob();
    }

    // ─────────────────────────────────────────────────────────────
    // Managed users
    // ─────────────────────────────────────────────────────────────

    /** Active internal users on the managed license type who aren't enrolled yet. Blank term lists all. */
    @AuraEnabled
    public static List<User> searchUsers(String searchTerm) {
        String term = '%' + (searchTerm == null ? '' : searchTerm.trim()) + '%';
        String licenseName = LicenseManagerService.getSettings().Managed_License_Name__c;
        return [
            SELECT Id, Name, Email, Title, Department, LastLoginDate
            FROM User
            WHERE IsActive = true
              AND UserType = 'Standard'
              AND Profile.UserLicense.Name = :licenseName
              AND (Name LIKE :term OR Email LIKE :term OR Username LIKE :term)
              AND Id NOT IN (SELECT User__c FROM License_Assignment__c WHERE Is_Managed__c = true)
            ORDER BY Name
            LIMIT 100
        ];
    }

    /** Enrolls users, re-enrolling any whose management was suspended. Returns how many changed. */
    @AuraEnabled
    public static Integer enrollUsers(List<Id> userIds) {
        if (userIds == null || userIds.isEmpty()) return 0;

        Map<Id, License_Assignment__c> existing = new Map<Id, License_Assignment__c>();
        for (License_Assignment__c a : [
            SELECT User__c, Is_Managed__c FROM License_Assignment__c WHERE User__c IN :userIds
        ]) {
            existing.put(a.User__c, a);
        }

        List<License_Assignment__c> toSave = new List<License_Assignment__c>();
        for (User u : [
            SELECT Id, LastLoginDate FROM User
            WHERE Id IN :userIds AND IsActive = true AND UserType = 'Standard'
        ]) {
            License_Assignment__c a = existing.get(u.Id);
            if (a != null && a.Is_Managed__c) continue;
            if (a == null) a = new License_Assignment__c(User__c = u.Id);
            a.Is_Managed__c = true;
            a.Status__c = u.LastLoginDate == null ? 'Pending_First_Login' : 'Active';
            a.Last_Login_Date__c = u.LastLoginDate;
            toSave.add(a);
        }
        upsert toSave;
        return toSave.size();
    }

    @AuraEnabled
    public static void unenrollUser(Id assignmentId) {
        delete [SELECT Id FROM License_Assignment__c WHERE Id = :assignmentId];
    }

    @AuraEnabled
    public static void setExcluded(Id assignmentId, Boolean excluded) {
        update new License_Assignment__c(Id = assignmentId, Is_Excluded__c = excluded == true);
    }

    /** Admin override: works in dry run too. UserTrigger updates the managed-user record. */
    @AuraEnabled
    public static void reactivateUser(Id assignmentId) {
        Id userId = [SELECT User__c FROM License_Assignment__c WHERE Id = :assignmentId].User__c;
        try {
            update new User(Id = userId, IsActive = true);
        } catch (DmlException e) {
            throw error('Could not reactivate this user: ' + e.getDmlMessage(0));
        }
        License_Swap_Log__c log = LicenseManagerService.newLog('Reactivate', userId,
            LicenseManagerService.TriggerSource.Manual.name(), LicenseManagerService.getSettings(),
            'Reactivated by an administrator.');
        log.Dry_Run__c = false;
        LicenseManagerService.saveLogs(new List<License_Swap_Log__c>{ log });
    }

    // ─────────────────────────────────────────────────────────────
    // Jobs
    // ─────────────────────────────────────────────────────────────

    /** Schedules the nightly job at the configured time, unless it is already scheduled. */
    @AuraEnabled
    public static void scheduleJob() {
        if (!scheduledJobs().isEmpty()) return;
        try {
            System.schedule(JOB_NAME, LicenseManagerService.getSettings().Daily_Job_Cron__c, new LicenseDailyJobSchedulable());
        } catch (Exception e) {
            throw error('The nightly job could not be scheduled: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static void abortJob() {
        for (CronTrigger job : scheduledJobs()) System.abortJob(job.Id);
    }

    @AuraEnabled
    public static LicenseManagerService.SwapPlan runJobNow() {
        return LicenseManagerService.dailyDeactivation();
    }

    /** Starts the user sync and returns its job Id for getJobStatus. */
    @AuraEnabled
    public static Id syncAllUsers() {
        return Database.executeBatch(new LicenseAssignmentSyncBatch(), 200);
    }

    @AuraEnabled
    public static Map<String, Object> getJobStatus(Id jobId) {
        AsyncApexJob job = [SELECT Status, NumberOfErrors FROM AsyncApexJob WHERE Id = :jobId];
        return new Map<String, Object>{
            'isDone' => new Set<String>{ 'Completed', 'Failed', 'Aborted' }.contains(job.Status),
            'isSuccess' => job.Status == 'Completed' && job.NumberOfErrors == 0
        };
    }

    private static List<CronTrigger> scheduledJobs() {
        return [SELECT Id, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME];
    }

    private static void rescheduleIfChanged(String cron) {
        List<CronTrigger> jobs = scheduledJobs();
        if (jobs.isEmpty() || jobs[0].CronExpression == cron) return;
        abortJob();
        System.schedule(JOB_NAME, cron, new LicenseDailyJobSchedulable());
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
