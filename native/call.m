// Read-only macOS call evidence: which applications use the microphone and play
// sound and, for sites, the addresses of open browser tabs. No sound is captured,
// no TCC prompt is raised, no page contents, titles or messages are read.
#import <AppKit/AppKit.h>
#include "processes.h"

// Teams keeps this helper's streams open all day, with or without a call.
static bool evidence(NSString *process) {
    return [process caseInsensitiveCompare:@"com.microsoft.teams2.modulehost"] != NSOrderedSame;
}

// One line per application that uses audio now: "2 bundle.id" for the
// microphone, 4 for sound, 6 for both. Blood decides which of them can call.
int tape_call_scan(char *out, size_t cap) {
    @autoreleasepool {
        NSMutableDictionary<NSString *, NSNumber *> *apps = [NSMutableDictionary new];
        for (NSNumber *item in audio_processes()) {
            AudioObjectID process = item.unsignedIntValue;
            // Most clients are silent. Ask who they are only when they are not.
            int use = audio_use(process);
            if (!use || !evidence(text(process,kAudioProcessPropertyBundleID))) continue;
            pid_t pid = (pid_t)property(process,kAudioProcessPropertyPID);
            NSString *bundle = pid == getpid() ? nil : owner(pid);
            if (bundle.length) apps[bundle] = @(apps[bundle].intValue | use);
        }
        NSMutableString *lines = [NSMutableString new];
        for (NSString *bundle in [apps.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [lines appendFormat:@"%@ %@\n", apps[bundle], bundle];
        NSData *data = [lines dataUsingEncoding:NSUTF8StringEncoding];
        if (data.length > cap) return -1;
        [data getBytes:out length:data.length];
        return (int)data.length;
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

static bool scriptable(NSString *bundle) {
    return [@[@"com.google.Chrome", @"ru.yandex.desktop.yandex-browser"] containsObject:bundle];
}

static NSAppleScript *tab_script(NSString *bundle) {
    static NSMutableDictionary *scripts;
    if (!scripts) scripts = [NSMutableDictionary new];
    if (!scripts[bundle]) scripts[bundle] = [[NSAppleScript alloc] initWithSource:[NSString stringWithFormat:
        @"with timeout of 1 second\ntell application id \"%@\" to get URL of tabs of windows\nend timeout", bundle]];
    return scripts[bundle];
}

// Newline-separated addresses. Works only after the user allowed Automation.
int tape_call_tabs(const char *identifier, size_t n, char *out, size_t cap) {
    @autoreleasepool {
        NSString *bundle = [[NSString alloc] initWithBytes:identifier length:n encoding:NSUTF8StringEncoding];
        // A script would launch a closed browser.
        if (!scriptable(bundle) || ![NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].count) return -1;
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
