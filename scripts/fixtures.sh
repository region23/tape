#!/bin/sh
# Two non-overlapping synthetic speakers, no recording devices or network.
set -eu
cd "$(dirname "$0")/.."
dest=build/fixtures
mkdir -p "$dest"
/usr/bin/say -v Milena -o "$dest/first.aiff" 'Добрый день. Сегодня мы обсуждаем план проекта. Отчёт подготовим к пятнице.'
/usr/bin/say -v Milena -o "$dest/second.aiff" 'Решили провести следующую встречу во вторник. Остальные вопросы пока открыты.'
for file in "$dest/first.aiff" "$dest/second.aiff"; do
    test "$(stat -f %z "$file")" -gt 32044 || { echo "No synthesis from macOS Milena." >&2; exit 1; }
done
ffmpeg -v error -y -i "$dest/first.aiff" -af 'apad' -t 14 -ar 16000 -ac 1 -f s16le "$dest/mic.pcm"
ffmpeg -v error -y -i "$dest/second.aiff" -af 'adelay=7000:all=1,apad' -t 14 -ar 16000 -ac 1 -f s16le "$dest/remote.pcm"
