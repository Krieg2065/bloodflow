// Replaces the app with a newer one. The new app is unpacked next to the running one and looked at from all sides;
// then the two change places in one step, so there is a whole app at every moment. macOS keeps the permissions, because
// the new app must meet the designated requirement of the running one.
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#import "td_mac.h"

// Keep in step with src/mac/updates.blood.
enum { NEW_FINE, NEW_DAMAGED, NEW_NOT_UNPACKED, NEW_OTHER, NEW_SIGNATURE, NEW_NO_START, NEW_NO_PLACE };
enum { MAY_REPLACE, IS_ELSEWHERE, IS_LOCKED };

static const NSTimeInterval kStartWithin = 90;

static NSURL *g_folder = nil; // Holds the unpacked app. Written before g_ended, read after it.
static NSURL *g_new = nil;
static _Atomic uint32_t g_problem = NEW_FINE;
static _Atomic bool g_ended = false;

uint64_t td_mac_update_system(uint8_t *out, size_t cap) {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *text = [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion];
    return td_copy_out((__bridge CFStringRef)text, out, cap);
}

// macOS runs a downloaded app that was never moved from a read-only copy.
uint32_t td_mac_update_hindrance(void) {
    NSString *app = NSBundle.mainBundle.bundlePath;
    if (!td_in_app_bundle() || [app containsString:@"/AppTranslocation/"]) return IS_ELSEWHERE;
    struct stat s;
    if (lstat(app.fileSystemRepresentation, &s) != 0 || !S_ISDIR(s.st_mode)) return IS_ELSEWHERE;
    const char *folder = app.stringByDeletingLastPathComponent.fileSystemRepresentation;
    if (access(folder, W_OK) != 0) return errno == EROFS ? IS_ELSEWHERE : IS_LOCKED;
    return access(app.fileSystemRepresentation, W_OK) == 0 ? MAY_REPLACE : IS_LOCKED;
}

bool td_mac_update_signed(const uint8_t *text, size_t text_len, const uint8_t *signature, size_t signature_len,
                          const uint8_t *key, size_t key_len) {
    @autoreleasepool {
        NSDictionary *kind = @{
            (__bridge id)kSecAttrKeyType : (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
            (__bridge id)kSecAttrKeyClass : (__bridge id)kSecAttrKeyClassPublic,
        };
        NSData *raw = [NSData dataWithBytes:key length:key_len];
        SecKeyRef public_key = SecKeyCreateWithData((__bridge CFDataRef)raw, (__bridge CFDictionaryRef)kind, NULL);
        if (public_key == NULL) return false;
        NSData *message = [NSData dataWithBytes:text length:text_len];
        NSData *seal = [NSData dataWithBytes:signature length:signature_len];
        bool good = SecKeyVerifySignature(public_key, kSecKeyAlgorithmECDSASignatureMessageRFC4754SHA256,
                                          (__bridge CFDataRef)message, (__bridge CFDataRef)seal, NULL);
        CFRelease(public_key);
        return good;
    }
}

static bool has_digest(NSString *path, uint64_t bytes, NSString *sha256) {
    int file = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (file < 0) return false;
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    static uint8_t piece[1 << 18]; // One preparation at a time.
    uint64_t all = 0;
    ssize_t n;
    while ((n = read(file, piece, sizeof piece)) > 0 || (n < 0 && errno == EINTR)) {
        if (n < 0) continue;
        CC_SHA256_Update(&sum, piece, (CC_LONG)n);
        all += (uint64_t)n;
    }
    close(file);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &sum);
    NSMutableString *hex = [NSMutableString string];
    for (size_t i = 0; i < sizeof digest; i++) [hex appendFormat:@"%02x", digest[i]];
    return n == 0 && all == bytes && [hex isEqualToString:sha256];
}

// The exit status, or -1 when it did not end by itself in time.
static int run(NSString *program, NSArray<NSString *> *arguments, NSTimeInterval within) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:program];
    task.arguments = arguments;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    dispatch_semaphore_t over = dispatch_semaphore_create(0);
    task.terminationHandler = ^(NSTask *t) { (void)t; dispatch_semaphore_signal(over); };
    if (![task launchAndReturnError:nil]) return -1;
    if (dispatch_semaphore_wait(over, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(within * NSEC_PER_SEC))) != 0) {
        kill(task.processIdentifier, SIGKILL);
        return -1;
    }
    return task.terminationReason == NSTaskTerminationReasonExit ? task.terminationStatus : -1;
}

// Signed as a whole and unchanged; and, unless the release says otherwise, by the same signer as this app.
static bool is_well_signed(NSURL *app, bool new_signer) {
    SecStaticCodeRef code = NULL, own_file = NULL;
    SecCodeRef own = NULL;
    SecRequirementRef same = NULL;
    bool good = SecStaticCodeCreateWithPath((__bridge CFURLRef)app, kSecCSDefaultFlags, &code) == errSecSuccess;
    if (good && !new_signer) {
        good = SecCodeCopySelf(kSecCSDefaultFlags, &own) == errSecSuccess &&
               SecCodeCopyStaticCode(own, kSecCSDefaultFlags, &own_file) == errSecSuccess &&
               SecCodeCopyDesignatedRequirement(own_file, kSecCSDefaultFlags, &same) == errSecSuccess;
    }
    if (good) {
        SecCSFlags flags = kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate;
        good = SecStaticCodeCheckValidity(code, flags, same) == errSecSuccess;
    }
    if (same != NULL) CFRelease(same);
    if (own_file != NULL) CFRelease(own_file);
    if (own != NULL) CFRelease(own);
    if (code != NULL) CFRelease(code);
    return good;
}

static bool is_version(NSURL *app, NSString *version) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:[app URLByAppendingPathComponent:@"Contents/Info.plist"]];
    return [info[@"CFBundleIdentifier"] isEqual:NSBundle.mainBundle.bundleIdentifier] &&
           [info[@"CFBundleShortVersionString"] isEqual:version] &&
           [info[@"CFBundleExecutable"] isEqual:NSBundle.mainBundle.infoDictionary[@"CFBundleExecutable"]];
}

static uint32_t look_over(NSString *file, uint64_t bytes, NSString *sha256, NSString *version, bool new_signer) {
    if (!has_digest(file, bytes, sha256)) return NEW_DAMAGED;
    // On the app's own disk, so that changing places is one step.
    g_folder = [NSFileManager.defaultManager URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask
                                          appropriateForURL:NSBundle.mainBundle.bundleURL create:YES error:nil];
    if (g_folder == nil) return NEW_NO_PLACE;
    if (run(@"/usr/bin/ditto", @[ @"-x", @"-k", file, g_folder.path ], 600) != 0) return NEW_NOT_UNPACKED;
    NSURL *app = [g_folder URLByAppendingPathComponent:@"BloodFlow.app" isDirectory:YES];
    struct stat s;
    if (lstat(app.fileSystemRepresentation, &s) != 0 || !S_ISDIR(s.st_mode) || !is_version(app, version)) return NEW_OTHER;
    if (!is_well_signed(app, new_signer)) return NEW_SIGNATURE;
    // It loads on this Mac: 0 or 1 is its answer whether it may type.
    NSString *program = [app URLByAppendingPathComponent:[@"Contents/MacOS/" stringByAppendingString:NSBundle.mainBundle.executablePath.lastPathComponent]].path;
    int answer = run(program, @[ @"--td-preflight" ], kStartWithin);
    if (answer != 0 && answer != 1) return NEW_NO_START;
    g_new = app;
    return NEW_FINE;
}

static void clear_away(void) {
    if (g_folder != nil) [NSFileManager.defaultManager removeItemAtURL:g_folder error:nil];
    g_folder = nil;
    g_new = nil;
}

void td_mac_update_prepare(const uint8_t *file, size_t file_len, uint64_t bytes, const uint8_t *sha256, size_t sha256_len,
                           const uint8_t *version, size_t version_len, bool new_signer) {
    NSString *path = td_string(file, file_len), *digest = td_string(sha256, sha256_len), *wanted = td_string(version, version_len);
    atomic_store(&g_ended, false);
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("app.bloodflow.update", DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL); });
    dispatch_async(queue, ^{
        clear_away();
        uint32_t problem = look_over(path, bytes, digest, wanted, new_signer);
        if (problem != NEW_FINE) clear_away();
        atomic_store(&g_problem, problem);
        atomic_store(&g_ended, true);
        td_mac_wake();
    });
}

bool td_mac_update_prepared(uint32_t *problem) {
    if (!atomic_exchange(&g_ended, false)) return false;
    *problem = atomic_load(&g_problem);
    return true;
}

// Not every disk can swap; there the old app steps aside for a moment and comes back if the new one cannot take over.
static bool change_places(const char *app, const char *new) {
    if (renamex_np(new, app, RENAME_SWAP) == 0) return true;
    if (errno != ENOTSUP && errno != EINVAL) return false;
    NSString *aside = [[NSString stringWithUTF8String:new] stringByAppendingString:@".old"];
    if (rename(app, aside.fileSystemRepresentation) != 0) return false;
    if (rename(new, app) == 0) return true;
    (void)rename(aside.fileSystemRepresentation, app);
    return false;
}

bool td_mac_update_install(bool start, bool window) {
    @autoreleasepool {
        if (g_new == nil || td_mac_update_hindrance() != MAY_REPLACE) return false;
        const char *app = NSBundle.mainBundle.bundlePath.fileSystemRepresentation, *new = g_new.fileSystemRepresentation;
        if (!change_places(app, new)) return false;
        g_new = nil;
        // Without a way to start again this one stays; the new app is then there at the next start.
        if (start && !td_mac_reopen(window)) return false;
        // What is in there now is the old app. This process still has its own files open.
        clear_away();
        return true;
    }
}

uint64_t td_mac_idle_ms(void) {
    double s = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType);
    return s > 0 ? (uint64_t)(s * 1000) : 0;
}
