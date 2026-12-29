// Read-only macOS call evidence: Core Audio use by a signed client and, for
// sites, the addresses of open browser tabs. Never ask for TCC here, and never
// read page contents, window titles or messages.
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <Security/Security.h>
#include <libproc.h>

enum { Present = 1, Input = 2, Output = 4 };

static NSString *team(NSString *bundle) {
    return @{
        @"ru.unlimitedtech.express.desktop": @"NUMFWSGG8Z",
        @"ru.yandex.desktop.telemost": @"477EAT77S3",
        @"ru.weteams.desktop": @"ZZ645F8B29",
        @"com.google.Chrome": @"EQHXZ8M8AV",
        @"ru.yandex.desktop.yandex-browser": @"477EAT77S3",
    }[bundle];
}

static bool signed_client(pid_t pid, NSString *bundle) {
    if (!team(bundle)) return false;
    NSString *rule = [NSString stringWithFormat:
        @"anchor apple generic and identifier \"%@\" and certificate leaf[subject.OU] = \"%@\"", bundle, team(bundle)];
    SecCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:@(pid) forKey:(__bridge NSString *)kSecGuestAttributePid];
    bool ok = SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,kSecCSDefaultFlags,&code) == errSecSuccess
        && SecRequirementCreateWithString((__bridge CFStringRef)rule,kSecCSDefaultFlags,&requirement) == errSecSuccess
        && SecCodeCheckValidity(code,kSecCSDefaultFlags,requirement) == errSecSuccess;
    if (code) CFRelease(code);
    if (requirement) CFRelease(requirement);
    return ok;
}

// Chromium and Electron own input/output through a child audio process.
static bool belongs_to(pid_t pid, pid_t owner) {
    for (int i=0; i<5 && pid>1; i++) {
        if (pid == owner) return true;
        struct proc_bsdinfo info;
        if (proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,sizeof info) != sizeof info) break;
        pid = (pid_t)info.pbi_ppid;
    }
    return false;
}

static UInt32 property(AudioObjectID object, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress addr = {selector,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 value = 0, size = sizeof value;
    return AudioObjectGetPropertyData(object,&addr,0,NULL,&size,&value) == noErr ? value : 0;
}

static int audio_state(pid_t owner) {
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyProcessObjectList,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    AudioObjectID ids[512];
    UInt32 bytes = sizeof ids;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject,&addr,0,NULL,&bytes,ids) != noErr) return 0;
    int mask = 0;
    for (unsigned i=0; i<bytes/sizeof(AudioObjectID); i++) {
        if (!belongs_to((pid_t)property(ids[i],kAudioProcessPropertyPID),owner)) continue;
        if (property(ids[i],kAudioProcessPropertyIsRunningInput)) mask |= Input;
        if (property(ids[i],kAudioProcessPropertyIsRunningOutput)) mask |= Output;
    }
    return mask;
}

// -1 means unknown, 0 means that the application is not running.
int tape_call_state(const char *identifier, size_t n) {
    @autoreleasepool {
        NSString *bundle = [[NSString alloc] initWithBytes:identifier length:n encoding:NSUTF8StringEncoding];
        if (!team(bundle)) return -1;
        NSArray<NSRunningApplication *> *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle];
        if (apps.count != 1) return apps.count ? -1 : 0;
        pid_t pid = apps.firstObject.processIdentifier;
        if (pid <= 1) return -1;
        int audio = audio_state(pid);
        // A silent client is not a call. Skip its slower signature check.
        if (audio && !signed_client(pid,bundle)) return -1;
        return Present | audio;
    }
}

// Origin and path only. A query may carry a meeting password or a token.
static void addresses(NSAppleEventDescriptor *value, NSMutableOrderedSet<NSString *> *found) {
    if (value.descriptorType == typeAEList) {
        for (NSInteger i=1; i<=value.numberOfItems; i++) addresses([value descriptorAtIndex:i],found);
        return;
    }
    NSURLComponents *url = [NSURLComponents componentsWithString:value.stringValue ?: @""];
    if (![url.scheme.lowercaseString isEqualToString:@"https"] || !url.host.length) return;
    url.query = url.fragment = url.user = url.password = nil;
    if (url.string.length <= 2048) [found addObject:url.string];
}

static NSAppleScript *tab_script(NSString *bundle) {
    static NSMutableDictionary *scripts;
    if (!scripts) scripts = [NSMutableDictionary new];
    if (!scripts[bundle]) scripts[bundle] = [[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:
        @"with timeout of 1 second\ntell application id \"%@\" to get URL of tabs of windows\nend timeout", bundle]];
    return scripts[bundle];
}

// Newline-separated addresses. Works only after the user allowed Automation.
// Called while that browser already uses audio, so it is known to be running.
int tape_call_tabs(const char *identifier, size_t n, char *out, size_t cap) {
    @autoreleasepool {
        NSString *bundle = [[NSString alloc] initWithBytes:identifier length:n encoding:NSUTF8StringEncoding];
        if (!team(bundle)) return -1;
        NSAppleEventDescriptor *target = [NSAppleEventDescriptor descriptorWithBundleIdentifier:bundle];
        if (AEDeterminePermissionToAutomateTarget(target.aeDesc,typeWildCard,typeWildCard,false) != noErr) return -1;
        NSAppleEventDescriptor *reply = [tab_script(bundle) executeAndReturnError:nil];
        if (!reply) return -1;
        NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet new];
        addresses(reply,found);
        NSData *text = [[found.array componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        if (text.length > cap) return -1;
        [text getBytes:out length:text.length];
        return (int)text.length;
    }
}
