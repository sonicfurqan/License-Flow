public without sharing class LicenseDailyJobSchedulable implements Schedulable {
    public void execute(SchedulableContext sc) {
        LicenseManagerService.dailyDeactivation();
    }
}
