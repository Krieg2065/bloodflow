// File dialogs, opening addresses, the login keychain, global shortcuts and the borrowed clipboard.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <Security/Security.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <unistd.h>
#import "td_mac.h"

// MARK: File dialogs

static NSModalResponse run_front(NSModalResponse (^run)(void)) {
    NSRunningApplication *previous = NSWorkspace.sharedWorkspace.frontmostApplication;
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse response = run();
    if (previous != nil && previous.processIdentifier != getpid()) [previous activateWithOptions:0];
    td_mac_hotkey_discard();
    return response;
}

bool td_mac_open_file(const uint8_t *title, size_t title_len, const uint8_t *endings, size_t endings_len,
                      uint8_t *out, size_t cap, uint64_t *out_len) {
    *out_len = 0;
    if (NSApp == nil) return false;
    @autoreleasepool {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.message = td_string(title, title_len);
        panel.canChooseDirectories = NO;
        panel.allowsMultipleSelection = NO;
        NSMutableArray<UTType *> *types = [NSMutableArray array];
        for (NSString *ending in [td_string(endings, endings_len) componentsSeparatedByString:@","]) {
            UTType *type = ending.length > 0 ? [UTType typeWithFilenameExtension:ending] : nil;
            if (type != nil) [types addObject:type];
        }
        if (types.count > 0) panel.allowedContentTypes = types;
        if (run_front(^{ return [panel runModal]; }) != NSModalResponseOK) return false;
        *out_len = td_copy_out((__bridge CFStringRef)panel.URL.path, out, cap);
        return *out_len > 0;
    }
}

bool td_mac_save_file(const uint8_t *title, size_t title_len, const uint8_t *name, size_t name_len,
                      uint8_t *out, size_t cap, uint64_t *out_len) {
    *out_len = 0;
    if (NSApp == nil) return false;
    @autoreleasepool {
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.message = td_string(title, title_len);
        panel.nameFieldStringValue = td_string(name, name_len);
        if (run_front(^{ return [panel runModal]; }) != NSModalResponseOK) return false;
        *out_len = td_copy_out((__bridge CFStringRef)panel.URL.path, out, cap);
        return *out_len > 0;
    }
}

bool td_mac_open(const uint8_t *place, size_t len, bool is_folder) {
    @autoreleasepool {
        NSString *text = td_string(place, len);
        NSURL *url = is_folder ? [NSURL fileURLWithPath:text isDirectory:YES] : [NSURL URLWithString:text];
        return url != nil && [NSWorkspace.sharedWorkspace openURL:url];
    }
}

bool td_mac_ask_secret(const uint8_t *title, size_t title_len, const uint8_t *message, size_t message_len,
                       uint8_t *out, size_t cap, uint64_t *out_len) {
    *out_len = 0;
    if (NSApp == nil) return false;
    @autoreleasepool {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = td_string(title, title_len);
        alert.informativeText = td_string(message, message_len);
        NSSecureTextField *field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
        [field setAccessibilityLabel:td_string(title, title_len)];
        alert.accessoryView = field;
        [alert addButtonWithTitle:@"Save"];
        [alert addButtonWithTitle:@"Cancel"];
        [alert layout];
        alert.window.initialFirstResponder = field;
        if (run_front(^{ return [alert runModal]; }) != NSAlertFirstButtonReturn) return false;
        *out_len = td_copy_out((__bridge CFStringRef)field.stringValue, out, cap);
        return *out_len > 0;
    }
}

// MARK: Keychain

static NSMutableDictionary *vault_query(const uint8_t *name, size_t len) {
    return [@{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : @"BloodFlow",
        (__bridge id)kSecAttrAccount : td_string(name, len),
    } mutableCopy];
}

// Length of the secret, 0 when there is none, -1 with `detail` on failure.
int64_t td_mac_vault_read(const uint8_t *name, size_t len, uint8_t *out, size_t cap, int64_t *detail) {
    @autoreleasepool {
        *detail = 0;
        NSMutableDictionary *query = vault_query(name, len);
        query[(__bridge id)kSecReturnData] = @YES;
        CFTypeRef found = NULL;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
        if (status == errSecItemNotFound) return 0;
        NSData *data = CFBridgingRelease(found);
        if (status != errSecSuccess || data.length > cap) {
            *detail = status;
            return -1;
        }
        [data getBytes:out length:data.length];
        return (int64_t)data.length;
    }
}

bool td_mac_vault_write(const uint8_t *name, size_t len, const uint8_t *secret, size_t secret_len, int64_t *detail) {
    @autoreleasepool {
        NSMutableDictionary *query = vault_query(name, len);
        NSDictionary *change = @{ (__bridge id)kSecValueData : [NSData dataWithBytes:secret length:secret_len] };
        OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)change);
        if (status == errSecItemNotFound) {
            [query addEntriesFromDictionary:change];
            query[(__bridge id)kSecAttrLabel] = @"BloodFlow AI key";
            status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
        }
        *detail = status;
        return status == errSecSuccess;
    }
}

bool td_mac_vault_remove(const uint8_t *name, size_t len, int64_t *detail) {
    @autoreleasepool {
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)vault_query(name, len));
        *detail = status;
        return status == errSecSuccess || status == errSecItemNotFound;
    }
}

// MARK: Shortcuts

enum { CHORDS = 32 };
static EventHotKeyRef g_chords[CHORDS];
static uint32_t g_pressed[CHORDS];
static size_t g_pressed_count = 0;
static const OSType kChordSignature = 'BFlw';

static OSStatus on_chord(EventHandlerCallRef next, EventRef event, void *context) {
    (void)next;
    (void)context;
    EventHotKeyID id;
    OSStatus status = GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id);
    if (status != noErr || id.signature != kChordSignature) return eventNotHandledErr;
    if (g_pressed_count < CHORDS) g_pressed[g_pressed_count++] = id.id;
    td_mac_wake();
    return noErr;
}

// The key that types `ch` with the Carbon modifiers `mods` on the current layout, or -1.
static int32_t key_with(UniChar ch, UInt32 mods) {
    TISInputSourceRef source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
    if (source == NULL) return -1;
    int32_t found = -1;
    CFDataRef data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
    if (data != NULL) {
        const UCKeyboardLayout *layout = (const UCKeyboardLayout *)CFDataGetBytePtr(data);
        for (uint16_t code = 0; code < 0x40 && found < 0; code++) {
            UInt32 dead = 0;
            UniChar typed[4];
            UniCharCount count = 0;
            OSStatus status = UCKeyTranslate(layout, code, kUCKeyActionDown, (mods >> 8) & 0xFF, LMGetKbdType(),
                                             kUCKeyTranslateNoDeadKeysMask, &dead, 4, &count, typed);
            if (status == noErr && count == 1 && typed[0] == ch) found = code;
        }
    }
    CFRelease(source);
    return found;
}

static int32_t key_for(UniChar ch) { return key_with(ch, 0); }

// `key` as in Chord: an upper-case letter or digit, or 0x100 + n for Fn.
static int32_t code_for(uint32_t key) {
    static const uint16_t kFunctionKeys[] = { 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111 };
    static const uint16_t kDigits[] = { 29, 18, 19, 20, 21, 23, 22, 26, 28, 25 };
    if (key > 0x100 && key <= 0x10C) return kFunctionKeys[key - 0x101];
    // The digit row by place: French keyboards need Shift to type digits.
    if (key >= '0' && key <= '9') return kDigits[key - '0'];
    if (key >= 'A' && key <= 'Z') return key_for((UniChar)(key + 32));
    return -1;
}

void td_mac_chords_clear(void) {
    for (size_t i = 0; i < CHORDS; i++) {
        if (g_chords[i] != NULL) UnregisterEventHotKey(g_chords[i]);
        g_chords[i] = NULL;
    }
    g_pressed_count = 0;
}

bool td_mac_chord_add(uint32_t index, uint32_t mods, uint32_t key) {
    static bool installed = false;
    if (index >= CHORDS || g_chords[index] != NULL) return false;
    if (!installed) {
        EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
        installed = InstallEventHandler(GetEventDispatcherTarget(), on_chord, 1, &pressed, NULL, NULL) == noErr;
        if (!installed) return false;
    }
    int32_t code = code_for(key);
    if (code < 0) return false;
    uint32_t carbon = (mods & 1 ? controlKey : 0) | (mods & 2 ? optionKey : 0) | (mods & 4 ? shiftKey : 0) |
                      (mods & 8 ? cmdKey : 0);
    EventHotKeyID id = { kChordSignature, index };
    return RegisterEventHotKey((UInt32)code, carbon, id, GetEventDispatcherTarget(), 0, &g_chords[index]) == noErr;
}

bool td_mac_chord_next(uint32_t *index) {
    if (g_pressed_count == 0) return false;
    *index = g_pressed[0];
    g_pressed_count--;
    memmove(g_pressed, g_pressed + 1, g_pressed_count * sizeof g_pressed[0]);
    return true;
}

// MARK: Clipboard

static NSArray<NSPasteboardItem *> *g_kept = nil;
static const NSUInteger kMaxKept = 64 * 1024 * 1024;

int64_t td_mac_clip_stamp(void) { return NSPasteboard.generalPasteboard.changeCount; }

// Length, or 0 when there is no text or it is longer than `cap`.
uint64_t td_mac_clip_text(uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
        return text != nil ? td_copy_out((__bridge CFStringRef)text, out, cap) : 0;
    }
}

bool td_mac_clip_keep(void) {
    @autoreleasepool {
        NSMutableArray<NSPasteboardItem *> *kept = [NSMutableArray array];
        NSUInteger total = 0;
        for (NSPasteboardItem *item in NSPasteboard.generalPasteboard.pasteboardItems) {
            NSPasteboardItem *copy = [[NSPasteboardItem alloc] init];
            bool any = item.types.count == 0;
            for (NSPasteboardType type in item.types) {
                NSData *data = [item dataForType:type];
                if (data == nil) continue;
                any = true;
                total += data.length;
                if (total > kMaxKept) return false;
                [copy setData:data forType:type];
            }
            // Nothing of it can be copied: borrowing the clipboard would lose it.
            if (!any) return false;
            [kept addObject:copy];
        }
        g_kept = kept;
        return true;
    }
}

void td_mac_clip_put_back(void) {
    @autoreleasepool {
        if (g_kept == nil) return;
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        [board clearContents];
        if (g_kept.count > 0) [board writeObjects:g_kept];
        g_kept = nil;
    }
}

bool td_mac_clip_put(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
        [item setString:td_string(text, len) forType:NSPasteboardTypeString];
        // The agreed marks that keep clipboard managers from storing it: nspasteboard.org.
        [item setData:NSData.data forType:@"org.nspasteboard.TransientType"];
        [item setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        [board clearContents];
        return [board writeObjects:@[ item ]];
    }
}

// Command and the key that types `ch`. The flags are set outright, so a held Option does not count.
bool td_mac_press(uint32_t ch) {
    if (!td_mac_can_control()) return false;
    // "Dvorak - QWERTY ⌘" moves the letters while Command is held.
    int32_t code = key_with((UniChar)ch, cmdKey);
    if (code < 0) code = key_for((UniChar)ch);
    if (code < 0) return false;
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
    if (source == NULL) return false;
    bool done = true;
    for (int down = 1; down >= 0; down--) {
        CGEventRef event = CGEventCreateKeyboardEvent(source, (CGKeyCode)code, down == 1);
        if (event == NULL) {
            done = false;
            break;
        }
        CGEventSetFlags(event, kCGEventFlagMaskCommand);
        CGEventSetIntegerValueField(event, kCGEventSourceUserData, TD_SYNTHETIC_MARKER);
        CGEventPost(kCGHIDEventTap, event);
        CFRelease(event);
    }
    CFRelease(source);
    return done;
}
