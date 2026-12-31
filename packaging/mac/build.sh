#!/bin/sh
# Builds dist/BloodFlow.app, and from it BloodFlow-<version>-macos-arm64.dmg for new users and .zip for the updates, on an
# Apple silicon Mac.
# Needs Blood 0.0.28, on PATH or in ~/.blood, CMake, and Xcode's command line tools. The version comes from package.blood.
#
# sign.sh signs with an Apple Development certificate if this Mac has one, else ad hoc. Neither is notarized: macOS warns
# at the first start.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
here="$root/packaging/mac"
work="$root/build/mac"
dist="$root/dist"
app="$dist/BloodFlow.app"
bundle_id=app.bloodflow

die() { echo "build.sh: $*" >&2; exit 1; }

[ "$(uname -sm)" = "Darwin arm64" ] || die "needs an Apple silicon Mac"
PATH="$PATH:$HOME/.blood/bin"
command -v blood >/dev/null || die "blood is not on PATH"

version=$(sed -n 's/^ *version: "\([0-9][0-9.]*\)".*/\1/p' "$root/package.blood")
[ -n "$version" ] || die "no version in package.blood"
grep -q "VERSION: str = \"$version\"" "$root/src/update/trust.blood" || die "src/update/trust.blood names another version than package.blood"

rm -rf "$work" "$app"
mkdir -p "$work" "$app/Contents/MacOS" "$app/Contents/Resources/models" "$app/Contents/Resources/fonts" \
    "$app/Contents/Resources/sounds" "$app/Contents/Resources/Licenses"

cd "$root"
# GitHub keeps the helper from one run to the next, as long as nothing it is made of changes.
if [ "${BLOODFLOW_HELPER_READY:-}" = 1 ]; then [ -x "$root/build/helper/bloodflow-clean" ] || die "BLOODFLOW_HELPER_READY is set, but there is no helper"; else "$here/helper.sh"; fi
"$here/blood.sh" build tinydictate.mac.app.main -o "$work/BloodFlow"
[ "$(lipo -archs "$work/BloodFlow")" = arm64 ] || die "the program is not arm64"

cp "$work/BloodFlow" "$app/Contents/MacOS/BloodFlow"
strip -S "$app/Contents/MacOS/BloodFlow" # notes for a debugger, with the folders of this Mac
cp "$root/build/helper/bloodflow-clean" "$app/Contents/MacOS/bloodflow-clean"
cp "$here/AppIcon.icns" "$root/assets/Mark.svg" "$app/Contents/Resources/"
cp "$root"/assets/models/* "$app/Contents/Resources/models/"
cp "$root"/assets/fonts/* "$app/Contents/Resources/fonts/"
cp "$root"/assets/sounds/*.wav "$app/Contents/Resources/sounds/"
cp "$root/LICENSE" "$here"/licenses/* "$app/Contents/Resources/Licenses/"

plist="$app/Contents/Info.plist"
cp "$here/Info.plist" "$plist"
plutil -replace CFBundleShortVersionString -string "$version" "$plist"
plutil -replace CFBundleVersion -string "$version" "$plist"
plutil -lint "$plist" >/dev/null
[ "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$bundle_id" ] || die "unexpected bundle id"

# Nothing about this Mac belongs in a public download. (Before signing: the signature holds the name in the certificate.)
if found=$(grep -rlaF "$HOME/" "$app"); then die "these files name this Mac's home folder: $found"; fi

"$here/sign.sh" "$app"

# The signed program loads and links on this Mac: it answers whether it may type, and exits at once.
set +e
"$app/Contents/MacOS/BloodFlow" --td-preflight
answer=$?
set -e
[ "$answer" -le 1 ] || die "the app does not start (exit $answer)"

# So does the helper: without a model it says so. It ends as soon as its input does, hence the pause.
# macOS looks a new program over at its first start, which can take longer than that.
for try in 1 2 3; do
    answer=$( (echo '{"do":"serve","model":""}'; sleep 5) | "$app/Contents/MacOS/bloodflow-clean" || true)
    [ -z "$answer" ] || break
done
[ "$answer" = '{"failed":"load"}' ] || die "the clean-up helper does not start ($answer)"

# What an installed BloodFlow updates itself from.
zip="$dist/BloodFlow-$version-macos-arm64.zip"
rm -f "$zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
echo "Built $zip"
[ -z "${BLOODFLOW_NO_DMG:-}" ] || exit 0

stage="$work/dmg"
dmg="$dist/BloodFlow-$version-macos-arm64.dmg"
mkdir -p "$stage"
ditto "$app" "$stage/BloodFlow.app"
ln -s /Applications "$stage/Applications"
# hdiutil sometimes reports "Resource busy" on shared machines.
for try in 1 2 3; do
    if hdiutil create -volname "BloodFlow" -srcfolder "$stage" -format UDZO -ov "$dmg"; then break; fi
    [ "$try" -lt 3 ] || die "hdiutil failed"
    sleep 5
done
hdiutil verify "$dmg"
echo "Built $dmg"
