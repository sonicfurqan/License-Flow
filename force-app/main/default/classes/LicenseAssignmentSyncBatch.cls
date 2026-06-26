public class LicenseAssignmentSyncBatch implements Database.Batchable<sObject> {
    
    public Database.QueryLocator start(Database.BatchableContext BC) {
        return Database.getQueryLocator([
            SELECT Id, User__c, Status__c, Reactivated_At__c, Deactivated_At__c, Reason__c,
                   Last_Login_Date__c, Last_Password_Change__c, Last_Activity__c, CreatedDate
            FROM License_Assignment__c 
            WHERE Is_Managed__c = true
        ]);
    }
    
    public void execute(Database.BatchableContext BC, List<License_Assignment__c> scope) {
        Set<Id> userIds = new Set<Id>();
        for (License_Assignment__c a : scope) {
            userIds.add(a.User__c);
        }
        
        Map<Id, User> userMap = new Map<Id, User>([
            SELECT Id, IsActive, LastLoginDate, LastPasswordChangeDate 
            FROM User 
            WHERE Id IN :userIds
        ]);
        
        List<License_Assignment__c> toUpdate = new List<License_Assignment__c>();
        
        for (License_Assignment__c a : scope) {
            User u = userMap.get(a.User__c);
            if (u == null) continue;
            
            Boolean changed = false;
            
            if (a.Last_Login_Date__c != u.LastLoginDate) {
                a.Last_Login_Date__c = u.LastLoginDate;
                changed = true;
            }
            if (a.Last_Password_Change__c != u.LastPasswordChangeDate) {
                a.Last_Password_Change__c = u.LastPasswordChangeDate;
                changed = true;
            }
            
            // Sync Status based on IsActive
            if (u.IsActive && a.Status__c != 'Active') {
                a.Status__c = 'Active';
                a.Reactivated_At__c = System.now();
                changed = true;
            } else if (!u.IsActive && (a.Status__c == 'Active' || a.Status__c == 'Pending_First_Login')) {
                a.Status__c = 'Deactivated_Manual';
                a.Deactivated_At__c = System.now();
                a.Reason__c = 'Manual';
                changed = true;
            }
            
            // Calculate Last_Activity__c
            DateTime maxTime = a.Last_Activity__c;
            if (u.LastLoginDate != null && (maxTime == null || u.LastLoginDate > maxTime)) maxTime = u.LastLoginDate;
            if (u.LastPasswordChangeDate != null && (maxTime == null || u.LastPasswordChangeDate > maxTime)) maxTime = u.LastPasswordChangeDate;
            
            if (a.Last_Activity__c != maxTime) {
                a.Last_Activity__c = maxTime;
                changed = true;
            }
            
            if (changed) {
                toUpdate.add(a);
            }
        }
        
        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }
    }
    
    public void finish(Database.BatchableContext BC) {
        // Optional completion logic
    }
}
