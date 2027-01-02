// Where text would go, asked of a made-up program that answers, is busy or has moved on: no window opens and no
// permission is needed. Run by tests/mac/run.sh focus.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <objc/runtime.h>
#import "../../src/mac/native/td_mac.h"

enum { BUSY_MS = 25 };
static pid_t g_pid = 4242;
// Accessibility elements are made from process numbers here; only their being the same or not counts.
static pid_t g_window = 5001, g_field = 6001;
static int g_late = 0; // So many of the next questions get no answer in time.
static bool g_unreachable = false, g_password = false;
static int g_asked = 0;

static Boolean fake_trusted(void) { return true; }
static Boolean fake_secure_input(void) { return false; }
static AXError fake_timeout(AXUIElementRef element, float seconds) { (void)element; (void)seconds; return kAXErrorSuccess; }
static AXError fake_answer(AXUIElementRef element, CFStringRef name, CFTypeRef *value) {
    (void)element;
    g_asked++;
    if (g_unreachable) return kAXErrorCannotComplete;
    if (g_late > 0) {
        g_late--;
        usleep(BUSY_MS * 1000);
        return kAXErrorCannotComplete;
    }
    if (CFEqual(name, kAXFocusedWindowAttribute)) *value = AXUIElementCreateApplication(g_window);
    else if (CFEqual(name, kAXFocusedUIElementAttribute)) *value = AXUIElementCreateApplication(g_field);
    else if (CFEqual(name, kAXSubroleAttribute) && g_password) *value = CFRetain(kAXSecureTextFieldSubrole);
    else return kAXErrorNoValue;
    return kAXErrorSuccess;
}
#define AXIsProcessTrusted fake_trusted
#define IsSecureEventInputEnabled fake_secure_input
#define AXUIElementSetMessagingTimeout fake_timeout
#define AXUIElementCopyAttributeValue fake_answer
#include "../../src/mac/native/focus.m"

@interface FrontProgram : NSObject
@property(readonly) pid_t processIdentifier;
@end
@implementation FrontProgram
- (pid_t)processIdentifier { return g_pid; }
- (id)fakeFront { return [[FrontProgram alloc] init]; }
@end

static int g_failed = 0;
static void check(bool ok, const char *what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) g_failed++;
}

typedef struct { uint64_t window, control, process; bool unsure; } Focus;
static Focus look(void) {
    Focus f;
    td_mac_focus(&f.window, &f.control, &f.process, &f.unsure);
    return f;
}
static bool same(Focus a, Focus b) { return a.window == b.window && a.control == b.control && a.process == b.process; }

int main(void) {
    @autoreleasepool {
        method_setImplementation(class_getInstanceMethod(NSWorkspace.class, @selector(frontmostApplication)),
                                 class_getMethodImplementation(FrontProgram.class, @selector(fakeFront)));
        Focus first = look();
        check(!first.unsure && first.window != 0 && first.control != 0 && same(first, look()), "a program that answers is known, and stays the same");
        g_late = 1;
        Focus once = look();
        check(!once.unsure && same(first, once), "one late answer is asked for again");
        g_late = 2;
        g_asked = 0;
        Focus busy = look();
        check(busy.unsure && busy.window == 0 && busy.control == 0 && busy.process == first.process, "a busy program is unsure, and names no other window");
        check(g_asked == 2, "and is not asked on, which would hold the app up");
        check(!look().unsure && same(first, look()), "afterwards it is the same place again");
        g_field = 6002;
        Focus other = look();
        check(!other.unsure && other.window == first.window && other.control != first.control, "another field is a move");
        g_window = 5002;
        check(look().window != first.window, "another window is a move");
        g_pid = 4343;
        g_late = 2;
        busy = look();
        check(busy.unsure && busy.process != first.process, "another program is known even while it is busy");

        check(td_mac_field() == TD_FIELD_PLAIN, "a plain field");
        g_password = true;
        check(td_mac_field() == TD_FIELD_SECURE, "a password field");
        g_late = 2;
        check(td_mac_field() == TD_FIELD_SILENT, "no answer about the field is never a plain field");
        g_late = 0;
        g_unreachable = true;
        check(!look().unsure && td_mac_field() == TD_FIELD_PLAIN, "a program without Accessibility is not taken for a busy one");
    }
    return g_failed == 0 ? 0 : 1;
}
