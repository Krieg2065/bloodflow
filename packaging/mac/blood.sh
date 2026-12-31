#!/bin/sh
# Runs blood on the Mac half of the app: packaging/mac/blood.sh check|test|build ... (arguments as for blood).
#
# Blood 0.0.28 compiles every @c_fn callback into every program, so with src/win loaded each Mac build is
# refused over Windows functions. package.blood cannot name files per system, and Blood refuses symlinked
# folders, so this copies everything but src/win and src/main.blood to build/mac-src and runs there.
# Edit the originals: the copy is replaced on every run.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
tree="$root/build/mac-src"
from=$(pwd)

command -v blood >/dev/null || PATH="$HOME/.blood/bin:$PATH"
command -v blood >/dev/null || { echo "blood.sh: blood is not on PATH" >&2; exit 1; }

mkdir -p "$tree"
rsync -a --delete --exclude /src/win --exclude /src/main.blood \
    "$root/src" "$root/assets" "$root/tests" "$root/vendor" "$tree/"
sed 's/entry: "tinydictate.main"/entry: "tinydictate.mac.app.main"/' "$root/package.blood" > "$tree/package.blood.new"
cmp -s "$tree/package.blood.new" "$tree/package.blood" || cp "$tree/package.blood.new" "$tree/package.blood"
rm "$tree/package.blood.new"
# Without the lock the copy is refused: "needs blood pkg lock".
cmp -s "$root/package.lock" "$tree/package.lock" || cp "$root/package.lock" "$tree/package.lock"

# `-o` is relative to where the caller stands.
n=$#
output=0
while [ "$n" -gt 0 ]; do
    arg=$1
    shift
    if [ "$output" = 1 ]; then
        case $arg in /*) ;; *) arg="$from/$arg" ;; esac
    fi
    if [ "$arg" = -o ]; then output=1; else output=0; fi
    set -- "$@" "$arg"
    n=$((n - 1))
done

cd "$tree"
exec blood "$@"
