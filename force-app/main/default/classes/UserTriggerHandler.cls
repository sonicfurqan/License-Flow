public without sharing class UserTriggerHandler {
    
    /**
     * @description Handles after update logic on User records.
     *              Specifically listens for manual IsActive changes and updates
     *              corresponding License_Assignment__c records accordingly.
     */
    public static void handleAfterUpdate(List<User> newUsers, Map<Id, User> oldMap) {
        // Skip processing if the DML is initiated by the system (LicenseManagerService)
        if (LicenseManagerService.isSystemProcessing) {
            return;
        }

        Set<Id> manuallyActivatedIds = new Set<Id>();
        Set<Id> manuallyDeactivatedIds = new Set<Id>();

        for (User u : newUsers) {
            User oldU = oldMap.get(u.Id);
            if (u.IsActive != oldU.IsActive) {
                if (u.IsActive) {
                    manuallyActivatedIds.add(u.Id);
                } else {
                    manuallyDeactivatedIds.add(u.Id);
                }
            }
        }

        if (manuallyActivatedIds.isEmpty() && manuallyDeactivatedIds.isEmpty()) {
            return;
        }

        Set<Id> allChangedIds = new Set<Id>();
        allChangedIds.addAll(manuallyActivatedIds);
        allChangedIds.addAll(manuallyDeactivatedIds);

        List<License_Assignment__c> assignments = [
            SELECT Id, User__c, Status__c
            FROM License_Assignment__c
            WHERE User__c IN :allChangedIds AND Is_Managed__c = true
        ];

        if (assignments.isEmpty()) {
            return;
        }

        List<License_Assignment__c> toUpdate = new List<License_Assignment__c>();

        for (License_Assignment__c a : assignments) {
            if (manuallyActivatedIds.contains(a.User__c)) {
                a.Status__c = 'Active';
                a.Reactivated_At__c = System.now();
                a.Last_Activity__c = System.now();
                toUpdate.add(a);
            } else if (manuallyDeactivatedIds.contains(a.User__c)) {
                a.Status__c = 'Deactivated_Manual';
                a.Deactivated_At__c = System.now();
                a.Reason__c = 'Manual';
                toUpdate.add(a);
            }
        }

        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }

        // If an admin manually activated a managed user, they consumed a license.
        // We might be over our license pool limit, so we should asynchronously enforce the pool.
        if (!manuallyActivatedIds.isEmpty()) {
            License_Settings__c cfg = LicenseManagerService.getSettings();
            if (cfg.Is_Enabled__c && !System.isFuture() && !System.isBatch() && !System.isQueueable()) {
                System.enqueueJob(new LicenseSwapQueueable(LicenseManagerService.TriggerSource.Manual.name()));
            }
        }
    }
}
