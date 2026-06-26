global class LicenseJitHandler implements Auth.SamlJitHandler {
    
    global User createUser(Id samlJitProfileId, Id communityId, Id portalId,
                           String federationIdentifier, Map<String, String> attributes, String assertion) {
        List<User> users = [SELECT Id, IsActive FROM User WHERE FederationIdentifier = :federationIdentifier LIMIT 1];
        if (!users.isEmpty()) {
            return handleUser(users[0]);
        }
        if (attributes != null && attributes.containsKey('User.Email')) {
            users = [SELECT Id, IsActive FROM User WHERE Email = :attributes.get('User.Email') LIMIT 1];
            if (!users.isEmpty()) {
                return handleUser(users[0]);
            }
        }
        throw new JitException('User not found for SSO');
    }

    global void updateUser(Id userId, Id samlJitProfileId, Id communityId, Id portalId,
                           String federationIdentifier, Map<String, String> attributes, String assertion) {
        List<User> users = [SELECT Id, IsActive FROM User WHERE Id = :userId LIMIT 1];
        if (!users.isEmpty()) {
            handleUser(users[0]);
        }
    }
    
    private User handleUser(User u) {
        if (!u.IsActive) {
            u.IsActive = true;
            update u;
        }
        
        LicenseManagerService.reactivateAndEnforce(u.Id, LicenseManagerService.TriggerSource.SSO_Login);
        
        return u;
    }

    global class JitException extends Exception {}
}
