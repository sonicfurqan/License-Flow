public class LicenseAssignmentSyncBatch implements Database.Batchable<sObject> {
    
    public Database.QueryLocator start(Database.BatchableContext BC) {
        return Database.getQueryLocator([
            SELECT Id, User__c, Status__c, Reactivated_At__c, Deactivated_At__c, Reason__c,
                   Last_Login_Date__c, Last_Password_Change__c, Last_Activity__c, CreatedDate,
                   Has_Active_Session__c, Is_Frequent_User__c, Avg_Login_Gap_Days__c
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
        
        // 1. Get Live Sessions
        Set<Id> activeSessionIds = LicenseManagerService.usersWithLiveSession(userIds);
        
        // 2. Get Login Cadence Config
        License_Settings__c cfg = LicenseManagerService.getSettings();
        Decimal lookbackDays = cfg.Frequency_Lookback_Days__c != null ? cfg.Frequency_Lookback_Days__c : 14;
        Decimal windowDays = cfg.Frequent_Login_Window_Days__c != null ? cfg.Frequent_Login_Window_Days__c : 2;
        DateTime lookbackDate = System.now().addDays(-(Integer)lookbackDays);
        
        // Query Login History for this batch
        List<LoginHistory> histories = [
            SELECT UserId, LoginTime 
            FROM LoginHistory 
            WHERE UserId IN :userIds AND LoginTime >= :lookbackDate 
            ORDER BY UserId, LoginTime DESC
        ];
        
        Map<Id, List<DateTime>> loginMap = new Map<Id, List<DateTime>>();
        for (LoginHistory lh : histories) {
            if (!loginMap.containsKey(lh.UserId)) loginMap.put(lh.UserId, new List<DateTime>());
            loginMap.get(lh.UserId).add(lh.LoginTime);
        }
        
        List<License_Assignment__c> toUpdate = new List<License_Assignment__c>();
        
        for (License_Assignment__c a : scope) {
            User u = userMap.get(a.User__c);
            if (u == null) continue;
            
            Boolean changed = false;
            
            // Sync Session
            Boolean hasSession = activeSessionIds.contains(u.Id);
            if (a.Has_Active_Session__c != hasSession) {
                a.Has_Active_Session__c = hasSession;
                changed = true;
            }
            
            // Sync Cadence
            List<DateTime> logins = loginMap.get(a.User__c);
            if (logins != null && logins.size() > 1) {
                Long totalGapMs = 0;
                for (Integer i = 0; i < logins.size() - 1; i++) {
                    totalGapMs += (logins[i].getTime() - logins[i+1].getTime());
                }
                Decimal avgGapDays = (Decimal)totalGapMs / (1000 * 60 * 60 * 24 * (logins.size() - 1));
                Boolean isFreq = avgGapDays <= windowDays;
                
                if (a.Avg_Login_Gap_Days__c != avgGapDays) {
                    a.Avg_Login_Gap_Days__c = avgGapDays;
                    changed = true;
                }
                if (a.Is_Frequent_User__c != isFreq) {
                    a.Is_Frequent_User__c = isFreq;
                    changed = true;
                }
            } else {
                if (a.Avg_Login_Gap_Days__c != null) {
                    a.Avg_Login_Gap_Days__c = null;
                    changed = true;
                }
                if (a.Is_Frequent_User__c != false) {
                    a.Is_Frequent_User__c = false;
                    changed = true;
                }
            }
            
            // Sync User Fields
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
