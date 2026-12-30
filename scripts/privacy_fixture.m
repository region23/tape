// Standalone adapter test. The app never links this file. No real request,
// audio device, calendar event, or System Settings window is involved.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <EventKit/EventKit.h>
#include <assert.h>

static bool active, failLink;
static _Atomic bool screen, trusted, running, microphone, calendar;
static int prompts, opened;
static NSString *lastURL;
static dispatch_semaphore_t started, resumeCheck;

static OSStatus automation(const AEAddressDesc *target, bool ask) {
    assert(target);
    if (ask) prompts++;
    return trusted ? noErr : ask ? errAEEventNotPermitted : errAEEventWouldRequireUserConsent;
}

static bool screenCheck(void);
@interface FakeHost : NSObject
@end
@implementation FakeHost
+ (FakeHost *)mainBundle { return [FakeHost new]; }
- (NSString *)bundleIdentifier { return @"test.tape"; }
+ (NSArray *)runningApplicationsWithBundleIdentifier:(id)bundle { return running ? @[bundle] : @[]; }
+ (FakeHost *)sharedWorkspace { return [FakeHost new]; }
- (BOOL)active { return active; }
+ (FakeHost *)standardUserDefaults { return [FakeHost new]; }
- (BOOL)boolForKey:(NSString *)key { (void)key; return screenCheck(); }
- (void)setBool:(BOOL)value forKey:(NSString *)key { (void)key; assert(value == screen); }
- (void)openURL:(NSURL *)url configuration:(id)config completionHandler:(void (^)(id, NSError *))done {
    assert(NSThread.isMainThread);
    lastURL = url.absoluteString;
    opened++;
    done(nil, failLink ? [NSError errorWithDomain:@"test" code:1 userInfo:nil] : nil);
}
+ (AVAuthorizationStatus)authorizationStatusForMediaType:(id)type {
    return microphone ? AVAuthorizationStatusAuthorized : AVAuthorizationStatusNotDetermined;
}
+ (void)requestAccessForMediaType:(id)type completionHandler:(void (^)(BOOL))done { microphone = true; done(YES); }
+ (EKAuthorizationStatus)authorizationStatusForEntityType:(int)type {
    return calendar ? EKAuthorizationStatusFullAccess : EKAuthorizationStatusNotDetermined;
}
- (void)requestFullAccessToEventsWithCompletion:(void (^)(BOOL, NSError *))done { calendar = true; done(YES, nil); }
- (id)predicateForEventsWithStartDate:(id)start endDate:(id)end calendars:(id)list { abort(); }
- (id)eventsMatchingPredicate:(id)predicate { abort(); }
@end

bool tape_hears_itself(void) { prompts++; return screen; }

static bool screenCheck(void) {
    static bool first = true;
    if (!first) return screen;
    first = false;
    assert(!NSThread.isMainThread);
    dispatch_semaphore_signal(started);
    assert(dispatch_semaphore_wait(resumeCheck, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)) == 0);
    return true; // Stale answer, after the more recent denial.
}

#define NSApp [FakeHost new]
#define NSBundle FakeHost
#define NSWorkspace FakeHost
#define AVCaptureDevice FakeHost
#define EKEventStore FakeHost
#define NSUserDefaults FakeHost
#define NSRunningApplication FakeHost
#define AEDeterminePermissionToAutomateTarget(target, a, b, ask) automation(target, ask)
#import "../native/privacy.m"

@interface FakePerson : NSObject
@property NSString *name;
@property NSURL *URL;
@property EKParticipantType participantType;
@end
@implementation FakePerson
@end
static id guest(NSString *name, NSString *url, EKParticipantType type) {
    FakePerson *p = [FakePerson new];
    p.name = name; p.URL = [NSURL URLWithString:url]; p.participantType = type;
    return p;
}
static void guests(void) {
    id organizer = guest(nil, @"mailto:lead%2Bteam@example.org", EKParticipantTypeUnknown);
    NSArray *invited = @[guest(@"Анна Белова", @"mailto:anna@example.org", EKParticipantTypePerson),
        guest(@" ", @"MAILTO:boris@example.org?subject=x", EKParticipantTypePerson),
        guest(@"Переговорная", @"mailto:room@example.org", EKParticipantTypeRoom),
        guest(nil, @"urn:uuid:1", EKParticipantTypePerson)];
    NSArray *wanted = @[@"Анна Белова", @"boris@example.org", @"lead+team@example.org"];
    assert([people(invited, organizer) isEqual:wanted]);
    assert([people([invited arrayByAddingObject:organizer], organizer) isEqual:wanted]);
    assert(!people(nil, nil).count);
}

static void expect(int kind, int status) {
    for (int i = 0; i < 200; i++) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
        if (tape_permission_view(kind, false) == status) return;
    }
    fprintf(stderr, "permission %d: wanted %d, got %d\n", kind, status, permissions[kind].status);
    abort();
}

int main(void) {
    @autoreleasepool {
        guests();
        started = dispatch_semaphore_create(0);
        resumeCheck = dispatch_semaphore_create(0);
        assert(tape_permission_view(2, false) == Checking);
        assert(dispatch_semaphore_wait(started, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0);
        assert(!prompts && !opened);
        assert(tape_permission(2, true) == Requesting);
        expect(2, Settings);
        assert([lastURL hasSuffix:@"?Privacy_ScreenCapture"] && prompts == 1 && opened == 1);
        dispatch_semaphore_signal(resumeCheck);
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        assert(permissions[2].status == Settings);
        screen = active = true;
        expect(2, Granted);
        screen = false;
        assert(!tape_permission(2, false));
        expect(5, Closed);
        assert(tape_permission(5, true) == Requesting);
        expect(5, Closed);
        assert(prompts == 1 && opened == 1);
        running = true;
        assert(tape_permission(5, true) == Requesting);
        expect(5, Settings);
        assert(prompts == 3 && opened == 1); // Both browsers, no settings window.
        failLink = true;
        assert(tape_permission(2, true) == Requesting);
        expect(2, OpenFailed);
        assert(prompts == 4 && opened == 2);
        trusted = true;
        expect(5, Granted);
        assert(tape_permission(1, true) == Requesting);
        expect(1, Granted);
        assert(tape_permission(3, true) == Requesting);
        expect(3, Granted);
        puts("privacy OK");
    }
}
