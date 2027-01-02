#!/bin/sh
# Native GTK desktop build. Rebuild speech by default for new or updated checkouts.
set -eu
cd "$(dirname "$0")/.."
case "$(uname -sm)" in
    "Linux x86_64"|"Linux aarch64") ;;
    *) echo "Use Linux x86_64 or aarch64 with glibc." >&2; exit 1 ;;
esac
case "$(blood --version)" in
    "blood 0.0.30 "*) ;;
    *) echo "Tape requires Blood 0.0.30." >&2; exit 1 ;;
esac
pkg-config --print-errors --exists gtk+-3.0 libsecret-1 gstreamer-1.0 libpulse 'libecal-2.0 >= 3.48' json-glib-1.0
command -v espeak-ng >/dev/null || { echo "Install espeak-ng for the demo voices." >&2; exit 1; }
ffmpeg -v error -encoders | grep -qw libmp3lame || { echo "Install FFmpeg with libmp3lame." >&2; exit 1; }
export BLOOD_CC="$PWD/scripts/linux-cc.sh" BLOOD_CPU=generic
case "${1:-}" in
    "") scripts/linux-speech.sh ;;
    --reuse-speech) ;;
    *) echo "Usage: $0 [--reuse-speech]" >&2; exit 2 ;;
esac
scripts/copy-speech.sh linux
scripts/fixtures.sh
mkdir -p build/linux/fixtures
cp build/fixtures/mic.pcm build/fixtures/remote.pcm build/linux/fixtures/
blood build -o build/linux/Tape
for file in build/linux/Tape build/linux/.speech/tape-*; do
    test -x "$file" && ldd "$file" > build/linux-deps.log && ! grep -q 'not found' build/linux-deps.log ||
        { echo "Wrong architecture or missing libraries for $file" >&2; exit 1; }
done
echo "$PWD/build/linux/Tape"
