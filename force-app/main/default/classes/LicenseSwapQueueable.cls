public without sharing class LicenseSwapQueueable implements Queueable {
    private String triggerSource;

    public LicenseSwapQueueable(String source) {
        this.triggerSource = source;
    }

    public void execute(QueueableContext context) {
        LicenseManagerService.enforcePool(LicenseManagerService.TriggerSource.valueOf(this.triggerSource));
    }
}
