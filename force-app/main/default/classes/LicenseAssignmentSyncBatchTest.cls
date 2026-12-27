@isTest
private class LicenseAssignmentSyncBatchTest {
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
    static void testBatchSync() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            FirstName = 'Batch',
            LastName = 'Test',
            Email = 'batchtest@licenseflow.example.com',
            Username = 'batchtest@licenseflow.example.com.' + UserInfo.getOrganizationId(),
            Alias = 'btest',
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
            Status__c = 'Deactivated_By_System' // Intentionally out of sync
        );
        insert assign;
        
        Test.startTest();
        Database.executeBatch(new LicenseAssignmentSyncBatch(), 200);
        Test.stopTest();
        
        License_Assignment__c updatedAssign = [SELECT Status__c FROM License_Assignment__c WHERE Id = :assign.Id];
        System.assertEquals('Active', updatedAssign.Status__c, 'Status should be synced to Active');
    }
}
