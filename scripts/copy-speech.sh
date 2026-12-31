#!/bin/sh
# Copy a complete, explicitly requested set of local speech models.
set -eu
cd "$(dirname "$0")/.."
case "$1" in
    macos)
        src=.speech
        dst=${2:?Missing application resource directory}
        suffix=
        libs="libonnxruntime.1.20.1.dylib libsherpa-onnx-c-api.dylib"
        ;;
    windows)
        src=build/windows-ml
        dst=build/windows/.speech
        suffix=.exe
        libs="onnxruntime.dll onnxruntime_providers_shared.dll sherpa-onnx-c-api.dll"
        ;;
    *) exit 2 ;;
esac
asr_manifest=$PWD/scripts/asr-model.sha256
(cd "$src" && shasum -a 256 --strict -c "$asr_manifest") || {
    echo "Expected TinyASR-RU-IT. Refresh the speech models before packaging." >&2
    exit 1
}
required="tape-asr$suffix tape-speakers$suffix en-ru-uk.tzf TinyASR-RU-IT-LICENSE tinylid.bin silero_vad.onnx segment.onnx speaker.onnx echo.onnx
    Apache-2.0-LICENSE FastAEC-NOTICE Pyannote-LICENSE TinyASR-LICENSE $libs"
extra="tape-redim$suffix redimnet2-b2.onnx ReDimNet2-LICENSE tape-nemotron$suffix nemotron-q8.gguf
    Nemotron-LICENSE Nemotron-NOTICE speech-LICENSE ggml-LICENSE"
if [ "${TAPE_VOICE_MODELS:-0}" = 1 ]; then
    required="$required $extra"
    manifest=$PWD/scripts/redim.sha256
    (cd "$src" && shasum -a 256 --strict -c "$manifest")
    echo "336df6350dce2ea5ff06aa6e2b249d331a859ced13305fbb45c44bdb3c0abe20  $src/nemotron-q8.gguf" | shasum -a 256 --strict -c -
fi
for file in $required; do
    test -s "$src/$file" || { echo "Missing $src/$file. Check the TAPE_VOICE_MODELS build option." >&2; exit 1; }
done
mkdir -p "$dst"
for file in $required; do cp -p "$src/$file" "$dst/"; done
# The Windows staging directory is reused across builds.
if [ "$1" = windows ] && [ "${TAPE_VOICE_MODELS:-0}" != 1 ]; then
    for file in $extra; do rm -f "$dst/$file"; done
fi
