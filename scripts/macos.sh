#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case "$(blood --version)" in
    "blood 0.0.26 "*) ;;
    *) echo "Tape requires Blood 0.0.26." >&2; exit 1 ;;
esac
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
for dep in tape-asr tape-speakers en-ru-uk.tzf silero_vad.onnx segment.onnx speaker.onnx; do
    test -s ".speech/$dep" || { echo "Run scripts/speech-setup.sh first." >&2; exit 1; }
done
command -v ffmpeg >/dev/null || { echo "Missing FFmpeg with libmp3lame." >&2; exit 1; }
app="$PWD/build/Tape.app"
dst="$app/Contents"
mkdir -p "$dst/MacOS" "$dst/Resources/.speech" "$dst/Resources/fixtures"
blood build -o "$dst/MacOS/Tape"
scripts/bridge.sh "$dst/MacOS/tape-bridge"
plutil -lint native/Info.plist
cp native/Info.plist "$dst/"
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
plutil -replace CFBundleShortVersionString -string "$version" "$dst/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$dst/Info.plist"
cp native/Tape.icns LICENSE THIRD_PARTY.md "$dst/Resources/"
cp -p .speech/* "$dst/Resources/.speech/"
if [ ! -s build/fixtures/mic.pcm ] || [ ! -s build/fixtures/remote.pcm ]; then
    scripts/fixtures.sh
fi
cp build/fixtures/mic.pcm build/fixtures/remote.pcm "$dst/Resources/fixtures/"
for file in "$dst/Resources/.speech/"*.dylib "$dst/Resources/.speech/"tape-*; do
    codesign --force --sign - "$file"
done
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
echo "$app"
