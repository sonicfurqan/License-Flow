public without sharing class LicenseManagerService {

    public static License_Settings__c getSettings() {
        License_Settings__c cfg = License_Settings__c.getOrgDefaults();
        if (cfg.Id == null) {
            cfg = new License_Settings__c(
                Is_Enabled__c = true,
                Dry_Run__c = false,
                Inactivity_Threshold_Hours__c = 6,
                Min_Available_Licenses__c = 1,
                Managed_License_Name__c = 'Salesforce',
                Process_Mode__c = 'SSO_And_KeepWarm',
                Require_Prior_Login__c = true,
                Frequent_Login_Window_Days__c = 2,
                Frequency_Lookback_Days__c = 14,
                Run_Async__c = true,
                Reactivation_Grace_Minutes__c = 8
            );
        }
        return cfg;
    }

    public static Boolean isSystemProcessing = false;

    public enum TriggerSource {
        SSO_Login,
        Daily_Job,
        Manual,
        Out_Of_Band
    }

    public static void reactivateAndEnforce(Id userId, TriggerSource source) {
        License_Settings__c cfg = getSettings();
        if (!cfg.Is_Enabled__c) return;

        Boolean userUpdated = false;

        List<User> targetUser = [SELECT Id, IsActive FROM User WHERE Id = :userId LIMIT 1];
        if (!targetUser.isEmpty()) {
            if (!targetUser[0].IsActive) {
                if (!cfg.Dry_Run__c) {
                    isSystemProcessing = true;
                    update new User(Id = userId, IsActive = true);
                    isSystemProcessing = false;
                    userUpdated = true;
                }
                
                List<License_Assignment__c> assigns = [SELECT Id FROM License_Assignment__c WHERE User__c = :userId LIMIT 1];
                if (!assigns.isEmpty()) {
                    assigns[0].Reactivated_At__c = System.now();
                    assigns[0].Last_Activity__c = System.now();
                    assigns[0].Status__c = 'Active';
                    commitCustomObjectsAsync(JSON.serialize(new List<License_Assignment__c>{assigns[0]}));
                }
                logSwapAction('Reactivate', userId, source.name(), null, 'Reactivated returning user');
            } else {
                List<License_Assignment__c> assigns = [SELECT Id FROM License_Assignment__c WHERE User__c = :userId LIMIT 1];
                if (!assigns.isEmpty()) {
                    assigns[0].Last_Activity__c = System.now();
                    update assigns[0];
                }
            }
        }

        if (cfg.Run_Async__c || userUpdated) {
            if (!System.isFuture() && !System.isBatch() && !System.isQueueable()) {
                System.enqueueJob(new LicenseSwapQueueable(source.name()));
            } else if (System.isQueueable()) {
                System.enqueueJob(new LicenseSwapQueueable(source.name()));
            } else {
                if (!userUpdated) {
                    enforcePool(source);
                } else {
                    System.debug('Skipped enforcePool due to Mixed DML risk in future/batch context.');
                }
            }
        } else {
            enforcePool(source);
        }
    }

    public static void enforcePool(TriggerSource source) {
        License_Settings__c cfg = getSettings();
        if (!cfg.Is_Enabled__c) return;
        executeSwapLogic(cfg, source.name());
    }

    public static void dailyDeactivation() {
        License_Settings__c cfg = getSettings();
        if (!cfg.Is_Enabled__c) return;
        
        refreshLoginCadence(cfg);
        executeSwapLogic(cfg, TriggerSource.Daily_Job.name());
    }

    private static void executeSwapLogic(License_Settings__c cfg, String sourceName) {
        List<UserLicense> lic = [SELECT TotalLicenses, UsedLicenses FROM UserLicense WHERE Name = :cfg.Managed_License_Name__c LIMIT 1];
        if (lic.isEmpty()) {
            logSwapAction('Error', null, sourceName, null, 'UserLicense not found for ' + cfg.Managed_License_Name__c);
            return;
        }

        Integer availableLicenses = lic[0].TotalLicenses - lic[0].UsedLicenses;
        Integer deficit = (Integer)cfg.Min_Available_Licenses__c - availableLicenses;

        if (deficit <= 0) {
            logSwapAction('Skip', null, sourceName, null, 'Available licenses (' + availableLicenses + ') >= target (' + cfg.Min_Available_Licenses__c + ') \u2014 no deactivation needed');
            return;
        }

        List<Candidate> eligible = new List<Candidate>();
        
        List<License_Assignment__c> assignments = [
            SELECT Id, User__c, Last_Activity__c, Last_Login_Date__c, Last_Password_Change__c,
                   Is_Frequent_User__c, Reactivated_At__c, CreatedDate,
                   User__r.LastLoginDate, User__r.LastPasswordChangeDate, User__r.UserType, User__r.IsActive
            FROM License_Assignment__c
            WHERE Is_Managed__c = true AND Is_Excluded__c = false
        ];

        Set<Id> candidateUserIds = new Set<Id>();
        for (License_Assignment__c a : assignments) {
            candidateUserIds.add(a.User__c);
        }

        Set<Id> usersWithSession = usersWithLiveSession(candidateUserIds);
        DateTime now = System.now();
        Decimal thresholdHours = cfg.Inactivity_Threshold_Hours__c != null ? cfg.Inactivity_Threshold_Hours__c : 6;
        Decimal graceMinutes = cfg.Reactivation_Grace_Minutes__c != null ? cfg.Reactivation_Grace_Minutes__c : 0;

        for (License_Assignment__c a : assignments) {
            User u = a.User__r;

            if (u.UserType != 'Standard') continue;
            if (!u.IsActive) continue;
            if (cfg.Require_Prior_Login__c && u.LastLoginDate == null) continue;
            if (usersWithSession.contains(a.User__c)) continue;
            if (a.Reactivated_At__c != null) {
                Long msSinceReactivation = now.getTime() - a.Reactivated_At__c.getTime();
                if (msSinceReactivation < (graceMinutes * 60000)) continue;
            }

            DateTime effectiveLastSeen = getEffectiveLastSeen(a, u);
            Long inactivityMs = now.getTime() - effectiveLastSeen.getTime();
            Decimal inactivityHours = (Decimal)inactivityMs / (1000 * 60 * 60);

            if (inactivityHours < thresholdHours) continue;

            eligible.add(new Candidate(a, effectiveLastSeen, a.Is_Frequent_User__c));
        }

        eligible.sort();

        List<Candidate> victims = new List<Candidate>();
        for (Candidate c : eligible) {
            if (!c.isFrequent && victims.size() < deficit) {
                victims.add(c);
            }
        }
        
        if (victims.size() < deficit) {
            for (Candidate c : eligible) {
                if (c.isFrequent && !victims.contains(c) && victims.size() < deficit) {
                    victims.add(c);
                }
            }
        }

        if (victims.isEmpty()) {
            logSwapAction('Skip', null, sourceName, null, 'No eligible users to deactivate despite deficit of ' + deficit);
            return;
        }

        List<Id> usersToDeactivateIds = new List<Id>();
        List<License_Assignment__c> assignsToUpdate = new List<License_Assignment__c>();
        
        for (Candidate v : victims) {
            if (!cfg.Dry_Run__c) {
                usersToDeactivateIds.add(v.assignment.User__c);
                v.assignment.Status__c = 'Deactivated_By_System';
                v.assignment.Deactivated_At__c = System.now();
                v.assignment.Reason__c = sourceName == 'Daily_Job' ? 'Daily_Job' : 'Login_Swap';
                assignsToUpdate.add(v.assignment);
            }
            logSwapAction('Deactivate', v.assignment.User__c, sourceName, String.valueOf(v.effectiveLastSeen), 'Deactivated to free license. Target deficit: ' + deficit);
        }

        if (!cfg.Dry_Run__c) {
            if (!assignsToUpdate.isEmpty()) {
                update assignsToUpdate;
            }
            if (!usersToDeactivateIds.isEmpty()) {
                if (System.isFuture() || System.isBatch()) {
                    isSystemProcessing = true;
                    List<User> toUpdate = new List<User>();
                    for (Id uid : usersToDeactivateIds) toUpdate.add(new User(Id = uid, IsActive = false));
                    update toUpdate;
                    isSystemProcessing = false;
                } else {
                    deactivateUsersAsync(usersToDeactivateIds);
                }
            }
        }
    }

    @future
    public static void deactivateUsersAsync(List<Id> userIds) {
        List<User> toUpdate = new List<User>();
        for (Id uid : userIds) {
            toUpdate.add(new User(Id = uid, IsActive = false));
        }
        if (!toUpdate.isEmpty()) {
            isSystemProcessing = true;
            update toUpdate;
            isSystemProcessing = false;
        }
    }
    
    @future
    private static void commitCustomObjectsAsync(String serializedAssigns) {
        List<License_Assignment__c> assigns = (List<License_Assignment__c>) JSON.deserialize(serializedAssigns, List<License_Assignment__c>.class);
        update assigns;
    }

    private static DateTime getEffectiveLastSeen(License_Assignment__c a, User u) {
        DateTime t1 = a.Last_Activity__c;
        DateTime t2 = u.LastLoginDate;
        DateTime t3 = u.LastPasswordChangeDate;
        
        DateTime maxTime = null;
        if (t1 != null && (maxTime == null || t1 > maxTime)) maxTime = t1;
        if (t2 != null && (maxTime == null || t2 > maxTime)) maxTime = t2;
        if (t3 != null && (maxTime == null || t3 > maxTime)) maxTime = t3;
        
        if (maxTime == null) {
            maxTime = a.CreatedDate;
        }
        return maxTime;
    }

    public static Set<Id> usersWithLiveSession(Set<Id> candidateIds) {
        Set<Id> activeIds = new Set<Id>();
        if (candidateIds.isEmpty()) return activeIds;
        
        for (AuthSession session : [
            SELECT UsersId FROM AuthSession 
            WHERE UsersId IN :candidateIds 
            AND IsCurrent = true 
            AND SessionType IN ('UI','UI_OAuth','SubstituteUser')
        ]) {
            activeIds.add(session.UsersId);
        }
        return activeIds;
    }

    private static void refreshLoginCadence(License_Settings__c cfg) {
        Decimal lookbackDays = cfg.Frequency_Lookback_Days__c != null ? cfg.Frequency_Lookback_Days__c : 14;
        Decimal windowDays = cfg.Frequent_Login_Window_Days__c != null ? cfg.Frequent_Login_Window_Days__c : 2;
        DateTime lookbackDate = System.now().addDays(-(Integer)lookbackDays);
        
        List<License_Assignment__c> assigns = [SELECT Id, User__c FROM License_Assignment__c WHERE Is_Managed__c = true];
        Set<Id> uids = new Set<Id>();
        for (License_Assignment__c a : assigns) uids.add(a.User__c);
        
        List<LoginHistory> histories = [SELECT UserId, LoginTime FROM LoginHistory WHERE UserId IN :uids AND LoginTime >= :lookbackDate ORDER BY UserId, LoginTime DESC];
        
        Map<Id, List<DateTime>> loginMap = new Map<Id, List<DateTime>>();
        for (LoginHistory lh : histories) {
            if (!loginMap.containsKey(lh.UserId)) loginMap.put(lh.UserId, new List<DateTime>());
            loginMap.get(lh.UserId).add(lh.LoginTime);
        }
        
        List<License_Assignment__c> assignsToUpdate = new List<License_Assignment__c>();
        for (License_Assignment__c a : assigns) {
            List<DateTime> logins = loginMap.get(a.User__c);
            if (logins != null && logins.size() > 1) {
                Long totalGapMs = 0;
                for (Integer i = 0; i < logins.size() - 1; i++) {
                    totalGapMs += (logins[i].getTime() - logins[i+1].getTime());
                }
                Decimal avgGapDays = (Decimal)totalGapMs / (1000 * 60 * 60 * 24 * (logins.size() - 1));
                a.Avg_Login_Gap_Days__c = avgGapDays;
                a.Is_Frequent_User__c = avgGapDays <= windowDays;
                assignsToUpdate.add(a);
            } else {
                a.Avg_Login_Gap_Days__c = null;
                a.Is_Frequent_User__c = false;
                assignsToUpdate.add(a);
            }
        }
        if (!assignsToUpdate.isEmpty()) {
            update assignsToUpdate;
        }
    }

    public static void logSwapAction(String action, Id affectedUser, String source, String details, String rationale) {
        String runId = Request.getCurrent().getRequestId();
        License_Swap_Log__c log = new License_Swap_Log__c(
            Action__c = action,
            Affected_User__c = affectedUser,
            Trigger_Source__c = source,
            Details__c = details != null ? details + ' - ' + rationale : rationale,
            Run_Id__c = runId
        );
        insertLogAsync(JSON.serialize(log));
    }
    
    @future
    private static void insertLogAsync(String serializedLog) {
        License_Swap_Log__c log = (License_Swap_Log__c) JSON.deserialize(serializedLog, License_Swap_Log__c.class);
        insert log;
    }

    private class Candidate implements Comparable {
        public License_Assignment__c assignment;
        public DateTime effectiveLastSeen;
        public Boolean isFrequent;

        public Candidate(License_Assignment__c a, DateTime dt, Boolean isFreq) {
            this.assignment = a;
            this.effectiveLastSeen = dt;
            this.isFrequent = isFreq;
        }

        public Integer compareTo(Object compareTo) {
            Candidate other = (Candidate)compareTo;
            if (this.effectiveLastSeen == other.effectiveLastSeen) {
                return (String.valueOf(this.assignment.Id)).compareTo(String.valueOf(other.assignment.Id));
            }
            return this.effectiveLastSeen > other.effectiveLastSeen ? 1 : -1;
        }
    }
}
