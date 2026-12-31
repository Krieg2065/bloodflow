// Plays WAV files in Core Audio's place, so that src/mac/native/mic.m and sound.m run for real without a permission,
// a microphone or a loudspeaker. Only built by tests/mac/run.sh meeting.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import "../../src/mac/native/td_mac.h"

static double g_speed = 1;
static double g_rate = 48000;      // Of the loudspeaker.
static _Atomic int g_mic_on = 0;
static _Atomic int g_tap_on = 0;

typedef struct { float *samples; size_t frames; size_t at; int channels; } Tape;
static Tape g_mic, g_far;

// A converter of Apple's own brings the file to the wanted format, as AudioQueue does with a device.
static Tape load(NSString *path, double rate, int channels) {
    Tape t = { .channels = channels };
    ExtAudioFileRef file = NULL;
    if (path.length == 0 || ExtAudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], &file) != noErr) return t;
    UInt32 frame = (UInt32)(sizeof(float) * (size_t)channels);
    AudioStreamBasicDescription want = { rate, kAudioFormatLinearPCM, kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked, frame, 1, frame, (UInt32)channels, 32, 0 };
    ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(want), &want);
    size_t room = (size_t)rate * 120;
    t.samples = calloc(room * (size_t)channels, sizeof(float));
    for (;;) {
        UInt32 n = 4096;
        if (t.frames + n > room) break;
        AudioBufferList list = { 1, { { (UInt32)channels, n * frame, t.samples + t.frames * (size_t)channels } } };
        if (ExtAudioFileRead(file, &n, &list) != noErr || n == 0) break;
        t.frames += n;
    }
    ExtAudioFileDispose(file);
    return t;
}

// The next `n` frames, silence after the end.
static void next(Tape *t, float *out, size_t n) {
    memset(out, 0, n * (size_t)t->channels * sizeof(float));
    size_t have = t->frames - t->at < n ? t->frames - t->at : n;
    if (have > 0) memcpy(out, t->samples + t->at * (size_t)t->channels, have * (size_t)t->channels * sizeof(float));
    t->at += have;
}

void td_play(const uint8_t *mic, size_t mic_len, const uint8_t *far, size_t far_len, double rate, double speed) {
    free(g_mic.samples);
    free(g_far.samples);
    g_speed = speed;
    g_rate = rate;
    g_mic = load(td_string(mic, mic_len), 16000, 1);
    g_far = load(td_string(far, far_len), rate, 2);
}
bool td_played(void) { return g_mic.at >= g_mic.frames && g_far.at >= g_far.frames; }

// Calls `turn` for every `frames` at `rate` until `on` is another number.
static void every(size_t frames, double rate, _Atomic int *on, void (^turn)(void)) {
    int run = *on;
    [NSThread detachNewThreadWithBlock:^{
        uint64_t due = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        while (*on == run) {
            @autoreleasepool { turn(); }
            due += (uint64_t)((double)frames / rate / g_speed * 1e9);
            uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (due > now) usleep((useconds_t)((due - now) / 1000));
        }
    }];
}

// MARK: Permission: given

@interface NSBundle (Played)
- (id)played_objectForInfoDictionaryKey:(NSString *)key;
@end
@implementation NSBundle (Played)
- (id)played_objectForInfoDictionaryKey:(NSString *)key {
    return [key hasSuffix:@"UsageDescription"] ? @"Test" : [self played_objectForInfoDictionaryKey:key];
}
@end
@interface AVCaptureDevice (Played)
@end
@implementation AVCaptureDevice (Played)
+ (AVAuthorizationStatus)played_authorizationStatusForMediaType:(AVMediaType)type {
    (void)type;
    return AVAuthorizationStatusAuthorized;
}
@end
__attribute__((constructor)) static void allow(void) {
    method_exchangeImplementations(class_getInstanceMethod(NSBundle.class, @selector(objectForInfoDictionaryKey:)),
                                   class_getInstanceMethod(NSBundle.class, @selector(played_objectForInfoDictionaryKey:)));
    method_exchangeImplementations(class_getClassMethod(AVCaptureDevice.class, @selector(authorizationStatusForMediaType:)),
                                   class_getClassMethod(AVCaptureDevice.class, @selector(played_authorizationStatusForMediaType:)));
}

// MARK: Microphone

static AudioQueueInputCallback g_heard = NULL;
OSStatus AudioQueueNewInput(const AudioStreamBasicDescription *f, AudioQueueInputCallback heard, void *context, CFRunLoopRef loop, CFStringRef mode, UInt32 flags, AudioQueueRef *queue) {
    (void)f; (void)context; (void)loop; (void)mode; (void)flags;
    g_heard = heard;
    *queue = (AudioQueueRef)(void *)&g_heard;
    return noErr;
}
OSStatus AudioQueueSetProperty(AudioQueueRef q, AudioQueuePropertyID id, const void *data, UInt32 size) { (void)q; (void)id; (void)data; (void)size; return noErr; }
OSStatus AudioQueueAllocateBuffer(AudioQueueRef q, UInt32 size, AudioQueueBufferRef *buffer) { (void)q; (void)size; *buffer = NULL; return noErr; }
OSStatus AudioQueueEnqueueBuffer(AudioQueueRef q, AudioQueueBufferRef b, UInt32 n, const AudioStreamPacketDescription *d) { (void)q; (void)b; (void)n; (void)d; return noErr; }
OSStatus AudioQueueStart(AudioQueueRef q, const AudioTimeStamp *at) {
    (void)at;
    every(320, 16000, &g_mic_on, ^{
        float samples[320];
        next(&g_mic, samples, 320);
        AudioQueueBuffer b = { .mAudioDataBytesCapacity = sizeof(samples), .mAudioData = samples, .mAudioDataByteSize = sizeof(samples) };
        g_heard(NULL, q, &b, &(AudioTimeStamp){ 0 }, 0, NULL);
    });
    return noErr;
}
OSStatus AudioQueueStop(AudioQueueRef q, Boolean now) { (void)q; (void)now; g_mic_on++; return noErr; }
OSStatus AudioQueueDispose(AudioQueueRef q, Boolean now) { (void)q; (void)now; return noErr; }

// MARK: Computer sound, stereo

static AudioDeviceIOBlock g_block = nil;
static dispatch_queue_t g_block_queue = nil;
OSStatus AudioHardwareCreateProcessTap(CATapDescription *about, AudioObjectID *tap) { (void)about; *tap = 100; return noErr; }
OSStatus AudioHardwareDestroyProcessTap(AudioObjectID tap) { (void)tap; return noErr; }
OSStatus AudioHardwareCreateAggregateDevice(CFDictionaryRef plan, AudioObjectID *device) { (void)plan; *device = 200; return noErr; }
OSStatus AudioHardwareDestroyAggregateDevice(AudioObjectID device) { (void)device; return noErr; }
OSStatus AudioDeviceCreateIOProcIDWithBlock(AudioDeviceIOProcID *id, AudioObjectID device, dispatch_queue_t queue, AudioDeviceIOBlock block) {
    (void)device;
    g_block = block;
    g_block_queue = queue;
    *id = (AudioDeviceIOProcID)(void *)1;
    return noErr;
}
OSStatus AudioDeviceDestroyIOProcID(AudioObjectID device, AudioDeviceIOProcID id) { (void)device; (void)id; return noErr; }
OSStatus AudioDeviceStart(AudioObjectID device, AudioDeviceIOProcID id) {
    (void)device; (void)id;
    AudioDeviceIOBlock block = g_block;
    dispatch_queue_t queue = g_block_queue;
    every(512, g_rate, &g_tap_on, ^{
        dispatch_sync(queue, ^{
            float samples[1024];
            next(&g_far, samples, 512);
            AudioTimeStamp at = { 0 };
            AudioBufferList list = { 1, { { 2, sizeof(samples), samples } } }, none = { 0 };
            block(&at, &list, &at, &none, &at);
        });
    });
    return noErr;
}
OSStatus AudioDeviceStop(AudioObjectID device, AudioDeviceIOProcID id) { (void)device; (void)id; g_tap_on++; return noErr; }
OSStatus AudioObjectGetPropertyDataSize(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *size) {
    (void)o; (void)a; (void)qs; (void)q;
    *size = 0;
    return noErr;
}
OSStatus AudioObjectGetPropertyData(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *size, void *out) {
    (void)o; (void)qs; (void)q; (void)size;
    switch (a->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice: *(AudioObjectID *)out = 7; return noErr;
        case kAudioDevicePropertyDeviceUID: *(CFStringRef *)out = CFStringCreateWithCString(NULL, "speaker", kCFStringEncodingUTF8); return noErr;
        case kAudioDevicePropertyNominalSampleRate: *(Float64 *)out = g_rate; return noErr;
        default: return kAudioHardwareUnknownPropertyError;
    }
}
