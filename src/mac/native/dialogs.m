// Notifications, the one-line prompt and the yes/no question.
//
// A notification is delivered by the system when the user allows it. Until then, and when they do not,
// the same text appears for a few seconds in a small panel that never takes focus, so a problem such as a
// refused microphone is never silent.
#import <AppKit/AppKit.h>
#import <UserNotifications/UserNotifications.h>
#import <unistd.h>
#import "td_mac.h"

// MARK: Notifications

static NSPanel *g_toast = nil;
static NSTimer *g_toast_timer = nil;

static void hide_toast(void) {
    [g_toast_timer invalidate];
    g_toast_timer = nil;
    [g_toast orderOut:nil];
    g_toast = nil;
}

static void show_toast(NSString *title, NSString *body) {
    hide_toast();
    NSScreen *screen = NSScreen.mainScreen != nil ? NSScreen.mainScreen : NSScreen.screens.firstObject;
    if (screen == nil) return;

    NSTextField *heading = [NSTextField labelWithString:title];
    heading.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    NSTextField *text = [NSTextField wrappingLabelWithString:body];
    text.preferredMaxLayoutWidth = 300;
    NSStackView *stack = [NSStackView stackViewWithViews:@[ heading, text ]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 4;
    stack.edgeInsets = NSEdgeInsetsMake(12, 16, 12, 16);
    NSSize size = stack.fittingSize;

    NSRect area = screen.visibleFrame;
    NSRect frame = NSMakeRect(NSMaxX(area) - size.width - 12, NSMaxY(area) - size.height - 12, size.width, size.height);
    NSVisualEffectView *back = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    back.material = NSVisualEffectMaterialPopover;
    back.state = NSVisualEffectStateActive;
    back.wantsLayer = YES;
    back.layer.cornerRadius = 12;
    stack.translatesAutoresizingMaskIntoConstraints = YES;
    stack.frame = back.bounds;
    [back addSubview:stack];

    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.releasedWhenClosed = NO;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hidesOnDeactivate = NO;
    panel.ignoresMouseEvents = YES;
    panel.level = NSStatusWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.contentView = back;
    [panel orderFrontRegardless];
    g_toast = panel;
    g_toast_timer = [NSTimer timerWithTimeInterval:6 repeats:NO block:^(NSTimer *timer) {
        (void)timer;
        hide_toast();
    }];
    [NSRunLoop.mainRunLoop addTimer:g_toast_timer forMode:NSRunLoopCommonModes];
}

static void toast_later(NSString *title, NSString *body) {
    dispatch_async(dispatch_get_main_queue(), ^{ show_toast(title, body); });
}

static void deliver(UNUserNotificationCenter *center, NSString *title, NSString *body) {
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title;
    content.body = body;
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                                          content:content
                                                                          trigger:nil];
    [center addNotificationRequest:request withCompletionHandler:^(NSError *error) {
        if (error != nil) toast_later(title, body);
    }];
}

void td_mac_notify(const uint8_t *title_ptr, size_t title_len, const uint8_t *body_ptr, size_t body_len) {
    if (NSApp == nil) return;
    @autoreleasepool {
        NSString *title = td_string(title_ptr, title_len);
        NSString *body = td_string(body_ptr, body_len);
        // UNUserNotificationCenter raises an exception outside an app bundle.
        if (!td_in_app_bundle()) {
            show_toast(title, body);
            return;
        }
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            switch (settings.authorizationStatus) {
                case UNAuthorizationStatusAuthorized:
                case UNAuthorizationStatusProvisional:
                    deliver(center, title, body);
                    break;
                case UNAuthorizationStatusNotDetermined:
                    // Show this one now; the answer decides about the next.
                    toast_later(title, body);
                    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert
                                          completionHandler:^(BOOL granted, NSError *error) {
                                              (void)granted;
                                              (void)error;
                                          }];
                    break;
                default:
                    toast_later(title, body);
                    break;
            }
        }];
    }
}

// MARK: Modal dialogs

static NSAlert *make_alert(NSString *title, NSString *message) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = message;
    // Menu-bar apps can get a generic icon by default.
    NSURL *url = [NSBundle.mainBundle URLForResource:@"AppIcon" withExtension:@"icns"];
    NSImage *icon = url != nil ? [[NSImage alloc] initWithContentsOfURL:url] : nil;
    if (icon != nil) alert.icon = icon;
    return alert;
}

// Runs the alert in front, then gives focus back to the app the user came from.
static bool run_alert(NSAlert *alert) {
    NSRunningApplication *previous = NSWorkspace.sharedWorkspace.frontmostApplication;
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse response = [alert runModal];
    if (previous != nil && previous.processIdentifier != getpid()) [previous activateWithOptions:0];
    td_mac_hotkey_discard();
    return response == NSAlertFirstButtonReturn;
}

bool td_mac_prompt(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len,
                   const uint8_t *initial, size_t initial_len, uint8_t *out, size_t cap, uint64_t *out_len) {
    *out_len = 0;
    if (NSApp == nil) return false;
    @autoreleasepool {
        NSAlert *alert = make_alert(td_string(title, title_len), td_string(message, message_len));
        NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)];
        field.stringValue = td_string(initial, initial_len);
        field.cell.usesSingleLineMode = YES;
        field.cell.scrollable = YES;
        [field setAccessibilityLabel:td_string(title, title_len)];
        alert.accessoryView = field;
        [alert addButtonWithTitle:@"OK"];
        [alert addButtonWithTitle:@"Cancel"];
        [alert layout];
        alert.window.initialFirstResponder = field;
        if (!run_alert(alert)) return false;
        *out_len = td_copy_out((__bridge CFStringRef)field.stringValue, out, cap);
        return *out_len > 0 || field.stringValue.length == 0;
    }
}

bool td_mac_confirm(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len) {
    if (NSApp == nil) return false;
    @autoreleasepool {
        NSAlert *alert = make_alert(td_string(title, title_len), td_string(message, message_len));
        [alert addButtonWithTitle:@"OK"];
        [alert addButtonWithTitle:@"Cancel"];
        return run_alert(alert);
    }
}
