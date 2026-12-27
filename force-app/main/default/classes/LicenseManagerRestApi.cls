@RestResource(urlMapping='/licenseflow/v1/reactivate')
global with sharing class LicenseManagerRestApi {

    @HttpPost
    global static ResponseWrapper doPost(String identifier, String identifierType, String reason) {
        ResponseWrapper res = new ResponseWrapper();
        
        try {
            License_Settings__c cfg = LicenseManagerService.getSettings();
            if (!cfg.Out_Of_Band_Enabled__c) {
                res.status = 'error';
                res.message = 'Out-of-band reactivation is disabled.';
                return res;
            }
            List<User> users;
            if (identifierType == 'Email') {
                users = [SELECT Id, IsActive FROM User WHERE Email = :identifier AND UserType = 'Standard' LIMIT 1];
            } else if (identifierType == 'Username') {
                users = [SELECT Id, IsActive FROM User WHERE Username = :identifier AND UserType = 'Standard' LIMIT 1];
            } else if (identifierType == 'FederationIdentifier') {
                users = [SELECT Id, IsActive FROM User WHERE FederationIdentifier = :identifier AND UserType = 'Standard' LIMIT 1];
            } else {
                res.status = 'error';
                res.message = 'Invalid identifierType. Use Email, Username, or FederationIdentifier.';
                return res;
            }

            if (users.isEmpty()) {
                res.status = 'not_managed';
                res.message = 'User not found or not standard.';
                return res;
            }

            Id userId = users[0].Id;
            Boolean wasInactive = !users[0].IsActive;

            List<License_Assignment__c> assigns = [SELECT Id, Is_Managed__c FROM License_Assignment__c WHERE User__c = :userId LIMIT 1];
            if (assigns.isEmpty() || !assigns[0].Is_Managed__c) {
                res.status = 'not_managed';
                res.message = 'User is not enrolled in the license pool.';
                return res;
            }

            LicenseManagerService.reactivateAndEnforce(userId, LicenseManagerService.TriggerSource.Out_Of_Band);

            res.status = wasInactive ? 'reactivated' : 'already_active';
            if (wasInactive && cfg.Dry_Run__c) res.message = 'Dry run is on, so the user was not actually reactivated.';
            res.userId = userId;
            res.runId = Request.getCurrent().getRequestId();

        } catch (Exception e) {
            res.status = 'error';
            res.message = e.getMessage();
        }
        
        return res;
    }

    global class ResponseWrapper {
        global String status;
        global String userId;
        global Integer activeCount;
        global String runId;
        global String message;
    }
}
