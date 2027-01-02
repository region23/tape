#!/bin/sh
# A private PulseAudio server with no ALSA modules. Optional second pass in
# a device-free Ubuntu 24.04 container: dbus-run-session -- ./audio.sh pipewire
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d /tmp/tape-synthetic.XXXXXXXX)
cleanup() {
    for pid in ${noise:-} ${mic:-} ${server:-} ${wp:-} ${pw:-}; do kill "$pid" 2>/dev/null || true; done
    wait || true
    rm -rf "$tmp"
}
trap cleanup EXIT
cd "$tmp"
export HOME="$tmp" PULSE_RUNTIME_PATH="$tmp" XDG_RUNTIME_DIR="$tmp" PULSE_SERVER="unix:$tmp/native"
${CC:-cc} -Wall -Wextra -Werror "$dir/audio.c" $(pkg-config --cflags --libs glib-2.0 libpulse-simple) -lm -o test-audio
for hz in 440 650 880; do
    ffmpeg -loglevel error -f lavfi -i "sine=frequency=$hz:sample_rate=16000:duration=30" "$hz.wav"
done
if [ "${1:-}" = pipewire ]; then
    test ! -e /dev/snd && test -f /usr/share/wireplumber/wireplumber.conf || exit 1
    export XDG_CONFIG_HOME="$tmp/.config" PIPEWIRE_RUNTIME_DIR="$tmp" PIPEWIRE_REMOTE=pipewire-0
    mkdir -p .config/wireplumber/main.lua.d
    sed '/name = bluetooth.lua/d' /usr/share/wireplumber/wireplumber.conf > .config/wireplumber/wireplumber.conf
    echo 'alsa_monitor.enabled = false' > .config/wireplumber/main.lua.d/51-alsa.lua
    pipewire >pw.log 2>&1 &
    pw=$!
    sleep 0.3
    wireplumber >wp.log 2>&1 &
    wp=$!
    pipewire-pulse >server.log 2>&1 &
    server=$!
    sleep 0.5
else
    pulseaudio -n --use-pid-file=no --exit-idle-time=-1 \
        --load="module-native-protocol-unix socket=$tmp/native" >server.log 2>&1 &
    server=$!
fi
for i in $(seq 1 50); do
    if pactl info >/dev/null 2>&1; then break; fi
    sleep 0.05
done
pactl info >/dev/null || { cat server.log; exit 1; }
pactl load-module module-null-sink sink_name=mix
pactl load-module module-null-sink sink_name=voice
pactl load-module module-remap-source master=voice.monitor source_name=fake_mic
pactl set-default-source mix.monitor
paplay -d voice --client-name=Microphone 880.wav &
mic=$!
paplay -d mix --client-name=Unrelated 650.wav &
noise=$!
timeout 20s ./test-audio
kill -0 "$noise" "$mic"
