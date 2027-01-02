// The talk key's listener and its permission, with made-up events and a made-up system: no event is posted, no
// permission is touched and nothing opens. Run by tests/mac/run.sh keys.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import "../../src/mac/native/td_mac.h"

static bool g_trusted = false, g_split = false;
static int g_prompts = 0, g_requests = 0, g_panes = 0, g_checks = 0, g_opens = 0, g_taps = 0;
static int g_fresh_exit = 1;
static double g_clock = 1000;
static bool g_locked = false;
static NSString *g_window = nil;

static Boolean fake_trusted(void) { return g_trusted; }
static Boolean fake_prompt(CFDictionaryRef options) { (void)options; g_prompts++; return g_trusted; }
static bool fake_preflight(void) { return g_trusted; }
static bool fake_request(void) { g_requests++; return g_trusted; }
static CFMachPortRef no_tap(CGEventTapLocation a, CGEventTapPlacement b, CGEventTapOptions c, CGEventMask d, CGEventTapCallBack e, void *f) {
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f;
    g_taps++;
    return CFMachPortCreate(NULL, NULL, NULL, NULL); // A port nothing ever arrives at.
}
static void no_enable(CFMachPortRef tap, bool on) { (void)tap; (void)on; }
#define AXIsProcessTrusted fake_trusted
#define AXIsProcessTrustedWithOptions fake_prompt
#define CGPreflightPostEventAccess fake_preflight
#define CGRequestPostEventAccess fake_request
#define CGEventTapCreate no_tap
#define CGEventTapEnable no_enable
#define td_in_app_bundle() true
#include "../../src/mac/native/permissions.m"
#include "../../src/mac/native/hotkey.m"

void td_mac_wake(void) {}
void td_mac_show_locked(bool locked) { g_locked = locked; }

@interface NSObject (Fakes)
@end
@implementation NSObject (Fakes)
- (BOOL)fakeAtLeast:(NSOperatingSystemVersion)v { return v.majorVersion == 27 && v.minorVersion == 3 && g_split; }
- (NSTimeInterval)fakeUptime { return g_clock; }
- (BOOL)fakeOpen:(NSURL *)url { if ([url.absoluteString containsString:@"Privacy_Accessibility"]) g_panes++; return YES; }
- (NSRunningApplication *)fakeFront { return nil; }
- (BOOL)fakeLaunch:(NSError **)error {
    (void)error;
    NSTask *task = (NSTask *)self;
    if ([task.arguments.firstObject isEqualToString:@(kPreflightArgument)]) {
        g_checks++;
        atomic_store(&g_fresh_allowed, g_fresh_exit == 0);
        atomic_store(&g_checking, false);
    } else {
        g_opens++;
        g_window = task.arguments.lastObject;
    }
    return YES;
}
@end

static void swap(Class c, SEL real, SEL fake) {
    method_setImplementation(class_getInstanceMethod(c, real), class_getMethodImplementation(NSObject.class, fake));
}

static int g_failed = 0;
static void check(bool ok, NSString *what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) g_failed++;
}

static void drain(void) {
    uint32_t kind, code;
    uint64_t flags;
    while (td_mac_hotkey_next(&kind, &code, &flags)) {}
}

// As the loop does: a turn every 100 ms.
static void run_for(double seconds) {
    for (int i = 0; i < seconds * 10; i++) { g_clock += 0.1; drain(); }
}

// Feeds a modifier as another program would post it, and reports what is queued for hold_key.blood.
static bool feed(CGEventSourceStateID state, int64_t mark, CGKeyCode code, bool down, bool bare, bool hardware, RawEvent *out) {
    CGEventSourceRef source = CGEventSourceCreate(state);
    CGEventRef event = CGEventCreateKeyboardEvent(source, code, down);
    CGEventSetIntegerValueField(event, kCGEventSourceUserData, mark);
    if (bare) CGEventSetFlags(event, 0);
    if (hardware) CGEventSetIntegerValueField(event, kCGEventSourceUnixProcessID, 0);
    CGEventRef passed = on_event(NULL, CGEventGetType(event), event, NULL);
    bool kept = passed == event;
    CFRelease(event);
    if (source != NULL) CFRelease(source);
    bool found = td_mac_hotkey_next(&out->kind, &out->key_code, &out->flags);
    return kept && found;
}

static void events(void) {
    td_mac_hotkey_stop();
    g_wanted_key = 59;
    const CGEventSourceStateID states[] = { kCGEventSourceStatePrivate, kCGEventSourceStateCombinedSessionState, kCGEventSourceStateHIDSystemState };
    const CGKeyCode keys[] = { 59, 62, 58, 61 };
    const uint64_t general[] = { kCGEventFlagMaskControl, kCGEventFlagMaskControl, kCGEventFlagMaskAlternate, kCGEventFlagMaskAlternate };
    const uint64_t side[] = { 0x1, 0x2000, 0x20, 0x40 };
    bool down = true, up = true, posted = true;
    for (int s = 0; s < 3; s++) for (int k = 0; k < 4; k++) for (int64_t mark = 0; mark <= 100; mark += 100) {
        RawEvent e = { 0 };
        down = down && feed(states[s], mark, keys[k], true, false, false, &e) && e.kind == TD_RAW_FLAGS && e.key_code == keys[k] &&
               (e.flags & general[k]) && (e.flags & side[k]);
        posted = posted && (e.flags & TD_POSTED);
        up = up && feed(states[s], mark, keys[k], false, false, false, &e) && e.kind == TD_RAW_FLAGS && !(e.flags & side[k]);
    }
    check(down, @"a posted Control or Option, left or right, from any source, arrives as a pressed modifier");
    check(up, @"and its release as a release");
    check(posted, @"both are known to come from another program");
    RawEvent e = { 0 };
    check(!feed(kCGEventSourceStateCombinedSessionState, TD_SYNTHETIC_MARKER, 59, true, false, false, &e), @"the app's own events are left out");
    check(feed(kCGEventSourceStateCombinedSessionState, 0, 59, true, false, true, &e) && !(e.flags & TD_POSTED), @"the keyboard's own events are not taken for posted ones");
    check(feed(kCGEventSourceStateCombinedSessionState, 100, 59, true, true, false, &e) && !(e.flags & kCGEventFlagMaskControl),
          @"a modifier posted without any flag arrives, but does not say that it is down");
}

// It does not listen to SIGTERM, like a process that hangs. Needs the real NSTask, so it runs before the fakes are in.
static void watchdog(void) {
    NSTask *task = [[NSTask alloc] init];
    NSPipe *pipe = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[ @"-c", @"trap '' TERM; echo ready; exec /bin/sleep 20" ];
    task.standardOutput = pipe;
    end_now(task);
    check([task launchAndReturnError:nil] && pipe.fileHandleForReading.availableData.length > 0, @"a process that ignores SIGTERM runs");
    end_now(task);
    [task waitUntilExit];
    check(task.terminationReason == NSTaskTerminationReasonUncaughtSignal && task.terminationStatus == SIGKILL, @"the watchdog ends it all the same");
}

static void permission(void) {
    NSString *kind = g_split ? @"27.3: " : @"before 27.3: ";
    for (int start = 0; start < 3; start++) {
        td_mac_hotkey_stop();
        check(td_mac_hotkey_start(59, false) == TD_NEEDS_PERMISSION && td_mac_hotkey_access() == TD_ACCESS_MISSING && g_locked,
              [kind stringByAppendingString:@"start says that access is missing"]);
        run_for(120);
    }
    check(g_prompts + g_requests + g_panes == 0, [kind stringByAppendingString:@"three starts and six minutes ask for nothing"]);
    check(g_split ? g_checks >= 6 && g_checks <= 20 : g_checks == 0, [kind stringByAppendingFormat:@"%d processes looked meanwhile", g_checks]);

    td_mac_permission_ask(false);
    check(g_prompts + g_requests == 0 && g_panes == 1, [kind stringByAppendingString:@"a later press only opens the list"]);
    td_mac_permission_ask(true);
    check((g_split ? g_requests : g_prompts) == 1 && g_prompts + g_requests == 1 && g_panes == 2, [kind stringByAppendingString:@"the first press asks once"]);
    run_for(30);
    check(g_prompts + g_requests == 1 && g_panes == 2, [kind stringByAppendingString:@"and nothing follows by itself"]);

    if (g_split) {
        g_fresh_exit = 0;
        run_for(2.3);
        check(td_mac_hotkey_access() == TD_ACCESS_RESTART && g_opens == 0, [kind stringByAppendingString:@"the switch is noticed within about two seconds"]);
        check(td_mac_reopen(true) && g_opens == 1 && [g_window isEqualToString:@"window"], [kind stringByAppendingString:@"the app can start again with its window"]);
        // As the new process, refused all the same and without a press.
        setenv("BLOODFLOW_REOPENED", "window", 1);
        g_asked = false;
        check(td_mac_hotkey_access() == TD_ACCESS_MISSING, [kind stringByAppendingString:@"it does not start again and again"]);
        return;
    }
    g_trusted = true;
    run_for(2.3);
    check(td_mac_hotkey_access() == TD_ACCESS_FINE && g_running && !g_locked, [kind stringByAppendingString:@"the listener starts within about two seconds"]);
    int before = g_taps;
    for (int i = 0; i < 100; i++) { g_clock += 0.1; atomic_store(&g_dead, true); drain(); }
    check(g_taps - before >= 5 && g_taps - before <= 6, [kind stringByAppendingFormat:@"a listener that dies at once is started %d times in ten seconds", g_taps - before]);
    g_clock += 2;
    atomic_store(&g_dead, true);
    drain();
    td_mac_hotkey_start(59, false);
    before = g_taps;
    atomic_store(&g_dead, true);
    drain();
    check(g_taps - before == 1, [kind stringByAppendingString:@"after stop and start the first death is not made to wait for the last one"]);
    g_clock += 2;
    g_trusted = false;
    on_event(NULL, kCGEventTapDisabledByUserInput, NULL, NULL);
    atomic_store(&g_dead, true);
    drain();
    check(td_mac_hotkey_access() == TD_ACCESS_MISSING && g_locked, [kind stringByAppendingString:@"access taken away is noticed"]);
    td_mac_hotkey_stop();
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        g_split = argc > 1 && strcmp(argv[1], "split") == 0;
        if (!g_split) watchdog();
        swap(object_getClass(NSProcessInfo.processInfo), @selector(isOperatingSystemAtLeastVersion:), @selector(fakeAtLeast:));
        swap(object_getClass(NSProcessInfo.processInfo), @selector(systemUptime), @selector(fakeUptime));
        swap(object_getClass(NSWorkspace.sharedWorkspace), @selector(openURL:), @selector(fakeOpen:));
        swap(object_getClass(NSWorkspace.sharedWorkspace), @selector(frontmostApplication), @selector(fakeFront));
        swap(object_getClass([[NSTask alloc] init]), @selector(launchAndReturnError:), @selector(fakeLaunch:));
        if (!g_split) events();
        permission();
        printf(g_failed ? "%d failed\n" : "all ok\n", g_failed);
        return g_failed != 0;
    }
}
