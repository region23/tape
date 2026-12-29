#!/bin/sh
# Generate the registration file in build/ only. Never edit a Chrome profile.
set -eu
cd "$(dirname "$0")/.."
app="${1:-$PWD/build/Tape.app}"
bindir="$(cd "$app/Contents/MacOS" && pwd -P)"
test -x "$bindir/Tape"
test -x "$bindir/tape-bridge"
mkdir -p build
out="$PWD/build/local.tape.recorder.json"
plutil -create xml1 "$out"
plutil -insert name -string local.tape.recorder "$out"
plutil -insert description -string "Tape Native Messaging" "$out"
plutil -insert type -string stdio "$out"
plutil -insert path -string "$bindir/tape-bridge" "$out"
plutil -insert allowed_origins -json '["chrome-extension://aimbokoelmpgkedcdpiemkobebllelkj/"]' "$out"
plutil -convert json "$out"
echo "$out"
