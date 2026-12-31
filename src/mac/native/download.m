// Large files from the web straight to disk, through NSURLSession. Only https, also after redirects.
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/mount.h>
#include <unistd.h>
#import "td_mac.h"

@interface TDDownload : NSObject <NSURLSessionDataDelegate>
@property(atomic) bool done;
@property(atomic) uint64_t got; // On disk, with what an earlier try has left.
@property(atomic) uint32_t status;
@property NSURLSession *session;
@property NSString *path;
@property int file;
@property uint64_t limit;
@property uint32_t problem;
@property bool keep; // The file outlives a failure, to go on from there.
@end

static NSMutableDictionary<NSNumber *, TDDownload *> *g_downloads = nil; // Main thread only.
static uint64_t g_next_download = 1;

static uint32_t file_problem(int code) { return code == ENOSPC || code == EDQUOT ? WEB_DISK_FULL : WEB_NO_FILE; }

// Delegate calls come one at a time on the session's own queue; `done` is written last.
@implementation TDDownload
- (void)stop:(NSURLSessionTask *)task problem:(uint32_t)problem {
    if (self.problem == WEB_NONE) self.problem = problem;
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))reply {
    (void)session;
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
    self.status = (uint32_t)status;
    // 200 brings the file from its beginning, whatever is there already.
    if (status == 200 && self.got > 0) {
        if (ftruncate(self.file, 0) != 0 || lseek(self.file, 0, SEEK_SET) != 0) [self stop:task problem:WEB_NO_FILE];
        self.got = 0;
    }
    if (status != 200 && !(status == 206 && self.got > 0)) {
        [self stop:task problem:WEB_FAILED];
    } else if (response.expectedContentLength > 0 && self.got + (uint64_t)response.expectedContentLength > self.limit) {
        [self stop:task problem:WEB_TOO_LARGE];
    }
    reply(self.problem == WEB_NONE ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    (void)session;
    if (self.problem != WEB_NONE) return;
    if (self.got + data.length > self.limit) return [self stop:task problem:WEB_TOO_LARGE];
    [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange range, BOOL *stop) {
        const char *at = bytes;
        size_t left = range.length;
        while (left > 0) {
            ssize_t n = write(self.file, at, left);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) {
                [self stop:task problem:file_problem(errno)];
                *stop = YES;
                return;
            }
            at += n;
            left -= (size_t)n;
            self.got += (uint64_t)n;
        }
    }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))reply {
    (void)session;
    (void)task;
    (void)response;
    reply([request.URL.scheme isEqualToString:@"https"] ? request : nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)task;
    if (error != nil && self.problem == WEB_NONE) self.problem = td_web_problem(error.code);
    if (close(self.file) != 0 && self.problem == WEB_NONE) self.problem = file_problem(errno);
    if (self.problem != WEB_NONE && !self.keep) unlink(self.path.fileSystemRepresentation);
    [session finishTasksAndInvalidate];
    self.done = true;
    td_mac_wake();
}
@end

// `idle_ms` without a byte ends it. `keep` goes on from what is there and leaves it there, `spare` avoids connections
// that cost money. Returns 0 with `problem` set when it cannot start.
uint64_t td_mac_download_start(const uint8_t *url, size_t url_len, const uint8_t *path, size_t path_len, uint64_t limit,
                               uint32_t idle_ms, bool keep, bool spare, uint32_t *problem) {
    @autoreleasepool {
        NSURL *address = [NSURL URLWithString:td_string(url, url_len)];
        if (address == nil || ![address.scheme isEqualToString:@"https"]) {
            *problem = WEB_BAD_ADDRESS;
            return 0;
        }
        TDDownload *job = [[TDDownload alloc] init];
        job.path = td_string(path, path_len);
        job.limit = limit;
        job.keep = keep;
        job.file = open(job.path.fileSystemRepresentation, O_WRONLY | O_CREAT | (keep ? 0 : O_TRUNC) | O_NOFOLLOW | O_CLOEXEC, 0644);
        if (job.file < 0) {
            *problem = file_problem(errno);
            return 0;
        }
        off_t have = lseek(job.file, 0, SEEK_END);
        // As long as it should be, or longer: it was not accepted, so it begins anew.
        if (have > 0 && (uint64_t)have >= limit) have = ftruncate(job.file, 0) == 0 ? lseek(job.file, 0, SEEK_SET) : -1;
        if (have < 0) {
            *problem = file_problem(errno);
            close(job.file);
            return 0;
        }
        job.got = (uint64_t)have;
        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = idle_ms / 1000.0;
        config.URLCache = nil;
        config.HTTPShouldSetCookies = NO;
        config.waitsForConnectivity = NO;
        // The usual ones name the version of macOS and the user's languages.
        config.HTTPAdditionalHeaders = @{ @"User-Agent" : @"BloodFlow", @"Accept-Language" : @"en" };
        config.allowsExpensiveNetworkAccess = !spare;
        config.allowsConstrainedNetworkAccess = !spare;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:address];
        // The bytes as they are: the sum is over the packed file.
        [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
        if (have > 0) [request setValue:[NSString stringWithFormat:@"bytes=%lld-", (long long)have] forHTTPHeaderField:@"Range"];
        job.session = [NSURLSession sessionWithConfiguration:config delegate:job delegateQueue:nil];
        if (g_downloads == nil) g_downloads = [NSMutableDictionary dictionary];
        uint64_t id = g_next_download++;
        g_downloads[@(id)] = job;
        [[job.session dataTaskWithRequest:request] resume];
        return id;
    }
}

// False for one that is unknown. A finished one is forgotten once it was reported.
bool td_mac_download_poll(uint64_t id, uint64_t *got, bool *done, uint32_t *status, uint32_t *problem) {
    TDDownload *job = g_downloads[@(id)];
    if (job == nil) return false;
    *done = job.done;
    *got = job.got;
    *status = job.status;
    *problem = *done ? job.problem : WEB_NONE;
    if (*done) [g_downloads removeObjectForKey:@(id)];
    return true;
}

// The file goes with it, unless it is kept.
void td_mac_download_cancel(uint64_t id) {
    TDDownload *job = g_downloads[@(id)];
    [g_downloads removeObjectForKey:@(id)];
    if (job == nil) return;
    if (job.done && !job.keep) unlink(job.path.fileSystemRepresentation);
    if (!job.done) [job.session invalidateAndCancel];
}

uint64_t td_mac_free_space(const uint8_t *dir, size_t len) {
    @autoreleasepool {
        struct statfs s;
        if (statfs(td_string(dir, len).fileSystemRepresentation, &s) != 0) return 0;
        return (uint64_t)s.f_bavail * s.f_bsize;
    }
}
