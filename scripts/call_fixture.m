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
        assert(tape_call_state("com.example.unknown",19) == -1);
        assert(!signed_client(getpid(),@"com.google.Chrome"));
        assert(!signed_client(getpid(),@"com.example.unknown"));
        assert(belongs_to(getpid(),getppid()) && !belongs_to(getppid(),getpid()));
        char out[8];
        assert(tape_call_tabs("com.example.unknown",19,out,sizeof out) == -1);
        puts("Synthetic tab addresses and client identity passed");
    }
}
