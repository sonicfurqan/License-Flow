@isTest
private class LicmanWizardControllerTest {

    // ─── Shared test user factory ─────────────────────────────────
    private static User makeUser(String alias) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        return new User(
            FirstName          = 'Licman',
            LastName           = alias,
            Email              = alias + '@test.licman.example.com',
            Username           = alias + '@test.licman.example.com.' + UserInfo.getOrganizationId(),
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
        License_Settings__c cfg = LicmanWizardController.getSettings();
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
        License_Settings__c cfg = LicmanWizardController.getSettings();
        Test.stopTest();

        System.assertEquals(12, cfg.Inactivity_Threshold_Hours__c, 'Should return upserted threshold');
    }

    @isTest
    static void testSaveSettings() {
        License_Settings__c cfg = LicmanWizardController.getSettings();
        cfg.Inactivity_Threshold_Hours__c = 8;
        cfg.Min_Available_Licenses__c     = 2;

        Test.startTest();
        LicmanWizardController.saveSettings(cfg);
        Test.stopTest();

        License_Settings__c saved = License_Settings__c.getOrgDefaults();
        System.assertEquals(8, saved.Inactivity_Threshold_Hours__c, 'Threshold should be 8h after save');
        System.assertEquals(2, saved.Min_Available_Licenses__c,     'Min available should be 2');
    }

    // ─── Enrollment ───────────────────────────────────────────────

    @isTest
    static void testEnrollUsers_success() {
        User u = makeUser('wiz_enroll');
        insert u;

        Test.startTest();
        Integer count = LicmanWizardController.enrollUsers(new List<Id>{ u.Id });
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
        Integer count = LicmanWizardController.enrollUsers(new List<Id>{ u.Id });
        Test.stopTest();

        System.assertEquals(0, count, 'Should not enroll already-managed user');
    }

    @isTest
    static void testEnrollUsers_emptyList() {
        Test.startTest();
        Integer count = LicmanWizardController.enrollUsers(new List<Id>());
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
        LicmanWizardController.unenrollUser(la.Id);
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
        List<User> results = LicmanWizardController.searchUsers('wiz_srch');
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
        List<User> results = LicmanWizardController.searchUsers('wiz_excl');
        Test.stopTest();

        for (User r : results) {
            System.assertNotEquals(u.Id, r.Id, 'Already-managed user should not appear in search');
        }
    }

    // ─── Managed users list ───────────────────────────────────────

    @isTest
    static void testGetManagedUsers() {
        User u = makeUser('wiz_mgd');
        insert u;
        insert new License_Assignment__c(User__c = u.Id, Is_Managed__c = true, Status__c = 'Active');

        Test.startTest();
        List<License_Assignment__c> result = LicmanWizardController.getManagedUsers();
        Test.stopTest();

        System.assert(result.size() >= 1, 'Should return at least one managed user');
    }

    // ─── License capacity ─────────────────────────────────────────

    @isTest
    static void testGetLicenseCapacity() {
        Test.startTest();
        Map<String, Object> cap = LicmanWizardController.getLicenseCapacity();
        Test.stopTest();

        System.assertNotEquals(null, cap);
        System.assert(cap.containsKey('totalLicenses'),     'Should have totalLicenses');
        System.assert(cap.containsKey('usedLicenses'),      'Should have usedLicenses');
        System.assert(cap.containsKey('availableLicenses'), 'Should have availableLicenses');
    }

    // ─── Schedule stub ────────────────────────────────────────────

    @isTest
    static void testScheduleJob_throwsStub() {
        Test.startTest();
        Boolean threw = false;
        try {
            LicmanWizardController.scheduleJob('0 0 2 * * ?');
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'scheduleJob stub should throw AuraHandledException');
    }
}
