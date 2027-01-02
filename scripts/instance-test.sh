#!/bin/sh
# macOS. Run with Tape closed. No process is killed, even if a check fails.
set -eu
cd "$(dirname "$0")/.."
app=${TAPE_APP:-"$PWD/build/Tape.app"}
bin="$app/Contents/MacOS/Tape"
test -x "$bin"
out=$(mktemp -d "$PWD/build/instance.XXXXXX")
models=${TAPE_MODELS_DIR:-"$PWD/.speech"}
test -s "$models/en-ru-uk.tzf"
open_fixture() {
    open --env "HOME=$out" --env "TAPE_MODELS_DIR=$models" "$@"
}
echo "Synthetic run in $out"
open_fixture -n -W "$app" --args --smoke "$out/first" &
launcher=$!
for i in $(seq 1 100); do
    if [ -f "$out/first/recording.png" ]; then break; fi
    if ! kill -0 "$launcher" 2>/dev/null; then echo "Close Tape before testing." >&2; exit 1; fi
    sleep 0.2
done
test -s "$out/first/recording.png"
# Exercise LaunchServices, a forced new instance and direct execution.
open_fixture "$app" --args --smoke "$out/reopen"
open_fixture -n -W "$app" --args --smoke "$out/forced"
status=0
HOME="$out" TAPE_MODELS_DIR="$models" "$bin" --smoke "$out/direct" || status=$?
test "$status" = 3
test ! -e "$out/direct"
test ! -e "$out/reopen"
test ! -e "$out/forced"
echo "Duplicate launches rejected before creating their output folders."
wait "$launcher"
test -s "$out/first/verified.txt"
cmp "$out/first/idle.png" "$out/first/idle-after-ready.png"
cat "$out/first/verified.txt"
