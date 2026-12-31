// Where text would go: the front app, its focused window and field, through Accessibility. Ported from
// BloodFlow's DictationFocus.swift and CaretSpacing.swift. Also the clipboard.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <unistd.h>
#import "td_mac.h"

// A hung app must not freeze dictation.
static const float kTimeoutSeconds = 0.025f;
// Marks a WindowServer window number, so it can never equal the number given to an element.
static const uint64_t kWindowNumberTag = 1ull << 63;

// Accessibility elements are only comparable with CFEqual. Each distinct one gets a number that stays
// the same while it is among the last seen. A forgotten element gets a new number, which reads as "focus
// changed": the safe direction.
enum { SEEN = 32 };
static AXUIElementRef g_seen[SEEN];
static uint64_t g_seen_id[SEEN];
static uint64_t g_next_id = 1;
static size_t g_next_slot = 0;

static uint64_t identify(AXUIElementRef element) {
    if (element == NULL) return 0;
    for (size_t i = 0; i < SEEN; i++) {
        if (g_seen[i] != NULL && CFEqual(g_seen[i], element)) return g_seen_id[i];
    }
    size_t slot = g_next_slot;
    g_next_slot = (g_next_slot + 1) % SEEN;
    if (g_seen[slot] != NULL) CFRelease(g_seen[slot]);
    g_seen[slot] = (AXUIElementRef)CFRetain(element);
    g_seen_id[slot] = g_next_id++;
    return g_seen_id[slot];
}

static AXError copy_value(AXUIElementRef element, CFStringRef name, CFTypeRef *value) {
    AXError status = AXUIElementCopyAttributeValue(element, name, value);
    // One retry: a busy app that misses the short timeout once is not a change of focus.
    if (status == kAXErrorCannotComplete) status = AXUIElementCopyAttributeValue(element, name, value);
    return status;
}

// Returns an owned element, or NULL.
static AXUIElementRef copy_element(AXUIElementRef app, CFStringRef name) {
    CFTypeRef value = NULL;
    if (copy_value(app, name, &value) != kAXErrorSuccess || value == NULL) return NULL;
    if (CFGetTypeID(value) != AXUIElementGetTypeID()) {
        CFRelease(value);
        return NULL;
    }
    AXUIElementRef element = (AXUIElementRef)value;
    AXUIElementSetMessagingTimeout(element, kTimeoutSeconds);
    return element;
}

static pid_t front_pid(void) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    return front != nil ? front.processIdentifier : 0;
}

// Returns an owned element, or NULL without Accessibility access.
static AXUIElementRef copy_app(pid_t pid) {
    if (pid <= 0 || !AXIsProcessTrusted()) return NULL;
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (app != NULL) AXUIElementSetMessagingTimeout(app, kTimeoutSeconds);
    return app;
}

// WindowServer lists windows front to back. Titles are not compared: editors and shells change them
// while the user dictates.
static uint64_t front_window_number(pid_t pid) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *window in windows) {
        NSNumber *owner = window[(__bridge NSString *)kCGWindowOwnerPID];
        NSNumber *layer = window[(__bridge NSString *)kCGWindowLayer];
        NSNumber *number = window[(__bridge NSString *)kCGWindowNumber];
        if (owner.intValue == pid && layer != nil && layer.intValue == 0) {
            return kWindowNumberTag | number.unsignedIntValue;
        }
    }
    return 0;
}

void td_mac_focus(uint64_t *window, uint64_t *control, uint64_t *process) {
    @autoreleasepool {
        *window = 0;
        *control = 0;
        pid_t pid = front_pid();
        *process = pid > 0 ? (uint64_t)pid : 0;
        if (pid <= 0) return;
        AXUIElementRef app = copy_app(pid);
        if (app != NULL) {
            AXUIElementRef w = copy_element(app, kAXFocusedWindowAttribute);
            AXUIElementRef c = copy_element(app, kAXFocusedUIElementAttribute);
            *window = identify(w);
            *control = identify(c);
            if (w != NULL) CFRelease(w);
            if (c != NULL) CFRelease(c);
            CFRelease(app);
        }
        if (*window == 0) *window = front_window_number(pid);
    }
}

// Unknown counts as secure, except for the plain answers "no such attribute" and "no focused field".
bool td_mac_is_secure(void) {
    @autoreleasepool {
        if (IsSecureEventInputEnabled()) return true;
        pid_t pid = front_pid();
        if (pid <= 0) return true;
        // Our own window: its notes are there to be dictated into, and its password fields turn secure event input on.
        if (pid == getpid()) return false;
        AXUIElementRef app = copy_app(pid);
        if (app == NULL) return false; // No Accessibility access: secure event input is all there is.
        bool secure = false;
        AXUIElementRef field = copy_element(app, kAXFocusedUIElementAttribute);
        if (field != NULL) {
            CFTypeRef subrole = NULL;
            AXError status = copy_value(field, kAXSubroleAttribute, &subrole);
            if (status == kAXErrorSuccess) {
                secure = subrole != NULL && CFEqual(subrole, kAXSecureTextFieldSubrole);
            } else {
                secure = status != kAXErrorAttributeUnsupported && status != kAXErrorNoValue;
            }
            if (subrole != NULL) CFRelease(subrole);
            CFRelease(field);
        }
        CFRelease(app);
        return secure;
    }
}

uint64_t td_mac_window_title(uint8_t *out, size_t cap) {
    @autoreleasepool {
        uint64_t len = 0;
        pid_t pid = front_pid();
        AXUIElementRef app = pid == getpid() ? NULL : copy_app(pid);
        if (app == NULL) return 0;
        AXUIElementRef window = copy_element(app, kAXFocusedWindowAttribute);
        if (window != NULL) {
            CFTypeRef title = NULL;
            if (copy_value(window, kAXTitleAttribute, &title) == kAXErrorSuccess && title != NULL &&
                CFGetTypeID(title) == CFStringGetTypeID()) {
                len = td_copy_out((CFStringRef)title, out, cap);
            }
            if (title != NULL) CFRelease(title);
            CFRelease(window);
        }
        CFRelease(app);
        return len;
    }
}

// Owned text of an attribute that holds an address, as text or as a URL, or nil.
static NSString *address_of(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value = NULL;
    if (copy_value(element, name, &value) != kAXErrorSuccess || value == NULL) return nil;
    NSString *text = nil;
    if (CFGetTypeID(value) == CFStringGetTypeID()) text = [(__bridge NSString *)value copy];
    if (CFGetTypeID(value) == CFURLGetTypeID()) text = [((__bridge NSURL *)value).absoluteString copy];
    CFRelease(value);
    return text;
}

// Of the outermost page around the focused field: a page can hold others.
static NSString *page_around_focus(AXUIElementRef app) {
    enum { STEPS = 60 };
    NSString *found = nil;
    AXUIElementRef at = copy_element(app, kAXFocusedUIElementAttribute);
    for (int i = 0; at != NULL && i < STEPS; i++) {
        CFTypeRef role = NULL;
        if (copy_value(at, kAXRoleAttribute, &role) == kAXErrorSuccess && role != NULL && CFEqual(role, CFSTR("AXWebArea"))) {
            NSString *address = address_of(at, CFSTR("AXURL"));
            if (address != nil) found = address;
        }
        if (role != NULL) CFRelease(role);
        AXUIElementRef above = copy_element(at, kAXParentAttribute);
        CFRelease(at);
        at = above;
    }
    if (at != NULL) CFRelease(at);
    return found;
}

uint64_t td_mac_web_page(uint8_t *out, size_t cap) {
    @autoreleasepool {
        pid_t pid = front_pid();
        AXUIElementRef app = pid == getpid() ? NULL : copy_app(pid);
        if (app == NULL) return 0;
        NSString *address = nil;
        AXUIElementRef window = copy_element(app, kAXFocusedWindowAttribute);
        if (window != NULL) {
            address = address_of(window, kAXDocumentAttribute);
            CFRelease(window);
        }
        if (address == nil) address = page_around_focus(app);
        CFRelease(app);
        NSURLComponents *url = address != nil ? [NSURLComponents componentsWithString:address] : nil;
        if (url.host.length == 0 || ![url.scheme hasPrefix:@"http"]) return 0;
        NSArray<NSString *> *path = [url.path componentsSeparatedByString:@"/"];
        NSString *page = path.count > 1 && path[1].length > 0 ? [NSString stringWithFormat:@"%@/%@", url.host, path[1]] : url.host;
        return td_copy_out((__bridge CFStringRef)page, out, cap);
    }
}

void td_mac_front_app(uint8_t *id, size_t id_cap, uint64_t *id_len, uint8_t *name, size_t name_cap, uint64_t *name_len) {
    @autoreleasepool {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        *id_len = td_copy_out((__bridge CFStringRef)front.bundleIdentifier, id, id_cap);
        *name_len = td_copy_out((__bridge CFStringRef)front.localizedName, name, name_cap);
    }
}

bool td_mac_copy(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        [board clearContents];
        return [board setString:td_string(text, len) forType:NSPasteboardTypeString];
    }
}
