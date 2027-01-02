// The keyboard and mouse listener: a CGEventTap on its own thread that queues raw events for
// src/mac/hold_key.blood. The tap callback only copies a few integers under a short lock, so macOS has
// no reason to disable it for being slow.
//
// Privacy: the code of any ordinary key other than the talk key is replaced before it is queued.
#import <ApplicationServices/ApplicationServices.h>
#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <pthread.h>
#import <stdatomic.h>
#import "td_mac.h"

static const uint32_t kOtherKey = 0xFFFF;

typedef struct {
    uint32_t kind;
    uint32_t key_code;
    uint64_t flags;
} RawEvent;

enum { RING = 256 };
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static RawEvent g_ring[RING];
static size_t g_head = 0;
static size_t g_count = 0;

static CFMachPortRef g_tap = NULL;
static CFRunLoopRef g_loop = NULL;
static pthread_t g_thread;
static dispatch_semaphore_t g_ready = nil; // The new thread has set g_loop.
static bool g_running = false;          // Main thread: a tap thread exists and must be joined.
static bool g_wanted = false;           // Main thread: start was requested and stop was not.
static bool g_missing = false;          // Main thread: the listener waits for the user's permission.
static uint32_t g_wanted_key = 0;
static bool g_wanted_swallow = false;
static _Atomic bool g_stopping = false;
static _Atomic bool g_dead = false;     // The tap thread ended on its own.
static const NSTimeInterval kReviveEvery = 2.0;
static NSTimeInterval g_next_revive = 0;     // Main thread: a listener that keeps dying is not started again before this.

static void clear_locked(void) {
    g_head = 0;
    g_count = 0;
}

static void push(RawEvent e) {
    pthread_mutex_lock(&g_lock);
    bool repeat = false;
    if (g_count > 0) {
        RawEvent last = g_ring[(g_head + g_count - 1) % RING];
        // A burst of typing says no more than its first key.
        repeat = last.kind == e.kind && last.key_code == kOtherKey && e.key_code == kOtherKey;
    }
    if (!repeat) {
        if (g_count == RING) {
            // The app stopped polling. Never hand it half a story: report the gap instead.
            clear_locked();
            e = (RawEvent){ TD_RAW_LOST, kOtherKey, 0 };
        }
        g_ring[(g_head + g_count) % RING] = e;
        g_count++;
    }
    pthread_mutex_unlock(&g_lock);
    if (!repeat) td_mac_wake();
}

// Runs on the tap thread. `g_wanted_key` and `g_wanted_swallow` do not change while it exists.
static CGEventRef on_event(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *context) {
    (void)proxy;
    (void)context;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        push((RawEvent){ TD_RAW_LOST, kOtherKey, 0 });
        // Without access, enabling again would only fight the system.
        if (td_mac_can_control()) {
            CGEventTapEnable(g_tap, true);
        } else {
            CFRunLoopStop(CFRunLoopGetCurrent());
        }
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == TD_SYNTHETIC_MARKER) return event;

    RawEvent raw = { 0, kOtherKey, CGEventGetFlags(event) };
    // 0 is the keyboard itself.
    if (CGEventGetIntegerValueField(event, kCGEventSourceUnixProcessID) != 0) raw.flags |= TD_POSTED;
    uint32_t code = (uint32_t)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
    switch (type) {
        case kCGEventFlagsChanged:
            raw.kind = TD_RAW_FLAGS;
            raw.key_code = code;
            break;
        case kCGEventKeyDown:
            raw.kind = TD_RAW_KEY_DOWN;
            if (code == g_wanted_key) raw.key_code = code;
            break;
        case kCGEventKeyUp:
            if (code != g_wanted_key) return event;
            raw.kind = TD_RAW_KEY_UP;
            raw.key_code = code;
            break;
        case kCGEventLeftMouseDown:
        case kCGEventRightMouseDown:
        case kCGEventOtherMouseDown:
            raw.kind = TD_RAW_MOUSE;
            break;
        default:
            return event;
    }
    push(raw);

    // Only F9 is swallowed, and only when pressed alone, so the focused app does not act on it too.
    static bool swallowing = false;
    if (g_wanted_swallow && raw.kind == TD_RAW_KEY_DOWN && raw.key_code == g_wanted_key) {
        const CGEventFlags modifiers = kCGEventFlagMaskShift | kCGEventFlagMaskControl |
                                       kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand;
        bool repeat = CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) != 0;
        if (!repeat) swallowing = (raw.flags & modifiers) == 0;
        if (swallowing) return NULL;
    }
    if (raw.kind == TD_RAW_KEY_UP && swallowing) {
        swallowing = false;
        return NULL;
    }
    return event;
}

static void *tap_thread(void *context) {
    (void)context;
    pthread_setname_np("BloodFlow hotkey");
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_tap, 0);
    g_loop = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
    if (source != NULL) CFRunLoopAddSource(g_loop, source, kCFRunLoopDefaultMode);
    CGEventTapEnable(g_tap, true);
    dispatch_semaphore_signal(g_ready);

    while (source != NULL && !atomic_load(&g_stopping)) {
        // The timeout covers a stop that arrives just before the loop starts running.
        CFRunLoopRunResult result = CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0, false);
        if (result == kCFRunLoopRunFinished || result == kCFRunLoopRunStopped) break;
    }
    if (source != NULL) {
        CFRunLoopRemoveSource(g_loop, source, kCFRunLoopDefaultMode);
        CFRelease(source);
    }
    if (!atomic_load(&g_stopping)) atomic_store(&g_dead, true);
    return NULL;
}

static void join_tap(void) {
    if (!g_running) return;
    atomic_store(&g_stopping, true);
    CGEventTapEnable(g_tap, false);
    CFRunLoopStop(g_loop);
    pthread_join(g_thread, NULL);
    CFMachPortInvalidate(g_tap);
    CFRelease(g_tap);
    CFRelease(g_loop);
    g_tap = NULL;
    g_loop = NULL;
    g_running = false;
}

static int32_t start_tap(void) {
    join_tap();
    g_missing = !td_mac_can_control();
    if (g_missing) return TD_NEEDS_PERMISSION;
    CGEventMask mask = CGEventMaskBit(kCGEventFlagsChanged) | CGEventMaskBit(kCGEventKeyDown) |
                       CGEventMaskBit(kCGEventKeyUp) | CGEventMaskBit(kCGEventLeftMouseDown) |
                       CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventOtherMouseDown);
    CGEventTapOptions options = g_wanted_swallow ? kCGEventTapOptionDefault : kCGEventTapOptionListenOnly;
    g_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, options, mask, on_event, NULL);
    if (g_tap == NULL) return TD_FAILED;

    atomic_store(&g_stopping, false);
    atomic_store(&g_dead, false);
    if (g_ready == nil) g_ready = dispatch_semaphore_create(0);
    if (pthread_create(&g_thread, NULL, tap_thread, NULL) != 0) {
        CFMachPortInvalidate(g_tap);
        CFRelease(g_tap);
        g_tap = NULL;
        return TD_FAILED;
    }
    dispatch_semaphore_wait(g_ready, DISPATCH_TIME_FOREVER);
    g_running = true;
    return TD_OK;
}

// When access is missing this only says so. The listener starts by itself (from td_mac_hotkey_next) once
// the user has given it.
int32_t td_mac_hotkey_start(uint32_t key_code, bool swallow) {
    td_mac_hotkey_stop();
    g_wanted = true;
    g_wanted_key = key_code;
    g_wanted_swallow = swallow;
    int32_t status = start_tap();
    td_mac_show_locked(status != TD_OK);
    return status;
}

void td_mac_hotkey_stop(void) {
    g_wanted = false;
    g_missing = false;
    g_next_revive = 0;
    join_tap();
    pthread_mutex_lock(&g_lock);
    clear_locked();
    pthread_mutex_unlock(&g_lock);
    td_mac_show_locked(false);
}

uint32_t td_mac_hotkey_access(void) {
    if (!g_missing) return TD_ACCESS_FINE;
    return td_mac_permission_restart_due() ? TD_ACCESS_RESTART : TD_ACCESS_MISSING;
}

bool td_mac_hotkey_next(uint32_t *kind, uint32_t *key_code, uint64_t *flags) {
    if (g_wanted && (!g_running || atomic_load(&g_dead))) {
        // A listener that has just died is tried again at once, which also tells whether access is gone. One that
        // dies over and over has to wait between tries.
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        bool again = g_running ? now >= g_next_revive : td_mac_permission_check();
        if (again && g_running) g_next_revive = now + kReviveEvery;
        if (again) td_mac_show_locked(start_tap() != TD_OK);
    }
    pthread_mutex_lock(&g_lock);
    bool found = g_count > 0;
    if (found) {
        RawEvent e = g_ring[g_head];
        g_head = (g_head + 1) % RING;
        g_count--;
        *kind = e.kind;
        *key_code = e.key_code;
        *flags = e.flags;
    }
    pthread_mutex_unlock(&g_lock);
    return found;
}

bool td_mac_key_is_down(uint32_t key_code) {
    return CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, (CGKeyCode)key_code);
}

// After a menu or dialog blocked the main thread, its keystrokes are history, not commands.
void td_mac_hotkey_discard(void) {
    pthread_mutex_lock(&g_lock);
    clear_locked();
    g_ring[0] = (RawEvent){ TD_RAW_LOST, kOtherKey, 0 };
    g_count = 1;
    pthread_mutex_unlock(&g_lock);
}
