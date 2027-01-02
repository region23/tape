// AppKit bindings. Blood owns all layouts, labels, actions, transitions and pixels of the icon.
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <libproc.h>
#include <signal.h>

// Blood owns file I/O and lifetime. Keep platform SHA-256 state local to the caller.
CC_SHA256_CTX *tape_sha256_create(void) {
    CC_SHA256_CTX *ctx = malloc(sizeof *ctx);
    if (ctx && !CC_SHA256_Init(ctx)) { free(ctx); return NULL; }
    return ctx;
}
bool tape_sha256_update(CC_SHA256_CTX *ctx, const uint8_t *bytes, size_t n) {
    return n <= UINT32_MAX && CC_SHA256_Update(ctx, bytes, (CC_LONG)n) == 1;
}
bool tape_sha256_finish(CC_SHA256_CTX *ctx, uint8_t *digest, size_t n) {
    return n == CC_SHA256_DIGEST_LENGTH && CC_SHA256_Final(digest, ctx) == 1;
}
void tape_sha256_destroy(CC_SHA256_CTX *ctx) { free(ctx); }

void tape_capture_stop(void);
static NSStatusItem *item;
static NSPopover *popup;
static NSWindow *panel;
static NSView *canvas;
static NSMutableArray<NSNumber *> *events;
static NSImage *image;
static BOOL waiting;
static NSMutableDictionary<NSNumber *, NSNumber *> *scrolled;
// Blood lays out the smallest window. A larger one adds this space to it.
static NSSize base, extra;
// Blood counts in its own units. This makes the text the usual 13 points.
static const CGFloat Unit = .92;
static CGFloat Z(CGFloat n) { return round(n*Unit); }
static BOOL inPanel, inList, belowList;

// Status-item actions can arrive from AppKit while nextEvent is still waiting
// for an event in our own window. Wake the Blood loop in that case only.
static void enqueue(NSInteger tag) {
    [events addObject:@(tag)];
    if (waiting) {
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint
            modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
    }
}

// Anchor to the cassette itself. The adjacent timer changes the button width
// both at start/stop and when a recording passes one hour.
static NSRect cassetteRect(void) {
    NSStatusBarButton *button = item.button;
    NSRect bounds = button.bounds;
    NSRect icon = [button.cell imageRectForBounds:bounds];
    if (button.title.length && icon.size.width > 0 && NSContainsRect(bounds, icon)) {
        bounds.origin.x = NSMinX(icon);
        bounds.size.width = icon.size.width;
    }
    return bounds;
}

static void positionMenu(void) {
    NSStatusBarButton *button = item.button;
    [popup showRelativeToRect:cassetteRect() ofView:button
        preferredEdge:button.flipped ? NSRectEdgeMaxY : NSRectEdgeMinY];
}

@interface TapeTarget : NSObject <NSApplicationDelegate, NSTextFieldDelegate, NSPopoverDelegate>
@property (weak) NSButton *submit;
@property (weak) NSButton *cancel;
@property (strong) id outsideClick;
@end
@implementation TapeTarget
- (void)action:(NSControl *)control { enqueue(control.tag); }
- (void)alignMenu:(NSNotification *)notification {
    if (popup.shown) positionMenu();
}
- (void)popoverDidShow:(NSNotification *)notification {
    // Only while the menu is up. No global keyboard monitor or Accessibility
    // access. Clicks in our own windows are handled in tape_poll.
    if (self.outsideClick) return;
    self.outsideClick = [NSEvent addGlobalMonitorForEventsMatchingMask:
        NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown
        handler:^(NSEvent *event) {
            (void)event;
            if (!NSPointInRect(NSEvent.mouseLocation, item.button.window.frame)) [popup close];
        }];
}
- (void)popoverDidClose:(NSNotification *)notification {
    if (self.outsideClick) [NSEvent removeMonitor:self.outsideClick];
    self.outsideClick = nil;
}
- (void)applicationDidResignActive:(NSNotification *)notification { [popup close]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (command == @selector(insertNewline:) && self.submit) { [self.submit performClick:nil]; return YES; }
    if (command == @selector(cancelOperation:) && self.cancel) { [self.cancel performClick:nil]; return YES; }
    return NO;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (panel.visible) [panel makeKeyAndOrderFront:nil];
    else if (!popup.shown) enqueue(1);
    return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    // Never veto logout, restart or shutdown. Captured audio is already on disk
    // and Tape finishes that meeting at the next launch.
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    if ([event attributeDescriptorForKeyword:kAEQuitReason] || [event paramDescriptorForKeyword:kAEQuitReason]) {
        tape_capture_stop();
        return NSTerminateNow;
    }
    enqueue(-1);
    return NSTerminateCancel;
}
@end
static TapeTarget *target;

@interface TapeCanvas : NSView
@end
@implementation TapeCanvas
- (BOOL)isFlipped { return YES; }
@end

// NSProgressIndicator is an NSView, so provide a writable tag for find().
@interface TapeProgress : NSProgressIndicator
@property NSInteger tag;
@property(copy) NSData *cuts;
@end
@implementation TapeProgress
@synthesize tag;
- (void)drawRect:(NSRect)dirty {
    if (!self.cuts.length) { [super drawRect:dirty]; return; }
    // Keep the native progress value for VoiceOver. Only the track needs
    // custom drawing because AppKit's standard bar has no file boundaries.
    const int32_t *cuts = self.cuts.bytes;
    NSUInteger count = self.cuts.length / sizeof(*cuts);
    CGFloat width = NSWidth(self.bounds), height = MIN(8,NSHeight(self.bounds));
    CGFloat y = round(NSMidY(self.bounds)-height/2);
    NSRect track = NSMakeRect(0,y,width,height);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:track xRadius:height/2 yRadius:height/2] addClip];
    NSBezierPath *pieces = [NSBezierPath bezierPath];
    CGFloat left = 0;
    for (NSUInteger i=0; i<=count; ++i) {
        CGFloat right = i==count ? width : round(width*cuts[i]/10000)-1;
        if (right>left) {
            NSRect piece = NSMakeRect(left,y,right-left,height);
            [pieces appendBezierPathWithRoundedRect:piece xRadius:2 yRadius:2];
        }
        left = right+3;
    }
    [pieces addClip];
    [[NSColor.labelColor colorWithAlphaComponent:0.13] setFill];
    NSRectFill(track);
    [NSColor.controlAccentColor setFill];
    NSRectFill(NSMakeRect(0,y,width*self.doubleValue/100,height));
    [NSGraphicsContext restoreGraphicsState];
}
@end

// Blood supplies a short envelope, never PCM, to this read-only indicator.
@interface TapeWave : NSView
@property NSInteger tag;
@property NSColor *tint;
@property NSData *levels;
@property BOOL silent;
@end
@implementation TapeWave
@synthesize tag;
- (void)drawRect:(NSRect)dirty {
    CGFloat mid = NSMidY(self.bounds);
    if (self.silent) {
        [NSColor.systemRedColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,mid-1,NSWidth(self.bounds),2) xRadius:1 yRadius:1] fill];
        return;
    }
    const uint8_t *bars = self.levels.bytes;
    for (NSUInteger i=0; i<self.levels.length; i++) {
        CGFloat h = MAX(2,bars[i]);
        [(bars[i] ? self.tint : NSColor.tertiaryLabelColor) setFill];
        NSRect r = NSMakeRect(2+3*i,mid-h/2,2,h);
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:1 yRadius:1] fill];
    }
}
@end

// The colored card of a stage and the round mark on it. "blue" is a card,
// "blue doc.text" is a mark.
@interface TapeMark : NSView
@property NSInteger tag;
@property (nonatomic) NSString *look;
@end
@implementation TapeMark
@synthesize tag;
- (BOOL)isFlipped { return YES; }
- (void)setLook:(NSString *)look {
    if ([_look isEqualToString:look]) return;
    _look = [look copy];
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSArray<NSString *> *parts = [self.look componentsSeparatedByString:@" "];
    NSColor *color = @{@"blue":NSColor.systemBlueColor, @"orange":NSColor.systemOrangeColor,
        @"green":[NSColor colorWithSRGBRed:.13 green:.55 blue:.3 alpha:1]}[parts[0]] ?: NSColor.systemGrayColor;
    if (parts.count < 2) {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,.5,.5) xRadius:10 yRadius:10];
        [[color colorWithAlphaComponent:.12] setFill];
        [card fill];
        [[color colorWithAlphaComponent:.28] setStroke];
        [card stroke];
        return;
    }
    [color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:self.bounds] fill];
    NSImageSymbolConfiguration *cfg = [[NSImageSymbolConfiguration configurationWithPointSize:round(NSWidth(self.bounds)*.46) weight:NSFontWeightSemibold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.whiteColor]]];
    NSImage *img = [[NSImage imageWithSystemSymbolName:parts[1] accessibilityDescription:nil] imageWithSymbolConfiguration:cfg];
    [img drawInRect:NSMakeRect(NSMidX(self.bounds)-img.size.width/2,NSMidY(self.bounds)-img.size.height/2,img.size.width,img.size.height)
        fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
@end

// A shared cell layout keeps the leading symbol and text on the same baseline
// when the native button changes selection. NSButton handles focus and actions.
static NSColor *doneColor(void) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        BOOL dark = [[appearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua,NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
        return dark ? NSColor.systemGreenColor : [NSColor colorWithSRGBRed:0 green:.45 blue:.2 alpha:1];
    }];
}

@interface TapeButton : NSButton
@property NSInteger style;
@property BOOL hovered;
@property BOOL recordSymbol;
@property BOOL dim;
@property NSTrackingArea *tracking;
@end
@implementation TapeButton
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return self.window == popup.contentViewController.view.window; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.tracking) [self removeTrackingArea:self.tracking];
    self.tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
        owner:self userInfo:nil];
    [self addTrackingArea:self.tracking];
}
- (void)mouseEntered:(NSEvent *)event { self.hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event { self.hovered = NO; self.needsDisplay = YES; }
- (void)resetCursorRects { if (self.style == 31 || self.style == 33) [self addCursorRect:self.bounds cursor:NSCursor.pointingHandCursor]; }
- (void)drawLink {
    NSMutableParagraphStyle *format = [NSMutableParagraphStyle new];
    format.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *attrs = [@{NSFontAttributeName:[NSFont systemFontOfSize:Z(self.dim ? 13 : 14) weight:self.dim ? NSFontWeightRegular : NSFontWeightMedium],
        NSForegroundColorAttributeName:self.dim ? NSColor.secondaryLabelColor : NSColor.linkColor, NSParagraphStyleAttributeName:format} mutableCopy];
    if (self.hovered || self.highlighted) attrs[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
    CGFloat h = [self.title sizeWithAttributes:attrs].height;
    [self.title drawInRect:NSMakeRect(0,round(NSMidY(self.bounds)-h/2),NSWidth(self.bounds),h) withAttributes:attrs];
}
- (void)drawRect:(NSRect)dirty {
    if (self.style == 31) { [self drawLink]; return; }
    BOOL row = self.style == 7 || self.style == 8;
    BOOL status = self.style >= 26 && self.style <= 28;
    BOOL icon = self.style == 15 || self.style == 24 || self.style == 33 || status;
    BOOL accent = self.style == 5 || self.style == 6 || self.style == 8;
    BOOL over = self.enabled && self.hovered;
    NSRect rect = self.bounds;
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect,.5,.5) xRadius:8 yRadius:8];
    if (accent) {
        [(self.style == 5 ? [NSColor colorWithSRGBRed:.94 green:.13 blue:.18 alpha:1] : NSColor.systemBlueColor) setFill];
        [path fill];
    } else if (!row && !icon) {
        [[NSColor.whiteColor colorWithAlphaComponent:.1] setFill];
        [path fill];
        [NSColor.separatorColor setStroke];
        [path stroke];
    }
    if (over || self.highlighted) {
        [[(accent ? NSColor.blackColor : NSColor.labelColor)
            colorWithAlphaComponent:self.highlighted ? .16 : .07] setFill];
        [path fill];
    }
    NSColor *ink = accent ? NSColor.whiteColor : NSColor.labelColor;
    if (self.style == 33) ink = self.contentTintColor ?: (over ? NSColor.systemBlueColor : NSColor.labelColor);
    if (self.style == 24) {
        ink = NSColor.whiteColor;
        [(self.enabled ? NSColor.systemBlueColor : NSColor.disabledControlTextColor) setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(rect,1.5,1.5)] fill];
    }
    if (status) ink = self.style == 26 ? doneColor() : self.style == 28 ? NSColor.systemBlueColor : self.enabled ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor;
    if (!self.enabled && self.style != 24 && !status) ink = [NSColor.labelColor colorWithAlphaComponent:.42];
    NSFont *font = [NSFont systemFontOfSize:Z(14) weight:row ? NSFontWeightRegular : NSFontWeightMedium];
    NSMutableParagraphStyle *format = [NSMutableParagraphStyle new];
    format.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = @{NSFontAttributeName:font, NSForegroundColorAttributeName:ink,
        NSParagraphStyleAttributeName:format};
    NSSize size = [self.title sizeWithAttributes:attrs];
    CGFloat gap = self.image ? 24 : 0;
    CGFloat start = row ? 8 : MAX(5,round((rect.size.width - size.width - gap)/2));
    if (self.image) {
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:Z(row || self.style == 33 ? 16 : self.style == 15 || status ? 15 : 12)
            weight:self.style == 33 ? NSFontWeightMedium : row || self.style == 15 || status ? NSFontWeightRegular : NSFontWeightSemibold];
        NSColor *symbol = self.recordSymbol && self.enabled ? NSColor.systemRedColor : ink;
        cfg = [cfg configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[symbol]]];
        NSImage *img = [self.image imageWithSymbolConfiguration:cfg];
        CGFloat cx = icon ? NSMidX(rect) : start + (row ? 11 : 7);
        [img drawInRect:NSMakeRect(round(cx-img.size.width/2),round(NSMidY(rect)-img.size.height/2),
             img.size.width,img.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
             fraction:1 respectFlipped:YES hints:nil];
    }
    if (!icon) {
        CGFloat x = row ? 36 : start + gap;
        [self.title drawInRect:NSMakeRect(x,round(NSMidY(rect)-size.height/2),rect.size.width-x-5,size.height)
            withAttributes:attrs];
    }
}
@end

// A long list inside a fixed form. Rows keep their own coordinates.
@interface TapeScroll : NSScrollView
@property NSInteger tag;
@end
@implementation TapeScroll
@synthesize tag;
@end

@interface TapeGroup : TapeCanvas
@property NSInteger tag;
@end
@implementation TapeGroup
@synthesize tag;
- (NSView *)hitTest:(NSPoint)point {
    NSView *hit = [super hitTest:point];
    return hit == self ? nil : hit;
}
@end

// A sheet to write on: white in the light theme, with a clear edge.
@interface TapeSheet : TapeGroup
@end
@implementation TapeSheet
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *sheet = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds,.5,.5) xRadius:8 yRadius:8];
    [NSColor.textBackgroundColor setFill];
    [sheet fill];
    [[NSColor colorWithWhite:.5 alpha:.5] setStroke];
    [sheet stroke];
}
@end

#define TEXT(x) const char *x, size_t x##N
#define STR(x) [[NSString alloc] initWithBytes:x length:x##N encoding:NSUTF8StringEncoding]

static bool tapeEnglish;

bool tape_system_english(void) {
    @autoreleasepool {
        NSString *first = NSLocale.preferredLanguages.firstObject;
        return ![[first componentsSeparatedByString:@"-"].firstObject.lowercaseString isEqualToString:@"ru"];
    }
}

void tape_localize(bool english) {
    tapeEnglish = english;
    if (!target) return;
    @autoreleasepool {
        NSMenu *bar = [NSMenu new];
        NSMenuItem *app = [NSMenuItem new], *edit = [NSMenuItem new];
        [bar addItem:app]; [bar addItem:edit];
        app.submenu = [[NSMenu alloc] initWithTitle:@"Tape"];
        [app.submenu addItemWithTitle:(tapeEnglish ? @"Quit Tape" : @"Выйти из Tape") action:@selector(terminate:) keyEquivalent:@"q"];
        edit.submenu = [[NSMenu alloc] initWithTitle:(tapeEnglish ? @"Edit" : @"Правка")];
        [edit.submenu addItemWithTitle:(tapeEnglish ? @"Cut" : @"Вырезать") action:@selector(cut:) keyEquivalent:@"x"];
        [edit.submenu addItemWithTitle:(tapeEnglish ? @"Copy" : @"Скопировать") action:@selector(copy:) keyEquivalent:@"c"];
        [edit.submenu addItemWithTitle:(tapeEnglish ? @"Paste" : @"Вставить") action:@selector(paste:) keyEquivalent:@"v"];
        [edit.submenu addItemWithTitle:(tapeEnglish ? @"Select All" : @"Выбрать всё") action:@selector(selectAll:) keyEquivalent:@"a"];
        NSApp.mainMenu = bar;
    }
}

int tape_start(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (target) return item.button.window != nil;
        events = [NSMutableArray new];
        scrolled = [NSMutableDictionary new];
        target = [TapeTarget new];
        NSApp.delegate = target;
        item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        item.button.target = target;
        item.button.action = @selector(action:);
        item.button.tag = 1;
        [item.button sendActionOn:NSEventMaskLeftMouseDown];
        item.button.imagePosition = NSImageLeft;
        item.button.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        popup = [NSPopover new];
        // A transient popover can dismiss itself on the very click that
        // toggles it. Give one press to Blood, without an animated close race.
        popup.behavior = NSPopoverBehaviorApplicationDefined;
        popup.animates = NO;
        popup.delegate = target;
        item.button.postsFrameChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:target selector:@selector(alignMenu:)
            name:NSViewFrameDidChangeNotification object:item.button];
        [NSNotificationCenter.defaultCenter addObserver:target selector:@selector(alignMenu:)
            name:NSWindowDidMoveNotification object:item.button.window];
        popup.contentViewController = [NSViewController new];
        popup.contentViewController.view = [TapeCanvas new];
        panel = [[NSWindow alloc] initWithContentRect:NSZeroRect styleMask:
            NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        panel.releasedWhenClosed = NO;
        panel.toolbarStyle = NSWindowToolbarStyleUnifiedCompact;
        panel.toolbar = [[NSToolbar alloc] initWithIdentifier:@"Tape"];
        panel.contentView = [TapeCanvas new];
        tape_localize(tapeEnglish);
        [NSApp finishLaunching];
        return item.button.window != nil;
    }
}

int tape_poll(int ms) {
    @autoreleasepool {
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:ms/1000.];
        while (!events.count && end.timeIntervalSinceNow > 0) {
            waiting = YES;
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end
                inMode:NSDefaultRunLoopMode dequeue:YES];
            waiting = NO;
            if (popup.shown && event) {
                if (event.type == NSEventTypeKeyDown && event.keyCode == 53) { [popup close]; continue; }
                if ((event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown ||
                     event.type == NSEventTypeOtherMouseDown) && event.window != item.button.window &&
                    event.window != popup.contentViewController.view.window) [popup close];
            }
            if (event) [NSApp sendEvent:event];
            [NSApp updateWindows];
        }
        if (!events.count) return 0;
        int result = events.firstObject.intValue;
        [events removeObjectAtIndex:0];
        return result;
    }
}

void tape_view(int window, int w, int h, TEXT(title)) {
    @autoreleasepool {
        int ow = w, oh = h;
        w = Z(w); h = Z(h);
        canvas = window ? panel.contentView : popup.contentViewController.view;
        if (window) {
            [panel makeFirstResponder:nil];
            // A list redraws after every edit. Keep the place the user is at.
            [scrolled removeAllObjects];
            for (TapeScroll *list in canvas.subviews)
                if ([list isKindOfClass:TapeScroll.class]) scrolled[@(list.tag)] = @(NSMinY(list.documentVisibleRect));
        }
        canvas.subviews = @[];
        inPanel = window; inList = belowList = NO;
        BOOL resize = !NSEqualSizes(canvas.bounds.size, NSMakeSize(w,h));
        if (window) {
            if (!base.width) {
                // The scenario draws the smallest window and leaves the saved frame alone.
                BOOL smoke = [NSProcessInfo.processInfo.arguments containsObject:@"--smoke"] || [NSProcessInfo.processInfo.arguments containsObject:@"--smoke-llm"];
                panel.contentMinSize = NSMakeSize(w,h);
                if (smoke || ![panel setFrameUsingName:@"Tape"]) {
                    [panel setContentSize:smoke ? NSMakeSize(w,h) : NSMakeSize(w+90,h+80)];
                    [panel center];
                }
                if (!smoke) [panel setFrameAutosaveName:@"Tape"];
            }
            base = NSMakeSize(ow,oh);
            NSSize now = canvas.bounds.size;
            if (now.width < w || now.height < h) { [panel setContentSize:NSMakeSize(MAX(w,now.width),MAX(h,now.height))]; now = canvas.bounds.size; }
            extra = NSMakeSize(now.width-w,now.height-h);
            panel.title = STR(title);
        } else if (resize) { canvas.frame = NSMakeRect(0,0,w,h); popup.contentSize = NSMakeSize(w,h); }
    }
}
void tape_show(int window) {
    @autoreleasepool {
        if (window == -2) { [panel orderOut:nil]; return; }
        if (window != 0) [popup close];
        if (window == 1) {
            [NSApp activateIgnoringOtherApps:YES];
            [panel makeKeyAndOrderFront:nil];
            [panel makeFirstResponder:nil];
        } else if (window == 0 && !popup.isShown) {
            [item.button.window layoutIfNeeded];
            positionMenu();
            [popup.contentViewController.view.window makeKeyWindow];
            [popup.contentViewController.view.window displayIfNeeded];
        }
    }
}
void tape_resize(int w, int h) { [panel setContentSize:NSMakeSize(Z(w),Z(h))]; }
bool tape_visible(int window) { return window ? panel.isVisible : popup.isShown; }
static NSView *find(int tag) {
    return [panel.contentView viewWithTag:tag] ?: [popup.contentViewController.view viewWithTag:tag];
}
// Optional subviews let Blood switch forms without discarding edited fields.
void tape_group(int tag, bool hidden) {
    @autoreleasepool {
        canvas = panel.contentView;
        inPanel = YES;
        if (inList) { inList = NO; belowList = YES; }
        if (!tag) return;
        TapeGroup *g = [[TapeGroup alloc] initWithFrame:canvas.bounds];
        g.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        g.tag = tag;
        g.hidden = hidden;
        [canvas addSubview:g];
        canvas = g;
    }
}
// Controls added next belong to the list until tape_group(0).
void tape_scroll(int tag, int x, int y, int w, int h, int content) {
    @autoreleasepool {
        x = Z(x); y = Z(y); w = Z(w); h = Z(h); content = Z(content);
        // The frame around the list grows with it.
        for (NSView *box in panel.contentView.subviews) {
            if (![box isKindOfClass:NSBox.class] || !NSContainsRect(box.frame,NSMakeRect(x,y,w+extra.width,h))) continue;
            [box setFrameSize:NSMakeSize(NSWidth(box.frame),NSHeight(box.frame)+extra.height)];
            box.autoresizingMask |= NSViewHeightSizable;
        }
        h += extra.height;
        TapeScroll *list = [[TapeScroll alloc] initWithFrame:NSMakeRect(x,y,w+extra.width,h)];
        list.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        list.tag = tag;
        list.drawsBackground = NO;
        list.borderType = NSNoBorder;
        list.hasVerticalScroller = YES;
        list.autohidesScrollers = YES;
        list.scrollerStyle = NSScrollerStyleOverlay;
        TapeCanvas *rows = [[TapeCanvas alloc] initWithFrame:NSMakeRect(0,0,w+extra.width,content)];
        rows.autoresizingMask = NSViewWidthSizable;
        inList = YES;
        list.documentView = rows;
        [panel.contentView addSubview:list];
        CGFloat offset = MIN(scrolled[@(tag)].doubleValue, MAX(0,content-h));
        [rows scrollPoint:NSMakePoint(0,offset)];
        [list flashScrollers];
        canvas = rows;
    }
}
void tape_hide(int tag, bool hidden) {
    @autoreleasepool {
        NSView *view = find(tag);
        if (view.hidden == hidden) return;
        // End editing inside the hidden part. Text typed elsewhere keeps the focus.
        NSResponder *focus = panel.firstResponder;
        if (hidden && [focus isKindOfClass:NSView.class] && [(NSView *)focus isDescendantOf:view]) [panel makeFirstResponder:nil];
        view.hidden = hidden;
    }
}
void tape_enable(int tag, bool enabled, TEXT(reason)) {
    @autoreleasepool {
        NSControl *c = (NSControl *)find(tag);
        c.enabled = enabled;
        if (reasonN) c.toolTip = STR(reason);
    }
}
void tape_focus(int tag, int submit, int cancel) {
    @autoreleasepool {
        target.submit = submit > 0 ? (NSButton *)find(submit) : nil;
        target.cancel = cancel > 0 ? (NSButton *)find(cancel) : nil;
        [(NSTextField *)find(tag) setDelegate:target];
        [panel makeFirstResponder:find(tag)];
        [find(tag) scrollRectToVisible:NSInsetRect(find(tag).bounds,0,-14)];
    }
}
void tape_choices(int tag, int first, TEXT(one), TEXT(two), bool testFirst) {
    @autoreleasepool {
        NSMenu *menu = [NSMenu new];
        NSArray *names = @[STR(one), STR(two)];
        for (NSInteger i = 0; i < 2; i++) {
            NSMenuItem *entry = [menu addItemWithTitle:names[i] action:@selector(action:) keyEquivalent:@""];
            entry.target = target;
            entry.tag = first+i;
        }
        if (testFirst) [menu performActionForItemAtIndex:0];
        else {
            NSView *b = find(tag);
            [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0,b.isFlipped ? b.bounds.size.height : 0) inView:b];
        }
    }
}
void tape_appearance(bool dark) {
    @autoreleasepool {
        NSApp.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        popup.appearance = NSApp.appearance;
        popup.contentViewController.view.appearance = NSApp.appearance;
    }
}
// The sidebar keeps its width. To its right wide controls stretch, and those of
// the right column stay at the right edge. Everything below a list stays below it.
static void anchor(NSView *view, int type, int tag, NSRect asked) {
    NSRect r = view.frame;
    CGFloat left = asked.origin.x + (inList ? 238 : 0);
    BOOL press = (type >= 4 && type <= 9) || type == 15 || type == 24 || (type >= 26 && type <= 28) || type == 31 || type == 33;
    if (left < 212) {
        if (asked.size.height >= base.height) { r.size.height += extra.height; view.autoresizingMask = NSViewHeightSizable; }
        else if (asked.origin.y >= 450 || (tag >= 160 && tag <= 165)) { r.origin.y += extra.height; view.autoresizingMask = NSViewMinYMargin; }
        view.frame = r;
        return;
    }
    NSUInteger mask = 0;
    if (asked.size.width >= (press ? 400 : 170)) { r.size.width += extra.width; mask = NSViewWidthSizable; }
    else if (left >= 440) { r.origin.x += extra.width; mask = NSViewMinXMargin; }
    // The sheet of the prompt and its frame take the free height.
    if (type == 21 || (type == 29 && asked.size.height > 100)) { r.size.height += extra.height; mask |= NSViewHeightSizable; }
    if ((belowList && !inList) || tag == 102 || tag == 38) { r.origin.y += extra.height; mask |= NSViewMinYMargin; }
    view.autoresizingMask = mask;
    view.frame = r;
}
void tape_control(int type, int tag, int x, int y, int w, int h, TEXT(label), TEXT(value)) {
    @autoreleasepool {
        NSString *s = STR(label), *v = STR(value);
        NSView *view;
        NSRect asked = NSMakeRect(x,y,w,h);
        w = Z(x+w)-Z(x); h = Z(y+h)-Z(y); x = Z(x); y = Z(y);
        if (type == 25) { x += w-68; w = 68; } // Its bars have a fixed width.
        NSRect r = NSMakeRect(x,y,w,h);
        if (type <= 3 || type == 20 || type == 22 || type == 23) {
            NSTextField *f = [NSTextField labelWithString:s];
            f.font = type == 20 ? [NSFont monospacedDigitSystemFontOfSize:Z(16) weight:NSFontWeightMedium]
                : type == 22 ? [NSFont systemFontOfSize:Z(20) weight:NSFontWeightBold]
                : type == 23 ? [NSFont monospacedDigitSystemFontOfSize:Z(14) weight:NSFontWeightMedium]
                : [NSFont systemFontOfSize:Z(((CGFloat[]){14,13,17,25})[type])
                weight:type == 3 ? NSFontWeightBold : type == 2 ? NSFontWeightSemibold : NSFontWeightRegular];
            if (type == 1) f.alphaValue = .68;
            if (type == 23) f.textColor = doneColor();
            BOOL wrap = asked.size.height > 34;
            f.maximumNumberOfLines = wrap ? MAX(2,asked.size.height/16) : 1;
            f.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
            f.cell.truncatesLastVisibleLine = wrap;
            if (!wrap) {
                CGFloat height = ceil(f.fittingSize.height);
                r.origin.y += round((h-height)/2);
                r.size.height = height;
                if (f.fittingSize.width > w) f.toolTip = s;
            }
            r = NSInsetRect(r,-2,0);
            view = f;
        } else if ((type >= 4 && type <= 8) || type == 15 || type == 24 || (type >= 26 && type <= 28) || type == 31 || type == 33) {
            TapeButton *b = [TapeButton buttonWithTitle:s target:target action:@selector(action:)];
            b.style = type;
            b.recordSymbol = type == 4 && [v isEqualToString:@"circle.fill"];
            b.bordered = NO;
            b.focusRingType = NSFocusRingTypeExterior;
            b.dim = type == 31 && v.length;
            if (v.length && type != 31) b.image = [NSImage imageWithSystemSymbolName:v accessibilityDescription:nil];
            if (type == 15 || type == 24 || type >= 26 || (type == 7 && [s sizeWithAttributes:@{NSFontAttributeName:[NSFont systemFontOfSize:Z(14)]}].width + 41 > w)) b.toolTip = s;
            if (type == 8) b.accessibilitySelected = YES;
            view = b;
        } else if (type == 9) {
            NSSwitch *sw = [NSSwitch new];
            sw.controlSize = NSControlSizeSmall;
            sw.state = v.boolValue ? NSControlStateValueOn : NSControlStateValueOff;
            sw.action = @selector(action:); sw.target = target;
            NSSize fit = sw.fittingSize;
            r = NSMakeRect(x+w-fit.width,y+round((h-fit.height)/2),fit.width,fit.height);
            view = sw;
        } else if (type == 32) {
            // One bezel for the selectable command and its trailing icon.
            TapeSheet *sheet = [[TapeSheet alloc] initWithFrame:r];
            anchor(sheet,type,tag,asked);
            [canvas addSubview:sheet];
            NSTextField *f = [NSTextField labelWithString:v];
            f.font = [NSFont monospacedSystemFontOfSize:Z(14) weight:NSFontWeightRegular];
            f.selectable = YES;
            f.cell.usesSingleLineMode = YES;
            CGFloat height = ceil(f.intrinsicContentSize.height);
            r = NSMakeRect(x+Z(10), y+round((h-height)/2), w-Z(54), height);
            view = f;
        } else if (type >= 10 && type <= 12) {
            NSTextField *f = type == 11 ? [NSSecureTextField new] : type == 12 ? [NSComboBox new] : [NSTextField new];
            f.placeholderString = s;
            f.stringValue = v;
            f.bezelStyle = NSTextFieldRoundedBezel;
            f.controlSize = NSControlSizeLarge;
            f.font = [NSFont systemFontOfSize:Z(14)];
            f.cell.scrollable = YES;
            f.cell.wraps = NO;
            // A bezelled cell draws from the top of a taller frame. Center it.
            f.cell.usesSingleLineMode = YES;
            CGFloat height = ceil(f.intrinsicContentSize.height);
            if (height > 0 && height < h) {
                r.origin.y += round((h-height)/2);
                r.size.height = height;
            }
            view = f;
        } else if (type == 25) {
            TapeWave *wave = [TapeWave new];
            wave.tag = tag;
            wave.tint = [v isEqualToString:@"blue"] ? NSColor.systemBlueColor : NSColor.systemPurpleColor;
            wave.accessibilityElement = YES;
            wave.accessibilityRole = NSAccessibilityImageRole;
            wave.toolTip = s;
            view = wave;
        } else if (type == 30) {
            // The action comes when the knob is released.
            NSSlider *line = [NSSlider sliderWithValue:v.doubleValue minValue:0 maxValue:10000 target:target action:@selector(action:)];
            line.controlSize = NSControlSizeSmall;
            line.continuous = NO;
            view = line;
        } else if (type == 34) {
            TapeProgress *bar = [TapeProgress new];
            bar.tag = tag;
            bar.style = NSProgressIndicatorStyleBar;
            bar.indeterminate = NO;
            bar.minValue = 0;
            bar.maxValue = 100;
            bar.doubleValue = v.integerValue;
            view = bar;
        } else if (type == 29) {
            TapeMark *mark = [TapeMark new];
            mark.tag = tag;
            mark.look = v;
            view = mark;
        } else if (type == 14) {
            NSColor *color = @{@"red":NSColor.systemRedColor, @"blue":NSColor.systemBlueColor,
                @"gray":NSColor.systemGrayColor, @"orange":NSColor.systemOrangeColor, @"green":NSColor.systemGreenColor,
                @"ready":[NSColor colorWithSRGBRed:27/255. green:122/255. blue:61/255. alpha:1]}[v];
            view = [NSView new];
            view.wantsLayer = YES;
            view.layer.backgroundColor = color.CGColor;
            view.layer.cornerRadius = w / 2.;
        } else if (type == 16) {
            NSImageView *iv = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:v accessibilityDescription:nil]];
            iv.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:Z(17) weight:NSFontWeightRegular];
            iv.contentTintColor = NSColor.secondaryLabelColor;
            iv.accessibilityElement = NO;
            view = iv;
        } else if (type == 17 || type == 18) {
            NSBox *box = [NSBox new];
            box.boxType = NSBoxCustom;
            box.titlePosition = NSNoTitle;
            box.borderWidth = type == 17 ? 0 : 1;
            box.cornerRadius = type == 17 ? 0 : 10;
            box.borderColor = NSColor.separatorColor;
            box.fillColor = type == 17 ? [NSColor.blackColor colorWithAlphaComponent:.045]
                : [NSColor.whiteColor colorWithAlphaComponent:.06];
            view = box;
        } else if (type == 19) {
            NSPopUpButton *b = [NSPopUpButton new];
            b.target = target;
            b.action = @selector(action:);
            b.controlSize = NSControlSizeLarge;
            b.font = [NSFont systemFontOfSize:Z(14)];
            view = b;
        } else if (type == 21) {
            NSScrollView *scroll = [NSTextView scrollableTextView];
            scroll.hasVerticalScroller = YES;
            scroll.borderType = NSNoBorder;
            // Always visible, so it is clear that the text goes on.
            scroll.scrollerStyle = NSScrollerStyleLegacy;
            scroll.autohidesScrollers = NO;
            scroll.drawsBackground = NO;
            NSTextView *t = scroll.documentView;
            t.richText = NO;
            t.drawsBackground = NO;
            t.allowsUndo = YES;
            t.font = [NSFont systemFontOfSize:Z(14)];
            t.textContainerInset = NSMakeSize(6,7);
            t.string = v;
            t.accessibilityLabel = s;
            TapeGroup *group = [[TapeSheet alloc] initWithFrame:r];
            group.tag = tag;
            scroll.frame = NSInsetRect(group.bounds,2,3);
            scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [group addSubview:scroll];
            view = group;
        } else {
            NSBox *box = [NSBox new];
            box.boxType = NSBoxSeparator;
            view = box;
        }
        view.frame = r;
        if (inPanel) anchor(view,type,tag,asked);
        if ([view isKindOfClass:NSControl.class]) ((NSControl *)view).tag = tag;
        if (s.length) view.accessibilityLabel = s;
        [canvas addSubview:view];
    }
}
static NSTextView *editor(NSView *v) {
    return [(NSScrollView *)v.subviews.firstObject documentView];
}
void tape_progress(int tag, int value, const int32_t *cuts, size_t count) {
    @autoreleasepool {
        TapeProgress *bar = (TapeProgress *)find(tag);
        if (![bar isKindOfClass:TapeProgress.class] || count>5 || (count && !cuts)) return;
        size_t bytes = count*sizeof(*cuts);
        if (bar.cuts.length != bytes || (bytes && memcmp(bar.cuts.bytes,cuts,bytes))) {
            bar.cuts = bytes ? [NSData dataWithBytes:cuts length:bytes] : nil;
        }
        bar.doubleValue = value/100.0;
        bar.needsDisplay = YES;
    }
}
void tape_wave(int tag, const uint8_t *levels, size_t count, bool silent) {
    @autoreleasepool {
        TapeWave *wave = (TapeWave *)find(tag);
        if (![wave isKindOfClass:TapeWave.class] || count != 22) return;
        if (wave.silent == silent && wave.levels.length == count && !memcmp(wave.levels.bytes,levels,count)) return;
        wave.levels = [NSData dataWithBytes:levels length:count];
        wave.silent = silent;
        wave.accessibilityValue = silent ? (tapeEnglish ? @"No audio" : @"Звук не поступает") : @"";
        wave.toolTip = silent ? [wave.accessibilityLabel stringByAppendingString:(tapeEnglish ? @" · No audio" : @" · Звук не поступает")] : wave.accessibilityLabel;
        wave.needsDisplay = YES;
    }
}
void tape_set_icon(int tag, TEXT(label), TEXT(glyph)) {
    @autoreleasepool {
        TapeButton *b = (TapeButton *)find(tag);
        if (![b isKindOfClass:TapeButton.class]) return;
        NSString *name = STR(glyph);
        b.title = b.toolTip = b.accessibilityLabel = STR(label);
        b.image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        b.contentTintColor = [name isEqualToString:@"checkmark"] ? doneColor() : nil;
        b.needsDisplay = YES;
    }
}
void tape_set(int tag, TEXT(text), bool add) {
    @autoreleasepool {
        NSControl *c = (NSControl *)find(tag);
        if ([c isKindOfClass:NSPopUpButton.class]) {
            if (add) [(NSPopUpButton *)c addItemWithTitle:STR(text)];
            else [(NSPopUpButton *)c selectItemAtIndex:STR(text).integerValue];
        } else if (add && [c isKindOfClass:NSComboBox.class]) {
            if (textN) [(NSComboBox *)c addItemWithObjectValue:STR(text)];
            else [(NSComboBox *)c removeAllItems];
        } else if ([c isKindOfClass:TapeGroup.class]) editor(c).string = STR(text);
        else if ([(NSView *)c isKindOfClass:TapeMark.class]) ((TapeMark *)(NSView *)c).look = STR(text);
        else if ([(NSView *)c isKindOfClass:TapeProgress.class]) ((TapeProgress *)(NSView *)c).doubleValue = STR(text).integerValue;
        else if (!add) {
            if ([c isKindOfClass:NSTextField.class] && ![(NSTextField *)c isEditable] && [c.stringValue isEqualToString:STR(text)]) return;
            c.stringValue = STR(text);
            if ([c isKindOfClass:NSTextField.class] && ![(NSTextField *)c isEditable]) {
                c.accessibilityLabel = STR(text);
                c.toolTip = STR(text);
            }
        }
    }
}
size_t tape_get(int tag, char *out, size_t n) {
    @autoreleasepool {
        NSString *s;
        if (tag < 0) {
            NSOpenPanel *p = NSOpenPanel.openPanel;
            p.canChooseDirectories = tag == -2; p.canChooseFiles = !p.canChooseDirectories;
            if (tag == -3) { p.allowedContentTypes = @[UTTypeApplicationBundle]; p.directoryURL = [NSURL fileURLWithPath:@"/Applications"]; }
            else if (tag == -1) {
                NSMutableArray *types = [@[UTTypeAudio, UTTypeMovie, UTTypeVideo] mutableCopy];
                for (NSString *ext in @[@"mkv", @"webm", @"avi", @"wmv", @"wma", @"asf", @"ts", @"mts", @"m2ts", @"ogg", @"opus"]) {
                    UTType *type = [UTType typeWithFilenameExtension:ext];
                    if (type) [types addObject:type];
                }
                p.allowedContentTypes = types;
            }
            [NSApp activateIgnoringOtherApps:YES];
            if ([p runModal] != NSModalResponseOK) return 0;
            s = tag == -3 ? [NSBundle bundleWithURL:p.URL].bundleIdentifier : p.URL.path;
        } else {
            NSView *c = find(tag);
            if ([c isKindOfClass:NSPopUpButton.class]) s = @([(NSPopUpButton *)c indexOfSelectedItem]).stringValue;
            else if ([c isKindOfClass:TapeButton.class]) s = ((TapeButton *)c).title;
            else if ([c isKindOfClass:TapeGroup.class]) s = editor(c).string;
            else if ([c isKindOfClass:NSSlider.class]) s = @([(NSSlider *)c integerValue]).stringValue;
            else if ([c isKindOfClass:TapeProgress.class]) s = @((NSInteger)[(TapeProgress *)c doubleValue]).stringValue;
            else s = [(NSControl *)c stringValue];
        }
        if (!s || ![s getCString:out maxLength:n encoding:NSUTF8StringEncoding]) return 0;
        return [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
}
size_t tape_app_name(TEXT(bundle), char *out, size_t n) {
    @autoreleasepool {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:STR(bundle)];
        if (!url) return 0;
        NSString *s = [[NSFileManager.defaultManager displayNameAtPath:url.path] stringByDeletingPathExtension];
        if (![s getCString:out maxLength:n encoding:NSUTF8StringEncoding]) return 0;
        return [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
}
void tape_open(TEXT(path)) {
    @autoreleasepool { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:STR(path)]]; }
}
bool tape_copy_text(TEXT(text), bool test) {
    @autoreleasepool {
        NSString *s = STR(text);
        if (!s.length) return false;
        // Smoke tests use a private pasteboard and never read the user's clipboard.
        NSPasteboard *board = test ? [NSPasteboard pasteboardWithUniqueName] : NSPasteboard.generalPasteboard;
        [board clearContents];
        BOOL ok = [board setString:s forType:NSPasteboardTypeString];
        if (test) {
            ok = ok && [[board stringForType:NSPasteboardTypeString] isEqualToString:s];
            [board releaseGlobally];
        }
        return ok;
    }
}
// Only Tape's own public pages, never a file or another scheme.
void tape_browse(TEXT(url)) {
    @autoreleasepool {
        NSURL *page = [NSURL URLWithString:STR(url)];
        if ([page.scheme isEqualToString:@"https"]) [NSWorkspace.sharedWorkspace openURL:page];
    }
}
bool tape_confirm(TEXT(title), TEXT(detail), TEXT(yes)) {
    @autoreleasepool {
        NSAlert *a = [NSAlert new];
        a.messageText = STR(title); a.informativeText = STR(detail);
        [a addButtonWithTitle:(tapeEnglish ? @"Cancel" : @"Отмена")]; [a addButtonWithTitle:STR(yes)];
        [NSApp activateIgnoringOtherApps:YES];
        return [a runModal] == NSAlertSecondButtonReturn;
    }
}
// Blood does not stop a child process when its task is cancelled. Tape starts
// only its own helpers: FFmpeg, speech recognition and curl.
void tape_end_children(void) {
    pid_t children[64];
    int n = proc_listchildpids(getpid(),children,sizeof children);
    for (int i=0; i<n && i<64; i++) if (children[i] > 1) kill(children[i],SIGKILL);
}
bool tape_reduce(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }
void tape_ink(int color, double alpha) {
    @autoreleasepool {
        [[NSColor colorWithSRGBRed:((color>>16)&255)/255. green:((color>>8)&255)/255. blue:(color&255)/255. alpha:alpha] set];
    }
}
void tape_canvas(double w, double h, int color) {
    @autoreleasepool {
        image = [[NSImage alloc] initWithSize:NSMakeSize(w,h)];
        [image lockFocus];
        tape_ink(color,1);
    }
}
void tape_draw(int op, double x, double y, double w, double h, double r) {
    @autoreleasepool {
        NSBezierPath *path;
        if (op == 2 || op == 3) {
            path = [NSBezierPath new];
            [path moveToPoint:NSMakePoint(x,y)]; [path lineToPoint:NSMakePoint(w,h)];
            path.lineWidth = r; path.lineCapStyle = NSLineCapStyleRound;
        } else path = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x,y,w,h) xRadius:r yRadius:r];
        [NSGraphicsContext saveGraphicsState];
        if (op == 1 || op == 3) NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationClear;
        if (op == 2 || op == 3) [path stroke]; else [path fill];
        [NSGraphicsContext restoreGraphicsState];
    }
}
void tape_present(TEXT(timer), TEXT(tip)) {
    @autoreleasepool {
        [image unlockFocus];
        item.button.image = image;
        if (![item.button.title isEqualToString:STR(timer)]) {
            item.button.title = STR(timer);
        }
        if (![item.button.toolTip isEqualToString:STR(tip)]) {
            item.button.toolTip = STR(tip);
            item.button.accessibilityLabel = STR(tip);
        }
    }
}

// Enforce the geometry of the visible form, including intrinsic switch widths.
// Group containers themselves can overlap, their controls must not.
static void collectControls(NSView *view, NSMutableArray *controls) {
    for (NSView *child in view.subviews) {
        if (child.hidden) continue;
        if ([child isKindOfClass:TapeGroup.class]) collectControls(child,controls);
        else if ([child isKindOfClass:NSControl.class] || [child isKindOfClass:NSScrollView.class] ||
                 [child isKindOfClass:TapeWave.class] || [child isKindOfClass:TapeProgress.class]) [controls addObject:child];
    }
}
static BOOL fits(NSView *view) {
    NSMutableArray *controls = [NSMutableArray new];
    collectControls(view,controls);
    NSMutableArray<NSValue *> *frames = [NSMutableArray new];
    for (NSView *c in controls) {
        NSRect frame = [c convertRect:c.bounds toView:view];
        if (!NSContainsRect(view.bounds,frame)) { NSLog(@"Control outside bounds %@",NSStringFromRect(frame)); return NO; }
        for (NSValue *value in frames) {
            NSRect overlap = NSIntersectionRect(frame,value.rectValue);
            if (overlap.size.width > 2 && overlap.size.height > 2) {
                NSLog(@"Overlapping controls %@ and %@", NSStringFromRect(frame),NSStringFromRect(value.rectValue));
                return NO;
            }
        }
        [frames addObject:[NSValue valueWithRect:frame]];
    }
    return YES;
}
// Inspect only Tape's own views in --smoke. Never capture the desktop.
size_t tape_snapshot(int which, char *out, size_t cap) {
    @autoreleasepool {
        NSView *view = which == 0 ? popup.contentViewController.view : which == 3 ? panel.contentView.superview : panel.contentView;
        if (which <= 1 && !fits(view)) return 0;
        NSBitmapImageRep *rep;
        if (which == 2) rep = [NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
        else if (which == 4) {
            // Sample the status image at its native size, including wider stage marks.
            const int backgrounds[] = {0x8bc5ef,0x457db9,0x075be6,0xe1ecf5,0x202129,0x888888};
            const int count = sizeof(backgrounds)/sizeof(backgrounds[0]);
            NSImage *sample = [[NSImage alloc] initWithSize:NSMakeSize(58*count,28)];
            [sample lockFocus];
            for (int i=0; i<count; i++) {
                tape_ink(backgrounds[i],1);
                NSRectFill(NSMakeRect(i*58,0,58,28));
                NSPoint origin = NSMakePoint(i*58+round((58-image.size.width)/2),5);
                [image drawAtPoint:origin fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
            }
            [sample unlockFocus];
            rep = [NSBitmapImageRep imageRepWithData:sample.TIFFRepresentation];
        }
        else {
            rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
            [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
            // The window's material is not part of its transparent content view.
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            [view.effectiveAppearance performAsCurrentDrawingAppearance:^{
                [NSColor.windowBackgroundColor setFill];
                NSRectFillUsingOperation(NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh), NSCompositingOperationDestinationOver);
            }];
            [NSGraphicsContext restoreGraphicsState];
        }
        NSData *data = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (data.length > cap) return 0;
        [data getBytes:out length:data.length];
        return data.length;
    }
}

// Smoke tests dispatch through the actual button/target bindings, without
// accessibility permissions or screen automation.
bool tape_edit_command(bool submit) {
    @autoreleasepool {
        NSResponder *r = panel.firstResponder;
        if (![r isKindOfClass:NSTextView.class]) return false;
        [r doCommandBySelector:submit ? @selector(insertNewline:) : @selector(cancelOperation:)];
        return true;
    }
}
bool tape_click(int tag) {
    @autoreleasepool {
        NSView *view = tag == 1 ? item.button : find(tag);
        if ((![view isKindOfClass:NSButton.class] && ![view isKindOfClass:NSSwitch.class]) ||
            ![(NSControl *)view isEnabled] || view.hiddenOrHasHiddenAncestor) return false;
        if (tag != 1) {
            [view scrollRectToVisible:NSInsetRect(view.bounds,0,-10)];
            NSView *root = view.window.contentView;
            NSPoint p = [view convertPoint:NSMakePoint(NSMidX(view.bounds),NSMidY(view.bounds)) toView:root.superview];
            if ([root hitTest:p] != view) { NSLog(@"Unreachable control %d",tag); return false; }
        }
        [(NSControl *)view performClick:nil];
        return true;
    }
}
