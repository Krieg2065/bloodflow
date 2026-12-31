// Works the top bar of tests/mac/bar_run.blood by itself: BAR_OUT names the folder for the pictures. Only the drag and
// the double click use the real pointer, for about a second each, and only when nobody has touched the Mac for a few seconds.
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import "../../src/mac/native/td_mac.h"

static int g_failed = 0;
static void check(bool ok, const char *what) {
    printf("%s: %s\n", ok ? "ok" : "FAILED", what);
    fflush(stdout);
    if (!ok) g_failed++;
}

static NSWindow *window(void) {
    for (NSWindow *w in NSApp.windows) if ([w standardWindowButton:NSWindowCloseButton] != nil && ![w isKindOfClass:NSPanel.class] && w.isVisible) return w;
    return nil;
}

// An app may always take a picture of its own window, system buttons included.
static void picture(NSString *name) {
    typedef CGImageRef (*Take)(CGRect, uint32_t, uint32_t, uint32_t);
    Take take = (Take)dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    const char *folder = getenv("BAR_OUT");
    if (take == NULL || folder == NULL) return;
    CGImageRef image = take(CGRectNull, kCGWindowListOptionIncludingWindow, (uint32_t)window().windowNumber, 1 /* without the shadow */);
    if (image == NULL) return;
    NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[NSString stringWithFormat:@"%s/%@.png", folder, name] atomically:YES];
    CGImageRelease(image);
}

static void click(double x, double y, NSInteger count) {
    NSWindow *w = window();
    for (NSInteger n = 1; n <= count; n++) {
        for (NSNumber *type in @[ @(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp) ]) {
            [NSApp postEvent:[NSEvent mouseEventWithType:type.unsignedIntegerValue location:NSMakePoint(x, NSHeight(w.frame) - y) modifierFlags:0
                                               timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil
                                             eventNumber:0 clickCount:n pressure:1] atStart:NO];
        }
    }
}

static void pointer_count(CGEventType type, CGPoint at, int64_t count) {
    CGEventRef e = CGEventCreateMouseEvent(NULL, type, at, kCGMouseButtonLeft);
    CGEventSetIntegerValueField(e, kCGMouseEventClickState, count);
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

static void pointer(CGEventType type, CGPoint at) { pointer_count(type, at, 1); }

static bool nobody_is_here(void) {
    return CGPreflightPostEventAccess() && CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType) > 5;
}

__attribute__((constructor)) static void plan(void) {
    __block double after = 1.5;
    void (^step)(double, void (^)(void)) = ^(double seconds, void (^what)(void)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(after * NSEC_PER_SEC)), dispatch_get_main_queue(), what);
        after += seconds;
    };
    static float end, middle;
    static NSRect before;
    static bool dragged;
    step(0.1, ^{
        check(td_mac_window_buttons(&end, &middle) && end > 40 && middle > 8, "the window's buttons are measured");
        printf("they end at x %.1f, with their middle at y %.1f\n", end, middle);
        picture(@"light");
        click(end + 24, middle, 1);
    });
    step(0.8, ^{});
    step(0.1, ^{ picture(@"collapsed"); click(NSWidth(window().frame) - 26, middle, 1); });
    step(0.8, ^{});
    step(0.1, ^{ picture(@"dark-collapsed"); click(end + 24, middle, 1); });
    step(0.8, ^{});
    step(0.1, ^{ picture(@"dark"); [window() setContentSize:NSMakeSize(900, 600)]; });
    step(0.6, ^{});
    step(0.1, ^{ picture(@"dark-small"); click(NSWidth(window().frame) - 26, middle, 1); });
    step(0.6, ^{});
    step(0.8, ^{
        before = window().frame;
        dragged = nobody_is_here();
        if (!dragged) return;
        CGPoint home = CGEventGetLocation(CGEventCreate(NULL));
        double top = NSMaxY(NSScreen.screens.firstObject.frame);
        CGPoint from = { NSMidX(before), top - NSMaxY(before) + middle };
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            pointer(kCGEventMouseMoved, from);
            usleep(50000);
            pointer(kCGEventLeftMouseDown, from);
            for (int i = 1; i <= 10; i++) { usleep(20000); pointer(kCGEventLeftMouseDragged, (CGPoint){ from.x + 6 * i, from.y + 4 * i }); }
            usleep(50000);
            pointer(kCGEventLeftMouseUp, (CGPoint){ from.x + 60, from.y + 40 });
            CGWarpMouseCursorPosition(home);
        });
    });
    step(0.3, ^{
        NSRect now = window().frame;
        if (dragged) check(fabs(NSMinX(now) - NSMinX(before)) > 30 && NSWidth(now) == NSWidth(before), "the empty bar drags the window");
        else printf("not tried: dragging, someone is using this Mac\n");
        before = now;
        if (!dragged) return;
        CGPoint home = CGEventGetLocation(CGEventCreate(NULL));
        CGPoint at = { NSMidX(now), NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(now) + middle };
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            // Long enough after the drag that its press does not count as the first click.
            usleep(700000);
            pointer(kCGEventMouseMoved, at);
            for (int64_t n = 1; n <= 2; n++) {
                usleep(40000);
                pointer_count(kCGEventLeftMouseDown, at, n);
                usleep(40000);
                pointer_count(kCGEventLeftMouseUp, at, n);
            }
            CGWarpMouseCursorPosition(home);
        });
    });
    step(2.0, ^{});
    step(0.1, ^{
        if (dragged) check(NSWidth(window().frame) > NSWidth(before) + 50, "a double click on the empty bar zooms");
        else printf("not tried: the double click, someone is using this Mac\n");
        [window() toggleFullScreen:nil];
    });
    step(2.0, ^{});
    step(0.1, ^{
        float now_end = -1, now_middle = 0;
        check(td_mac_window_buttons(&now_end, &now_middle) && now_end == 0 && now_middle == middle, "in full screen there are no buttons to keep clear of");
        picture(@"full-screen");
        [window() toggleFullScreen:nil];
    });
    step(1.8, ^{});
    step(0.1, ^{
        float now_end = 0, now_middle = 0;
        check(td_mac_window_buttons(&now_end, &now_middle) && now_end == end, "after full screen they are back");
        fflush(stdout);
        _exit(g_failed);
    });
}
