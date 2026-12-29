// macOS-only TCC, EventKit and Keychain. No permission prompts on launch.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <EventKit/EventKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>

static EKEventStore *store;
enum { OpenFailed = -2, Settings = -1, Granted = 1, Requesting = 2, Checking = 3, Closed = 4 };

// Reading tab addresses needs a separate Automation consent for each browser.
// macOS can ask for it only while that browser is running.
static int browserAccess(bool ask) {
    int result = Closed;
    for (NSString *bundle in @[@"com.google.Chrome", @"ru.yandex.desktop.yandex-browser"]) {
        if (![NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].count) continue;
        NSAppleEventDescriptor *target = [NSAppleEventDescriptor descriptorWithBundleIdentifier:bundle];
        OSStatus s = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask);
        if (s == errAEEventWouldRequireUserConsent) result = 0;
        else if (s != noErr && result) result = Settings;
        else if (s == noErr && result == Closed) result = Granted;
    }
    return result;
}

// Keep the authorization gate independent from the display snapshot. Capture
// and calendar access must check the actual permission even after revocation.
static int accessStatus(int kind) {
    if (kind == 1) {
        AVAuthorizationStatus s = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio];
        return s == AVAuthorizationStatusAuthorized ? 1 : s == AVAuthorizationStatusNotDetermined ? 0 : -1;
    }
    if (kind == 2) return CGPreflightScreenCaptureAccess();
    if (kind == 3) {
        EKAuthorizationStatus s = [EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent];
        if (s == EKAuthorizationStatusFullAccess) return 1;
        return s == EKAuthorizationStatusDenied || s == EKAuthorizationStatusRestricted ? -1 : 0;
    }
    if (kind == 5) return browserAccess(false);
    return 0;
}

// Only the main thread touches these slots. Slow TCC checks never stall the
// settings page. A late preflight must not overwrite a newer prompt's answer.
typedef struct {
    int status;
    unsigned generation;
    bool checking, requested, active;
    NSTimeInterval nextCheck, fastUntil;
} PermissionView;
static PermissionView permissions[6];

int tape_permission_view(int kind, bool force) {
    @autoreleasepool {
        if (kind < 1 || kind > 5 || kind == 4) return OpenFailed;
        PermissionView *p = &permissions[kind];
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        bool active = NSApp.active;
        bool returned = active && !p->active;
        p->active = active;
        if (!p->checking && p->status != Requesting && (force || returned || now >= p->nextCheck)) {
            if (!p->generation || force) p->status = Checking;
            p->checking = true;
            p->nextCheck = now + (now < p->fastUntil ? .25 : 1.5);
            unsigned generation = ++p->generation;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                int status = accessStatus(kind);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (p->generation != generation) return;
                    p->checking = false;
                    if (status == Granted) p->fastUntil = 0;
                    if (status != Granted && p->status == OpenFailed) return;
                    p->status = status == 0 && p->requested ? Settings : status;
                });
            });
        }
        return p->status;
    }
}

static NSString *privacyPane(int kind) {
    switch (kind) {
        case 1: return @"Privacy_Microphone";
        case 2: return @"Privacy_ScreenCapture";
        case 3: return @"Privacy_Calendars";
        case 5: return @"Privacy_Automation";
        default: return nil;
    }
}

static void completeRequest(int kind, unsigned generation, bool granted, bool openSettings) {
    dispatch_async(dispatch_get_main_queue(), ^{
        PermissionView *p = &permissions[kind];
        if (p->generation != generation) return;
        p->nextCheck = 0;
        if (granted || !openSettings) {
            p->status = granted ? Granted : Settings;
            return;
        }
        NSString *url = [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:privacyPane(kind)];
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]
            configuration:[NSWorkspaceOpenConfiguration configuration]
            completionHandler:^(NSRunningApplication *app, NSError *error) {
                (void)app;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (p->generation == generation) p->status = error ? OpenFailed : Settings;
                });
            }];
    });
}

int tape_permission(int kind, bool ask) {
    @autoreleasepool {
        if (!ask) return accessStatus(kind);
        if (!NSBundle.mainBundle.bundleIdentifier) return OpenFailed;
        if (kind == 4) {
            [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *error){ (void)granted; (void)error; }];
            return 0;
        }
        if (!privacyPane(kind)) return OpenFailed;
        PermissionView *p = &permissions[kind];
        bool direct = p->requested && kind == 2;
        if (p->status == Requesting && !direct) return Requesting;
        p->requested = true;
        p->checking = false;
        p->status = Requesting;
        p->fastUntil = NSProcessInfo.processInfo.systemUptime + 30;
        unsigned generation = ++p->generation;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            int status = accessStatus(kind);
            if (status == Closed) {
                dispatch_async(dispatch_get_main_queue(), ^{ if (p->generation == generation) p->status = Closed; });
            } else if (status || direct) {
                completeRequest(kind, generation, status == Granted, status != Granted);
            } else if (kind == 1) {
                [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio completionHandler:^(BOOL granted) {
                    completeRequest(kind, generation, granted, false);
                }];
            } else if (kind == 5) {
                completeRequest(kind, generation, browserAccess(true) == Granted, false);
            } else if (kind == 3) {
                EKEventStore *request = [EKEventStore new];
                [request requestFullAccessToEventsWithCompletion:^(BOOL granted, NSError *error) {
                    (void)request; // Retain the dedicated store through this request only.
                    (void)error;
                    completeRequest(kind, generation, granted, false);
                }];
            } else {
                // CG does not prompt again after denial. Open its exact TCC pane.
                bool granted = CGRequestScreenCaptureAccess();
                completeRequest(kind, generation, granted, !granted);
            }
        });
        return Requesting;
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
            endDate:[NSDate dateWithTimeIntervalSince1970:start+601] calendars:nil];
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
