@isTest
private class LicenseFlowWizardControllerTest {

    // ─── Shared test user factory ─────────────────────────────────
    private static User makeUser(String alias) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        return new User(
            FirstName          = 'LicenseFlow',
            LastName           = alias,
            Email              = alias + '@test.licenseflow.example.com',
            Username           = alias + '@test.licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias              = alias.left(8),
            TimeZoneSidKey     = 'America/New_York',
            LocaleSidKey       = 'en_US',
            EmailEncodingKey   = 'UTF-8',
            ProfileId          = p.Id,
            LanguageLocaleKey  = 'en_US'
        );
    }

    // ─── Settings ────────────────────────────────────────────────

    @isTest
    static void testGetSettings_returnsDefaults() {
        Test.startTest();
        License_Settings__c cfg = LicenseFlowWizardController.getSettings();
        Test.stopTest();

        System.assertNotEquals(null, cfg, 'Settings must not be null');
        System.assertEquals(6,               cfg.Inactivity_Threshold_Hours__c, 'Default threshold 6h');
        System.assertEquals('SSO_And_KeepWarm', cfg.Process_Mode__c, 'Default process mode');
        System.assertEquals(true,             cfg.Require_Prior_Login__c, 'Default prior login true');
    }

    @isTest
    static void testGetSettings_existingRecord() {
        License_Settings__c existing = new License_Settings__c(
            Inactivity_Threshold_Hours__c = 12,
            Min_Available_Licenses__c     = 3,
            Managed_License_Name__c       = 'Salesforce'
        );
        upsert existing;

        Test.startTest();
        License_Settings__c cfg = LicenseFlowWizardController.getSettings();
        Test.stopTest();

        System.assertEquals(12, cfg.Inactivity_Threshold_Hours__c, 'Should return upserted threshold');
    }

    @isTest
    static void testSaveSettings() {
        License_Settings__c cfg = LicenseFlowWizardController.getSettings();
        cfg.Inactivity_Threshold_Hours__c = 8;

        Test.startTest();
        LicenseFlowWizardController.saveSettings(cfg);
        Test.stopTest();

        License_Settings__c saved = License_Settings__c.getOrgDefaults();
        System.assertEquals(8, saved.Inactivity_Threshold_Hours__c, 'Threshold should be 8h after save');
    }

    // ─── Enrollment ───────────────────────────────────────────────

    @isTest
    static void testEnrollUsers_success() {
        User u = makeUser('wiz_enroll');
        insert u;

        Test.startTest();
        Integer count = LicenseFlowWizardController.enrollUsers(new List<Id>{ u.Id });
        Test.stopTest();

        System.assertEquals(1, count, 'Should enroll 1 user');
        List<License_Assignment__c> result = [
            SELECT Id, Status__c FROM License_Assignment__c WHERE User__c = :u.Id
        ];
        System.assertEquals(1, result.size(), 'One assignment created');
        System.assertEquals('Pending_First_Login', result[0].Status__c);
    }

    @isTest
    static void testEnrollUsers_skipDuplicate() {
        User u = makeUser('wiz_dup');
        insert u;
        insert new License_Assignment__c(User__c = u.Id, Is_Managed__c = true, Status__c = 'Active');

        Test.startTest();
        Integer count = LicenseFlowWizardController.enrollUsers(new List<Id>{ u.Id });
        Test.stopTest();

        System.assertEquals(0, count, 'Should not enroll already-managed user');
    }

    @isTest
    static void testEnrollUsers_emptyList() {
        Test.startTest();
        Integer count = LicenseFlowWizardController.enrollUsers(new List<Id>());
        Test.stopTest();
        System.assertEquals(0, count);
    }

    @isTest
    static void testUnenrollUser() {
        User u = makeUser('wiz_unenroll');
        insert u;
        License_Assignment__c la = new License_Assignment__c(
            User__c = u.Id, Is_Managed__c = true, Status__c = 'Active'
        );
        insert la;

        Test.startTest();
        LicenseFlowWizardController.unenrollUser(la.Id);
        Test.stopTest();

        System.assertEquals(0,
            [SELECT COUNT() FROM License_Assignment__c WHERE Id = :la.Id],
            'Assignment should be deleted'
        );
    }

    // ─── Search ───────────────────────────────────────────────────

    @isTest
    static void testSearchUsers_returnsMatches() {
        User u = makeUser('wiz_srch');
        insert u;

        Test.startTest();
        List<User> results = LicenseFlowWizardController.searchUsers('wiz_srch');
        Test.stopTest();

        System.assertNotEquals(null, results, 'Search results not null');
        // User may appear in results if not already managed
        Boolean found = false;
        for (User r : results) {
            if (r.Id == u.Id) { found = true; break; }
        }
        System.assert(found, 'Newly created user should appear in search results');
    }

    @isTest
    static void testSearchUsers_excludesManaged() {
        User u = makeUser('wiz_excl');
        insert u;
        insert new License_Assignment__c(User__c = u.Id, Is_Managed__c = true, Status__c = 'Active');

        Test.startTest();
        List<User> results = LicenseFlowWizardController.searchUsers('wiz_excl');
        Test.stopTest();

        for (User r : results) {
            System.assertNotEquals(u.Id, r.Id, 'Already-managed user should not appear in search');
        }
    }

    // ─── License types ───────────────────────────────────────────

    @isTest
    static void testGetLicenseTypes() {
        Set<Object> names = new Set<Object>();
        for (Map<String, Object> t : LicenseFlowWizardController.getLicenseTypes()) names.add(t.get('name'));
        System.assert(names.contains('Salesforce'), 'Should offer the Salesforce license');
    }

    // ─── Saving and validation ───────────────────────────────────

    private static String saveError(License_Settings__c changes) {
        try {
            LicenseFlowWizardController.saveSettings(changes);
            return null;
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
    }

    @isTest
    static void testSaveSettings_onlyTouchesFieldsSent() {
        LicenseFlowWizardController.saveSettings(new License_Settings__c(Inactivity_Threshold_Hours__c = 9));
        LicenseFlowWizardController.saveSettings(new License_Settings__c(Process_Mode__c = 'SSO_Only'));
        License_Settings__c saved = License_Settings__c.getOrgDefaults();
        System.assertEquals(9, saved.Inactivity_Threshold_Hours__c);
        System.assertEquals('SSO_Only', saved.Process_Mode__c);
        System.assertEquals(1, [SELECT COUNT() FROM License_Settings__c]);
    }

    @isTest
    static void testSaveSettings_rejectsBadValues() {
        System.assertNotEquals(null, saveError(new License_Settings__c(Managed_License_Name__c = 'Nope')));
        System.assertNotEquals(null, saveError(new License_Settings__c(Min_Available_Licenses__c = 0)));
        System.assertNotEquals(null, saveError(new License_Settings__c(Min_Available_Licenses__c = 9999)));
        System.assertNotEquals(null, saveError(new License_Settings__c(Inactivity_Threshold_Hours__c = null)));
        System.assertNotEquals(null, saveError(new License_Settings__c(Daily_Job_Cron__c = '')));
        System.assertEquals(0, [SELECT COUNT() FROM License_Settings__c], 'Nothing should be saved');
    }

    @isTest
    static void testCannotGoLiveWithoutAWayBackIn() {
        System.assert(saveError(new License_Settings__c(Dry_Run__c = false)).contains('single sign-on'));
        System.assertEquals(null, saveError(new License_Settings__c(Dry_Run__c = false, SSO_Confirmed__c = true)));
    }

    // ─── Setup guide ─────────────────────────────────────────────

    @isTest
    static void testFinishSetup() {
        try {
            LicenseFlowWizardController.finishSetup(false);
            System.assert(false, 'Should need an enrolled user');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Enroll'));
        }

        insert new License_Assignment__c(User__c = UserInfo.getUserId(), Is_Managed__c = true);
        LicenseFlowWizardController.finishSetup(false);

        License_Settings__c saved = License_Settings__c.getOrgDefaults();
        System.assertEquals(true, saved.Dry_Run__c);
        System.assertEquals(true, saved.Setup_Completed__c);
        System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = 'LicenseFlow Daily Job']);
    }

    // ─── Managed users ───────────────────────────────────────────

    @isTest
    static void testEnrollUsers_resumesSuspended() {
        License_Assignment__c a = new License_Assignment__c(User__c = UserInfo.getUserId(), Is_Managed__c = false);
        insert a;
        System.assertEquals(1, LicenseFlowWizardController.enrollUsers(new List<Id>{ UserInfo.getUserId() }));
        System.assertEquals(true, [SELECT Is_Managed__c FROM License_Assignment__c].Is_Managed__c);
    }

    @isTest
    static void testSetExcluded() {
        License_Assignment__c a = new License_Assignment__c(User__c = UserInfo.getUserId());
        insert a;
        LicenseFlowWizardController.setExcluded(a.Id, true);
        System.assertEquals(true, [SELECT Is_Excluded__c FROM License_Assignment__c].Is_Excluded__c);
    }

    @isTest
    static void testReactivateUser() {
        User u = makeUser('wiz_react');
        u.IsActive = false;
        insert u;
        License_Assignment__c a = new License_Assignment__c(User__c = u.Id, Status__c = 'Deactivated_By_System');
        insert a;

        Test.startTest();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            LicenseFlowWizardController.reactivateUser(a.Id);
        }
        Test.stopTest();

        System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
        System.assertEquals('Active', [SELECT Status__c FROM License_Assignment__c].Status__c);
    }

    // ─── Jobs ────────────────────────────────────────────────────

    @isTest
    static void testChangingTheTimeReschedulesTheJob() {
        LicenseFlowWizardController.scheduleJob();
        LicenseFlowWizardController.saveSettings(new License_Settings__c(Daily_Job_Cron__c = '0 30 3 * * ?'));
        List<CronTrigger> jobs = [SELECT CronExpression FROM CronTrigger WHERE CronJobDetail.Name = 'LicenseFlow Daily Job'];
        System.assertEquals(1, jobs.size());
        System.assertEquals('0 30 3 * * ?', jobs[0].CronExpression);
        LicenseFlowWizardController.abortJob();
        System.assertEquals(0, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = 'LicenseFlow Daily Job']);
    }

    @isTest
    static void testRunAndSync() {
        Test.startTest();
        System.assertNotEquals(null, LicenseFlowWizardController.runJobNow().message);
        Id jobId = LicenseFlowWizardController.syncAllUsers();
        Test.stopTest();
        System.assertEquals(true, LicenseFlowWizardController.getJobStatus(jobId).get('isDone'));
    }
}
