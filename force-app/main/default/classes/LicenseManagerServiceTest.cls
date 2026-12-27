@isTest
private class LicenseManagerServiceTest {

    // The org under test has whatever licenses it has, so force a shortage by asking for more
    // free licenses than exist. (saveSettings rejects that; direct DML doesn't.)
    private static License_Settings__c shortOf(String mode, Boolean dryRun) {
        UserLicense lic = [SELECT TotalLicenses, UsedLicenses FROM UserLicense WHERE Name = 'Salesforce' LIMIT 1];
        License_Settings__c cfg = new License_Settings__c(
            SetupOwnerId = UserInfo.getOrganizationId(),
            Is_Enabled__c = true,
            Dry_Run__c = dryRun,
            Managed_License_Name__c = 'Salesforce',
            Min_Available_Licenses__c = lic.TotalLicenses - lic.UsedLicenses + 1, // exactly one short
            Inactivity_Threshold_Hours__c = 6,
            Process_Mode__c = mode,
            Require_Prior_Login__c = false,
            Notify_On_Deactivation__c = true
        );
        insert cfg;
        return cfg;
    }

    private static User makeUser(String alias, Boolean active) {
        return new User(
            LastName = alias, Alias = alias, Email = alias + '@licenseflow.example.com',
            Username = alias + '@licenseflow.example.com.' + UserInfo.getOrganizationId(),
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id,
            TimeZoneSidKey = 'America/New_York', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US', IsActive = active
        );
    }

    private static License_Assignment__c enroll(Id userId, Boolean frequent) {
        License_Assignment__c a = new License_Assignment__c(
            User__c = userId, Is_Managed__c = true, Status__c = 'Active', Is_Frequent_User__c = frequent
        );
        insert a;
        return a;
    }

    private static User activeUser(String alias) {
        User u = makeUser(alias, true);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    private static void backdate(License_Assignment__c a) {
        Test.setCreatedDate(a.Id, System.now().addDays(-3));
    }

    @isTest
    static void defaultsAreSafe() {
        License_Settings__c cfg = LicenseManagerService.getSettings();
        System.assertEquals(null, cfg.Id, 'Nothing saved yet');
        System.assertEquals(true, cfg.Dry_Run__c, 'New installs must start in dry run');
        System.assertEquals('Salesforce', cfg.Managed_License_Name__c);
        System.assertEquals(false, cfg.SSO_Confirmed__c);
    }

    @isTest
    static void previewChangesNothing() {
        User u = activeUser('lfprev');
        shortOf('SSO_And_KeepWarm', false);
        License_Assignment__c a = enroll(u.Id, false);
        backdate(a);

        Test.startTest();
        LicenseManagerService.SwapPlan plan = LicenseManagerService.previewSwap();
        Test.stopTest();

        System.assertEquals(1, plan.deactivateCount, plan.message);
        System.assertEquals(u.Id, plan.candidates[0].userId);
        System.assert(plan.candidates[0].reason.contains('3 days'), plan.candidates[0].reason);
        System.assertEquals(0, [SELECT COUNT() FROM License_Swap_Log__c], 'Preview must not log');
        System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
    }

    @isTest
    static void dryRunLogsButDeactivatesNobody() {
        User u = activeUser('lfdry');
        shortOf('SSO_And_KeepWarm', true);
        backdate(enroll(u.Id, false));

        Test.startTest();
        LicenseManagerService.dailyDeactivation();
        Test.stopTest();

        License_Swap_Log__c log = [SELECT Action__c, Dry_Run__c, Details__c FROM License_Swap_Log__c];
        System.assertEquals('Deactivate', log.Action__c);
        System.assertEquals(true, log.Dry_Run__c);
        System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
        System.assertEquals('Active', [SELECT Status__c FROM License_Assignment__c].Status__c);
        System.assertEquals(0, LicenseFlowDashboardController.getDashboardStats().get('recentDeactivations'),
            'Dry runs must not count as real deactivations');
    }

    @isTest
    static void liveRunDeactivatesAndLogs() {
        User u = activeUser('lflive');
        shortOf('SSO_And_KeepWarm', false);
        backdate(enroll(u.Id, false));

        Test.startTest();
        LicenseManagerService.dailyDeactivation();
        Test.stopTest();

        System.assertEquals(false, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
        System.assertEquals('Deactivated_By_System', [SELECT Status__c FROM License_Assignment__c].Status__c);
        License_Swap_Log__c log = [
            SELECT Dry_Run__c, Active_Count_Before__c, Active_Count_After__c
            FROM License_Swap_Log__c WHERE Action__c = 'Deactivate'
        ];
        System.assertEquals(false, log.Dry_Run__c);
        System.assertEquals(log.Active_Count_Before__c - 1, log.Active_Count_After__c);
    }

    @isTest
    static void processModeDecidesHowFrequentUsersAreTreated() {
        User u = activeUser('lffreq');
        License_Settings__c cfg = shortOf('Keep_Warm', true);
        backdate(enroll(u.Id, true));

        System.assertEquals(1, LicenseManagerService.previewSwap().deactivateCount, 'Nightly may take them last');

        Test.startTest();
        LicenseManagerService.enforcePool(LicenseManagerService.TriggerSource.SSO_Login);
        Test.stopTest();
        System.assertEquals('Skip', [SELECT Action__c FROM License_Swap_Log__c].Action__c,
            'Keep_Warm must not take frequent users on login');
    }

    @isTest
    static void usersMidwayBackOrOutAreLeftAlone() {
        User u = activeUser('lfback');
        shortOf('SSO_Only', false);
        License_Assignment__c a = enroll(u.Id, false);
        backdate(a);

        a.Status__c = 'Deactivated_By_System'; // just came back, record not caught up yet
        update a;
        LicenseManagerService.SwapPlan plan = LicenseManagerService.previewSwap();
        System.assertEquals(1, plan.deficit);
        System.assertEquals(0, plan.candidates.size(), 'A returning user must not be deactivated again');

        a.Deactivated_At__c = System.now(); // deactivation queued by another run
        update a;
        System.assertEquals(0, LicenseManagerService.previewSwap().deficit, 'Queued deactivations count as freed');

        a.Status__c = 'Active';
        update a;
        System.assertEquals(1, LicenseManagerService.previewSwap().deactivateCount);
    }

    @isTest
    static void excludedUsersAreNeverCandidates() {
        User u = activeUser('lfexcl');
        shortOf('SSO_Only', false);
        License_Assignment__c a = enroll(u.Id, false);
        backdate(a);
        a.Is_Excluded__c = true;
        update a;
        System.assertEquals(0, LicenseManagerService.previewSwap().candidates.size());
    }

    @isTest
    static void failedDeactivationIsReportedAndUndone() {
        // The running user can't deactivate themselves, so this update always fails.
        shortOf('SSO_And_KeepWarm', false);
        License_Assignment__c a = enroll(UserInfo.getUserId(), false);
        a.Status__c = 'Deactivated_By_System';
        update a;

        // Run it directly: async work queued by a job that itself runs at stopTest isn't executed.
        Test.startTest();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            new LicenseManagerService.DeactivateUsers(
                new List<License_Assignment__c>{ a }, LicenseManagerService.TriggerSource.Daily_Job.name()
            ).execute(null);
        }
        Test.stopTest();

        License_Swap_Log__c log = [SELECT Action__c, Details__c FROM License_Swap_Log__c];
        System.assertEquals('Error', log.Action__c);
        System.assert(log.Details__c.startsWith('Could not deactivate'), log.Details__c);
        System.assertEquals('Active', [SELECT Status__c FROM License_Assignment__c].Status__c);
    }

    @isTest
    static void emailTellsUsersHowToGetBack() {
        List<Messaging.SingleEmailMessage> mail =
            LicenseManagerService.deactivationEmails(new Set<Id>{ UserInfo.getUserId() });
        System.assertEquals(1, mail.size());
        System.assert(mail[0].getPlainTextBody().contains('single sign-on'));
    }

    @isTest
    static void jitLoginReactivatesUser() {
        User u = makeUser('lfjit', false);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        shortOf('SSO_Only', false);
        License_Assignment__c a = enroll(u.Id, false);
        a.Status__c = 'Deactivated_By_System';
        update a;

        Test.startTest();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            new LicenseJitHandler().updateUser(u.Id, null, null, null, null, null, null);
        }
        Test.stopTest();

        System.assertEquals(true, [SELECT IsActive FROM User WHERE Id = :u.Id].IsActive);
        System.assertEquals('Active', [SELECT Status__c FROM License_Assignment__c].Status__c);
    }
}
