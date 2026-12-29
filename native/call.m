// Read-only macOS call evidence. Never ask for TCC, enable accessibility,
// enumerate browser tabs, or read text fields, window titles or chat messages.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreAudio/CoreAudio.h>
#import <Security/Security.h>
#include <libproc.h>

enum { Present = 1, Leave = 2, Microphone = 4, Input = 8, Output = 16, Muted = 32 };

static bool signed_client(pid_t pid, NSString *bundle) {
    CFStringRef rule;
    if ([bundle isEqualToString:@"ru.unlimitedtech.express.desktop"])
        rule = CFSTR("anchor apple generic and identifier \"ru.unlimitedtech.express.desktop\" and certificate leaf[subject.OU] = \"NUMFWSGG8Z\"");
    else if ([bundle isEqualToString:@"ru.yandex.desktop.telemost"])
        rule = CFSTR("anchor apple generic and identifier \"ru.yandex.desktop.telemost\" and certificate leaf[subject.OU] = \"477EAT77S3\"");
    else return false;
    SecCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    NSDictionary *attrs = [NSDictionary dictionaryWithObject:@(pid) forKey:(__bridge NSString *)kSecGuestAttributePid];
    bool ok = SecCodeCopyGuestWithAttributes(NULL,(__bridge CFDictionaryRef)attrs,kSecCSDefaultFlags,&code) == errSecSuccess
        && SecRequirementCreateWithString(rule,kSecCSDefaultFlags,&requirement) == errSecSuccess
        && SecCodeCheckValidity(code,kSecCSDefaultFlags,requirement) == errSecSuccess;
    if (code) CFRelease(code);
    if (requirement) CFRelease(requirement);
    return ok;
}

// Electron may own input/output through a child audio utility process.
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

static id attribute(AXUIElementRef node, CFStringRef key) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(node,key,&value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static int control_flags(NSString *label) {
    if (![label isKindOfClass:NSString.class] || label.length > 100) return 0;
    NSString *s = [[[label.lowercaseString componentsSeparatedByString:@" ("] firstObject]
                   stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([@[@"выйти из встречи",@"покинуть встречу",@"завершить вызов",@"отключиться от звонка",
           @"завершить звонок",@"выйти из конференции",@"завершить звонок для всех",@"завершить встречу",
           @"leave meeting",@"leave call",@"hang up",@"end call",@"leave conference"] containsObject:s]) return Leave;
    if ([@[@"выключить микрофон",@"отключить микрофон",@"mute microphone",@"mute"] containsObject:s]) return Microphone;
    if ([@[@"включить микрофон",@"unmute microphone",@"unmute"] containsObject:s]) return Microphone | Muted;
    return 0;
}

static int controls(AXUIElementRef root, CFAbsoluteTime deadline, bool *complete) {
    NSMutableArray *nodes = [NSMutableArray arrayWithObject:(__bridge id)root];
    int flags = 0;
    while (nodes.count) {
        if (nodes.count > 768 || CFAbsoluteTimeGetCurrent() >= deadline) { *complete = false; break; }
        id object = nodes.lastObject;
        [nodes removeLastObject];
        AXUIElementRef node = (__bridge AXUIElementRef)object;
        // This timeout is scoped to the element. Do not change the process
        // or the other application's global Accessibility settings.
        AXUIElementSetMessagingTimeout(node,0.015);
        NSString *role = attribute(node,kAXRoleAttribute);
        if (!role) continue;
        if ([role isEqualToString:(__bridge NSString *)kAXButtonRole] ||
            [role isEqualToString:(__bridge NSString *)kAXCheckBoxRole]) {
            if (![attribute(node,kAXEnabledAttribute) boolValue]) continue;
            int bits = control_flags(attribute(node,kAXDescriptionAttribute));
            if (!bits) bits = control_flags(attribute(node,kAXTitleAttribute));
            if ((flags & bits & (Leave | Microphone)) != 0) { *complete = false; break; }
            flags |= bits;
            continue;
        }
        if ([role isEqualToString:(__bridge NSString *)kAXStaticTextRole] ||
            [role isEqualToString:(__bridge NSString *)kAXTextFieldRole] ||
            [role isEqualToString:(__bridge NSString *)kAXTextAreaRole]) continue;
        NSArray *children = attribute(node,kAXChildrenAttribute);
        if ([children isKindOfClass:NSArray.class]) [nodes addObjectsFromArray:children];
    }
    return flags;
}

int tape_call_state(const char *identifier, size_t n) {
    @autoreleasepool {
        if (!n || n > 255 || !AXIsProcessTrusted()) return -1;
        NSString *bundle = [[NSString alloc] initWithBytes:identifier length:n encoding:NSUTF8StringEncoding];
        if (!bundle) return -1;
        NSArray<NSRunningApplication *> *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle];
        if (apps.count != 1) return apps.count ? -1 : 0;
        pid_t pid = apps.firstObject.processIdentifier;
        if (pid <= 1 || !signed_client(pid,bundle)) return -1;
        int state = Present | audio_state(pid);
        AXUIElementRef client = AXUIElementCreateApplication(pid);
        if (!client) return -1;
        AXUIElementSetMessagingTimeout(client,0.04);
        NSArray *windows = attribute(client,kAXWindowsAttribute);
        CFRelease(client);
        if (![windows isKindOfClass:NSArray.class] || windows.count > 8) return -1;
        bool complete = true;
        CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent()+0.080;
        for (id object in windows) {
            AXUIElementRef window = (__bridge AXUIElementRef)object;
            int bits = controls(window,deadline,&complete);
            if (!complete) return -1;
            if (!(bits & Leave)) continue;
            if (state & Leave) return -1;
            state |= bits;
        }
        return state;
    }
}
