// Exercise our real NSStatusBarButton without sending events to other apps.
#import "../native/mac.m"
#include <assert.h>

void tape_capture_stop(void) {}

static void timerText(const char *text) {
    tape_canvas(26,18,0xffffff);
    tape_draw(0,1,1,24,16,3);
    tape_present(text,strlen(text),"Tape test",9);
}

static void checkPosition(void) {
    NSStatusBarButton *b = item.button;
    NSRect anchor = [b.window convertRectToScreen:[b convertRect:cassetteRect() toView:nil]];
    NSRect frame = popup.contentViewController.view.window.frame;
    CGFloat gap = NSMinY(anchor) - NSMaxY(frame);
    NSRect screen = b.window.screen.visibleFrame;
    CGFloat ideal = MAX(NSMinX(screen),MIN(NSMidX(anchor)-NSWidth(frame)/2,NSMaxX(screen)-NSWidth(frame)));
    printf("width %.0f, anchor %.0f, panel %.0f, offset %.1f, gap %.1f\n",
           NSWidth(b.bounds),NSMidX(anchor),NSMidX(frame),NSMinX(frame)-ideal,gap);
    assert(popup.shown && popup.contentViewController.view.window.visible);
    assert(NSMidX(anchor) >= NSMinX(frame) && NSMidX(anchor) <= NSMaxX(frame));
    assert(fabs(NSMinX(frame)-ideal) <= 16 && fabs(gap) <= 18);
}

static void press(void) {
    NSStatusBarButton *b = item.button;
    NSPoint pos = [b convertPoint:NSMakePoint(NSMidX(b.bounds),NSMidY(b.bounds)) toView:nil];
    for (NSNumber *type in @[@(NSEventTypeLeftMouseDown),@(NSEventTypeLeftMouseUp)]) {
        [NSApp postEvent:[NSEvent mouseEventWithType:type.integerValue location:pos modifierFlags:0
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:b.window.windowNumber
            context:nil eventNumber:1 clickCount:1 pressure:1] atStart:NO];
    }
    assert(tape_poll(350) == 1);
    tape_show(tape_visible(0) ? -1 : 0);
}

int main(void) {
    @autoreleasepool {
        setbuf(stdout,NULL);
        assert(tape_start() == 1);
        timerText("");
        tape_view(0,352,414,"",0);
        assert(tape_poll(150) == 0);
        for (int i=0;i<5;i++) {
            double begin = NSProcessInfo.processInfo.systemUptime;
            press();
            printf("open #%d: %.1f ms\n",i+1,1000*(NSProcessInfo.processInfo.systemUptime-begin));
            assert(tape_poll(30) == 0);
            checkPosition();
            press();
            assert(!popup.shown && !target.outsideClick);
        }
        press();
        for (NSString *s in @[@" 00:01",@" 59:59",@" 1:00:00",@""]) {
            timerText(s.UTF8String);
            assert(tape_poll(250) == 0);
            checkPosition();
        }
        [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
            timestamp:0 windowNumber:popup.contentViewController.view.window.windowNumber context:nil
            characters:@"\033" charactersIgnoringModifiers:@"\033" isARepeat:NO keyCode:53] atStart:YES];
        assert(tape_poll(30)==0 && !popup.shown);
        press();
        checkPosition();
        // A click outside while settings are open must dismiss the menu.
        // The very next click on the cassette must show it on the first try.
        tape_view(1,240,100,"Tape",4);
        NSWindow *other = panel;
        [other orderFront:nil];
        for (NSNumber *type in @[@(NSEventTypeLeftMouseDown),@(NSEventTypeLeftMouseUp)]) {
            [NSApp postEvent:[NSEvent mouseEventWithType:type.integerValue location:NSMakePoint(50,50)
                modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:other.windowNumber
                context:nil eventNumber:2 clickCount:1 pressure:1] atStart:NO];
        }
        assert(tape_poll(80)==0 && !popup.shown);
        [other orderOut:nil];
        press();
        checkPosition();
        tape_show(-1);
        // Deliver an action from a nested callback, not a local window event.
        double begin = NSProcessInfo.processInfo.systemUptime;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,15*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
            [target action:item.button];
        });
        assert(tape_poll(350)==1);
        double ms = 1000*(NSProcessInfo.processInfo.systemUptime-begin);
        printf("wake after scheduled action: %.1f ms (15 ms timer)\n",ms);
        assert(ms < 250);
        puts("menu OK");
    }
}
