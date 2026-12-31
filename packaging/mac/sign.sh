#!/bin/sh
# Signs an app bundle and everything runnable inside it: packaging/mac/sign.sh BloodFlow.app
#
# With an "Apple Development" certificate the app keeps the user's permissions after an update, because macOS then
# knows it by its certificate and not by its exact contents. BLOODFLOW_SIGN_IDENTITY names another identity, by
# hash or name; "-" signs ad hoc. Without a certificate it is ad hoc too, and permissions must be given again after
# each update. The certificate holds a name: nothing here prints it.
#
# There is no hardened runtime, so the microphone and the computer's sound need no entitlements, only the texts in
# Info.plist. macOS may ask once for the use of the key: choose "Always Allow".
set -eu

die() { echo "sign.sh: $*" >&2; exit 1; }

app=${1:?usage: sign.sh APP}
bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
main="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")"

identity=${BLOODFLOW_SIGN_IDENTITY:-}
if [ -z "$identity" ]; then
    found=$(security find-identity -v -p codesigning | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) "Apple Development: .*/\1/p' | sort -u)
    [ "$(printf '%s\n' "$found" | wc -l)" -eq 1 ] || die "several Apple Development certificates: choose one with BLOODFLOW_SIGN_IDENTITY"
    identity=$found
fi
if [ -z "$identity" ] || [ "$identity" = - ]; then
    identity=-
    echo "sign.sh: AD HOC signature, no certificate used. macOS will ask for all permissions again after each update." >&2
else
    echo "sign.sh: signing with a certificate from the keychain"
fi

sign() { # file, identifier
    codesign --force --timestamp=none --sign "$identity" --identifier "$2" "$1" 2>/dev/null ||
        die "could not sign ${1#"$app/"}. If macOS asked for the key, choose \"Always Allow\" and build again"
}

# Helpers first: the app's signature covers theirs.
find "$app/Contents" -type f ! -path "$main" | while IFS= read -r file; do
    case $(file -b "$file") in Mach-O*) sign "$file" "$bundle_id.$(basename "$file")" ;; esac
done
sign "$app" "$bundle_id"
codesign --verify --deep --strict "$app"

if [ "$identity" != - ]; then
    codesign -d -r- "$app" 2>/dev/null | grep -q "identifier \"$bundle_id\"" || die "the signature does not name $bundle_id"
    if codesign -d -r- "$app" 2>/dev/null | grep -q cdhash; then die "the signature is tied to this one build"; fi
fi
