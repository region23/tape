// macOS-only TCC, EventKit and Keychain. No permission prompts on launch.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <EventKit/EventKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>

static EKEventStore *store;
int tape_permission(int kind, bool ask) {
    @autoreleasepool {
        if (ask && !NSBundle.mainBundle.bundleIdentifier) return -1;
        if (kind == 5) {
            if (!ask) return AXIsProcessTrusted();
            return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@YES});
        }
        if (kind == 1) {
            AVAuthorizationStatus s = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
            if (s == AVAuthorizationStatusAuthorized) return 1;
            if (s != AVAuthorizationStatusNotDetermined) {
                if (ask) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"]];
                return -1;
            }
            if (ask) [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted){ (void)granted; }];
        } else if (kind == 2) {
            if (CGPreflightScreenCaptureAccess()) return 1;
            if (ask && CGRequestScreenCaptureAccess()) return 1;
        } else if (kind == 3) {
            EKAuthorizationStatus s = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
            if (s == EKAuthorizationStatusFullAccess) return 1;
            if (s == EKAuthorizationStatusDenied || s == EKAuthorizationStatusRestricted) {
                if (ask) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"]];
                return -1;
            }
            if (ask) {
                if (!store) store = [EKEventStore new];
                [store requestFullAccessToEventsWithCompletion:^(BOOL granted, NSError *error){ (void)granted; (void)error; }];
            }
        } else if (kind == 4 && ask && NSBundle.mainBundle.bundleIdentifier) {
            [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *error){ (void)granted; (void)error; }];
        }
        return 0;
    }
}

void tape_alert(const char *text, size_t n) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) return;
        UNMutableNotificationContent *msg = [UNMutableNotificationContent new];
        msg.title = @"Tape";
        msg.body = [[NSString alloc] initWithBytes:text length:n encoding:NSUTF8StringEncoding];
        UNUserNotificationCenter *c = UNUserNotificationCenter.currentNotificationCenter;
        [c getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s){
            if (s.authorizationStatus == UNAuthorizationStatusAuthorized)
                [c addNotificationRequest:[UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:msg trigger:nil] withCompletionHandler:nil];
        }];
    }
}

size_t tape_events(int64_t start, char *out, size_t cap) {
    @autoreleasepool {
        if (tape_permission(3, false) != 1) return 0;
        if (!store) store = [EKEventStore new];
        NSPredicate *range = [store predicateForEventsWithStartDate:[NSDate dateWithTimeIntervalSince1970:start]
            endDate:[NSDate dateWithTimeIntervalSince1970:start+1] calendars:nil];
        NSMutableArray *result = [NSMutableArray new];
        for (EKEvent *e in [store eventsMatchingPredicate:range]) {
            if (e.isAllDay || e.status == EKEventStatusCanceled || !e.eventIdentifier) continue;
            NSMutableArray *names = [NSMutableArray new];
            for (EKParticipant *a in e.attendees) if (a.name.length) [names addObject:a.name];
            NSString *origin = @"";
            if ([e.URL.scheme.lowercaseString isEqual:@"https"] && e.URL.host)
                origin = [@"https://" stringByAppendingString:e.URL.host.lowercaseString];
            [result addObject:@{@"id":e.eventIdentifier, @"title":e.title ?: @"",
                @"origin":origin, @"start":@((int64_t)e.startDate.timeIntervalSince1970),
                @"end":@((int64_t)e.endDate.timeIntervalSince1970), @"participants":names}];
        }
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        if (bytes.length > cap) return 0;
        [bytes getBytes:out length:bytes.length];
        return bytes.length;
    }
}

// One generic password per exact endpoint. Never pass a credential on argv.
int tape_secret(int mode, const char *base, size_t bn, const char *key, size_t kn, char *out, size_t cap) {
    @autoreleasepool {
        NSString *account = [[NSString alloc] initWithBytes:base length:bn encoding:NSUTF8StringEncoding];
        if (!account.length) return -1;
        NSMutableDictionary *q = [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService:@"local.tape.endpoint",
            (__bridge id)kSecAttrAccount:account} mutableCopy];
        if (mode == 2) {
            OSStatus status = SecItemDelete((__bridge CFDictionaryRef)q);
            return (status == errSecSuccess || status == errSecItemNotFound) ? 0 : -1;
        }
        if (mode == 1) {
            NSDictionary *value = @{(__bridge id)kSecValueData:[NSData dataWithBytes:key length:kn]};
            OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)q, (__bridge CFDictionaryRef)value);
            if (status == errSecItemNotFound) {
                [q addEntriesFromDictionary:value];
                status = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
            }
            return status == errSecSuccess ? 0 : -1;
        }
        q[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef ref = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)q, &ref);
        if (status == errSecItemNotFound) return 0;
        if (status != errSecSuccess) return -1;
        NSData *data = CFBridgingRelease(ref);
        if (data.length > cap) return -1;
        [data getBytes:out length:data.length];
        return (int)data.length;
    }
}

static AVAudioPlayer *player;
bool tape_preview(const char *path, size_t n, uint64_t start, uint64_t end) {
    @autoreleasepool {
        [player stop];
        if (!n) { player = nil; return true; }
        NSString *s = [[NSString alloc] initWithBytes:path length:n encoding:NSUTF8StringEncoding];
        AVAudioPlayer *clip = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:s] error:nil];
        if (!clip || end <= start || start/1000. >= clip.duration) return false;
        player = clip;
        clip.currentTime = start/1000.;
        if (![clip play]) return false;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(end-start, 8000)*NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{ [clip stop]; });
        return true;
    }
}
