#!/bin/bash
# Makes and publishes a release: packaging/release/release.sh [--draft] [--mac-only]
#
# Set the version in package.blood and src/update/trust.blood, write docs/releases/<version>.md, commit, push, and run
# this on the Mac that has the release key and the signing certificate. It
#   1. checks that everything is committed and pushed, and that the version is new,
#   2. opens a draft release, and has GitHub build, test and add the Windows files,
#   3. meanwhile tests, builds and signs the Mac app here,
#   4. signs release.json with the sums of all files, and publishes.
# The website and the apps read release.json from the newest release, so step 4 is what everyone sees, all at once.
#
# --draft     stops before publishing; running it again without this goes on from there
# --mac-only  leaves Windows at the version it has
set -euo pipefail

cd "$(dirname "$0")/../.."
here=packaging/release
work=build/release/files
trust=src/update/trust.blood

die() { echo "release.sh: $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }

draft_only=0 windows=1
for arg in "$@"; do
    case $arg in --draft) draft_only=1 ;; --mac-only) windows=0 ;; *) die "unknown option $arg" ;; esac
done

project=$(sed -n 's/.*"\(https:\/\/github.com\/[^"]*\)\/releases\/latest\/.*/\1/p' "$trust")
export GH_REPO=${project#https://github.com/}
version=$(sed -n 's/^ *version: "\([0-9.]*\)".*/\1/p' package.blood)
tag="v$version"
notes="docs/releases/$version.md"
head=$(git rev-parse HEAD)

step "Checks for $version in $GH_REPO"
grep -q "VERSION: str = \"$version\"" "$trust" || die "$trust names another version than package.blood"
grep -qF "\"$($here/key.sh public)\"," "$trust" || die "the key in the keychain is not the one in $trust"
[ -f "$notes" ] || die "write $notes first"
[ -z "$(git status --porcelain)" ] || die "there are changes that are not committed"
gh api "repos/$GH_REPO/commits/$head" --jq .sha >/dev/null 2>&1 || die "push this commit to $GH_REPO first"
state=$(gh release view "$tag" --json isDraft --jq .isDraft 2>/dev/null || echo none)
# The Windows files of an earlier run are as good as new ones, unless something they are made of has changed since.
ready=""
if [ "$state" = true ]; then
    made=$(gh release view "$tag" --json targetCommitish,assets --jq 'select([.assets[].name] | any(endswith("-SHA256SUMS.txt"))) | .targetCommitish')
    if [ -n "$made" ] && git diff --quiet "$made" "$head" -- . ':!site' ':!docs' ':!README.md' ':!.github' ':!packaging/release' ':!packaging/mac' 2>/dev/null; then ready=1; fi
fi
[ "$state" != false ] || die "$version is published already"

mkdir -p "$work"
rm -f "$work"/*
last=$(gh release list --exclude-drafts --limit 1 --json tagName --jq '.[0].tagName // ""')
if [ -n "$last" ]; then
    gh release download "$last" --pattern release.json --dir "$work" && mv "$work/release.json" "$work/last.json"
    [ "$(printf '%s\n%s\n' "${last#v}" "$version" | sort -V | tail -1)" = "$version" ] && [ "${last#v}" != "$version" ] || die "$version is not newer than $last"
fi

if [ "$state" = none ]; then
    step "A draft release"
    gh release create "$tag" --draft --target "$head" --title "BloodFlow $version (alpha)" --notes-file "$notes" >/dev/null
else
    # First, or the next run could take old files for new ones.
    if [ $windows = 1 ] && [ -z "$ready" ]; then
        for name in setup.exe windows-x64.zip SHA256SUMS.txt; do gh release delete-asset "$tag" "BloodFlow-$version-$name" --yes 2>/dev/null || true; done
    fi
    gh release edit "$tag" --draft --target "$head" --title "BloodFlow $version (alpha)" --notes-file "$notes" >/dev/null
fi

run=""
if [ $windows = 1 ]; then
    step "Windows, on GitHub"
    branch=$(git branch --show-current)
    [ "$(gh api "repos/$GH_REPO/commits/$branch" --jq .sha)" = "$head" ] || die "$branch on GitHub is at another commit"
    if [ -n "$ready" ]; then
        echo "They are in the draft already."
    else
        find_run() { gh run list --workflow build.yml --event workflow_dispatch --commit "$head" --json databaseId,status,displayTitle --jq "[.[] | select(.status != \"completed\" and .displayTitle == \"build $tag\")][0].databaseId // \"\""; }
        # One may be going on already, such as the failed part of an earlier one.
        run=$(find_run)
        if [ -z "$run" ]; then
            gh workflow run build.yml --ref "$branch" -f "release=$tag"
            for _ in $(seq 30); do
                sleep 3
                run=$(find_run)
                [ -z "$run" ] || break
            done
        fi
        [ -n "$run" ] || die "the build on GitHub did not start"
        echo "$project/actions/runs/$run"
    fi
fi

step "macOS, here"
packaging/mac/blood.sh check
packaging/mac/blood.sh test
packaging/mac/build.sh
dmg="BloodFlow-$version-macos-arm64.dmg" zip="BloodFlow-$version-macos-arm64.zip"
cp "dist/$dmg" "dist/$zip" "$work/"

# An installed app takes only updates that meet its designated requirement. The requirement holds the name in the
# certificate, so only its sum is kept, in the notes of the release data.
codesign -d -r- dist/BloodFlow.app 2>/dev/null | shasum -a 256 | cut -d ' ' -f 1 > "$work/signer.txt"
if [ -n "$last" ] && gh release download "$last" --pattern signer.txt --output "$work/last-signer.txt" 2>/dev/null; then
    cmp -s "$work/signer.txt" "$work/last-signer.txt" || die "the Mac app is signed by another certificate than in $last: installed apps would refuse it. See docs/releasing.md"
fi

step "Sources"
git archive --format=tar.gz --prefix="BloodFlow-$version/" -o "$work/BloodFlow-$version-source.tar.gz" "$head"
# Linked into the program, so its source belongs to it. Without its folder of language models, 1.3 GB: they are no source,
# and the ones in the program are in the archive above.
asr=$(sed -n 's/^commit: *//p' vendor/TINYASR.txt)
kept="build/release/tinyasr-$asr.tar.gz"
if [ ! -f "$kept" ]; then
    curl -fsSL --proto '=https' -A BloodFlow -o "$kept.part" "https://github.com/dkaraush/tinyasr/archive/$asr.tar.gz"
    mv "$kept.part" "$kept"
fi
tar -czf "$work/tinyasr-${asr:0:12}-source.tar.gz" --exclude '*/models/*.tzf.gz' "@$kept"

if [ $windows = 1 ]; then
    if [ -n "$run" ]; then
        step "Waiting for Windows"
        gh run watch "$run" --exit-status --interval 15 >/dev/null || die "the build on GitHub failed: $project/actions/runs/$run  If only chance was to blame: gh run rerun $run --failed, and this script again"
    fi
    gh release download "$tag" --pattern "BloodFlow-$version-setup.exe" --pattern "BloodFlow-$version-windows-x64.zip" --pattern "BloodFlow-$version-SHA256SUMS.txt" --dir "$work"
    # Made on Windows, with its line ends.
    (cd "$work" && tr -d '\r' < "BloodFlow-$version-SHA256SUMS.txt" | shasum -a 256 -c - && mv "BloodFlow-$version-SHA256SUMS.txt" "../windows-sums.txt")
fi

step "Release data"
base="$project/releases/download/$tag"
entries=("$(python3 $here/feed.py entry macos-arm64 "$version" 15.0 "$base" "$work/$dmg" "$work/$zip")")
if [ $windows = 1 ]; then
    entries+=("$(python3 $here/feed.py entry windows-x64 "$version" 10.0.17763 "$base" "$work/BloodFlow-$version-setup.exe")")
elif [ -f "$work/last.json" ] && old=$(python3 $here/feed.py old "$work/last.json" windows-x64 2>/dev/null); then
    entries+=("$old")
fi
text=$(python3 $here/feed.py text "$version" "$(date -u +%Y-%m-%d)" "$project/releases/tag/$tag" "${entries[@]}")
signature=$(printf %s "$text" | $here/key.sh sign)
python3 $here/feed.py seal "$text" "$signature" > "$work/release.json"
rm -f "$work"/last*
(cd "$work" && shasum -a 256 BloodFlow-* tinyasr-* release.json > SHA256SUMS.txt)
cat "$work/SHA256SUMS.txt"
# The ones from GitHub are there already.
for file in "$work"/*; do
    case $file in *-setup.exe | *-windows-x64.zip) ;; *) gh release upload "$tag" "$file" --clobber ;; esac
done

if [ $draft_only = 1 ]; then
    step "The draft is ready: $(gh release view "$tag" --json url --jq .url)"
    exit 0
fi

step "Publishing"
gh release delete-asset "$tag" "BloodFlow-$version-SHA256SUMS.txt" --yes 2>/dev/null || true
gh release edit "$tag" --draft=false --latest >/dev/null
for _ in $(seq 20); do
    sleep 3
    curl -fsSL -A BloodFlow "$project/releases/latest/download/release.json" 2>/dev/null | cmp -s - "$work/release.json" && break
done
curl -fsSL -A BloodFlow "$project/releases/latest/download/release.json" | cmp - "$work/release.json" || die "the published release.json is not the one made here"
step "BloodFlow $version is out: $project/releases/tag/$tag"
