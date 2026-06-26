trigger UserTrigger on User (after update) {
    UserTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
}
