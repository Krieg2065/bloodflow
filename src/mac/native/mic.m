// Microphone capture with an AudioQueue, which converts any device to 16 kHz mono float itself and
// calls back on its own thread. Device choice follows BloodFlow's Microphones.swift: the default
// input, unless it is Bluetooth and there is a built-in microphone (a headset's call mode hurts
// recognition).
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>
#import "td_mac.h"

enum {
    SAMPLE_RATE = 16000,
    BUFFER_FRAMES = SAMPLE_RATE / 50, // 20 ms
    BUFFERS = 8,
    MAX_SAMPLES = SAMPLE_RATE * 300,  // Five minutes without a read: nobody is listening.
};
static const uint64_t kFirstBufferNs = 4ull * NSEC_PER_SEC; // Bluetooth is slow to start.
static const uint64_t kNextBufferNs = 3ull * NSEC_PER_SEC / 2;

static AudioQueueRef g_queue = NULL; // Main thread.
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static float *g_samples = NULL;
static size_t g_count = 0;
static size_t g_capacity = 0;
static bool g_overrun = false;
static uint64_t g_deadline = 0;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// MARK: Devices

static AudioObjectPropertyAddress address(AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    return (AudioObjectPropertyAddress){ selector, scope, kAudioObjectPropertyElementMain };
}

static bool has_input(AudioDeviceID device) {
    AudioObjectPropertyAddress a = address(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(device, &a, 0, NULL, &size) != noErr || size < sizeof(UInt32)) return false;
    AudioBufferList *list = calloc(1, size);
    if (list == NULL) return false;
    UInt32 channels = 0;
    if (AudioObjectGetPropertyData(device, &a, 0, NULL, &size, list) == noErr) {
        for (UInt32 i = 0; i < list->mNumberBuffers; i++) channels += list->mBuffers[i].mNumberChannels;
    }
    free(list);
    return channels > 0;
}

static NSString *text_property(AudioDeviceID device, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress a = address(selector, kAudioObjectPropertyScopeGlobal);
    CFStringRef value = NULL; // The caller owns the returned string.
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(device, &a, 0, NULL, &size, &value) != noErr) return nil;
    return CFBridgingRelease(value);
}

static UInt32 transport(AudioDeviceID device) {
    AudioObjectPropertyAddress a = address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal);
    UInt32 value = 0;
    UInt32 size = sizeof(value);
    return AudioObjectGetPropertyData(device, &a, 0, NULL, &size, &value) == noErr ? value : 0;
}

static AudioDeviceID default_input(void) {
    AudioObjectPropertyAddress a = address(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal);
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &device) != noErr) {
        return kAudioObjectUnknown;
    }
    return device;
}

@interface TDInput : NSObject
@property(nonatomic) AudioDeviceID device;
@property(nonatomic, copy) NSString *uid;
@property(nonatomic, copy) NSString *name;
@end
@implementation TDInput
@end

static NSArray<TDInput *> *input_devices(void) {
    NSMutableArray<TDInput *> *found = [NSMutableArray array];
    AudioObjectPropertyAddress a = address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr || size == 0) return found;
    AudioDeviceID *ids = calloc(1, size);
    if (ids == NULL) return found;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, ids) == noErr) {
        for (size_t i = 0; i < size / sizeof(AudioDeviceID); i++) {
            if (!has_input(ids[i])) continue;
            NSString *uid = text_property(ids[i], kAudioDevicePropertyDeviceUID);
            if (uid.length == 0) continue;
            NSString *name = text_property(ids[i], kAudioObjectPropertyName);
            TDInput *input = [[TDInput alloc] init];
            input.device = ids[i];
            input.uid = uid;
            input.name = name.length > 0 ? name : @"Microphone";
            [found addObject:input];
        }
    }
    free(ids);
    return found;
}

static NSArray<TDInput *> *g_listed = nil;

uint32_t td_mac_mic_refresh(void) {
    @autoreleasepool {
        g_listed = input_devices();
        return (uint32_t)g_listed.count;
    }
}

bool td_mac_mic_device(uint32_t index, uint8_t *uid, size_t uid_cap, uint64_t *uid_len,
                       uint8_t *name, size_t name_cap, uint64_t *name_len) {
    @autoreleasepool {
        if (index >= g_listed.count) return false;
        TDInput *input = g_listed[index];
        *uid_len = td_copy_out((__bridge CFStringRef)input.uid, uid, uid_cap);
        *name_len = td_copy_out((__bridge CFStringRef)input.name, name, name_cap);
        return *uid_len > 0;
    }
}

// nil means "leave the queue on the system default".
static NSString *device_to_use(NSString *wanted) {
    NSArray<TDInput *> *inputs = input_devices();
    for (TDInput *input in inputs) {
        if (wanted.length > 0 && [input.uid isEqualToString:wanted]) return input.uid;
    }
    UInt32 kind = transport(default_input());
    if (kind != kAudioDeviceTransportTypeBluetooth && kind != kAudioDeviceTransportTypeBluetoothLE) return nil;
    for (TDInput *input in inputs) {
        if (transport(input.device) == kAudioDeviceTransportTypeBuiltIn) return input.uid;
    }
    return nil;
}

// MARK: Permission

static bool can_ask(void) {
    // macOS ends a process that asks for the microphone without this text in its Info.plist.
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"] != nil;
}

// macOS shows this once. It is asked when the first dictation or meeting wants the microphone, never at start.
static void request_permission(void) {
    if (!can_ask()) return;
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusNotDetermined) return;
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                             completionHandler:^(BOOL granted) {
                                 (void)granted;
                             }];
}

static int32_t permission_status(void) {
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusAuthorized:
            return TD_OK;
        case AVAuthorizationStatusNotDetermined:
            if (!can_ask()) return TD_MIC_NO_BUNDLE;
            request_permission();
            return TD_MIC_PENDING;
        default:
            return TD_MIC_DENIED;
    }
}

// MARK: Capture

static void append_locked(const float *samples, size_t n) {
    if (g_count + n > MAX_SAMPLES) {
        g_overrun = true;
        return;
    }
    if (g_count + n > g_capacity) {
        size_t capacity = g_capacity == 0 ? SAMPLE_RATE : g_capacity * 2;
        while (capacity < g_count + n) capacity *= 2;
        float *grown = realloc(g_samples, capacity * sizeof(float));
        if (grown == NULL) {
            g_overrun = true;
            return;
        }
        g_samples = grown;
        g_capacity = capacity;
    }
    memcpy(g_samples + g_count, samples, n * sizeof(float));
    g_count += n;
}

// Runs on the queue's thread. AudioQueueDispose(.., true) waits for it, so the main thread must never
// hold g_lock while it disposes.
static void on_audio(void *context, AudioQueueRef queue, AudioQueueBufferRef buffer, const AudioTimeStamp *time,
                     UInt32 packets, const AudioStreamPacketDescription *descriptions) {
    (void)context;
    (void)time;
    (void)packets;
    (void)descriptions;
    pthread_mutex_lock(&g_lock);
    append_locked(buffer->mAudioData, buffer->mAudioDataByteSize / sizeof(float));
    g_deadline = now_ns() + kNextBufferNs;
    pthread_mutex_unlock(&g_lock);
    // Fails harmlessly while the queue is stopping.
    (void)AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
}

static OSStatus start_queue(NSString *uid) {
    const AudioStreamBasicDescription format = {
        .mSampleRate = SAMPLE_RATE,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
        .mBytesPerPacket = sizeof(float),
        .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(float),
        .mChannelsPerFrame = 1,
        .mBitsPerChannel = 8 * sizeof(float),
    };
    OSStatus status = AudioQueueNewInput(&format, on_audio, NULL, NULL, NULL, 0, &g_queue);
    if (status != noErr) {
        g_queue = NULL;
        return status;
    }
    if (uid != nil) {
        CFStringRef device = (__bridge CFStringRef)uid;
        status = AudioQueueSetProperty(g_queue, kAudioQueueProperty_CurrentDevice, &device, sizeof(device));
        if (status != noErr) return status;
    }
    for (int i = 0; i < BUFFERS; i++) {
        AudioQueueBufferRef buffer = NULL; // Freed with the queue.
        status = AudioQueueAllocateBuffer(g_queue, BUFFER_FRAMES * sizeof(float), &buffer);
        if (status == noErr) status = AudioQueueEnqueueBuffer(g_queue, buffer, 0, NULL);
        if (status != noErr) return status;
    }
    return AudioQueueStart(g_queue, NULL);
}

int32_t td_mac_mic_open(const uint8_t *uid, size_t uid_len, int64_t *detail) {
    @autoreleasepool {
        *detail = 0;
        td_mac_mic_close();
        int32_t allowed = permission_status();
        if (allowed != TD_OK) return allowed;

        pthread_mutex_lock(&g_lock);
        g_deadline = now_ns() + kFirstBufferNs;
        pthread_mutex_unlock(&g_lock);
        OSStatus status = start_queue(device_to_use(td_string(uid, uid_len)));
        if (status != noErr) {
            *detail = status;
            td_mac_mic_close();
            return TD_FAILED;
        }
        return TD_OK;
    }
}

int32_t td_mac_mic_available(uint64_t *count) {
    *count = 0;
    if (g_queue == NULL) return TD_NOT_OPEN;
    pthread_mutex_lock(&g_lock);
    *count = g_count;
    bool overrun = g_overrun;
    bool stalled = now_ns() > g_deadline;
    pthread_mutex_unlock(&g_lock);
    // Hand over what was captured before reporting that it ended.
    if (*count > 0) return TD_OK;
    if (overrun) return TD_MIC_OVERRUN;
    return stalled ? TD_MIC_STALLED : TD_OK;
}

uint64_t td_mac_mic_read(float *out, size_t cap) {
    pthread_mutex_lock(&g_lock);
    size_t n = g_count < cap ? g_count : cap;
    if (n > 0) {
        memcpy(out, g_samples, n * sizeof(float));
        memmove(g_samples, g_samples + n, (g_count - n) * sizeof(float));
        g_count -= n;
    }
    pthread_mutex_unlock(&g_lock);
    return n;
}

void td_mac_mic_close(void) {
    if (g_queue != NULL) {
        (void)AudioQueueStop(g_queue, true);
        (void)AudioQueueDispose(g_queue, true);
        g_queue = NULL;
    }
    pthread_mutex_lock(&g_lock);
    free(g_samples);
    g_samples = NULL;
    g_count = 0;
    g_capacity = 0;
    g_overrun = false;
    pthread_mutex_unlock(&g_lock);
}
