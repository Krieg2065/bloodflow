// Permission to listen for the talk key and to post typed text. Ported from BloodFlow's
// Permissions.swift.
//
// Before macOS 27.3 one Accessibility grant covers both, and a running app sees it change. 27.3 moved
// event posting to "System & App Protection Override", whose preflight keeps its launch-time answer.
// There, a fresh process of this same executable is asked, and the app starts again once allowed.
//
// Nothing here asks by itself: macOS shows its request, or System Settings opens, only when the user pressed
// the button in the app's window (td_mac_permission_ask).
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <dlfcn.h>
#import <signal.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import "td_mac.h"

static NSString *const kSettingsPane =
    @"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility";
static const char kPreflightArgument[] = "--td-preflight";
static const NSTimeInterval kCheckEvery = 2.0;
static const NSTimeInterval kCheckFor = 600.0;
// Starting a process every two seconds for days would be a waste.
static const NSTimeInterval kFreshCheckAtRest = 30.0;
// It only asks one question. Without an answer by then it hangs, and no other check could ever start.
static const NSTimeInterval kFreshCheckFor = 10.0;
static NSString *const kSettingsApp = @"com.apple.systempreferences";

static bool g_asked = false;
static NSTimeInterval g_next_fresh = 0;
static NSTimeInterval g_next_check = 0;
static NSTimeInterval g_check_until = 0;
static _Atomic bool g_checking = false;
static _Atomic bool g_fresh_allowed = false;

static bool is_split(void) {
    static dispatch_once_t once;
    static bool split;
    dispatch_once(&once, ^{
        NSOperatingSystemVersion v = { .majorVersion = 27, .minorVersion = 3, .patchVersion = 0 };
        split = [NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:v];
    });
    return split;
}

// Safe from any thread: the event tap thread calls it.
bool td_mac_can_control(void) {
    return is_split() ? CGPreflightPostEventAccess() : AXIsProcessTrusted();
}

// Answers `BloodFlow --td-preflight` and exits before the app's own main runs. dyld passes argc and
// argv to initializers, and has already initialized the frameworks this image links.
__attribute__((constructor)) static void answer_preflight(int argc, const char **argv) {
    if (argc == 2 && strcmp(argv[1], kPreflightArgument) == 0) {
        _exit(td_mac_can_control() ? 0 : 1);
    }
}

void td_mac_permission_ask(bool system) {
    @autoreleasepool {
        g_asked = true;
        g_check_until = NSProcessInfo.processInfo.systemUptime + kCheckFor;
        if (system && is_split()) {
            (void)CGRequestPostEventAccess();
        } else if (system) {
            NSDictionary *options = @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES };
            (void)AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
        }
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:kSettingsPane]];
    }
}

// One that hangs may not listen to a polite request either.
static void end_now(NSTask *task) {
    pid_t pid = task.processIdentifier;
    if (task.running && pid > 0) kill(pid, SIGKILL);
}

static void start_fresh_check(void) {
    NSURL *binary = NSBundle.mainBundle.executableURL;
    if (binary == nil) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = binary;
    task.arguments = @[ @(kPreflightArgument) ];
    task.terminationHandler = ^(NSTask *done) {
        bool allowed = done.terminationReason == NSTaskTerminationReasonExit && done.terminationStatus == 0;
        atomic_store(&g_fresh_allowed, allowed);
        atomic_store(&g_checking, false);
        td_mac_wake();
    };
    atomic_store(&g_checking, true);
    if (![task launchAndReturnError:nil]) {
        atomic_store(&g_checking, false);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFreshCheckFor * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // Ended this way, it counts as "not allowed" in the handler above.
        end_now(task);
    });
}

// macOS has no public call for this one. Without the private one the app only notices the silence.
bool td_mac_sound_refused(void) {
    static dispatch_once_t once;
    static int (*preflight)(CFStringRef, CFDictionaryRef);
    dispatch_once(&once, ^{
        void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_LAZY);
        if (tcc != NULL) preflight = (int (*)(CFStringRef, CFDictionaryRef))dlsym(tcc, "TCCAccessPreflight");
    });
    return preflight != NULL && preflight(CFSTR("kTCCServiceAudioCapture"), NULL) == 1; // 0 allowed, 2 not decided.
}

// The paths are arguments, never part of the script. src/app/run.blood reads the variable. Quitting can wait 15 seconds
// for a meeting's last words; after a minute this one hangs, and opening it again only brings it to the front.
bool td_mac_reopen(bool window) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[
        @"-c", @"n=0; while [ $n -lt 600 ] && kill -0 \"$1\" 2>/dev/null; do sleep 0.1; n=$((n+1)); done; exec /usr/bin/open --env \"BLOODFLOW_REOPENED=$3\" \"$2\"",
        @"bloodflow-relaunch",
        [NSString stringWithFormat:@"%d", getpid()],
        NSBundle.mainBundle.bundlePath,
        window ? @"window" : @"quiet",
    ];
    return [task launchAndReturnError:nil];
}

// The user may be at the switch: they pressed our button, or System Settings is in front.
static bool is_expecting(NSTimeInterval now) {
    if (now < g_check_until) return true;
    return [NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqualToString:kSettingsApp];
}

bool td_mac_permission_restart_due(void) {
    // Once is enough: if the new process is refused all the same, starting again and again would not help.
    return atomic_load(&g_fresh_allowed) && (g_asked || getenv("BLOODFLOW_REOPENED") == NULL);
}

bool td_mac_permission_check(void) {
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (now < g_next_check) return false;
    g_next_check = now + kCheckEvery;
    if (td_mac_can_control()) return true;
    if (!is_split() || !td_in_app_bundle()) return false;
    if (atomic_load(&g_fresh_allowed) || atomic_load(&g_checking)) return false;
    if (now < g_next_fresh && !is_expecting(now)) return false;
    g_next_fresh = now + kFreshCheckAtRest;
    start_fresh_check();
    return false;
}
