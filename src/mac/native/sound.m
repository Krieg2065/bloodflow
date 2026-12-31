// What other programs play, through a Core Audio process tap (macOS 14.2 and later) inside a private
// aggregate device. The tap only listens: playback is not changed. The first tap makes macOS ask for
// the permission; when it is refused the tap still runs and delivers zeros, hence td_mac_sound_is_muted.
// Core Audio waits while macOS asks, so all calls that start, stop or look run one after another on a queue of their
// own. The main thread only takes the lock.
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <pthread.h>
#import <stdlib.h>
#import <time.h>
#import <unistd.h>
#import "td_mac.h"

enum {
    MAX_SOUND = 48000 * 300, // Five minutes without a read, as for the microphone: nobody is listening.
    MUTED_AFTER = 4,        // Checks, one a second.
};

enum { CLOSED, OPENING, RUNNING, FAILED };

// Only on the control queue.
static AudioObjectID g_tap = kAudioObjectUnknown;
static AudioObjectID g_device = kAudioObjectUnknown;
static AudioDeviceIOProcID g_proc = NULL;
static AudioObjectID g_output = kAudioObjectUnknown;
static Float64 g_nominal = 0; // Its rate when the tap started.

// Main thread.
static uint64_t g_next_look = 0;

// Under the lock.
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static uint64_t g_run = 0;  // Counts openings and closings: work for an older one is void.
static uint64_t g_feed = 0; // Counts starts and closings: samples of an older one are dropped.
static int g_state = CLOSED;
static OSStatus g_status = noErr; // Why it FAILED.
static uint32_t g_rate = 0;
static float *g_sound = NULL;
static size_t g_count = 0;
static bool g_heard = false; // Anything but zeros.
static bool g_looking = false;
static int g_silent_looks = 0;
static bool g_refused = false;

static dispatch_queue_t control(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("meeting sound control", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static bool is_current(uint64_t run) {
    pthread_mutex_lock(&g_lock);
    bool current = g_run == run;
    pthread_mutex_unlock(&g_lock);
    return current;
}

static OSStatus get(AudioObjectID object, AudioObjectPropertySelector selector, void *value, UInt32 size) {
    AudioObjectPropertyAddress a = { selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    return AudioObjectGetPropertyData(object, &a, 0, NULL, &size, value);
}

static AudioObjectID default_output(void) {
    AudioObjectID device = kAudioObjectUnknown;
    return get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, &device, sizeof(device)) == noErr
               ? device
               : kAudioObjectUnknown;
}

static AudioObjectID own_process(void) {
    AudioObjectPropertyAddress a = { kAudioHardwarePropertyTranslatePIDToProcessObject, kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain };
    pid_t pid = getpid();
    AudioObjectID object = kAudioObjectUnknown;
    UInt32 size = sizeof(object);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof(pid), &pid, &size, &object) != noErr) return kAudioObjectUnknown;
    return object;
}

static bool others_play(void) {
    AudioObjectPropertyAddress a = { kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal,
                                     kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &size) != noErr || size == 0) return false;
    AudioObjectID *all = calloc(1, size);
    if (all == NULL) return false;
    bool found = false;
    AudioObjectID mine = own_process();
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, all) == noErr) {
        for (size_t i = 0; i < size / sizeof(AudioObjectID) && !found; i++) {
            UInt32 running = 0;
            found = all[i] != mine && get(all[i], kAudioProcessPropertyIsRunningOutput, &running, sizeof(running)) == noErr && running != 0;
        }
    }
    free(all);
    return found;
}

// Runs on the dispatch queue given to Core Audio. The aggregate lists the inputs of the output device first,
// a headset's microphone for example, and the tap last.
static void take(const AudioBufferList *input, uint64_t feed) {
    if (input == NULL || input->mNumberBuffers == 0) return;
    const AudioBuffer *b = &input->mBuffers[input->mNumberBuffers - 1];
    if (b->mData == NULL || b->mNumberChannels == 0) return;
    const float *from = b->mData;
    size_t channels = b->mNumberChannels;
    size_t frames = b->mDataByteSize / (sizeof(float) * channels);
    pthread_mutex_lock(&g_lock);
    if (g_sound != NULL && g_feed == feed) {
        for (size_t i = 0; i < frames && g_count < MAX_SOUND; i++) {
            float sum = 0;
            for (size_t c = 0; c < channels; c++) sum += from[i * channels + c];
            if (sum != 0) g_heard = true;
            g_sound[g_count++] = sum / (float)channels;
        }
    }
    pthread_mutex_unlock(&g_lock);
}

// Control queue. Everything but the samples already captured.
static void stop(void) {
    if (g_proc != NULL) {
        (void)AudioDeviceStop(g_device, g_proc);
        (void)AudioDeviceDestroyIOProcID(g_device, g_proc);
        g_proc = NULL;
    }
    if (g_device != kAudioObjectUnknown) (void)AudioHardwareDestroyAggregateDevice(g_device);
    if (g_tap != kAudioObjectUnknown) (void)AudioHardwareDestroyProcessTap(g_tap);
    g_device = kAudioObjectUnknown;
    g_tap = kAudioObjectUnknown;
}

// Control queue. The caller calls stop() after a failure, and when `run` is no longer current.
static OSStatus start(uint64_t run) {
    AudioObjectID mine = own_process();
    NSArray<NSNumber *> *without = mine == kAudioObjectUnknown ? @[] : @[ @(mine) ];
    CATapDescription *about = [[CATapDescription alloc] initMonoGlobalTapButExcludeProcesses:without];
    about.name = @"Meeting";
    about.privateTap = YES;
    about.muteBehavior = CATapUnmuted;
    OSStatus status = AudioHardwareCreateProcessTap(about, &g_tap);
    if (status != noErr || !is_current(run)) return status; // The user may have pressed Stop while macOS asked.

    g_output = default_output();
    CFStringRef uid = NULL; // The caller owns the returned string.
    status = get(g_output, kAudioDevicePropertyDeviceUID, &uid, sizeof(uid));
    if (status != noErr || uid == NULL) return status != noErr ? status : kAudioHardwareBadDeviceError;
    NSString *output = CFBridgingRelease(uid);
    NSDictionary *plan = @{
        @kAudioAggregateDeviceNameKey : @"Meeting",
        @kAudioAggregateDeviceUIDKey : NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceMainSubDeviceKey : output,
        @kAudioAggregateDeviceIsPrivateKey : @YES,
        @kAudioAggregateDeviceIsStackedKey : @NO,
        @kAudioAggregateDeviceSubDeviceListKey : @[ @{ @kAudioSubDeviceUIDKey : output } ],
        @kAudioAggregateDeviceTapListKey :
            @[ @{ @kAudioSubTapUIDKey : about.UUID.UUIDString, @kAudioSubTapDriftCompensationKey : @YES } ],
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)plan, &g_device);
    if (status != noErr) return status;
    Float64 rate = 0;
    status = get(g_device, kAudioDevicePropertyNominalSampleRate, &rate, sizeof(rate));
    if (status != noErr) return status;
    g_nominal = rate;
    pthread_mutex_lock(&g_lock);
    bool current = g_run == run;
    uint64_t feed = ++g_feed;
    if (current) {
        g_rate = (uint32_t)rate;
        g_count = 0; // Samples of the last loudspeaker may be at another rate.
    }
    pthread_mutex_unlock(&g_lock);
    if (!current) return noErr;

    dispatch_queue_t queue = dispatch_queue_create("meeting sound", DISPATCH_QUEUE_SERIAL);
    status = AudioDeviceCreateIOProcIDWithBlock(&g_proc, g_device, queue,
                                                ^(const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *heard,
                                                  AudioBufferList *output_data, const AudioTimeStamp *due) {
                                                    (void)now;
                                                    (void)heard;
                                                    (void)output_data;
                                                    (void)due;
                                                    take(input, feed);
                                                });
    return status != noErr ? status : AudioDeviceStart(g_device, g_proc);
}

// Control queue.
static void begin(uint64_t run) {
    if (!is_current(run)) return;
    OSStatus status = start(run);
    pthread_mutex_lock(&g_lock);
    bool current = g_run == run;
    if (current) {
        g_state = status == noErr ? RUNNING : FAILED;
        g_status = status;
    }
    pthread_mutex_unlock(&g_lock);
    if (!current || status != noErr) stop();
}

// Control queue, once a second while running: is anyone else heard, may the app listen, and is it still the same
// loudspeaker at the same rate?
static void look(uint64_t run) {
    if (!is_current(run)) return;
    bool playing = others_play();
    bool refused = td_mac_sound_refused();
    bool allowed_now = false;
    pthread_mutex_lock(&g_lock);
    if (g_run == run) {
        g_silent_looks = !g_heard && playing ? g_silent_looks + 1 : 0;
        // Sound is the better proof.
        refused = refused && !g_heard;
        allowed_now = g_refused && !refused;
        g_refused = refused;
    }
    pthread_mutex_unlock(&g_lock);
    AudioObjectID output = default_output();
    bool moved = output != g_output && output != kAudioObjectUnknown;
    Float64 rate = 0;
    bool retuned = get(g_device, kAudioDevicePropertyNominalSampleRate, &rate, sizeof(rate)) == noErr && rate != g_nominal;
    if (moved || retuned || allowed_now) {
        // Headphones were plugged in or taken out; or a Bluetooth headset changed to its call mode, as it does a moment
        // after its microphone opens, and what comes now would be taken for sound of the old rate.
        stop();
        begin(run);
    }
    pthread_mutex_lock(&g_lock);
    if (g_run == run) g_looking = false;
    pthread_mutex_unlock(&g_lock);
}

int32_t td_mac_sound_open(int64_t *detail) {
    @autoreleasepool {
        *detail = 0;
        td_mac_sound_close();
        // Without this text macOS never asks, and the tap stays silent.
        if ([NSBundle.mainBundle objectForInfoDictionaryKey:@"NSAudioCaptureUsageDescription"] == nil) return TD_SOUND_NO_BUNDLE;
        float *room = malloc(MAX_SOUND * sizeof(float));
        if (room == NULL) {
            *detail = kAudioHardwareUnspecifiedError;
            return TD_FAILED;
        }
        pthread_mutex_lock(&g_lock);
        uint64_t run = ++g_run;
        g_sound = room;
        g_state = OPENING;
        pthread_mutex_unlock(&g_lock);
        dispatch_async(control(), ^{ @autoreleasepool { begin(run); } });
        return TD_OK;
    }
}

int32_t td_mac_sound_available(uint64_t *count, uint32_t *rate, int64_t *detail) {
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    pthread_mutex_lock(&g_lock);
    uint64_t run = g_run;
    int state = g_state;
    *count = g_count;
    *rate = g_rate;
    *detail = state == FAILED ? g_status : 0;
    bool due = state == RUNNING && !g_looking && now >= g_next_look;
    if (due) g_looking = true;
    pthread_mutex_unlock(&g_lock);
    if (state == CLOSED) return TD_NOT_OPEN;
    if (state == FAILED) {
        td_mac_sound_close();
        return TD_FAILED;
    }
    if (due) {
        g_next_look = now + NSEC_PER_SEC;
        dispatch_async(control(), ^{ @autoreleasepool { look(run); } });
    }
    return TD_OK;
}

uint64_t td_mac_sound_read(float *out, size_t cap) {
    pthread_mutex_lock(&g_lock);
    size_t n = g_count < cap ? g_count : cap;
    if (n > 0) {
        memcpy(out, g_sound, n * sizeof(float));
        memmove(g_sound, g_sound + n, (g_count - n) * sizeof(float));
        g_count -= n;
    }
    pthread_mutex_unlock(&g_lock);
    return n;
}

bool td_mac_sound_is_muted(void) {
    pthread_mutex_lock(&g_lock);
    bool muted = g_state == RUNNING && g_silent_looks >= MUTED_AFTER;
    pthread_mutex_unlock(&g_lock);
    return muted;
}

bool td_mac_sound_is_refused(void) {
    pthread_mutex_lock(&g_lock);
    bool refused = g_state == RUNNING && g_refused;
    pthread_mutex_unlock(&g_lock);
    return refused;
}

// From here on nothing more is kept. Core Audio itself stops as soon as its queue gets to it.
void td_mac_sound_close(void) {
    pthread_mutex_lock(&g_lock);
    bool was_open = g_state != CLOSED;
    g_run++;
    g_feed++;
    g_state = CLOSED;
    free(g_sound);
    g_sound = NULL;
    g_count = 0;
    g_heard = false;
    g_looking = false;
    g_silent_looks = 0;
    g_refused = false;
    pthread_mutex_unlock(&g_lock);
    g_next_look = 0;
    if (was_open) dispatch_async(control(), ^{ @autoreleasepool { stop(); } });
}
