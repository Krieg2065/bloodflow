#!/bin/sh
# Builds and runs the native tests: `run.sh sound` anywhere, `run.sh window` in a logged-in session (it takes the
# front for about seven seconds), without a name all four. `run.sh keys` tests the talk key's listener and its
# permission with made-up events, anywhere. `run.sh focus` tests where text would go with a made-up program, anywhere.
# `run.sh meeting` records made-up speech in about a minute. `run.sh bar FOLDER` works the top bar of a real window for 15 seconds and leaves pictures in FOLDER.
# `run.sh words MODEL` sends made-up speech through recogniser, rules and clean-up MODEL (a file); needs build/helper.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
native="$root/src/mac/native"
out="$root/build/mac-native-tests"
mkdir -p "$out"
flags="-std=gnu17 -fobjc-arc -Wall -Wextra -Wno-deprecated-declarations"
copy_tree() { # name: the Mac half of the project in build/NAME, for a test with files of its own
    PATH="$HOME/.blood/bin:$PATH"
    tree="$root/build/$1"
    mkdir -p "$tree"
    rsync -a --delete --exclude /src/win --exclude /src/main.blood --exclude /build --exclude /.blood \
        "$root/src" "$root/assets" "$root/tests" "$root/vendor" "$root/package.lock" "$tree/"
}

if [ "${1:-sound}" = sound ]; then
    plist="$out/sound.plist"
    printf '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>bloodflow.sound-test</string><key>NSAudioCaptureUsageDescription</key><string>Test</string></dict></plist>' > "$plist"
    clang $flags -o "$out/sound" "$root/tests/mac/sound_test.m" "${SOUND_SOURCE:-$native/sound.m}" -I"$native" \
        -framework Foundation -framework CoreAudio -Wl,-sectcreate,__TEXT,__info_plist,"$plist"
    "$out/sound"
fi
if [ "${1:-keys}" = keys ]; then
    clang $flags -Wno-unused-function -o "$out/keys" "$root/tests/mac/keys_test.m" -framework AppKit -framework ApplicationServices
    "$out/keys"
    "$out/keys" split
fi
if [ "${1:-focus}" = focus ]; then
    clang $flags -Wno-unused-function -o "$out/focus" "$root/tests/mac/focus_test.m" -framework AppKit -framework ApplicationServices -framework Carbon
    "$out/focus"
fi
if [ "${1:-window}" = window ]; then
    clang $flags -o "$out/window" "$root/tests/mac/window_test.m" "$native"/*.m \
        -framework AppKit -framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework ServiceManagement \
        -framework ApplicationServices -framework Carbon -framework Security -framework UserNotifications -framework UniformTypeIdentifiers
    "$out/window"
fi
if [ "${1:-}" = meeting ]; then
    copy_tree mac-meeting
    cp "$root/tests/mac/meeting_run.blood" "$tree/src/app/meeting_run_tests.blood"
    rm "$tree/tests/mac/meeting_run.blood"
    sed -e 's/entry: "tinydictate.main"/entry: "tinydictate.mac.app.main"/' -e 's|"src/mac/native/web.m"|&, "tests/mac/played_audio.m"|' \
        "$root/package.blood" > "$tree/package.blood"
    speak() { # name, voice, text; stereo, as a tap delivers it
        say -v "$2" --data-format=LEF32@48000 -o "$out/$1.wav" "$3"
        afconvert -f WAVE -d LEF32 -c 2 "$out/$1.wav" "$tree/tests/audio/$1.wav"
    }
    speak me Samantha "Good morning everyone. Let us start with the budget for the new kitchen. [[slnc 2500]] The carpenter wants the first payment before the work begins. [[slnc 3000]] I would rather pay in two parts, one now and one at the end. [[slnc 2500]] Please send me the final drawings by Thursday."
    speak others Daniel "[[slnc 4500]] The ferry leaves the harbor at nine in the morning. [[slnc 3000]] We will need two boxes of apples and a warm blanket. [[slnc 3500]] The children want to stay until the evening. [[slnc 2500]] Do not forget the lanterns for the walk home."
    cd "$tree"
    blood test -k "tape:" --show-output
fi
if [ "${1:-}" = bar ]; then
    pictures=$(mkdir -p "${2:-$out/bar}" && cd "${2:-$out/bar}" && pwd)
    copy_tree mac-bar
    cp "$root/tests/mac/bar_run.blood" "$tree/src/mac/bar_run.blood"
    rm "$tree"/tests/mac/*.blood
    sed -e 's/entry: "tinydictate.main"/entry: "tinydictate.mac.app.main"/' -e 's|"src/mac/native/web.m"|&, "tests/mac/bar_probe.m"|' \
        "$root/package.blood" > "$tree/package.blood"
    cd "$tree"
    blood build tinydictate.mac.bar.main -o "$out/bar-window" --dev
    BAR_OUT="$pictures" "$out/bar-window"
fi
if [ "${1:-}" = words ]; then
    model=${2:?run.sh words MODEL}
    helper=${HELPER:-$root/build/helper/bloodflow-clean}
    voices=${VOICES:-Samantha Daniel Karen Rishi}
    copy_tree mac-words
    cp "$root/tests/mac/words_run.blood" "$tree/src/mac/words_run.blood"
    rm "$tree"/tests/mac/*.blood
    sed -e 's/entry: "tinydictate.main"/entry: "tinydictate.mac.app.main"/' "$root/package.blood" > "$tree/package.blood"
    mkdir -p "$out/words"
    # Speech that is there already is used again, unless the cases changed.
    cmp -s "$root/tests/words/cases.tsv" "$out/words/cases.tsv" || rm -f "$out"/words/*.wav
    cp "$root/tests/words/cases.tsv" "$out/words/cases.tsv"
    for voice in $voices; do
        grep -v '^#' "$root/tests/words/cases.tsv" | cut -f 2 | {
            n=0
            while IFS= read -r said; do
                [ -f "$out/words/$voice-$n.wav" ] || say -v "$voice" --data-format=LEI16@16000 -o "$out/words/$voice-$n.wav" "$said" </dev/null
                n=$((n + 1))
            done
        } &
    done
    wait
    cd "$tree"
    blood build tinydictate.mac.words.main -o "$out/words-run" --dev
    # Two voices at a time: each run loads both models.
    printf '%s\n' $voices | xargs -P 2 -I VOICE sh -c '"$1" "$2" "$3" "$4" "$5" VOICE >"$3/VOICE.txt" 2>&1' - \
        "$out/words-run" "$root/tests/words/cases.tsv" "$out/words" "$helper" "$model" || failed=1
    for voice in $voices; do cat "$out/words/$voice.txt"; done
    exit ${failed:-0}
fi
