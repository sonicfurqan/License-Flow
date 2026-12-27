@isTest
private class LicenseFlowDashboardControllerTest {

    // ─── Setup ────────────────────────────────────────────────────
    @testSetup
    static void setup() {
        // Org-default settings
        License_Settings__c cfg = new License_Settings__c(
            Is_Enabled__c                 = true,
            Dry_Run__c                    = false,
            Inactivity_Threshold_Hours__c = 6,
            Min_Available_Licenses__c     = 1,
            Managed_License_Name__c       = 'Salesforce',
            Process_Mode__c               = 'SSO_And_KeepWarm'
        );
        upsert cfg;

        // Test user
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            FirstName         = 'Dash',
            LastName          = 'Test',
            Email             = 'dashtest@test.licenseflow.example.com',
            Username          = 'dashtest@test.licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias             = 'dashtest',
            TimeZoneSidKey    = 'America/New_York',
            LocaleSidKey      = 'en_US',
            EmailEncodingKey  = 'UTF-8',
            ProfileId         = p.Id,
            LanguageLocaleKey = 'en_US'
        );
        insert u;

        // Managed assignment
        insert new License_Assignment__c(
            User__c       = u.Id,
            Is_Managed__c = true,
            Status__c     = 'Active'
        );

        // Swap log entries
        List<License_Swap_Log__c> logs = new List<License_Swap_Log__c>{
            new License_Swap_Log__c(
                Action__c              = 'Deactivate',
                Affected_User__c       = u.Id,
                Trigger_Source__c      = 'Daily_Job',
                Active_Count_Before__c = 5,
                Active_Count_After__c  = 4,
                Run_Id__c              = 'RUN001'
            ),
            new License_Swap_Log__c(
                Action__c              = 'Reactivate',
                Affected_User__c       = u.Id,
                Trigger_Source__c      = 'SSO_Login',
                Active_Count_Before__c = 4,
                Active_Count_After__c  = 5,
                Run_Id__c              = 'RUN002'
            )
        };
        insert logs;
    }

    // ─── getDashboardStats ────────────────────────────────────────

    @isTest
    static void testGetDashboardStats_returnsAllKeys() {
        Test.startTest();
        Map<String, Object> stats = LicenseFlowDashboardController.getDashboardStats();
        Test.stopTest();

        System.assertNotEquals(null, stats, 'Stats must not be null');
        System.assert(stats.containsKey('totalManaged'),        'totalManaged key missing');
        System.assert(stats.containsKey('activeCount'),         'activeCount key missing');
        System.assert(stats.containsKey('inactiveCount'),       'inactiveCount key missing');
        System.assert(stats.containsKey('availableLicenses'),   'availableLicenses key missing');
        System.assert(stats.containsKey('isHealthy'),           'isHealthy key missing');
        System.assert(stats.containsKey('recentDeactivations'), 'recentDeactivations key missing');
        System.assert(stats.containsKey('recentReactivations'), 'recentReactivations key missing');
    }

    @isTest
    static void testGetDashboardStats_isEnabled() {
        Test.startTest();
        Map<String, Object> stats = LicenseFlowDashboardController.getDashboardStats();
        Test.stopTest();
        System.assertEquals(true, stats.get('isEnabled'), 'isEnabled should be true from setup');
    }

    @isTest
    static void testGetDashboardStats_countsManaged() {
        Test.startTest();
        Map<String, Object> stats = LicenseFlowDashboardController.getDashboardStats();
        Test.stopTest();
        System.assert((Integer) stats.get('totalManaged') >= 1, 'Should have at least 1 managed user');
    }

    @isTest
    static void testGetDashboardStats_7dayActivity() {
        Test.startTest();
        Map<String, Object> stats = LicenseFlowDashboardController.getDashboardStats();
        Test.stopTest();
        System.assert((Integer) stats.get('recentDeactivations') >= 1, 'Should count deactivation log');
        System.assert((Integer) stats.get('recentReactivations') >= 1, 'Should count reactivation log');
    }

    // ─── getRecentSwapLogs ────────────────────────────────────────

    @isTest
    static void testGetRecentSwapLogs_returnsRecords() {
        Test.startTest();
        List<License_Swap_Log__c> logs = LicenseFlowDashboardController.getRecentSwapLogs(10);
        Test.stopTest();
        System.assertNotEquals(null, logs);
        System.assert(logs.size() >= 2, 'Should return the 2 inserted log records');
    }

    @isTest
    static void testGetRecentSwapLogs_defaultLimit() {
        Test.startTest();
        List<License_Swap_Log__c> logs = LicenseFlowDashboardController.getRecentSwapLogs(null);
        Test.stopTest();
        System.assertNotEquals(null, logs);
    }

    @isTest
    static void testGetRecentSwapLogs_zeroLimit() {
        Test.startTest();
        List<License_Swap_Log__c> logs = LicenseFlowDashboardController.getRecentSwapLogs(0);
        Test.stopTest();
        System.assertNotEquals(null, logs);
    }

    // ─── getManagedUserDetails ────────────────────────────────────

    @isTest
    static void testGetManagedUserDetails_returnsUsers() {
        Test.startTest();
        List<License_Assignment__c> users = LicenseFlowDashboardController.getManagedUserDetails();
        Test.stopTest();
        System.assertNotEquals(null, users);
        System.assert(users.size() >= 1, 'Should return at least 1 managed user');
        System.assertNotEquals(null, users[0].User__r.Name, 'Related user name should be populated');
    }

    @isTest
    static void testGetManagedUserDetails_onlyManaged() {
        // All returned records must be Is_Managed__c = true
        Test.startTest();
        List<License_Assignment__c> users = LicenseFlowDashboardController.getManagedUserDetails();
        Test.stopTest();
        for (License_Assignment__c u : users) {
            System.assert(u.Is_Managed__c, 'All returned users should be managed');
        }
    }

    // ─── Scheduler ────────────────────────────────────────────────

    @isTest
    static void testSchedulerStatus() {
        System.assertEquals(false, LicenseFlowDashboardController.getSchedulerStatus().get('isScheduled'));
        LicenseFlowWizardController.scheduleJob();
        Map<String, Object> status = LicenseFlowDashboardController.getSchedulerStatus();
        System.assertEquals(true, status.get('isScheduled'));
        System.assertNotEquals(null, status.get('nextRun'));
    }

    // ─── Permissions ──────────────────────────────────────────────

    @isTest
    static void testViewerCanLookButNotTouch() {
        User viewer = [SELECT Id FROM User WHERE Alias = 'dashtest' LIMIT 1];
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new PermissionSetAssignment(
                AssigneeId = viewer.Id,
                PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'License_Manager_Viewer'].Id
            );
        }
        System.runAs(viewer) {
            Map<String, Object> stats = LicenseFlowDashboardController.getDashboardStats();
            System.assertEquals(false, stats.get('canManage'));
            System.assert(Schema.sObjectType.License_Assignment__c.fields.Status__c.isAccessible(), 'Viewer must be able to read the fields');
        }
        Set<Id> viewerClasses = new Set<Id>();
        for (SetupEntityAccess access : [
            SELECT SetupEntityId FROM SetupEntityAccess
            WHERE SetupEntityType = 'ApexClass' AND Parent.Name = 'License_Manager_Viewer'
        ]) viewerClasses.add(access.SetupEntityId);
        System.assert(viewerClasses.contains([SELECT Id FROM ApexClass WHERE Name = 'LicenseFlowDashboardController'].Id));
        System.assert(!viewerClasses.contains([SELECT Id FROM ApexClass WHERE Name = 'LicenseFlowWizardController'].Id),
            'Viewers must not reach the admin controller');
    }

    @isTest
    static void testGetPreview() {
        System.assertNotEquals(null, LicenseFlowDashboardController.getPreview().message);
    }
}
