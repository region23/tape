#!/bin/sh
# Offline GTK and audio regression checks. Start private virtual devices only.
set -eu
cd "$(dirname "$0")/.."
export BLOOD_CC="$PWD/scripts/linux-cc.sh" BLOOD_CPU=generic
blood check
blood lint
blood test
mkdir -p build/linux
blood build -o build/linux/Tape
native/linux/tests/audio.sh
native/linux/tests/call-ui.sh
native/linux/tests/login.sh
native/linux/tests/calendar.sh build/linux/Tape
out=$(mktemp -d "$PWD/build/linux-test.XXXXXXXX")
export HOME="$out" XDG_DATA_HOME="$out/data" XDG_CONFIG_HOME="$out/config" XDG_CACHE_HOME="$out/cache"
echo "Test output: $out"
for lang in ru en; do
    export TAPE_SMOKE_LANG="$lang"
    for scenario in about speakers speakers model-progress; do
        xvfb-run -a build/linux/Tape --smoke "$out/$lang-$scenario" "$scenario"
    done
    test -s "$out/$lang-speakers/speakers-restart.png"
    test -s "$out/$lang-model-progress/verified.txt"
done
if [ -n "${TAPE_MODELS_DIR:-}" ]; then
    scripts/copy-speech.sh linux --check
    test -s build/linux/fixtures/mic.pcm
    test -s build/linux/fixtures/remote.pcm
    xvfb-run -a build/linux/Tape --smoke "$out/full"
    cat "$out/full/verified.txt"
fi
