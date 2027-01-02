#!/bin/sh
# Run the ordinary Tape entry point with a private X display and virtual audio.
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
bin=$(realpath "${1:-build/linux/Tape}")
test -x "$bin"
command -v xdotool >/dev/null
tmp=$(mktemp -d /tmp/tape-synthetic.XXXXXXXX)
cleanup() {
    for pid in ${app:-} ${call:-} ${server:-} ${xvfb:-}; do kill "$pid" 2>/dev/null || true; done
    wait || true
    rm -rf "$tmp"
}
trap cleanup EXIT
cd "$tmp"
unset DISPLAY WAYLAND_DISPLAY
export HOME="$tmp" XDG_RUNTIME_DIR="$tmp" XDG_DATA_HOME="$tmp/data"
export XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache" GSETTINGS_BACKEND=memory
export DBUS_SESSION_BUS_ADDRESS="unix:path=$tmp/no-bus" GDK_BACKEND=x11
export PULSE_RUNTIME_PATH="$tmp" PULSE_SERVER="unix:$tmp/native"
${CC:-cc} -Wall -Wextra -Werror "$dir/audio.c" $(pkg-config --cflags --libs glib-2.0 libpulse-simple) -lm -o zoom

# An unrecognised local catalog blocks the startup download before any HTTP request.
mkdir -p data/tape/models meetings
printf 999999 >data/tape/models/active
cat >data/tape/settings.json <<EOF
{"root":"$tmp/meetings","ui_language":"en","updates":false,"calendar_match":false,
 "automatic":true,"linux_rules":true,"catalog":3,
 "sources":[{"label":"Zoom","app":true,"identity":"zoom","enabled":true}]}
EOF

Xvfb -displayfd 3 -nolisten tcp -screen 0 1280x960x24 3>display >xvfb.log 2>&1 &
xvfb=$!
pulseaudio -n --use-pid-file=no --exit-idle-time=-1 \
    --load="module-native-protocol-unix socket=$tmp/native" >server.log 2>&1 &
server=$!
for i in $(seq 1 50); do
    if test -s display && pactl info >/dev/null 2>&1; then break; fi
    sleep 0.1
done
test -s display && pactl info >/dev/null || { cat xvfb.log server.log; exit 1; }
export DISPLAY=":$(cat display)"
pactl load-module module-null-sink sink_name=mix >/dev/null
pactl load-module module-null-sink sink_name=voice >/dev/null
pactl load-module module-remap-source master=voice.monitor source_name=fake_mic >/dev/null
pactl set-default-source fake_mic
baseline=$(pactl list short source-outputs | wc -l)

prompt() {
    xdotool search --onlyvisible --all --pid "$app" --name '^Record the microphone and selected stream[?]$'
}
expect_no_prompt() {
    # Keep the same streams alive longer than the three-second detection delay.
    for i in $(seq 1 60); do
        kill -0 "$xvfb" "$app" "$call"
        if prompt >/dev/null; then echo "$1"; exit 1; fi
        sleep 0.1
    done
}
"$bin" >app.log 2>&1 &
app=$!
# Monitoring playback is not using a microphone, even for an enabled app.
./zoom Monitor &
call=$!
expect_no_prompt "Call prompt for a monitor source"
kill "$call"
wait "$call" 2>/dev/null || true

./zoom Zoom &
call=$!
for i in $(seq 1 120); do
    if dialog=$(prompt); then break; fi
    kill -0 "$app" "$call" || { cat app.log; exit 1; }
    sleep 0.1
done
test -n "$dialog" || { echo "No call prompt"; cat app.log; exit 1; }
timeout 3s xdotool windowfocus --sync "$dialog" key Escape
for i in $(seq 1 30); do
    if ! prompt >/dev/null; then break; fi
    sleep 0.1
done
expect_no_prompt "Call prompt remained or reappeared after Cancel"
# Only the synthetic call may be reading from the virtual devices.
test "$(pactl list short source-outputs | wc -l)" -eq "$((baseline + 1))"
test -z "$(find meetings -mindepth 1 -print -quit)"
echo "Call prompt appeared once, cancelled without recording"
