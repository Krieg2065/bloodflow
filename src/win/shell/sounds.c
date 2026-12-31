/* Blood 0.0.28 has no way to embed a file, so the four cue sounds enter the exe here with C23
   #embed. Nothing else is written in C. */
#include <stdint.h>

static const unsigned char start_wav[] = {
#embed "../../../assets/sounds/start.wav"
};
static const unsigned char stop_wav[] = {
#embed "../../../assets/sounds/stop.wav"
};
static const unsigned char cancel_wav[] = {
#embed "../../../assets/sounds/cancel.wav"
};
static const unsigned char error_wav[] = {
#embed "../../../assets/sounds/error.wav"
};

/* In the order of tinydictate.platform.Cue. */
const void *td_shell_sound(uint32_t cue, uint64_t *bytes) {
    switch (cue) {
    case 0: *bytes = sizeof start_wav; return start_wav;
    case 1: *bytes = sizeof stop_wav; return stop_wav;
    case 2: *bytes = sizeof cancel_wav; return cancel_wav;
    default: *bytes = sizeof error_wav; return error_wav;
    }
}
