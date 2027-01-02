#!/bin/sh
# Stage the signed runtime separately from downloaded model data.
set -eu
cd "$(dirname "$0")/.."
case "$1" in
    macos)
        src=.speech
        dst=${2:?Missing application resource directory}
        ;;
    windows)
        src=build/windows-ml
        dst=build/windows/.speech
        ;;
    linux)
        src=build/linux-ml
        dst=build/linux/.speech
        if [ "${2:-}" != --check ]; then dst=${2:-"$dst"}; fi
        ;;
    *) exit 2 ;;
esac
files=$(awk -v os="$1" '$1 == "all" || $1 == os {print $2}' scripts/speech-runtime.txt)
[ -n "$files" ] && [ ! -L "$dst" ] || exit 1
if [ "${2:-}" != --check ]; then
    for file in $files; do
        test -s "$src/$file" || { echo "Missing adapter or license $src/$file" >&2; exit 1; }
    done
    mkdir -p "$dst"
    if [ "$1" = windows ]; then
        # Older cross builds staged the weights in this same directory.
        for file in en-ru-uk.tzf silero_vad.onnx tinylid.bin segment.onnx speaker.onnx echo.onnx redimnet2-b2.onnx nemotron-q8.gguf; do
            rm -f "$dst/$file"
        done
    fi
    for file in $files; do
        [ ! -L "$dst/$file" ] && [ ! -d "$dst/$file" ] || exit 1
        cp -p "$src/$file" "$dst/"
    done
fi
# Fail closed on missing files, unlisted data and symlinks in the release tree.
for file in $files; do
    test -s "$dst/$file" && [ -f "$dst/$file" ] && [ ! -L "$dst/$file" ] || {
        echo "Missing or invalid $dst/$file" >&2; exit 1
    }
done
if [ "$(find "$dst" -mindepth 1 | wc -l)" -ne "$(printf '%s\n' "$files" | wc -l)" ]; then
    echo "Unexpected files in $dst. Only the speech runtime and licenses belong in a package." >&2
    exit 1
fi
