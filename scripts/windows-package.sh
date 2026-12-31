#!/bin/sh
# Pack build/windows for a release. FFmpeg is GPL and stays a separate install.
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
[ -n "$version" ] || { echo "No version in about.blood" >&2; exit 1; }
asr_manifest=$PWD/scripts/asr-model.sha256
(cd build/windows/.speech && shasum -a 256 --strict -c "$asr_manifest")
for file in Tape.exe fixtures/mic.pcm fixtures/remote.pcm .speech/tape-asr.exe .speech/tape-speakers.exe \
    .speech/onnxruntime.dll .speech/sherpa-onnx-c-api.dll .speech/en-ru-uk.tzf .speech/silero_vad.onnx \
    .speech/tinylid.bin .speech/segment.onnx .speech/speaker.onnx .speech/echo.onnx; do
    test -s "build/windows/$file" || { echo "Missing build/windows/$file, see docs/windows.md" >&2; exit 1; }
done
# Compilers may embed the paths of this computer.
if grep -rlaF "$HOME" build/windows/Tape.exe build/windows/.speech; then
    echo "These files contain the path of your home folder" >&2; exit 1
fi
out="$PWD/build/release/$version"
zip="$out/Tape-$version-windows-x64.zip"
mkdir -p "$out"
rm -f "$zip"
cp LICENSE THIRD_PARTY.md build/windows/
(cd build/windows && zip -qr -X "$zip" Tape.exe LICENSE THIRD_PARTY.md .speech fixtures -x '*.DS_Store')
sha=$(shasum -a 256 "$zip" | cut -d ' ' -f 1)
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/" scripts/scoop.json.in > "$out/tape.json"
plutil -convert json -o /dev/null "$out/tape.json"
echo "$zip"
echo "$out/tape.json"
