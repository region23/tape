#!/bin/sh
# Native integration test. Isolate synthetic audio and use Tape's own
# pinned manifest without linking AppKit, a calendar or any capture APIs.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/tape-speech-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
cp "$project/speech.blood" "$project/speech_tests.blood" .
printf 'Package { name: "tape", toolchain: "0.0.26" }\n' > package.blood
/usr/bin/say -v Milena -o ru.aiff 'Коллеги, добрый день. Мы решили провести встречу в четверг в десять утра.'
/usr/bin/say -v Samantha -o en.aiff 'Good morning everyone. Our team decided to meet on Thursday at ten.'
/usr/bin/say -v Daniel -o daniel.aiff 'Thanks very much for the reminder. I will prepare the documents and send the report to everyone by Wednesday night.'
for clip in ru en daniel; do
    ffmpeg -loglevel error -i "$clip.aiff" -ar 16000 -ac 1 -fflags +bitexact "$clip.wav"
    test "$(stat -f %z "$clip.wav")" -gt 32044
done
ffmpeg -loglevel error -i en.wav -i daniel.wav \
    -filter_complex '[0:a][1:a][0:a][1:a]concat=n=4:v=0:a=1' -ar 16000 -ac 1 -fflags +bitexact meeting.wav
ffmpeg -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 3 -fflags +bitexact silent.wav
ffmpeg -loglevel error -i ru.wav -i en.wav -filter_complex '[0:a][1:a]concat=n=2:v=0:a=1' \
    -ar 16000 -ac 1 -fflags +bitexact mixed.wav
TAPE_SPEECH_FIXTURES="$work" TAPE_SPEECH_DIR="$project/.speech" \
    blood test --engine native --show-output --timeout 120
cd "$project"
TAPE_SYNTHETIC_PROFILES="$work" TAPE_SPEECH_DIR="$project/.speech" \
    blood test --engine native -k "synthetic profile comparison" --timeout 120
