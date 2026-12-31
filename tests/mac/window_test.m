// The window must come back after a system prompt has taken the front, as macOS's permission prompts do. Uses the
// app's own shell code with a plain window, and a second process in the prompt's place: no permission is touched.
// Run by tests/mac/run.sh. It takes the front for about seven seconds.
#import <AppKit/AppKit.h>
#import "../../src/mac/native/td_mac.h"

// Whether the app was in the Dock after every poll.
static bool turn_for(double seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    uint32_t kind, id;
    bool in_dock = true;
    while (until.timeIntervalSinceNow > 0) {
        (void)td_mac_shell_poll(15, &kind, &id);
        in_dock = in_dock && NSApp.activationPolicy == NSApplicationActivationPolicyRegular;
    }
    return in_dock;
}

// The indicator in `state`, and what a click on it reports.
static NSPanel *indicator(uint32_t state) {
    td_mac_hud(state, 0.5f);
    for (NSWindow *w in NSApp.windows) if (w.isVisible && [w.contentView isKindOfClass:NSClassFromString(@"TDHudView")]) return (NSPanel *)w;
    return nil;
}

static uint32_t click(NSPanel *panel) {
    for (NSNumber *type in @[ @(NSEventTypeLeftMouseDown), @(NSEventTypeLeftMouseUp) ]) {
        [panel sendEvent:[NSEvent mouseEventWithType:type.unsignedIntegerValue location:NSMakePoint(NSWidth(panel.frame) / 2, 14) modifierFlags:0
                                           timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:panel.windowNumber context:nil
                                         eventNumber:0 clickCount:1 pressure:1]];
    }
    uint32_t kind = 0, id = 0;
    return td_mac_shell_poll(0, &kind, &id) ? kind : 0;
}

static bool in_front(void) { return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == getpid(); }

static NSTask *start_prompt(const char *program) {
    NSTask *other = [[NSTask alloc] init];
    other.executableURL = [NSURL fileURLWithPath:@(program)];
    other.arguments = @[ @"prompt" ];
    [other launchAndReturnError:nil];
    return other;
}

static int prompt(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [NSApp finishLaunching];
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(300, 300, 300, 100)
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    [NSApp activateIgnoringOtherApps:YES];
    [panel makeKeyAndOrderFront:nil];
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:1];
    NSEvent *event;
    while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES])) [NSApp sendEvent:event];
    return 0;
}

static int check(bool ok, const char *what) {
    printf("%s: %s\n", ok ? "ok" : "FAILED", what);
    return ok ? 0 : 1;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "prompt") == 0) return prompt();
        int failed = 0;
        if (td_mac_shell_start() != TD_OK) return check(false, "the shell starts");
        turn_for(0.2);
        failed += check(NSApp.activationPolicy == NSApplicationActivationPolicyAccessory, "without a window there is no Dock icon");
        failed += check(indicator(1).ignoresMouseEvents, "the indicator of a dictation lets clicks through");
        NSPanel *meeting = indicator(3);
        failed += check(!meeting.ignoresMouseEvents && [meeting.contentView acceptsFirstMouse:nil], "the indicator of a meeting takes them");
        failed += check(click(meeting) == TD_SHELL_REOPEN, "and a click asks for the window");
        failed += check(indicator(2).ignoresMouseEvents, "after Stop it lets clicks through again");
        td_mac_hud(0, 0);
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 200, 600, 400)
                                                       styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        window.releasedWhenClosed = NO;
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
        turn_for(0.7);
        failed += check(NSApp.activationPolicy == NSApplicationActivationPolicyRegular, "with a window the app is in the Dock and in Cmd-Tab");
        NSTask *other = start_prompt(argv[0]);
        turn_for(0.7);
        failed += check(!in_front(), "the prompt takes the front");
        [other waitUntilExit];
        turn_for(0.7);
        failed += check(in_front(), "after the prompt the window is in front again");
        other = start_prompt(argv[0]);
        turn_for(0.7);
        bool behind = !in_front();
        td_mac_shell_raise();
        turn_for(0.2);
        failed += check(behind && in_front() && window.isKeyWindow, "a window behind another app comes to the front when asked for");
        [other waitUntilExit];
        [window performMiniaturize:nil];
        bool in_dock = turn_for(1.5);
        failed += check(window.isMiniaturized && in_dock, "a minimised window keeps the app in the Dock");
        td_mac_shell_raise();
        in_dock = turn_for(1.5);
        failed += check(!window.isMiniaturized && window.isVisible && window.isKeyWindow && in_dock, "and comes back when asked for");
        [window close];
        turn_for(0.3);
        failed += check(NSApp.activationPolicy == NSApplicationActivationPolicyAccessory, "closing the window removes the Dock icon");
        td_mac_shell_stop();
        return failed;
    }
}
