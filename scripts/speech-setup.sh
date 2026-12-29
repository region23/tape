#!/bin/sh
# Install only Tape's two local CPU adapters. No global installation.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
asr=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
sherpa=sherpa-onnx-v1.12.29-onnxruntime-1.20.1-osx-universal2-shared
segment=sherpa-onnx-pyannote-segmentation-3-0
speaker=wespeaker_en_voxceleb_resnet34.onnx
work=$(mktemp -d "${TMPDIR:-/tmp}/tape-asr.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir -p src/lid include models out
# Match LSMinimumSystemVersion. Without this the adapters need the build machine's macOS.
export MACOSX_DEPLOYMENT_TARGET=26.0
while read -r hash file; do
    case "$file" in
        "$speaker") release=speaker-recongition-models ;;
        "$segment.tar.bz2") release=speaker-segmentation-models ;;
        "$sherpa.tar.bz2") release=v1.12.29 ;;
        *) release= ;;
    esac
    if [ -n "$release" ]; then
        url="https://github.com/k2-fsa/sherpa-onnx/releases/download/$release/$file"
    else
        url="https://raw.githubusercontent.com/dkaraush/tinyasr/$asr/$file"
    fi
    if [ -n "${TAPE_SPEECH_ARCHIVES:-}" ]; then
        cp "$TAPE_SPEECH_ARCHIVES/$file" "$file"
    else
        printf 'url = "%s"\noutput = "%s"\n' "$url" "$file" >> downloads
    fi
done < "$project/scripts/speech.sha256"
if [ -f downloads ]; then
    curl -fsSL --parallel --parallel-max 4 --retry 2 --max-time 300 --proto '=https' -K downloads
fi
shasum -a 256 --strict -c "$project/scripts/speech.sha256"
CARGO_HOME="$work/cargo" cargo build --release --features c-api --offline
clang -O2 -Wall -Wextra -Werror -Iinclude "$project/native/speech_asr.c" \
    target/release/libtinyasr.a -o out/tape-asr
for model in en-ru-uk.tzf silero_vad.onnx; do
    gzip -dc "models/$model.gz" > "out/$model"
done
cp LICENSE out/TinyASR-LICENSE

tar -xjf "$segment.tar.bz2" "$segment/model.onnx" "$segment/LICENSE"
mv "$segment/model.onnx" out/segment.onnx
mv "$segment/LICENSE" out/Pyannote-LICENSE
mv "$speaker" out/speaker.onnx
tar -xjf "$sherpa.tar.bz2" "$sherpa/include" "$sherpa/lib/libsherpa-onnx-c-api.dylib" \
    "$sherpa/lib/libonnxruntime.1.20.1.dylib"
mv "$sherpa"/lib/*.dylib out/
clang -O2 -Wall -Wextra -Werror -I"$sherpa/include" "$project/native/speech_speakers.c" \
    -Lout -lsherpa-onnx-c-api -Wl,-rpath,@loader_path -o out/tape-speakers
mkdir -p "$project/.speech"
cp -p out/* "$project/.speech/"
echo "Ready: $project/.speech"
