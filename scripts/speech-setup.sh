#!/bin/sh
# Prepare all four local adapters and test weights. Only code and licenses ship.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
asr=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
weights=https://huggingface.co/alesha-pro/TinyASR-RU-IT/resolve/f485418f3326d2b9c07fa233f4f529b9678b3b40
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
        models/en-ru-uk.tzf.gz) url="$weights/en-ru-uk.tzf.gz" ;;
        models/TinyASR-RU-IT-LICENSE) url="$weights/LICENSE" ;;
        "$speaker") url="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/$file" ;;
        "$segment.tar.bz2") url="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/$file" ;;
        "$sherpa.tar.bz2") url="https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.29/$file" ;;
        *) url="https://raw.githubusercontent.com/dkaraush/tinyasr/$asr/$file" ;;
    esac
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
# Apply only the ARM i8mm index fix to the verified temporary source tree.
patch -p1 -F 0 < "$project/scripts/tinyasr-i8mm.patch"
echo 'd66c817ca507b1874881e31711cdfff279e9f5f7cba15fe629091cbdbc72c4da  src/kernels.rs' | shasum -a 256 --strict -c -
CARGO_HOME="$work/cargo" cargo build --release --features c-api --offline
for model in en-ru-uk.tzf silero_vad.onnx tinylid.bin; do
    gzip -dc "models/$model.gz" > "out/$model"
done
cp LICENSE out/TinyASR-LICENSE
cp models/TinyASR-RU-IT-LICENSE out/
(cd out && shasum -a 256 --strict -c "$project/scripts/asr-model.sha256")

tar -xjf "$segment.tar.bz2" "$segment/model.onnx" "$segment/LICENSE"
mv "$segment/model.onnx" out/segment.onnx
mv "$segment/LICENSE" out/Pyannote-LICENSE
mv "$speaker" out/speaker.onnx
tar -xjf "$sherpa.tar.bz2" "$sherpa/include" "$sherpa/lib/libsherpa-onnx-c-api.dylib" \
    "$sherpa/lib/libonnxruntime.1.20.1.dylib"
mv "$sherpa"/lib/*.dylib out/
"$project/scripts/echo.sh" "$work/echo"
mv echo/FastAEC/fastaec/models/fastaec_16k.onnx out/echo.onnx
mv echo/FastAEC/NOTICE out/FastAEC-NOTICE
cp LICENSE out/Apache-2.0-LICENSE
clang -O2 -Wall -Wextra -Werror -Iinclude -I"$sherpa/include" -isystem echo/onnxruntime/include/onnxruntime/core/session \
    "$project/native/speech_asr.c" "$project/native/speech_echo.c" target/release/libtinyasr.a \
    out/libonnxruntime.1.20.1.dylib -Lout -lsherpa-onnx-c-api -Wl,-dead_strip,-rpath,@loader_path -o out/tape-asr
clang -O2 -Wall -Wextra -Werror -I"$sherpa/include" "$project/native/speech_speakers.c" \
    -Lout -lsherpa-onnx-c-api -Wl,-rpath,@loader_path -o out/tape-speakers
"$project/scripts/redim.sh"
cp -p "$project/build/redim/redimnet2-b2.onnx" "$project/build/redim/ReDimNet2-LICENSE" out/
clang -O2 -Wall -Wextra -Werror -isystem echo/onnxruntime/include/onnxruntime/core/session \
    "$project/native/speech_redim.c" out/libonnxruntime.1.20.1.dylib -Wl,-rpath,@loader_path -o out/tape-redim
"$project/scripts/nemotron.sh" macos "$work/out"
mkdir -p "$project/.speech"
# The former echo canceller.
rm -f "$project/.speech/echo.gguf" "$project/.speech/LocalVQE-LICENSE"
cp -p out/* "$project/.speech/"
echo "Ready: $project/.speech"
