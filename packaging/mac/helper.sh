#!/bin/sh
# Builds build/helper/bloodflow-clean, the program that runs the small clean-up model, from helper/ and llama.cpp at a
# pinned commit. Needs CMake 3.21 or newer and Xcode's command line tools; uses Ninja when it is there.
# LLAMA_ARCHIVE may name a copy of the source archive that is already on this computer.
set -eu

commit=627e27c65c9c6aa9f737683cecba7d93dff4b99b
digest=574ed6eb3c692bd36a0107406d378f417c98642dc1c0064b0d4265cd1453e550

root=$(cd "$(dirname "$0")/../.." && pwd)
work="$root/build/helper"
archive="${LLAMA_ARCHIVE:-$work/llama-$commit.tar.gz}"
source="$work/llama.cpp-$commit"

die() { echo "helper.sh: $*" >&2; exit 1; }
command -v cmake >/dev/null || die "cmake is not on PATH (for example: brew install cmake)"

mkdir -p "$work"
if [ ! -f "$archive" ]; then
    curl --fail --location --proto =https --silent --show-error -o "$archive.part" "https://github.com/ggml-org/llama.cpp/archive/$commit.tar.gz"
    mv "$archive.part" "$archive"
fi
[ "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" = "$digest" ] || die "$archive is not the expected llama.cpp source"
if [ ! -d "$source" ]; then
    rm -rf "$work/unpacking"
    mkdir "$work/unpacking"
    tar -xzf "$archive" -C "$work/unpacking"
    mv "$work/unpacking/llama.cpp-$commit" "$source"
    rmdir "$work/unpacking"
fi

if command -v ninja >/dev/null; then set -- -G Ninja; else set --; fi
# llama.cpp's error messages name its source files; without this, with the folders of whoever built it.
# The inner quotes are for the compiler's command line: the path may hold a space.
flags="\"-ffile-prefix-map=$work/=\""
cmake -S "$root/helper" -B "$work/cmake" "$@" -DLLAMA_SOURCE="$source" -DCMAKE_BUILD_TYPE=Release \
    "-DCMAKE_C_FLAGS=$flags" "-DCMAKE_CXX_FLAGS=$flags" "-DCMAKE_OBJC_FLAGS=$flags" "-DCMAKE_ASM_FLAGS=$flags" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 >"$work/configure.log" || { cat "$work/configure.log" >&2; exit 1; }
cmake --build "$work/cmake" --target bloodflow-clean --parallel 6 >"$work/build.log" || { tail -50 "$work/build.log" >&2; exit 1; }
cp "$work/cmake/bloodflow-clean" "$work/bloodflow-clean"
strip -x "$work/bloodflow-clean"
# Only what every Mac has.
if otool -L "$work/bloodflow-clean" | tail -n +2 | grep -v '^\s*/usr/lib/\|^\s*/System/'; then die "the helper needs a library that is not part of macOS"; fi
echo "Built $work/bloodflow-clean"
