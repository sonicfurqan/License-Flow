@isTest
private class UserTriggerHandlerTest {
    @testSetup
    static void setup() {
        License_Settings__c cfg = new License_Settings__c(
            Is_Enabled__c = true,
            Run_Async__c = true,
            Min_Available_Licenses__c = 1,
            Managed_License_Name__c = 'Salesforce'
        );
        insert cfg;
    }

    @isTest
    static void testManualActivation() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            FirstName = 'Test',
            LastName = 'User',
            Email = 'testuser1@licenseflow.example.com',
            Username = 'testuser1@licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias = 'tuser1',
            TimeZoneSidKey = 'America/New_York',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            ProfileId = p.Id,
            LanguageLocaleKey = 'en_US',
            IsActive = false
        );
        insert u;

        License_Assignment__c assign = new License_Assignment__c(
            User__c = u.Id,
            Is_Managed__c = true,
            Status__c = 'Deactivated_By_System'
        );
        insert assign;

        Test.startTest();
        // Manually activate in a separate setup-object context.
        User runner = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        System.runAs(runner) {
            u.IsActive = true;
            update u;
        }
        Test.stopTest();

        License_Assignment__c updatedAssign = [SELECT Status__c, Reactivated_At__c FROM License_Assignment__c WHERE Id = :assign.Id];
        System.assertEquals('Active', updatedAssign.Status__c, 'Status should be active');
        System.assertNotEquals(null, updatedAssign.Reactivated_At__c, 'Reactivated at should be populated');
    }

    @isTest
    static void testManualDeactivation() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            FirstName = 'Test2',
            LastName = 'User2',
            Email = 'testuser2@licenseflow.example.com',
            Username = 'testuser2@licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias = 'tuser2',
            TimeZoneSidKey = 'America/New_York',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            ProfileId = p.Id,
            LanguageLocaleKey = 'en_US',
            IsActive = true
        );
        insert u;

        License_Assignment__c assign = new License_Assignment__c(
            User__c = u.Id,
            Is_Managed__c = true,
            Status__c = 'Active'
        );
        insert assign;

        Test.startTest();
        // Manually deactivate in a separate setup-object context.
        User runner = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        System.runAs(runner) {
            u.IsActive = false;
            update u;
        }
        Test.stopTest();

        License_Assignment__c updatedAssign = [SELECT Status__c, Deactivated_At__c, Reason__c FROM License_Assignment__c WHERE Id = :assign.Id];
        System.assertEquals('Deactivated_Manual', updatedAssign.Status__c, 'Status should be Deactivated_Manual');
        System.assertEquals('Manual', updatedAssign.Reason__c, 'Reason should be Manual');
    }

    @isTest
    static void testSystemProcessingBypass() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            FirstName = 'Test3',
            LastName = 'User3',
            Email = 'testuser3@licenseflow.example.com',
            Username = 'testuser3@licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias = 'tuser3',
            TimeZoneSidKey = 'America/New_York',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            ProfileId = p.Id,
            LanguageLocaleKey = 'en_US',
            IsActive = true
        );
        insert u;

        License_Assignment__c assign = new License_Assignment__c(
            User__c = u.Id,
            Is_Managed__c = true,
            Status__c = 'Active'
        );
        insert assign;

        Test.startTest();
        LicenseManagerService.isSystemProcessing = true;
        User runner = [SELECT Id FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
        System.runAs(runner) {
            u.IsActive = false;
            update u;
        }
        LicenseManagerService.isSystemProcessing = false;
        Test.stopTest();

        License_Assignment__c updatedAssign = [SELECT Status__c, Reason__c FROM License_Assignment__c WHERE Id = :assign.Id];
        // Trigger should have bypassed, meaning Status and Reason were NOT updated to Manual
        System.assertEquals('Active', updatedAssign.Status__c, 'Status should remain unchanged due to bypass');
    }
}
