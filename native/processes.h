// Which application owns a Core Audio client. Read-only: no audio is captured
// here and no permission is needed. Shared by call.m and capture.m.
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#include <dlfcn.h>
#include <libproc.h>

enum { Input = 2, Output = 4 };

static inline AudioObjectPropertyAddress at(AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    return (AudioObjectPropertyAddress){selector,scope,kAudioObjectPropertyElementMain};
}

static inline UInt32 property(AudioObjectID object, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress addr = at(selector,kAudioObjectPropertyScopeGlobal);
    UInt32 value = 0, size = sizeof value;
    return AudioObjectGetPropertyData(object,&addr,0,NULL,&size,&value) == noErr ? value : 0;
}

static inline NSString *text(AudioObjectID object, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress addr = at(selector,kAudioObjectPropertyScopeGlobal);
    CFStringRef value = NULL;
    UInt32 size = sizeof value;
    if (AudioObjectGetPropertyData(object,&addr,0,NULL,&size,&value) != noErr || !value) return @"";
    return CFBridgingRelease(value);
}

static inline NSArray<NSNumber *> *objects(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress addr = at(selector,scope);
    AudioObjectID ids[512];
    UInt32 size = sizeof ids;
    if (AudioObjectGetPropertyData(object,&addr,0,NULL,&size,ids) != noErr) return @[];
    NSMutableArray *list = [NSMutableArray new];
    for (UInt32 i=0; i<size/sizeof *ids; i++) [list addObject:@(ids[i])];
    return list;
}

static inline NSArray<NSNumber *> *audio_processes(void) {
    return objects(kAudioObjectSystemObject,kAudioHardwarePropertyProcessObjectList,kAudioObjectPropertyScopeGlobal);
}

static inline NSString *regular_app(pid_t pid) {
    NSRunningApplication *app = pid > 1 ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid] : nil;
    return app.activationPolicy == NSApplicationActivationPolicyRegular ? app.bundleIdentifier : nil;
}

// Browsers and Electron apps use audio in a helper process, usually a child.
// WebKit starts its helper through launchd: macOS still knows who answers for it.
static inline NSString *owner(pid_t pid) {
    pid_t up = pid;
    for (int i=0; i<5 && up>1; i++) {
        NSString *bundle = regular_app(up);
        if (bundle.length) return bundle;
        struct proc_bsdinfo info;
        if (proc_pidinfo(up,PROC_PIDTBSDINFO,0,&info,sizeof info) != sizeof info) break;
        up = (pid_t)info.pbi_ppid;
    }
    static pid_t (*responsible)(pid_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ responsible = dlsym(RTLD_DEFAULT,"responsibility_get_pid_responsible_for_pid"); });
    return responsible ? regular_app(responsible(pid)) : nil;
}

// Ownership never changes while a process lives. Look it up once per process.
// The caller keeps the cache and its thread.
static inline NSArray<NSNumber *> *processes_of(NSString *bundle, NSMutableDictionary<NSString *, NSString *> *known) {
    NSMutableArray *list = [NSMutableArray new];
    for (NSNumber *process in audio_processes()) {
        pid_t pid = (pid_t)property(process.unsignedIntValue,kAudioProcessPropertyPID);
        if (pid <= 1 || pid == getpid()) continue;
        NSString *key = [NSString stringWithFormat:@"%@ %d", process, pid];
        if (!known[key]) known[key] = owner(pid) ?: @"";
        if ([known[key] isEqualToString:bundle]) [list addObject:process];
    }
    return list;
}

static inline int audio_use(AudioObjectID process) {
    return (property(process,kAudioProcessPropertyIsRunningInput) ? Input : 0)
        | (property(process,kAudioProcessPropertyIsRunningOutput) ? Output : 0);
}
