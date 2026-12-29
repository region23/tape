// System-owned, per-user login item. No helper, background service or plist.
#import <ServiceManagement/ServiceManagement.h>

static int loginStatus(SMAppService *service) {
    switch (service.status) {
        case SMAppServiceStatusNotRegistered: return 0;
        case SMAppServiceStatusEnabled: return 1;
        case SMAppServiceStatusRequiresApproval: return 2;
        case SMAppServiceStatusNotFound: return 3;
        default: return -1;
    }
}

int tape_login(int command) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.tape.recorder"]) return -1;
        SMAppService *service = SMAppService.mainAppService;
        if (!service) return -1;
        int state = loginStatus(service);
        if (command == 0) return state;
        if (command == 3) { [SMAppService openSystemSettingsLoginItems]; return 0; }
        if (command == 1) {
            // Local ad hoc bundles can report NotFound before any attempt
            // to register. Allow the explicit request. Only Enabled is on.
            if (state != 0 && state != 3) return state;
            if (![service registerAndReturnError:nil]) {
                int updated = loginStatus(service);
                return updated == 1 || updated == 2 ? updated : -1;
            }
        } else if (command == 2) {
            if (state <= 0) return state;
            if (![service unregisterAndReturnError:nil]) return -1;
        } else return -1;
        return loginStatus(service);
    }
}
