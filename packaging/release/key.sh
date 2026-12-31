#!/bin/sh
# Runs key.swift: packaging/release/key.sh new|public|sign. It is signed, so that the keychain lets it in without asking
# after it was built again.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
source="$root/packaging/release/key.swift"
tool="$root/build/release/release-key"

if [ ! -x "$tool" ] || [ "$source" -nt "$tool" ]; then
    mkdir -p "$(dirname "$tool")"
    swiftc -O -o "$tool.new" "$source"
    identity=${BLOODFLOW_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Apple Development: .*/\1/p' | head -1)}
    codesign --force --timestamp=none --sign "${identity:--}" --identifier app.bloodflow.release-key "$tool.new" 2>/dev/null
    mv "$tool.new" "$tool"
fi
exec "$tool" "$@"
