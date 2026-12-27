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

        updateAssignmentsAsync(manuallyActivatedIds, manuallyDeactivatedIds);
    }

    @future
    private static void updateAssignmentsAsync(Set<Id> manuallyActivatedIds, Set<Id> manuallyDeactivatedIds) {
        Set<Id> allChangedIds = new Set<Id>();
        allChangedIds.addAll(manuallyActivatedIds);
        allChangedIds.addAll(manuallyDeactivatedIds);

        List<License_Assignment__c> assignments = [
            SELECT Id, User__c, Status__c
            FROM License_Assignment__c
            WHERE User__c IN :allChangedIds AND Is_Managed__c = true
        ];

        List<License_Assignment__c> toUpdate = new List<License_Assignment__c>();
        for (License_Assignment__c assignment : assignments) {
            if (manuallyActivatedIds.contains(assignment.User__c)) {
                assignment.Status__c = 'Active';
                assignment.Reactivated_At__c = System.now();
                assignment.Last_Activity__c = System.now();
                toUpdate.add(assignment);
            } else if (manuallyDeactivatedIds.contains(assignment.User__c)) {
                assignment.Status__c = 'Deactivated_Manual';
                assignment.Deactivated_At__c = System.now();
                assignment.Reason__c = 'Manual';
                toUpdate.add(assignment);
            }
        }

        if (!toUpdate.isEmpty()) update toUpdate;

        // An activated user took a license, so check the pool. Only after the update above:
        // otherwise the check still sees them as idle and deactivates them again.
        if (!manuallyActivatedIds.isEmpty() && LicenseManagerService.getSettings().Is_Enabled__c) {
            System.enqueueJob(new LicenseSwapQueueable(LicenseManagerService.TriggerSource.Manual.name()));
        }
    }
}
