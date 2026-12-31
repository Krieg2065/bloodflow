// The recording indicator under the menu bar: never key or active, and click-through except during a meeting, when a
// click opens the window on the recording. The look and the
// motion are ported from BloodFlow's Hud.swift (GPL-3.0-or-later, Caliper Dynamics).
#import <AppKit/AppKit.h>
#import <math.h>
#import <string.h>
#import "td_mac.h"

enum { HIDDEN = 0, RECORDING = 1, FINALIZING = 2, MEETING = 3 }; // The order of `HudState` in platform.blood.
enum { COLUMNS = 7 };

// A short history of voice energy, sampled by elapsed time so the wave keeps its speed when frames drop.
typedef struct {
    double samples[COLUMNS];
    double last_time; // 0 before the first frame.
    double fraction;
    double energy;
    double processing;
} VoiceWave;

static void wave_advance(VoiceWave *w, double time, bool finalizing, double level) {
    double dt = w->last_time > 0 ? fmax(0, time - w->last_time) : 1.0 / 60;
    w->last_time = time;
    if (finalizing) {
        w->processing += dt;
        return;
    }
    // Suppress room tone, with a fast attack and a softer decay.
    double target = fmin(1, fmax(0, (level - 0.10) / 0.78));
    w->energy += (target - w->energy) * (1 - exp(-dt / (target > w->energy ? 0.022 : 0.065)));
    w->fraction += dt / 0.026;
    int steps = (int)fmin(COLUMNS, w->fraction);
    w->fraction -= floor(w->fraction);
    memmove(w->samples, w->samples + steps, (size_t)(COLUMNS - steps) * sizeof(double));
    for (int i = COLUMNS - steps; i < COLUMNS; i++) w->samples[i] = w->energy;
}

static double wave_amplitude(const VoiceWave *w, int column, int delay, bool reduce_motion) {
    if (reduce_motion) return w->processing > 0 ? 0.55 : w->energy;
    int index = COLUMNS - 1 - delay;
    double next = index == COLUMNS - 1 ? w->energy : w->samples[index + 1];
    double live = w->samples[index] * (1 - w->fraction) + next * w->fraction;
    if (w->processing <= 0) return live;
    // Ease from the last microphone levels into a quiet travelling wave.
    double t = fmin(1, w->processing / 0.16);
    double blend = t * t * (3 - 2 * t);
    double pulse = 0.52 + 0.26 * cos(w->processing * 8 - (column - 3) * 0.85);
    return live + blend * (pulse - live);
}

@interface TDHudView : NSView {
@public
    VoiceWave wave;
    bool reduceMotion;
    bool attached; // Beside the camera housing instead of below the menu bar.
    NSString *label; // The language, left of the wave; nil for none.
}
- (void)advanceFinalizing:(bool)finalizing level:(double)level;
@end

@implementation TDHudView
- (void)advanceFinalizing:(bool)finalizing level:(double)level {
    wave_advance(&wave, NSProcessInfo.processInfo.systemUptime, finalizing, level);
    self.needsDisplay = YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES; // Another app is active: the first click must count.
}

- (void)mouseDown:(NSEvent *)event {
    (void)event; // Taking it is what makes the release arrive.
}

- (void)mouseUp:(NSEvent *)event {
    if (NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], self.bounds)) td_mac_shell_reopen();
}

- (BOOL)accessibilityPerformPress {
    td_mac_shell_reopen();
    return YES;
}

+ (NSDictionary *)labelStyle {
    return @{ NSFontAttributeName : [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold],
              NSForegroundColorAttributeName : [NSColor colorWithWhite:1 alpha:0.82] };
}

// How much wider the label makes the indicator.
- (double)labelWidth {
    return label == nil ? 0 : ceil([label sizeWithAttributes:TDHudView.labelStyle].width) + 5;
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    // The middle responds first; short, unequal delays let each syllable travel outwards.
    static const int delays[COLUMNS] = { 5, 3, 1, 0, 2, 4, 6 };
    static const double peaks[COLUMNS] = { 7, 12, 16, 20, 14, 17, 8 };
    NSRect bounds = self.bounds;
    [NSColor.blackColor setFill];
    if (attached) {
        // Continue the housing's flat edge and round only the new outer corner.
        NSRect r = NSMakeRect(NSMinX(bounds) - 14, NSMinY(bounds), NSWidth(bounds) + 14, NSHeight(bounds) + 12);
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:12 yRadius:12] fill];
    } else {
        [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:14 yRadius:14] fill];
    }
    double center = NSMaxX(bounds) - (attached ? 23 : 26);
    if (label != nil) {
        NSSize size = [label sizeWithAttributes:TDHudView.labelStyle];
        [label drawAtPoint:NSMakePoint(center - 18 - size.width, NSMidY(bounds) - size.height / 2) withAttributes:TDHudView.labelStyle];
    }
    for (int i = 0; i < COLUMNS; i++) {
        double amplitude = wave_amplitude(&wave, i, delays[i], reduceMotion);
        NSColor *color = [NSColor colorWithSRGBRed:1 green:0.39 + i * 0.069 blue:0.22 alpha:1];
        [self drawColumnAt:center + (i - 3) * 4 extent:amplitude * (peaks[i] - 2.5) / 2 color:color];
    }
}

// One steady dot per column; pairs of dots grow above and below it as the wave rises.
- (void)drawColumnAt:(double)x extent:(double)extent color:(NSColor *)color {
    const double width = 2.5, pitch = 3;
    double mid = NSMidY(self.bounds);
    [color setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - width / 2, mid - width / 2, width, width)] fill];
    for (int row = 1; row <= 3; row++) {
        double amount = fmin(1, extent / pitch - (row - 1));
        if (amount <= 0) break;
        double radius = 0.75 + 0.45 * amount;
        [[color colorWithAlphaComponent:amount] setFill];
        for (int side = -1; side <= 1; side += 2) {
            double y = mid + side * row * pitch;
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - radius, y - radius, 2 * radius, 2 * radius)] fill];
        }
    }
}
@end

static TDHudView *g_view = nil;
static NSPanel *g_panel = nil;
static NSTimer *g_timer = nil;
static uint32_t g_state = HIDDEN;

static void place(NSPanel *panel) {
    NSScreen *screen = NSScreen.mainScreen != nil ? NSScreen.mainScreen : NSScreen.screens.firstObject;
    if (screen == nil) return;
    NSRect left = screen.auxiliaryTopLeftArea;
    NSRect right = screen.auxiliaryTopRightArea;
    g_view->attached = screen.safeAreaInsets.top >= 24 && !NSIsEmptyRect(left) && !NSIsEmptyRect(right) &&
                       NSMinX(right) > NSMaxX(left) && NSWidth(right) >= 42;
    double more = g_view.labelWidth;
    NSRect frame = g_view->attached
        ? NSMakeRect(NSMinX(right) - 14, NSMinY(right), 56 + more, NSHeight(right))
        : NSMakeRect(NSMidX(screen.frame) - 26 - more / 2, NSMaxY(screen.visibleFrame) - 32, 52 + more, 28);
    [panel setFrame:frame display:NO];
}

// A new panel each time: a long-lived one can stay tied to another Space.
static NSPanel *make_panel(void) {
    if (g_view == nil) g_view = [[TDHudView alloc] initWithFrame:NSMakeRect(0, 0, 52, 28)];
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 52, 28)
                                                styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    panel.releasedWhenClosed = NO;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = NO;
    panel.ignoresMouseEvents = YES;
    panel.hidesOnDeactivate = NO;
    panel.allowsToolTipsWhenApplicationIsInactive = YES;
    panel.canHide = NO;
    panel.level = NSStatusWindowLevel + 1;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllApplications |
                               NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorStationary;
    panel.contentView = g_view;
    place(panel);
    return panel;
}

static void fade(NSPanel *panel, double alpha, double seconds, void (^done)(void)) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = seconds;
        panel.animator.alphaValue = alpha;
    } completionHandler:done];
}

static void change_state(uint32_t state) {
    uint32_t previous = g_state;
    g_state = state;
    [g_timer invalidate];
    g_timer = nil;
    td_mac_show_activity(state == RECORDING || state == MEETING ? @"●" : state == FINALIZING ? @"…" : nil);
    if (state == HIDDEN) {
        NSPanel *panel = g_panel;
        g_panel = nil;
        fade(panel, 0, 0.16, ^{ [panel orderOut:nil]; });
        return;
    }
    if (previous == HIDDEN) {
        g_panel = make_panel();
        g_panel.alphaValue = 0;
        [g_panel orderFrontRegardless];
        fade(g_panel, 1, 0.12, nil);
    }
    bool clickable = state == MEETING;
    g_panel.ignoresMouseEvents = !clickable;
    g_view.toolTip = clickable ? @"Open the recording" : nil;
    g_view.accessibilityElement = clickable;
    g_view.accessibilityRole = NSAccessibilityButtonRole;
    g_view.accessibilityLabel = @"Open the recording";
    g_view->reduceMotion = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    if (state == RECORDING || state == MEETING || previous == HIDDEN) g_view->wave = (VoiceWave){ 0 };
    if (state == FINALIZING) {
        // The caller has no levels to report now, so the view animates itself.
        g_timer = [NSTimer timerWithTimeInterval:1.0 / 60
                                         repeats:YES
                                           block:^(NSTimer *timer) {
                                               (void)timer;
                                               [g_view advanceFinalizing:true level:0];
                                           }];
        [NSRunLoop.mainRunLoop addTimer:g_timer forMode:NSRunLoopCommonModes];
    }
}

void td_mac_hud(uint32_t state, float level) {
    if (NSApp == nil || state > MEETING) return;
    @autoreleasepool {
        if (state != g_state) change_state(state);
        if (state == RECORDING || state == MEETING) [g_view advanceFinalizing:false level:level];
    }
}

// The label is only a few letters, such as "EN".
void td_mac_hud_label(const uint8_t *text, size_t len) {
    if (NSApp == nil) return;
    @autoreleasepool {
        if (g_view == nil) g_view = [[TDHudView alloc] initWithFrame:NSMakeRect(0, 0, 52, 28)];
        NSString *label = len == 0 ? nil : td_string(text, len);
        if (label == g_view->label || [label isEqualToString:g_view->label]) return;
        g_view->label = label;
        g_view.needsDisplay = YES;
        if (g_panel != nil) place(g_panel);
    }
}
