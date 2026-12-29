// Compile separately. No registration or opening System Settings on this Mac.
#import <ServiceManagement/ServiceManagement.h>
#include <assert.h>

static int changes, opens;
static BOOL fail, pending;
static SMAppServiceStatus current;
@interface LoginFixture : NSObject
@end
@implementation LoginFixture
+ (LoginFixture *)mainAppService { return [LoginFixture new]; }
+ (LoginFixture *)mainBundle { return [LoginFixture new]; }
+ (void)openSystemSettingsLoginItems { opens++; }
- (NSString *)bundleIdentifier { return @"local.tape.recorder"; }
- (SMAppServiceStatus)status { return current; }
- (BOOL)registerAndReturnError:(NSError **)error {
    if (fail) return NO;
    changes++;
    current = pending ? SMAppServiceStatusRequiresApproval : SMAppServiceStatusEnabled;
    return !pending;
}
- (BOOL)unregisterAndReturnError:(NSError **)error {
    if (fail) return NO;
    changes++;
    current = SMAppServiceStatusNotRegistered;
    return YES;
}
@end

#define NSBundle LoginFixture
#define SMAppService LoginFixture
#import "../native/login.m"

int main(void) {
    assert(tape_login(0)==0 && tape_login(2)==0 && !changes && !opens);
    fail=YES;
    assert(tape_login(1)==-1 && tape_login(0)==0 && !changes);
    fail=NO;
    assert(tape_login(1)==1 && tape_login(1)==1 && changes==1);
    fail=YES;
    assert(tape_login(2)==-1 && tape_login(0)==1);
    fail=NO;
    assert(tape_login(2)==0 && changes==2);
    pending=YES;
    assert(tape_login(1)==2 && tape_login(0)==2 && changes==3);
    assert(tape_login(3)==0 && opens==1 && changes==3);
    current=SMAppServiceStatusEnabled;
    assert(tape_login(0)==1 && changes==3);
    current=SMAppServiceStatusRequiresApproval;
    assert(tape_login(2)==0 && changes==4);
    current=SMAppServiceStatusNotFound;
    assert(tape_login(0)==3 && changes==4);
    fail=YES;
    assert(tape_login(1)==-1 && tape_login(0)==3);
    fail=pending=NO;
    assert(tape_login(1)==1 && changes==5);
    assert(tape_login(2)==0 && changes==6);
    puts("login OK");
}
