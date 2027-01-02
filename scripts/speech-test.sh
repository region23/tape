#!/bin/sh
# Native integration test. Isolate synthetic audio and use Tape's own
# pinned manifest without linking AppKit, a calendar or any capture APIs.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
work=$(mktemp -d "${TMPDIR:-/tmp}/tape-speech-test.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
cp "$project/speech.blood" "$project/itn.blood" "$project/speech_tests.blood" "$project/itn_tests.blood" .
printf 'Package { name: "tape", toolchain: "0.0.30" }\n' > package.blood
/usr/bin/say -v Milena -o ru.aiff 'Коллеги, добрый день. Мы решили провести встречу в четверг в десять утра.'
/usr/bin/say -v Samantha -o en.aiff 'Good morning everyone. Our team decided to meet on Thursday at ten.'
/usr/bin/say -v Lesya -o uk.aiff 'Наступна зустріч відбудеться в четвер о третій годині.'
/usr/bin/say -v Daniel -o daniel.aiff 'Thanks very much for the reminder. I will prepare the documents and send the report to everyone by Wednesday night.'
for clip in ru en uk daniel; do
    ffmpeg -loglevel error -i "$clip.aiff" -ar 16000 -ac 1 -fflags +bitexact "$clip.wav"
    test "$(stat -f %z "$clip.wav")" -gt 32044
done
ffmpeg -loglevel error -i en.wav -i daniel.wav \
    -filter_complex '[0:a][1:a][0:a][1:a]concat=n=4:v=0:a=1' -ar 16000 -ac 1 -fflags +bitexact meeting.wav
ffmpeg -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 3 -fflags +bitexact silent.wav
ffmpeg -loglevel error -i ru.wav -i en.wav -filter_complex '[0:a][1:a]concat=n=2:v=0:a=1' \
    -ar 16000 -ac 1 -fflags +bitexact mixed.wav
ffmpeg -loglevel error -i mixed.wav -i uk.wav -filter_complex '[0:a][1:a]concat=n=2:v=0:a=1' \
    -ar 16000 -ac 1 -fflags +bitexact trilingual.wav
# The other side talks over the owner through loudspeakers in a room.
/usr/bin/say -v Milena -o far.aiff 'Нужно закончить подготовку презентации для заказчика. Финансовый отдел просит уменьшить расходы на рекламу в январе. Отправьте список вопросов до конца рабочего дня.'
ffmpeg -loglevel error -i far.aiff -af 'aresample=16000,asetrate=13120,aresample=16000,atempo=1.2195,apad' \
    -t 14 -ar 16000 -ac 1 -fflags +bitexact echo-remote.wav
ffmpeg -loglevel error -i echo-remote.wav -i ru.wav -filter_complex \
    '[0:a]volume=2,asoftclip=type=tanh,aecho=0.9:0.9:23|41|67:0.4|0.3|0.2,adelay=80:all=1[e];[1:a]adelay=4000:all=1,volume=0.7[m];[e][m]amix=inputs=2:normalize=0,apad' \
    -t 14 -ar 16000 -ac 1 -fflags +bitexact echo-mic.wav
TAPE_SPEECH_FIXTURES="$work" TAPE_SPEECH_DIR="$project/.speech" \
    blood test --engine native --show-output --timeout 120
cd "$project"
TAPE_SYNTHETIC_PROFILES="$work" TAPE_SPEECH_DIR="$project/.speech" \
    blood test --engine native -k "synthetic profile comparison" --timeout 120
