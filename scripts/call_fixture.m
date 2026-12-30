// No recording, microphone, browser or permission prompt.
#include "../native/call.m"
#include <assert.h>

static NSAppleEventDescriptor *run(NSString *source) {
    NSDictionary *error = nil;
    NSAppleEventDescriptor *value = [[[NSAppleScript alloc] initWithSource:source] executeAndReturnError:&error];
    if (!value) NSLog(@"%@", error);
    assert(value);
    return value;
}

int main(void) {
    @autoreleasepool {
        // The same shape as "URL of tabs of windows".
        NSMutableOrderedSet *found = [NSMutableOrderedSet new];
        addresses(run(@"{{\"https://call.example/j/1?pwd=secret#x\", \"http://call.example/\", missing value},"
            "{\"https://user:pw@call.example/j/2\", \"chrome://settings\", \"\"}, {}, {\"https://call.example/j/1\"}}"),found);
        assert(([found.array isEqual:@[@"https://call.example/j/1", @"https://call.example/j/2"]]));
        [found removeAllObjects];
        addresses(run(@"{}"),found);
        assert(!found.count);

        for (NSString *bundle in @[@"com.google.Chrome", @"ru.yandex.desktop.yandex-browser"]) {
            if (![NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle]) continue;
            NSDictionary *error = nil;
            assert([tab_script(bundle) compileAndReturnError:&error]);
            printf("%s: tab script compiles\n", bundle.UTF8String);
        }
        // Children and WebKit helpers belong to the application on screen.
        assert(!evidence(@"com.microsoft.teams2.modulehost") && evidence(@"com.microsoft.teams2.helper") && evidence(@""));
        assert(!owner(1) && !regular_app(getpid()));
        for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications)
            if (app.activationPolicy == NSApplicationActivationPolicyRegular && app.bundleIdentifier.length)
                assert([owner(app.processIdentifier) isEqual:app.bundleIdentifier]);
        char out[16384], small[8];
        int n = tape_call_scan(out,sizeof out);
        assert(n >= 0);
        for (NSString *line in [[[NSString alloc] initWithBytes:out length:n encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"])
            assert(!line.length || (line.length > 2 && [@"246" containsString:[line substringToIndex:1]] && [line characterAtIndex:1] == ' '));
        assert(tape_call_tabs("com.example.unknown",19,small,sizeof small) == -1);
        puts("Synthetic tab addresses and process ownership passed");
    }
}
