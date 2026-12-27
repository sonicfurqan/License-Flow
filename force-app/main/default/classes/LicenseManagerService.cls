public without sharing class LicenseManagerService {

    /** Org settings, or the field defaults (dry run on) when setup hasn't been saved yet. */
    public static License_Settings__c getSettings() {
        License_Settings__c cfg = License_Settings__c.getOrgDefaults();
        return cfg.Id != null
            ? cfg
            : (License_Settings__c) License_Settings__c.sObjectType.newSObject(null, true);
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

        List<User> users = [SELECT IsActive FROM User WHERE Id = :userId LIMIT 1];
        if (users.isEmpty()) return;

        Boolean wasInactive = !users[0].IsActive;
        Boolean reactivated = wasInactive && !cfg.Dry_Run__c;
        if (reactivated) {
            isSystemProcessing = true;
            update new User(Id = userId, IsActive = true);
            isSystemProcessing = false;
        }
        if (wasInactive) {
            saveLogs(new List<License_Swap_Log__c>{
                newLog('Reactivate', userId, source.name(), cfg,
                    reactivated ? 'User came back and was reactivated.' : 'Dry run: user would have been reactivated.')
            });
        }

        // User DML and custom-object DML can't share a transaction, so a swap must be async after a reactivation.
        String asyncSource = cfg.Run_Async__c || reactivated ? source.name() : null;
        List<License_Assignment__c> assigns = [SELECT Id FROM License_Assignment__c WHERE User__c = :userId LIMIT 1];
        if (!assigns.isEmpty() && (reactivated || !wasInactive)) {
            assigns[0].Last_Activity__c = System.now();
            if (reactivated) {
                assigns[0].Reactivated_At__c = System.now();
                assigns[0].Status__c = 'Active';
            }
            updateAssignmentsAsync(JSON.serialize(assigns), asyncSource);
        } else if (asyncSource != null) {
            System.enqueueJob(new LicenseSwapQueueable(asyncSource));
        }
        if (asyncSource == null) enforcePool(source);
    }

    public static void enforcePool(TriggerSource source) {
        License_Settings__c cfg = getSettings();
        if (!cfg.Is_Enabled__c) return;
        executeSwapLogic(cfg, source.name());
    }

    public static SwapPlan dailyDeactivation() {
        License_Settings__c cfg = getSettings();
        if (!cfg.Is_Enabled__c) {
            SwapPlan off = new SwapPlan();
            off.message = 'LicenseFlow is off, so nothing was run.';
            return off;
        }

        refreshLoginCadence(cfg);
        return executeSwapLogic(cfg, TriggerSource.Daily_Job.name());
    }

    /** What the nightly job would do right now. Reads only. */
    public static SwapPlan previewSwap() {
        return planSwap(getSettings(), TriggerSource.Daily_Job.name());
    }

    /** Decides who would be deactivated and why. Shared by preview, dry run and live runs. */
    private static SwapPlan planSwap(License_Settings__c cfg, String sourceName) {
        SwapPlan plan = new SwapPlan();
        plan.isDryRun = cfg.Dry_Run__c;

        List<UserLicense> lic = [SELECT TotalLicenses, UsedLicenses FROM UserLicense WHERE Name = :cfg.Managed_License_Name__c LIMIT 1];
        if (lic.isEmpty()) {
            plan.isError = true;
            plan.message = 'This org has no license type named "' + cfg.Managed_License_Name__c + '". Choose another in Settings.';
            return plan;
        }

        Integer target = Integer.valueOf(cfg.Min_Available_Licenses__c != null ? cfg.Min_Available_Licenses__c : 1);
        plan.usedLicenses = lic[0].UsedLicenses;
        plan.availableLicenses = lic[0].TotalLicenses - lic[0].UsedLicenses;
        List<License_Assignment__c> assignments = [
            SELECT Id, User__c, Last_Activity__c, Last_Login_Date__c, Last_Password_Change__c,
                   Is_Frequent_User__c, Reactivated_At__c, CreatedDate,
                   Status__c, Deactivated_At__c, User__r.Name, User__r.LastModifiedDate,
                   User__r.LastLoginDate, User__r.LastPasswordChangeDate, User__r.UserType, User__r.IsActive
            FROM License_Assignment__c
            WHERE Is_Managed__c = true AND Is_Excluded__c = false
              AND User__r.Profile.UserLicense.Name = :cfg.Managed_License_Name__c
        ];

        Set<Id> candidateUserIds = new Set<Id>();
        for (License_Assignment__c a : assignments) {
            candidateUserIds.add(a.User__c);
        }

        Set<Id> usersWithSession = usersWithLiveSession(candidateUserIds);
        DateTime now = System.now();
        Decimal thresholdHours = cfg.Inactivity_Threshold_Hours__c != null ? cfg.Inactivity_Threshold_Hours__c : 6;
        Decimal graceMinutes = cfg.Reactivation_Grace_Minutes__c != null ? cfg.Reactivation_Grace_Minutes__c : 0;

        // Marked deactivated but still active: either the deactivation is queued, or the user just came
        // back and their record hasn't caught up. Leave both alone, and count the queued ones as freed.
        DateTime settlingSince = now.addMinutes(-10);
        Integer queued = 0;

        List<Candidate> eligible = new List<Candidate>();
        for (License_Assignment__c a : assignments) {
            User u = a.User__r;

            if (u.UserType != 'Standard') continue;
            if (!u.IsActive) continue;
            if (a.Status__c != null && a.Status__c.startsWith('Deactivated')) {
                if (a.Deactivated_At__c > settlingSince) {
                    queued++;
                    continue;
                }
                if (u.LastModifiedDate > settlingSince) continue;
            }
            if (cfg.Require_Prior_Login__c && u.LastLoginDate == null) continue;
            if (usersWithSession.contains(a.User__c)) continue;
            if (a.Reactivated_At__c != null) {
                Long msSinceReactivation = now.getTime() - a.Reactivated_At__c.getTime();
                if (msSinceReactivation < (graceMinutes * 60000)) continue;
            }

            DateTime effectiveLastSeen = getEffectiveLastSeen(a, u);
            Decimal inactivityHours = (Decimal)(now.getTime() - effectiveLastSeen.getTime()) / (1000 * 60 * 60);
            if (inactivityHours < thresholdHours) continue;

            eligible.add(new Candidate(a, effectiveLastSeen, inactivityHours));
        }
        eligible.sort();
        plan.deficit = Math.max(target - plan.availableLicenses - queued, 0);

        // SSO_Only: longest idle first, nobody favoured.
        // Keep-warm modes: frequent users go to the back of the line. In Keep_Warm they are
        // only ever taken by the nightly job, never by a login-triggered swap.
        Boolean favourFrequent = cfg.Process_Mode__c != 'SSO_Only';
        Boolean mayTakeFrequent = cfg.Process_Mode__c != 'Keep_Warm' || sourceName == TriggerSource.Daily_Job.name();
        List<Candidate> frequent = new List<Candidate>();
        for (Candidate c : eligible) {
            if (favourFrequent && c.isFrequent) frequent.add(c);
            else plan.candidates.add(c);
        }
        if (mayTakeFrequent) plan.candidates.addAll(frequent);

        for (Integer i = 0; i < Math.min(plan.deficit, plan.candidates.size()); i++) {
            plan.candidates[i].willDeactivate = true;
            plan.deactivateCount++;
        }

        if (plan.deficit == 0) {
            plan.message = plan.availableLicenses + ' free, target ' + target + '. Nobody needs to be deactivated.';
        } else if (assignments.isEmpty()) {
            plan.message = plan.deficit + ' short of the target, but there is no enrolled user who may be deactivated.';
        } else if (plan.deactivateCount == 0) {
            plan.message = plan.deficit + ' short of the target, but every enrolled user was active recently, is protected or has never logged in.';
        } else {
            plan.message = plan.deficit + ' short of the target. ' + plan.deactivateCount
                + (plan.deactivateCount == 1 ? ' user' : ' users') + ' would be deactivated.';
        }
        return plan;
    }

    private static SwapPlan executeSwapLogic(License_Settings__c cfg, String sourceName) {
        SwapPlan plan = planSwap(cfg, sourceName);

        if (plan.deactivateCount == 0) {
            saveLogs(new List<License_Swap_Log__c>{
                newLog(plan.isError ? 'Error' : 'Skip', null, sourceName, cfg, plan.message)
            });
            return plan;
        }

        List<License_Swap_Log__c> logs = new List<License_Swap_Log__c>();
        List<License_Assignment__c> deactivated = new List<License_Assignment__c>();
        for (Candidate c : plan.candidates) {
            if (!c.willDeactivate) continue;

            License_Swap_Log__c log = newLog('Deactivate', c.userId, sourceName, cfg,
                (cfg.Dry_Run__c ? 'Dry run: would have been deactivated. ' : '')
                + c.reason + ' Org was ' + plan.deficit + ' short of its free-license target.');
            log.Active_Count_Before__c = plan.usedLicenses - logs.size();
            log.Active_Count_After__c = log.Active_Count_Before__c - 1;
            logs.add(log);

            deactivated.add(new License_Assignment__c(
                Id = c.assignmentId,
                User__c = c.userId,
                Status__c = 'Deactivated_By_System',
                Deactivated_At__c = System.now(),
                Reason__c = sourceName == TriggerSource.Daily_Job.name() ? 'Daily_Job' : 'Login_Swap'
            ));
        }
        saveLogs(logs);

        if (!cfg.Dry_Run__c) {
            update deactivated;
            System.enqueueJob(new DeactivateUsers(deactivated, sourceName));
        }
        return plan;
    }

    /** User DML can't share a transaction with custom-object DML, so it runs on its own. */
    public class DeactivateUsers implements Queueable {
        private List<License_Assignment__c> assignments;
        private String sourceName;

        public DeactivateUsers(List<License_Assignment__c> assignments, String sourceName) {
            this.assignments = assignments;
            this.sourceName = sourceName;
        }

        public void execute(QueueableContext context) {
            License_Settings__c cfg = getSettings();
            List<User> users = new List<User>();
            for (License_Assignment__c a : assignments) users.add(new User(Id = a.User__c, IsActive = false));

            isSystemProcessing = true;
            List<Database.SaveResult> results = Database.update(users, false);
            isSystemProcessing = false;

            Set<Id> doneIds = new Set<Id>();
            List<License_Swap_Log__c> errors = new List<License_Swap_Log__c>();
            List<License_Assignment__c> restore = new List<License_Assignment__c>();
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    doneIds.add(users[i].Id);
                    continue;
                }
                errors.add(newLog('Error', users[i].Id, sourceName, cfg,
                    'Could not deactivate this user: ' + results[i].getErrors()[0].getMessage()));
                restore.add(new License_Assignment__c(
                    Id = assignments[i].Id, Status__c = 'Active', Deactivated_At__c = null, Reason__c = null));
            }

            if (cfg.Notify_On_Deactivation__c && !doneIds.isEmpty()) {
                emailDeactivatedUsers(doneIds, sourceName);
            }

            if (!errors.isEmpty()) saveLogs(errors);
            if (!restore.isEmpty()) updateAssignmentsAsync(JSON.serialize(restore), null);
        }
    }

    /** On its own because Salesforce logs each email as a record, which can't follow User DML. */
    @future
    private static void emailDeactivatedUsers(Set<Id> userIds, String sourceName) {
        List<String> problems = new List<String>();
        try {
            for (Messaging.SendEmailResult r : Messaging.sendEmail(deactivationEmails(userIds), false)) {
                if (!r.isSuccess()) problems.add(r.getErrors()[0].getMessage());
            }
        } catch (Exception e) {
            problems.add(e.getMessage());
        }

        List<License_Swap_Log__c> errors = new List<License_Swap_Log__c>();
        for (String problem : problems) {
            errors.add(newLog('Error', null, sourceName, getSettings(), 'Could not email a deactivated user: ' + problem));
        }
        insert errors;
    }

    @TestVisible
    private static List<Messaging.SingleEmailMessage> deactivationEmails(Set<Id> userIds) {
        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        for (User u : [SELECT Name, Email FROM User WHERE Id IN :userIds]) {
            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            // Address, not targetObjectId: Salesforce rejects inactive users as targets.
            m.setToAddresses(new List<String>{ u.Email });
            m.setSubject('Your Salesforce access is paused');
            m.setPlainTextBody('Hi ' + u.Name + ',\n\n'
                + 'You had not used Salesforce for a while, so your license was freed for someone else. '
                + 'Your records and settings are unchanged.\n\n'
                + 'To get back in, sign in through your company\'s single sign-on as usual. '
                + 'If that does not work, contact your Salesforce administrator.\n\n'
                + URL.getOrgDomainUrl().toExternalForm());
            messages.add(m);
        }
        return messages;
    }

    /** Saves the assignments, then checks the pool if swapSource is given, so the check sees them. */
    @future
    private static void updateAssignmentsAsync(String serializedAssigns, String swapSource) {
        update (List<License_Assignment__c>) JSON.deserialize(serializedAssigns, List<License_Assignment__c>.class);
        if (swapSource != null) System.enqueueJob(new LicenseSwapQueueable(swapSource));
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

    /** Users with an interactive session that hasn't timed out, whoever is running this. */
    public static Set<Id> usersWithLiveSession(Set<Id> candidateIds) {
        Set<Id> activeIds = new Set<Id>();
        if (candidateIds.isEmpty()) return activeIds;

        // Not filtered on IsCurrent: that flag describes the session making this query.
        for (AuthSession session : [
            SELECT UsersId, LastModifiedDate, NumSecondsValid FROM AuthSession
            WHERE UsersId IN :candidateIds
            AND SessionType IN ('UI','UI_OAuth','SubstituteUser')
        ]) {
            if (session.LastModifiedDate.addSeconds(session.NumSecondsValid) > System.now()) {
                activeIds.add(session.UsersId);
            }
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

    public static License_Swap_Log__c newLog(String action, Id affectedUser, String source, License_Settings__c cfg, String details) {
        return new License_Swap_Log__c(
            Action__c = action,
            Affected_User__c = affectedUser,
            Trigger_Source__c = source,
            Dry_Run__c = cfg.Dry_Run__c,
            Details__c = details,
            Run_Id__c = Request.getCurrent().getRequestId()
        );
    }

    /** One async call per run, however many users it touched. */
    public static void saveLogs(List<License_Swap_Log__c> logs) {
        insertLogsAsync(JSON.serialize(logs));
    }

    @future
    private static void insertLogsAsync(String serializedLogs) {
        insert (List<License_Swap_Log__c>) JSON.deserialize(serializedLogs, List<License_Swap_Log__c>.class);
    }

    public class SwapPlan {
        @AuraEnabled public Integer usedLicenses = 0;
        @AuraEnabled public Integer availableLicenses = 0;
        @AuraEnabled public Integer deficit = 0;
        @AuraEnabled public Integer deactivateCount = 0;
        @AuraEnabled public Boolean isDryRun = false;
        @AuraEnabled public Boolean isError = false;
        @AuraEnabled public String message;
        /** Everyone eligible, in the order they would be deactivated. */
        @AuraEnabled public List<Candidate> candidates = new List<Candidate>();
    }

    public class Candidate implements Comparable {
        @AuraEnabled public Id assignmentId;
        @AuraEnabled public Id userId;
        @AuraEnabled public String userName;
        @AuraEnabled public DateTime lastSeen;
        @AuraEnabled public Boolean isFrequent;
        @AuraEnabled public Boolean willDeactivate = false;
        @AuraEnabled public String reason;

        public Candidate(License_Assignment__c a, DateTime lastSeen, Decimal idleHours) {
            this.assignmentId = a.Id;
            this.userId = a.User__c;
            this.userName = a.User__r.Name;
            this.lastSeen = lastSeen;
            this.isFrequent = a.Is_Frequent_User__c;
            this.reason = 'Idle for '
                + (idleHours < 48 ? idleHours.intValue() + ' hours' : (idleHours / 24).intValue() + ' days')
                + (isFrequent ? ', usually logs in often.' : '.');
        }

        public Integer compareTo(Object compareTo) {
            Candidate other = (Candidate)compareTo;
            if (this.lastSeen == other.lastSeen) {
                return String.valueOf(this.assignmentId).compareTo(String.valueOf(other.assignmentId));
            }
            return this.lastSeen > other.lastSeen ? 1 : -1;
        }
    }
}
