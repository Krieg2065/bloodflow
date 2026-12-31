// Web requests through NSURLSession: the system's TLS, certificates and proxy settings, nothing stored on disk.
#import <Foundation/Foundation.h>
#import "td_mac.h"

@interface TDWebJob : NSObject <NSURLSessionDataDelegate>
@property(atomic) bool done;
@property NSURLSession *session;
@property NSMutableData *body;
@property NSUInteger limit;
@property bool post;
@property uint32_t status;
@property uint32_t problem;
@end

static NSMutableDictionary<NSNumber *, TDWebJob *> *g_jobs = nil; // Main thread only.
static uint64_t g_next_job = 1;

uint32_t td_web_problem(NSInteger code) {
    switch (code) {
        case NSURLErrorNotConnectedToInternet:
        case NSURLErrorNetworkConnectionLost: return WEB_OFFLINE;
        case NSURLErrorCannotFindHost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorCannotConnectToHost: return WEB_NO_ANSWER;
        case NSURLErrorTimedOut: return WEB_TIMEOUT;
        case NSURLErrorServerCertificateHasBadDate:
        case NSURLErrorServerCertificateUntrusted:
        case NSURLErrorServerCertificateHasUnknownRoot:
        case NSURLErrorServerCertificateNotYetValid:
        case NSURLErrorSecureConnectionFailed: return WEB_CERTIFICATE;
        case NSURLErrorBadURL:
        case NSURLErrorUnsupportedURL:
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return WEB_BAD_ADDRESS;
        default: return WEB_FAILED;
    }
}

// Delegate calls come one at a time on the session's own queue; `done` is written last.
@implementation TDWebJob
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
    didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))reply {
    (void)session;
    (void)task;
    if ([response isKindOfClass:NSHTTPURLResponse.class]) self.status = (uint32_t)((NSHTTPURLResponse *)response).statusCode;
    reply(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    (void)session;
    if (self.body.length + data.length > self.limit) {
        self.problem = WEB_TOO_LARGE;
        [task cancel];
        return;
    }
    [self.body appendData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))reply {
    (void)session;
    (void)task;
    (void)response;
    reply(!self.post && [request.URL.scheme isEqualToString:@"https"] ? request : nil);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)task;
    if (error != nil && self.problem == WEB_NONE) self.problem = td_web_problem(error.code);
    [session finishTasksAndInvalidate];
    self.done = true;
    td_mac_wake();
}
@end

// `headers` is "Name: value" lines. Returns 0 for an address the system does not understand.
uint64_t td_mac_web_start(const uint8_t *url, size_t url_len, bool post, const uint8_t *headers, size_t headers_len,
                          const uint8_t *body, size_t body_len, uint32_t timeout_ms, uint64_t limit) {
    @autoreleasepool {
        NSURL *address = [NSURL URLWithString:td_string(url, url_len)];
        if (address == nil) return 0;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:address];
        request.HTTPMethod = post ? @"POST" : @"GET";
        for (NSString *line in [td_string(headers, headers_len) componentsSeparatedByString:@"\n"]) {
            NSRange colon = [line rangeOfString:@": "];
            if (colon.location == NSNotFound) continue;
            [request setValue:[line substringFromIndex:NSMaxRange(colon)]
                forHTTPHeaderField:[line substringToIndex:colon.location]];
        }
        if (post) request.HTTPBody = [NSData dataWithBytes:body length:body_len];

        NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        config.timeoutIntervalForRequest = timeout_ms / 1000.0;
        config.timeoutIntervalForResource = timeout_ms / 1000.0;
        config.URLCache = nil;
        config.HTTPShouldSetCookies = NO;
        config.waitsForConnectivity = NO;
        // The usual ones name the version of macOS and the user's languages.
        config.HTTPAdditionalHeaders = @{ @"User-Agent" : @"BloodFlow", @"Accept-Language" : @"en" };

        TDWebJob *job = [[TDWebJob alloc] init];
        job.body = [NSMutableData data];
        job.limit = (NSUInteger)limit;
        job.post = post;
        job.session = [NSURLSession sessionWithConfiguration:config delegate:job delegateQueue:nil];
        if (g_jobs == nil) g_jobs = [NSMutableDictionary dictionary];
        uint64_t id = g_next_job++;
        g_jobs[@(id)] = job;
        [[job.session dataTaskWithRequest:request] resume];
        return id;
    }
}

// True once it is over; then td_mac_web_take hands over the body and forgets the job.
bool td_mac_web_done(uint64_t id, uint32_t *status, uint32_t *problem, uint64_t *length) {
    TDWebJob *job = g_jobs[@(id)];
    if (job == nil || !job.done) return false;
    *status = job.status;
    *problem = job.problem;
    *length = job.body.length;
    return true;
}

void td_mac_web_take(uint64_t id, uint8_t *out, size_t cap) {
    TDWebJob *job = g_jobs[@(id)];
    if (job == nil) return;
    [job.body getBytes:out length:MIN(cap, job.body.length)];
    [g_jobs removeObjectForKey:@(id)];
}

void td_mac_web_cancel(uint64_t id) {
    TDWebJob *job = g_jobs[@(id)];
    [g_jobs removeObjectForKey:@(id)];
    [job.session invalidateAndCancel];
}
