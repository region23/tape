#!/bin/sh
# Fetch FastAEC, the echo canceller, and the C header of ONNX Runtime that runs
# it. The runtime itself comes with sherpa-onnx.
# Usage: echo.sh CACHE [--runtime-only]
set -eu
list=$(cd "$(dirname "$0")" && pwd)/echo.sha256
fast=86e89edb97c721ac4b1857d2c18a2c046113aada
runtime=5c1b7ccbff7e5141c1da7a9d963d660e5741c319
mkdir -p "$1"
cd "$1"
if [ "${2:-}" = --runtime-only ]; then
    awk '$2 !~ /\.onnx$/' "$list" > runtime.sha256
    list=runtime.sha256
fi
: > downloads
while read -r hash file; do
    if [ -f "$file" ] && printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c - >/dev/null 2>&1; then
        continue
    fi
    if [ -n "${TAPE_SPEECH_ARCHIVES:-}" ]; then
        mkdir -p "$(dirname "$file")"
        cp "$TAPE_SPEECH_ARCHIVES/$file" "$file"
        continue
    fi
    case "$file" in
        FastAEC/*) url="https://raw.githubusercontent.com/realtime-ai/FastAEC/$fast/${file#FastAEC/}" ;;
        *) url="https://raw.githubusercontent.com/microsoft/onnxruntime/$runtime/${file#onnxruntime/}" ;;
    esac
    printf 'url = "%s"\noutput = "%s"\n' "$url" "$file" >> downloads
done < "$list"
if [ -s downloads ]; then
    curl -fsSL --create-dirs --parallel --parallel-max 4 --retry 2 --max-time 300 --proto '=https' -K downloads
fi
rm downloads
shasum -a 256 --strict --quiet -c "$list"
