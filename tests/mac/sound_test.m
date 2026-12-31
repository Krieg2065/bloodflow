// The computer's sound while macOS asks for the permission: nothing may wait for the answer, and Stop must count.
// Core Audio is played by the functions below, so no permission is touched and nothing is recorded.
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <stdatomic.h>
#import <stdio.h>
#import <time.h>
#import <unistd.h>
#import "../../src/mac/native/td_mac.h"

static _Atomic int g_asks_ms = 0;
static _Atomic int g_refuses = 0;
static _Atomic int g_taps = 0;
static _Atomic int g_running = 0;
static _Atomic int g_starts = 0;
static _Atomic int g_speaker = 7;
static _Atomic int g_speaker_rate = 48000;
static _Atomic bool g_not_allowed = false;

bool td_mac_sound_refused(void) { return g_not_allowed; }
static AudioDeviceIOBlock g_block = nil;
static dispatch_queue_t g_block_queue = nil;

OSStatus AudioHardwareCreateProcessTap(CATapDescription *about, AudioObjectID *tap) {
    (void)about;
    usleep((useconds_t)g_asks_ms * 1000);
    if (g_refuses) return kAudioHardwareIllegalOperationError;
    g_taps++;
    *tap = 100;
    return noErr;
}
OSStatus AudioHardwareDestroyProcessTap(AudioObjectID tap) { (void)tap; g_taps--; return noErr; }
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
OSStatus AudioDeviceStart(AudioObjectID device, AudioDeviceIOProcID id) { (void)device; (void)id; g_running++; g_starts++; return noErr; }
OSStatus AudioDeviceStop(AudioObjectID device, AudioDeviceIOProcID id) { (void)device; (void)id; g_running--; return noErr; }
OSStatus AudioObjectGetPropertyDataSize(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *size) {
    (void)o; (void)a; (void)qs; (void)q;
    *size = 0;
    return noErr;
}
OSStatus AudioObjectGetPropertyData(AudioObjectID o, const AudioObjectPropertyAddress *a, UInt32 qs, const void *q, UInt32 *size, void *out) {
    (void)o; (void)qs; (void)q; (void)size;
    switch (a->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice: *(AudioObjectID *)out = (AudioObjectID)g_speaker; return noErr;
        case kAudioHardwarePropertyTranslatePIDToProcessObject: *(AudioObjectID *)out = 5; return noErr;
        case kAudioDevicePropertyDeviceUID: *(CFStringRef *)out = CFStringCreateWithCString(NULL, "speaker", kCFStringEncodingUTF8); return noErr;
        case kAudioDevicePropertyNominalSampleRate: *(Float64 *)out = g_speaker_rate; return noErr;
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static void play(AudioDeviceIOBlock block, int frames) {
    float samples[512] = { 0 };
    for (int i = 0; i < frames; i++) samples[i] = 0.25f;
    AudioBufferList list = { .mNumberBuffers = 1, .mBuffers = { { 1, (UInt32)(frames * sizeof(float)), samples } } };
    const AudioBufferList *heard = &list;
    AudioTimeStamp at = { 0 };
    const AudioTimeStamp *now = &at;
    AudioBufferList none = { 0 };
    AudioBufferList *unused = &none;
    dispatch_sync(g_block_queue, ^{ block(now, heard, now, unused, now); });
}

static double now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

static int g_failed = 0;
static void check(bool ok, const char *what) {
    printf("%s: %s\n", ok ? "ok" : "FAILED", what);
    if (!ok) g_failed++;
}

static uint64_t g_count;
static uint32_t g_rate;
static int64_t g_detail;
static int32_t available(void) { return td_mac_sound_available(&g_count, &g_rate, &g_detail); }
static void until_running(int starts) { for (int i = 0; i < 300 && g_starts < starts; i++) { (void)available(); usleep(10000); } usleep(20000); }

int main(void) {
    @autoreleasepool {
        float out[1024];
        g_asks_ms = 500;
        double from = now_ms();
        check(td_mac_sound_open(&g_detail) == TD_OK && now_ms() - from < 100, "opening does not wait for the permission prompt");
        from = now_ms();
        check(available() == TD_OK && g_count == 0 && now_ms() - from < 100, "asking for sound meanwhile does not wait either");
        from = now_ms();
        td_mac_sound_close();
        check(now_ms() - from < 100 && available() == TD_NOT_OPEN, "Stop during the prompt counts at once");
        usleep(700000);
        check(g_starts == 0 && g_running == 0 && g_taps == 0, "and the answer after it starts no recording");

        g_asks_ms = 0;
        (void)td_mac_sound_open(&g_detail);
        until_running(1);
        play(g_block, 480);
        check(available() == TD_OK && g_count == 480 && g_rate == 48000 && td_mac_sound_read(out, 1024) == 480 && out[0] == 0.25f, "sound arrives");
        AudioDeviceIOBlock old = g_block;
        play(g_block, 100);
        g_speaker = 8;
        g_speaker_rate = 44100;
        until_running(2);
        play(old, 50);
        play(g_block, 441);
        check(available() == TD_OK && g_rate == 44100 && g_count == 441 && g_running == 1, "another loudspeaker goes on at its own rate");
        // A Bluetooth headset goes to its call mode when its microphone opens.
        g_speaker_rate = 16000;
        until_running(3);
        play(g_block, 160);
        check(available() == TD_OK && g_rate == 16000 && g_count == 160, "the same loudspeaker at another rate is noticed");
        td_mac_sound_close();
        play(g_block, 480);
        check(available() == TD_NOT_OPEN && g_count == 0, "nothing is kept after Stop");
        usleep(100000);
        check(g_running == 0 && g_taps == 0, "and the device is released");

        g_not_allowed = true;
        (void)td_mac_sound_open(&g_detail);
        until_running(4);
        (void)available();
        usleep(50000);
        check(available() == TD_OK && td_mac_sound_is_refused(), "a refused permission is known at once");
        g_not_allowed = false;
        until_running(5);
        play(g_block, 160);
        check(available() == TD_OK && !td_mac_sound_is_refused() && g_count == 160, "and once it is given the sound starts by itself");
        td_mac_sound_close();
        usleep(100000);

        g_refuses = 1;
        (void)td_mac_sound_open(&g_detail);
        usleep(100000);
        check(available() == TD_FAILED && g_detail == kAudioHardwareIllegalOperationError && available() == TD_NOT_OPEN, "a failure is reported once");
        return g_failed;
    }
}
