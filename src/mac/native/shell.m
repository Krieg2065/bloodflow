// The menu-bar item, the AppKit event pump, sounds, launch at login and the single-instance lock.
//
// Blood's main loop owns the main thread, so there is no [NSApp run]: td_mac_shell_poll pumps events.
// Opening the menu is two steps. A click only reports TD_SHELL_OPENING; Blood answers with a fresh menu,
// and the next poll shows it. AppKit tracks an open menu in a nested loop, so that poll returns only
// after the menu has closed.
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <sys/file.h>
#import <unistd.h>
#import "td_mac.h"

typedef struct {
    uint32_t kind;
    uint32_t id;
} ShellEvent;

enum { QUEUE = 32 };
static ShellEvent g_queue[QUEUE];
static size_t g_head = 0;
static size_t g_count = 0;

static void push_event(uint32_t kind, uint32_t id) {
    if (g_count == QUEUE) return;
    g_queue[(g_head + g_count) % QUEUE] = (ShellEvent){ kind, id };
    g_count++;
}

static NSStatusItem *g_item = nil;
static NSImage *g_mark = nil;
static NSMenu *g_menu = nil;
static NSMutableArray<NSMenu *> *g_building = nil; // The open menu at each depth.
static bool g_show_menu = false;
static bool g_locked = false;
static NSArray<AVAudioPlayer *> *g_cues = nil;
static _Atomic bool g_wake_posted = false;

// kAEQuitReason: present only when the whole session ends.
static const AEKeyword kQuitReason = 'why?';

// MARK: Delegate

@interface TDShellDelegate : NSObject <NSApplicationDelegate>
- (void)statusClicked:(id)sender;
- (void)menuChosen:(NSMenuItem *)sender;
@end

@implementation TDShellDelegate
- (void)statusClicked:(id)sender {
    (void)sender;
    if (g_show_menu) return;
    g_show_menu = true;
    push_event(TD_SHELL_OPENING, 0);
}

- (void)menuChosen:(NSMenuItem *)sender {
    push_event(TD_SHELL_MENU, (uint32_t)sender.tag);
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    // Never hold up a logout, restart or shutdown. Any other quit goes through Blood for a clean exit.
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    if ([event attributeDescriptorForKeyword:kQuitReason] != nil) return NSTerminateNow;
    push_event(TD_SHELL_QUIT, 0);
    return NSTerminateCancel;
}

// Opening the app again in Finder opens the window, which also helps when the notch hides the icon.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    (void)sender;
    (void)visible;
    push_event(TD_SHELL_REOPEN, 0);
    return NO;
}

- (void)quitEvent:(NSAppleEventDescriptor *)event withReply:(NSAppleEventDescriptor *)reply {
    (void)event;
    (void)reply;
    [NSApp terminate:nil];
}
@end

static TDShellDelegate *g_delegate = nil;

// Opening the first window makes the ui library's own delegate and quit handler take over, for good. They know only
// windows: quitting would close the window and leave the app running, and opening the app again would do nothing.
static void take_back_delegate(void) {
    if (g_delegate == nil || NSApp.delegate == g_delegate) return;
    NSApp.delegate = g_delegate;
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_delegate
                                                     andSelector:@selector(quitEvent:withReply:)
                                                   forEventClass:kCoreEventClass
                                                      andEventID:kAEQuitApplication];
}

// MARK: Window

// The app's own window, if one is open: not the indicator, the menu-bar item or a dialog. macOS says of every minimised
// window that it cannot become the main one, so that is asked only of a visible window.
static NSWindow *open_window(void) {
    for (NSWindow *w in NSApp.windows) {
        if ([w isKindOfClass:NSPanel.class]) continue;
        if (w.isMiniaturized || (w.isVisible && w.canBecomeMainWindow)) return w;
    }
    return nil;
}

// While its window is open the app is in the Dock and in Cmd-Tab like any other. macOS never returns to a menu-bar
// app after a permission prompt, so the window would stay lost behind others.
static void follow_window(void) {
    if (g_delegate == nil || NSApp.isHidden) return;
    NSApplicationActivationPolicy wanted = open_window() != nil ? NSApplicationActivationPolicyRegular : NSApplicationActivationPolicyAccessory;
    if (NSApp.activationPolicy == wanted) return;
    [NSApp setActivationPolicy:wanted];
    if (wanted == NSApplicationActivationPolicyRegular) [NSApp activateIgnoringOtherApps:YES];
}

static bool has_window_on_screen(pid_t pid) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    for (NSDictionary *w in windows) if ([w[(__bridge NSString *)kCGWindowOwnerPID] intValue] == pid) return true;
    return false;
}

// When a system prompt over our window is answered, macOS may give the front to the app that had it before us. We
// take it back only then: a prompt took it from us, it is gone, and that very app came after it. Someone who leaves
// while the prompt still stands does so on purpose, and System Settings may be where the prompt has sent them.
static bool g_was_front = false;
static pid_t g_before = 0;
static pid_t g_prompt = 0;
static NSTimeInterval g_return_until = 0;

static void front_changed(NSRunningApplication *app) {
    if (app.processIdentifier == getpid()) {
        g_was_front = true;
        g_prompt = 0;
        g_return_until = 0;
        return;
    }
    bool prompt = app.activationPolicy != NSApplicationActivationPolicyRegular;
    if (prompt && (g_was_front || g_prompt != 0)) {
        g_prompt = app.processIdentifier;
        g_return_until = 0;
    } else if (g_prompt != 0 && app.processIdentifier == g_before && ![app.bundleIdentifier isEqualToString:@"com.apple.systempreferences"]) {
        g_return_until = NSProcessInfo.processInfo.systemUptime + 0.5; // The prompt may still be fading.
    } else {
        g_prompt = 0;
        g_return_until = 0;
    }
    if (!prompt) g_before = app.processIdentifier;
    g_was_front = false;
}

static void watch_front(void) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    g_was_front = front.processIdentifier == getpid();
    g_before = g_was_front ? 0 : front.processIdentifier;
    [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:nil
                                                            usingBlock:^(NSNotification *note) { front_changed(note.userInfo[NSWorkspaceApplicationKey]); }];
}

static void return_after_prompt(void) {
    if (g_return_until == 0) return;
    bool late = NSProcessInfo.processInfo.systemUptime > g_return_until;
    if (!late && has_window_on_screen(g_prompt)) return;
    g_return_until = 0;
    g_prompt = 0;
    NSWindow *window = open_window();
    if (late || window == nil || window.isMiniaturized || NSApp.isHidden) return;
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];
}

void td_mac_shell_raise(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        [NSApp unhide:nil];
        NSWindow *window = open_window();
        if (window == nil) return;
        if (window.isMiniaturized) [window deminiaturize:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [window makeKeyAndOrderFront:nil];
    }
}

bool td_mac_window_buttons(float *end, float *middle) {
    static float last_middle = 16;
    *end = 0;
    *middle = last_middle;
    if (NSApp == nil) return false;
    NSWindow *window = open_window();
    if (window == nil) return false;
    if (window.styleMask & NSWindowStyleMaskFullScreen) return true;
    for (NSWindowButton kind = NSWindowCloseButton; kind <= NSWindowZoomButton; kind++) {
        NSButton *button = [window standardWindowButton:kind];
        if (button == nil || button.hidden) continue;
        NSRect r = [button convertRect:button.bounds toView:nil];
        *end = fmaxf(*end, (float)NSMaxX(r));
        *middle = last_middle = (float)(NSHeight(window.frame) - NSMidY(r));
    }
    return true;
}

// How many clicks in a row the last release of the left button was.
static NSInteger g_clicks = 0;

static void count_clicks(void) {
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseUp handler:^NSEvent *(NSEvent *event) {
        g_clicks = event.clickCount;
        return event;
    }];
}

void td_mac_title_bar_clicked(void) {
    @autoreleasepool {
        NSWindow *window = NSApp == nil ? nil : open_window();
        if (window == nil || g_clicks != 2 || (window.styleMask & NSWindowStyleMaskFullScreen)) return;
        g_clicks = 0;
        NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
        if ([action isEqualToString:@"None"]) return;
        if ([action isEqualToString:@"Minimize"]) [window performMiniaturize:nil];
        else [window performZoom:nil];
    }
}

void td_mac_shell_reopen(void) { push_event(TD_SHELL_REOPEN, 0); }

// MARK: Start and stop

// Visible while the window is open. It also gives ⌘X ⌘C ⌘V ⌘A to the prompt's text field.
static void install_main_menu(void) {
    NSMenu *app = [[NSMenu alloc] initWithTitle:@"BloodFlow"];
    [app addItemWithTitle:@"Hide BloodFlow" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Quit BloodFlow" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenuItem *first = [[NSMenuItem alloc] initWithTitle:@"BloodFlow" action:nil keyEquivalent:@""];
    first.submenu = app;
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    NSMenuItem *holder = [[NSMenuItem alloc] initWithTitle:@"Edit" action:nil keyEquivalent:@""];
    holder.submenu = edit;
    NSMenu *main = [[NSMenu alloc] initWithTitle:@"Main"];
    [main addItem:first];
    [main addItem:holder];
    NSApp.mainMenu = main;
}

static NSArray<AVAudioPlayer *> *load_cues(void) {
    NSMutableArray<AVAudioPlayer *> *players = [NSMutableArray array];
    // The order of `Cue` in platform.blood.
    for (NSString *name in @[ @"start", @"stop", @"cancel", @"error" ]) {
        NSURL *url = [NSBundle.mainBundle URLForResource:name withExtension:@"wav" subdirectory:@"sounds"];
        AVAudioPlayer *player = url != nil ? [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil] : nil;
        if (player == nil) return @[];
        player.volume = 0.7f;
        [player prepareToPlay];
        [players addObject:player];
    }
    return players;
}

// `activity` replaces the mark while recording or finishing; nil shows the mark.
static NSString *g_activity = nil;
static void refresh_button(void) {
    NSStatusBarButton *button = g_item.button;
    if (button == nil) return;
    button.image = g_activity == nil ? g_mark : nil;
    button.imagePosition = NSImageLeading;
    NSString *idle = g_mark != nil ? (g_locked ? @"🔒" : @"") : (g_locked ? @"T🔒" : @"T");
    button.title = g_activity != nil ? g_activity : idle;
    [button setAccessibilityLabel:g_locked ? @"BloodFlow, permission needed" : @"BloodFlow"];
}

void td_mac_show_activity(NSString *activity) {
    g_activity = [activity copy];
    refresh_button();
}

void td_mac_show_locked(bool locked) {
    if (g_locked == locked) return;
    g_locked = locked;
    refresh_button();
}

uint64_t td_mac_program(uint8_t *out, size_t cap) {
    @autoreleasepool {
        return td_copy_out((__bridge CFStringRef)NSBundle.mainBundle.executablePath, out, cap);
    }
}

uint64_t td_mac_resources(uint8_t *out, size_t cap) {
    @autoreleasepool {
        return td_copy_out((__bridge CFStringRef)NSBundle.mainBundle.resourcePath, out, cap);
    }
}

int32_t td_mac_shell_start(void) {
    @autoreleasepool {
        if (!NSThread.isMainThread) return TD_FAILED;
        if (g_item != nil) return TD_OK;
        [NSApplication sharedApplication];
        if (g_delegate == nil) {
            g_delegate = [[TDShellDelegate alloc] init];
            NSApp.delegate = g_delegate;
            [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
            install_main_menu();
            count_clicks();
            watch_front();
            [NSApp finishLaunching];
        }
        g_item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        if (g_item.button == nil) {
            g_item = nil;
            return TD_FAILED;
        }
        NSURL *mark = [NSBundle.mainBundle URLForResource:@"Mark" withExtension:@"svg"];
        g_mark = mark != nil ? [[NSImage alloc] initWithContentsOfURL:mark] : nil;
        g_mark.template = YES;
        g_item.button.target = g_delegate;
        g_item.button.action = @selector(statusClicked:);
        [g_item.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
        refresh_button();
        g_cues = load_cues();
        return TD_OK;
    }
}

void td_mac_shell_stop(void) {
    @autoreleasepool {
        td_mac_hud(0, 0);
        if (g_item != nil) [NSStatusBar.systemStatusBar removeStatusItem:g_item];
        g_item = nil;
        g_menu = nil;
        g_cues = nil;
        g_show_menu = false;
        g_count = 0;
    }
}

// MARK: Pump

// -[NSApplication postEvent:atStart:] may be called from any thread. One pending wake is enough.
void td_mac_wake(void) {
    if (atomic_exchange(&g_wake_posted, true)) return;
    @autoreleasepool {
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                           location:NSZeroPoint
                                      modifierFlags:0
                                          timestamp:0
                                       windowNumber:0
                                            context:nil
                                            subtype:0
                                              data1:0
                                              data2:0];
        if (NSApp == nil || wake == nil) {
            atomic_store(&g_wake_posted, false);
            return;
        }
        [NSApp postEvent:wake atStart:NO];
    }
}

static void show_menu(void) {
    g_show_menu = false;
    if (g_item == nil || g_menu == nil) return;
    // Lending the menu to the item for one click gives the system's own placement and highlight.
    g_item.menu = g_menu;
    [g_item.button performClick:nil];
    g_item.menu = nil;
    td_mac_hotkey_discard();
}

static bool pop_event(uint32_t *kind, uint32_t *id) {
    if (g_count == 0) return false;
    *kind = g_queue[g_head].kind;
    *id = g_queue[g_head].id;
    g_head = (g_head + 1) % QUEUE;
    g_count--;
    return true;
}

bool td_mac_shell_poll(uint32_t wait_ms, uint32_t *kind, uint32_t *id) {
    if (NSApp == nil) return false;
    take_back_delegate();
    follow_window();
    return_after_prompt();
    if (pop_event(kind, id)) return true;
    // An open menu or dialog may have taken the last wake event for itself.
    atomic_store(&g_wake_posted, false);
    @autoreleasepool {
        if (g_show_menu) {
            show_menu();
            if (pop_event(kind, id)) return true;
        }
        NSDate *until = wait_ms == 0 ? NSDate.distantPast : [NSDate dateWithTimeIntervalSinceNow:wait_ms / 1000.0];
        NSEvent *event;
        while ((event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                           untilDate:until
                                              inMode:NSDefaultRunLoopMode
                                             dequeue:YES]) != nil) {
            until = NSDate.distantPast; // Wait once, then only drain.
            if (event.type == NSEventTypeApplicationDefined) {
                atomic_store(&g_wake_posted, false);
                break; // The talk key: let Blood look at once.
            }
            [NSApp sendEvent:event];
            if (g_count > 0) break;
        }
        [NSApp updateWindows];
    }
    return pop_event(kind, id);
}

// MARK: Menu

void td_mac_menu_begin(void) {
    NSMenu *root = [[NSMenu alloc] initWithTitle:@"BloodFlow"];
    root.autoenablesItems = NO;
    g_building = [NSMutableArray arrayWithObject:root];
}

// Blood sends depths that never skip a level (menu.blood); the clamp only keeps a mistake harmless.
void td_mac_menu_add(uint32_t id, const uint8_t *label, size_t len, uint32_t depth,
                     bool checked, bool enabled, bool separator) {
    @autoreleasepool {
        if (g_building == nil) return;
        while (g_building.count > (NSUInteger)depth + 1) [g_building removeLastObject];
        if (g_building.count < (NSUInteger)depth + 1) {
            NSMenuItem *parent = g_building.lastObject.itemArray.lastObject;
            if (parent != nil && !parent.isSeparatorItem) {
                NSMenu *sub = [[NSMenu alloc] initWithTitle:parent.title];
                sub.autoenablesItems = NO;
                parent.submenu = sub;
                [g_building addObject:sub];
            }
        }
        NSMenu *menu = g_building.lastObject;
        if (separator) {
            [menu addItem:NSMenuItem.separatorItem];
            return;
        }
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:td_string(label, len)
                                                      action:id != 0 ? @selector(menuChosen:) : nil
                                               keyEquivalent:@""];
        item.target = id != 0 ? g_delegate : nil;
        item.tag = (NSInteger)id;
        item.state = checked ? NSControlStateValueOn : NSControlStateValueOff;
        item.enabled = enabled;
        [menu addItem:item];
    }
}

void td_mac_menu_commit(void) {
    g_menu = g_building.firstObject;
    g_building = nil;
}

// MARK: Sounds, login item, single instance

void td_mac_cue(uint32_t cue) {
    if (cue >= g_cues.count) return;
    AVAudioPlayer *player = g_cues[cue];
    player.currentTime = 0;
    [player play];
}

int32_t td_mac_launch_at_login(bool on, int64_t *detail) {
    @autoreleasepool {
        *detail = 0;
        SMAppService *service = SMAppService.mainAppService;
        SMAppServiceStatus before = service.status;
        bool registered = before == SMAppServiceStatusEnabled || before == SMAppServiceStatusRequiresApproval;
        if (registered != on) {
            NSError *error = nil;
            BOOL done = on ? [service registerAndReturnError:&error] : [service unregisterAndReturnError:&error];
            if (!done) {
                *detail = error.code;
                return TD_FAILED;
            }
        }
        if (!on || service.status != SMAppServiceStatusRequiresApproval) return TD_OK;
        // Open Settings only for a new request, not each time the app starts.
        if (!registered) [SMAppService openSystemSettingsLoginItems];
        return TD_NEEDS_APPROVAL;
    }
}

// A file lock, not a process list: it is atomic, and the kernel drops it however the app ends.
// The descriptor stays open on purpose. O_CLOEXEC keeps the relaunch helper from inheriting the lock.
bool td_mac_claim_single_instance(void) {
    static int held = -1;
    if (held >= 0) return true;
    @autoreleasepool {
        NSURL *support = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
                                                              inDomain:NSUserDomainMask
                                                     appropriateForURL:nil
                                                                create:YES
                                                                 error:nil];
        NSString *name = NSBundle.mainBundle.bundleIdentifier;
        NSURL *folder = [support URLByAppendingPathComponent:name != nil ? name : @"bloodflow-dev"];
        if (folder == nil) return true;
        [NSFileManager.defaultManager createDirectoryAtURL:folder
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:nil];
        NSURL *file = [folder URLByAppendingPathComponent:@"instance.lock"];
        int fd = open(file.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
        if (fd < 0) return true; // An unwritable folder must not stop the only copy from starting.
        if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
            close(fd);
            return false;
        }
        held = fd;
        return true;
    }
}
