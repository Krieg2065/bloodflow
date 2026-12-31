// Our own small programs beside the app: pipes to their input and output that never block the main thread.
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#import "td_mac.h"

enum { MOST_WAITING = 4 << 20 };

@interface TDHelper : NSObject
@property pid_t pid;
@property int input;
@property int output;
@property NSMutableData *unread;  // From the program, not yet a whole line.
@property NSMutableData *unsent;  // To the program, when its pipe is full.
@end
@implementation TDHelper
@end

static NSMutableDictionary<NSNumber *, TDHelper *> *g_helpers = nil; // Main thread only.
static uint64_t g_next_helper = 1;

static void close_input(TDHelper *h) {
    if (h.input >= 0) close(h.input);
    h.input = -1;
}

static void close_output(TDHelper *h) {
    if (h.output >= 0) close(h.output);
    h.output = -1;
}

// Waits for the end elsewhere, so that no zombie is left.
static void reap(TDHelper *h) {
    pid_t pid = h.pid;
    if (pid <= 0) return;
    h.pid = 0;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int status;
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    });
}

static bool pipe_with_quiet_end(int ends[2], int ours) {
    if (pipe(ends) != 0) return false;
    fcntl(ends[ours], F_SETFL, O_NONBLOCK);
    return true;
}

// Returns 0 and the reason in `detail` when it did not start.
uint64_t td_mac_helper_start(const uint8_t *program, size_t len, int64_t *detail) {
    @autoreleasepool {
        NSString *path = td_string(program, len);
        int in[2], out[2];
        if (!pipe_with_quiet_end(in, 1)) {
            *detail = errno;
            return 0;
        }
        if (!pipe_with_quiet_end(out, 0)) {
            *detail = errno;
            close(in[0]);
            close(in[1]);
            return 0;
        }
        // Writing to a program that has died must not end this one.
        fcntl(in[1], F_SETNOSIGPIPE, 1);
        posix_spawn_file_actions_t files;
        posix_spawn_file_actions_init(&files);
        posix_spawn_file_actions_adddup2(&files, in[0], 0);
        posix_spawn_file_actions_adddup2(&files, out[1], 1);
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0);
        posix_spawnattr_t how;
        posix_spawnattr_init(&how);
        sigset_t none;
        sigemptyset(&none);
        posix_spawnattr_setsigmask(&how, &none);
        posix_spawnattr_setflags(&how, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK);
        char *const args[] = {(char *)path.fileSystemRepresentation, NULL};
        // Graphics code is cached under the user's own folders, which it finds through these.
        NSString *home = [@"HOME=" stringByAppendingString:NSHomeDirectory()];
        NSString *temp = [@"TMPDIR=" stringByAppendingString:NSTemporaryDirectory()];
        char *const env[] = {(char *)home.UTF8String, (char *)temp.UTF8String, NULL};
        pid_t pid = 0;
        int failed = posix_spawn(&pid, args[0], &files, &how, args, env);
        posix_spawn_file_actions_destroy(&files);
        posix_spawnattr_destroy(&how);
        close(in[0]);
        close(out[1]);
        if (failed != 0) {
            *detail = failed;
            close(in[1]);
            close(out[0]);
            return 0;
        }
        TDHelper *h = [[TDHelper alloc] init];
        h.pid = pid;
        h.input = in[1];
        h.output = out[0];
        h.unread = [NSMutableData data];
        h.unsent = [NSMutableData data];
        if (g_helpers == nil) g_helpers = [NSMutableDictionary dictionary];
        uint64_t id = g_next_helper++;
        g_helpers[@(id)] = h;
        return id;
    }
}

static void push_unsent(TDHelper *h) {
    while (h.input >= 0 && h.unsent.length > 0) {
        ssize_t n = write(h.input, h.unsent.bytes, h.unsent.length);
        if (n > 0) [h.unsent replaceBytesInRange:NSMakeRange(0, (NSUInteger)n) withBytes:NULL length:0];
        else if (n < 0 && errno == EINTR) continue;
        else if (n < 0 && errno == EAGAIN) return;
        else close_input(h);
    }
}

bool td_mac_helper_send(uint64_t id, const uint8_t *line, size_t len) {
    TDHelper *h = g_helpers[@(id)];
    if (h == nil || h.input < 0 || h.unsent.length > MOST_WAITING) return false;
    [h.unsent appendBytes:line length:len];
    [h.unsent appendBytes:"\n" length:1];
    push_unsent(h);
    return h.input >= 0;
}

static void pull_unread(TDHelper *h) {
    uint8_t piece[16384];
    while (h.output >= 0 && h.unread.length <= MOST_WAITING) {
        ssize_t n = read(h.output, piece, sizeof piece);
        if (n > 0) [h.unread appendBytes:piece length:(NSUInteger)n];
        else if (n < 0 && errno == EINTR) continue;
        else if (n < 0 && errno == EAGAIN) return;
        else {
            close_output(h);
            close_input(h);
            reap(h);
        }
    }
}

// The next line without its end. -1: none yet. -2: none ever again; the helper is forgotten then.
// A line that does not fit is dropped and counts as none.
int64_t td_mac_helper_read(uint64_t id, uint8_t *out, size_t cap) {
    TDHelper *h = g_helpers[@(id)];
    if (h == nil) return -2;
    push_unsent(h);
    pull_unread(h);
    const uint8_t *all = h.unread.bytes;
    const uint8_t *end = h.unread.length == 0 ? NULL : memchr(all, '\n', h.unread.length);
    if (end == NULL) {
        if (h.output >= 0) return -1;
        [g_helpers removeObjectForKey:@(id)];
        return -2;
    }
    size_t len = (size_t)(end - all);
    bool fits = len <= cap;
    if (fits) memcpy(out, all, len);
    [h.unread replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:NULL length:0];
    return fits ? (int64_t)len : -1;
}

void td_mac_helper_stop(uint64_t id) {
    TDHelper *h = g_helpers[@(id)];
    if (h == nil) return;
    [g_helpers removeObjectForKey:@(id)];
    close_input(h);
    close_output(h);
    if (h.pid > 0) kill(h.pid, SIGKILL);
    reap(h);
}

uint64_t td_mac_memory(void) { return NSProcessInfo.processInfo.physicalMemory; }
