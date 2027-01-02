// The C boundary between src/mac/*.blood and the Objective-C files in this folder.
//
// Objective-C is used only for what Blood cannot express cleanly: C callbacks that run on system
// threads (event tap, audio queue), blocks, delegates, NSView drawing and CoreFoundation ownership.
// Decisions (hold-key state, text chunks, menu structure, messages) are in Blood, with tests.
//
// Text crosses as UTF-8 pointer + length and is never NUL-terminated. Unless noted, every function
// must be called on the main thread.
#ifndef TD_MAC_H
#define TD_MAC_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Status codes. Keep in step with src/mac/status.blood.
enum {
    TD_OK = 0,
    TD_FAILED = -1,
    TD_NEEDS_PERMISSION = -2,
    TD_MIC_PENDING = -3,
    TD_MIC_DENIED = -4,
    TD_MIC_NO_BUNDLE = -5,
    TD_MIC_STALLED = -6,
    TD_MIC_OVERRUN = -7,
    TD_NOT_OPEN = -8,
    TD_NEEDS_APPROVAL = -9,
    TD_SOUND_NO_BUNDLE = -10,
};

// Raw keyboard event kinds. Keep in step with src/mac/hold_key.blood.
enum {
    TD_RAW_FLAGS = 1,
    TD_RAW_KEY_DOWN = 2,
    TD_RAW_KEY_UP = 3,
    TD_RAW_MOUSE = 4,
    TD_RAW_LOST = 5,
};

// Shell event kinds. Keep in step with src/mac/shell.blood.
enum {
    TD_SHELL_MENU = 1,
    TD_SHELL_OPENING = 2,
    TD_SHELL_QUIT = 3,
    TD_SHELL_REOPEN = 4,
};

// Whether the talk key may be listened for. Keep in step with src/mac/hotkey.blood.
enum {
    TD_ACCESS_FINE = 0,
    TD_ACCESS_MISSING = 1,
    TD_ACCESS_RESTART = 2,
};

// What the focused field is. Keep in step with src/mac/typer.blood.
enum {
    TD_FIELD_PLAIN = 0,
    TD_FIELD_SECURE = 1,
    TD_FIELD_SILENT = 2,
};

// Set in the flags of an event that another program posted, such as remote control. macOS uses no bit this high.
// Same value as POSTED in src/mac/hold_key.blood.
#define TD_POSTED (1ULL << 63)

// Marks events typed by this app, so the listener skips them. Same value as MARKER in src/mac/typer.blood.
#define TD_SYNTHETIC_MARKER 0x5444424C44LL

// permissions.m
bool td_mac_can_control(void);
// The user pressed the button for it: opens the Accessibility list, and with `system` also has macOS show its own
// request, which puts the app on that list. Nothing else in the app may ask.
void td_mac_permission_ask(bool system);
// Call regularly while access is missing. True once shortcuts may be used in this process.
bool td_mac_permission_check(void);
// Access was given, but this process will not see it: the app has to start again.
bool td_mac_permission_restart_due(void);
// Opens the app again once this process has ended; with `window` it opens its window. False when that failed.
bool td_mac_reopen(bool window);
// Whether the user has refused to let the app record the computer's sound; false when undecided or unknown. Any thread.
bool td_mac_sound_refused(void);

// hotkey.m
int32_t td_mac_hotkey_start(uint32_t key_code, bool swallow);
void td_mac_hotkey_stop(void);
// TD_ACCESS_* for the wanted listener. Cheap, for every turn.
uint32_t td_mac_hotkey_access(void);
bool td_mac_hotkey_next(uint32_t *kind, uint32_t *key_code, uint64_t *flags);
bool td_mac_key_is_down(uint32_t key_code);
void td_mac_hotkey_discard(void);

// mic.m
uint32_t td_mac_mic_refresh(void);
bool td_mac_mic_device(uint32_t index, uint8_t *uid, size_t uid_cap, uint64_t *uid_len,
                       uint8_t *name, size_t name_cap, uint64_t *name_len);
int32_t td_mac_mic_open(const uint8_t *uid, size_t uid_len, int64_t *detail);
int32_t td_mac_mic_available(uint64_t *count);
uint64_t td_mac_mic_read(float *out, size_t cap);
void td_mac_mic_close(void);

// sound.m: what other programs play, mono, at the rate of the output device. Opening returns at once and goes on
// elsewhere, because macOS may ask for the permission first; td_mac_sound_available tells when it failed.
int32_t td_mac_sound_open(int64_t *detail);
int32_t td_mac_sound_available(uint64_t *count, uint32_t *rate, int64_t *detail);
uint64_t td_mac_sound_read(float *out, size_t cap);
bool td_mac_sound_is_muted(void);
bool td_mac_sound_is_refused(void);
void td_mac_sound_close(void);

// focus.m
// `unsure` when the front app was too busy to answer in time; what it did not say is 0.
void td_mac_focus(uint64_t *window, uint64_t *control, uint64_t *process, bool *unsure);
// One of TD_FIELD_*.
uint32_t td_mac_field(void);
uint64_t td_mac_window_title(uint8_t *out, size_t cap);
// Host and first part of the path of the web page in front, such as "mail.google.com/mail"; 0 when it is not known.
uint64_t td_mac_web_page(uint8_t *out, size_t cap);
// The front app's bundle id and name; a length of 0 means unknown.
void td_mac_front_app(uint8_t *id, size_t id_cap, uint64_t *id_len, uint8_t *name, size_t name_cap, uint64_t *name_len);
bool td_mac_copy(const uint8_t *text, size_t len);

// shell.m
uint64_t td_mac_program(uint8_t *out, size_t cap);   // Works before start.
uint64_t td_mac_resources(uint8_t *out, size_t cap); // Works before start.
int32_t td_mac_shell_start(void);
void td_mac_shell_stop(void);
bool td_mac_shell_poll(uint32_t wait_ms, uint32_t *kind, uint32_t *id);
// Brings the open window in front of other apps; nothing without one.
void td_mac_shell_raise(void);
// Where the open window's close, minimise and zoom buttons end, from its left edge, and their middle, from its top.
// `end` is 0 in full screen. False without a window.
bool td_mac_window_buttons(float *end, float *middle);
// After a click on the empty title bar: a double click zooms or minimises the window, or does nothing, as the user has
// set it in System Settings.
void td_mac_title_bar_clicked(void);
// Reports TD_SHELL_REOPEN at the next poll. Main thread.
void td_mac_shell_reopen(void);
void td_mac_menu_begin(void);
void td_mac_menu_add(uint32_t id, const uint8_t *label, size_t len, uint32_t depth,
                     bool checked, bool enabled, bool separator);
void td_mac_menu_commit(void);
void td_mac_cue(uint32_t cue);
bool td_mac_claim_single_instance(void);
int32_t td_mac_launch_at_login(bool on, int64_t *detail);
void td_mac_wake(void); // Any thread.
void td_mac_show_locked(bool locked);

// hud.m
void td_mac_hud(uint32_t state, float level);
void td_mac_hud_label(const uint8_t *text, size_t len); // Beside the wave; empty for none.

// dialogs.m
void td_mac_notify(const uint8_t *title, size_t title_len, const uint8_t *body, size_t body_len);
bool td_mac_prompt(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len,
                   const uint8_t *initial, size_t initial_len, uint8_t *out, size_t cap, uint64_t *out_len);
bool td_mac_confirm(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len);

// system.m
bool td_mac_open_file(const uint8_t *title, size_t title_len, const uint8_t *endings, size_t endings_len,
                      uint8_t *out, size_t cap, uint64_t *out_len);
bool td_mac_save_file(const uint8_t *title, size_t title_len, const uint8_t *name, size_t name_len,
                      uint8_t *out, size_t cap, uint64_t *out_len);
bool td_mac_open(const uint8_t *place, size_t len, bool is_folder);
bool td_mac_ask_secret(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len,
                       uint8_t *out, size_t cap, uint64_t *out_len);
int64_t td_mac_vault_read(const uint8_t *name, size_t len, uint8_t *out, size_t cap, int64_t *detail);
bool td_mac_vault_write(const uint8_t *name, size_t len, const uint8_t *secret, size_t secret_len, int64_t *detail);
bool td_mac_vault_remove(const uint8_t *name, size_t len, int64_t *detail);
void td_mac_chords_clear(void);
bool td_mac_chord_add(uint32_t index, uint32_t mods, uint32_t key);
bool td_mac_chord_next(uint32_t *index);
int64_t td_mac_clip_stamp(void);
uint64_t td_mac_clip_text(uint8_t *out, size_t cap);
bool td_mac_clip_keep(void);
void td_mac_clip_put_back(void);
bool td_mac_clip_put(const uint8_t *text, size_t len);
bool td_mac_press(uint32_t ch);

// Problem codes of web.m and download.m. Keep in step with src/mac/system.blood.
enum {
    WEB_NONE, WEB_OFFLINE, WEB_NO_ANSWER, WEB_TIMEOUT, WEB_TOO_LARGE, WEB_CERTIFICATE, WEB_BAD_ADDRESS, WEB_FAILED,
    WEB_DISK_FULL, WEB_NO_FILE,
};

// web.m
uint32_t td_web_problem(NSInteger code); // For an NSURLError code.
uint64_t td_mac_web_start(const uint8_t *url, size_t url_len, bool post, const uint8_t *headers, size_t headers_len,
                          const uint8_t *body, size_t body_len, uint32_t timeout_ms, uint64_t limit);
bool td_mac_web_done(uint64_t id, uint32_t *status, uint32_t *problem, uint64_t *length);
void td_mac_web_take(uint64_t id, uint8_t *out, size_t cap);
void td_mac_web_cancel(uint64_t id);

// helper.m
uint64_t td_mac_helper_start(const uint8_t *program, size_t len, int64_t *detail);
bool td_mac_helper_send(uint64_t id, const uint8_t *line, size_t len);
int64_t td_mac_helper_read(uint64_t id, uint8_t *out, size_t cap);
void td_mac_helper_stop(uint64_t id);

uint64_t td_mac_memory(void);

// download.m
uint64_t td_mac_download_start(const uint8_t *url, size_t url_len, const uint8_t *path, size_t path_len, uint64_t limit,
                               uint32_t idle_ms, bool keep, bool spare, uint32_t *problem);
bool td_mac_download_poll(uint64_t id, uint64_t *got, bool *done, uint32_t *status, uint32_t *problem);
void td_mac_download_cancel(uint64_t id);
uint64_t td_mac_free_space(const uint8_t *dir, size_t len);

// update.m
uint64_t td_mac_update_system(uint8_t *out, size_t cap);
uint32_t td_mac_update_hindrance(void);
bool td_mac_update_signed(const uint8_t *text, size_t text_len, const uint8_t *signature, size_t signature_len,
                          const uint8_t *key, size_t key_len);
void td_mac_update_prepare(const uint8_t *file, size_t file_len, uint64_t bytes, const uint8_t *sha256, size_t sha256_len,
                           const uint8_t *version, size_t version_len, bool new_signer);
bool td_mac_update_prepared(uint32_t *problem);
bool td_mac_update_install(bool start, bool window); // After true the app must quit.
uint64_t td_mac_idle_ms(void);

// Copies UTF-8 into `out` only when it fits; returns the length, or 0 when it does not.
static inline uint64_t td_copy_out(CFStringRef text, uint8_t *out, size_t cap) {
    if (text == NULL) return 0;
    CFRange all = CFRangeMake(0, CFStringGetLength(text));
    CFIndex need = 0;
    CFIndex done = CFStringGetBytes(text, all, kCFStringEncodingUTF8, 0, false, NULL, 0, &need);
    if (done != all.length || need <= 0 || (size_t)need > cap) return 0;
    CFStringGetBytes(text, all, kCFStringEncodingUTF8, 0, false, out, need, NULL);
    return (uint64_t)need;
}

#ifdef __OBJC__
#import <Foundation/Foundation.h>
static inline NSString *td_string(const uint8_t *text, size_t len) {
    if (text == NULL || len == 0) return @"";
    NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
    return s != nil ? s : @"";
}
void td_mac_show_activity(NSString *activity); // shell.m
static inline bool td_in_app_bundle(void) {
    NSBundle *b = NSBundle.mainBundle;
    return b.bundleIdentifier != nil && [b.bundlePath hasSuffix:@".app"];
}
#endif

#endif
