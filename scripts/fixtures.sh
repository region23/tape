#!/bin/sh
# Two non-overlapping synthetic speakers, no recording devices or network.
set -eu
cd "$(dirname "$0")/.."
dest=build/fixtures
mkdir -p "$dest"
if [ "$(uname -s)" = Linux ]; then
    # Keep both phrases under seven seconds, with speech crossing 4.5s
    # and 10s for the channel meters in the synthetic recording test.
    ext=wav
    espeak-ng -v ru+m3 -s 130 -w "$dest/first.wav" 'Сегодня мы обсуждаем этот проект. Я думаю что это хороший проект.'
    espeak-ng -v ru+m4 -s 156 -w "$dest/second.wav" 'Я думаю что следующий вторник будет хорошим днём для встречи.'
else
    ext=aiff
    /usr/bin/say -v Milena -o "$dest/first.aiff" 'Добрый день. Сегодня мы обсуждаем план проекта. Отчёт подготовим к пятнице.'
    /usr/bin/say -v Milena -o "$dest/second.aiff" 'Решили провести следующую встречу во вторник. Остальные вопросы пока открыты.'
fi
for file in "$dest/first.$ext" "$dest/second.$ext"; do
    test "$(wc -c < "$file")" -gt 32044 || { echo "No synthesis in $file" >&2; exit 1; }
done
ffmpeg -v error -y -i "$dest/first.$ext" -af 'apad' -t 14 -ar 16000 -ac 1 -f s16le "$dest/mic.pcm"
ffmpeg -v error -y -i "$dest/second.$ext" -af 'adelay=7000:all=1,apad' -t 14 -ar 16000 -ac 1 -f s16le "$dest/remote.pcm"
