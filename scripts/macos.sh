#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
case "$(blood --version)" in
    "blood 0.0.26 "*) ;;
    *) echo "Tape requires Blood 0.0.26." >&2; exit 1 ;;
esac
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
for dep in tape-asr tape-speakers en-ru-uk.tzf silero_vad.onnx tinylid.bin segment.onnx speaker.onnx echo.onnx; do
    test -s ".speech/$dep" || { echo "Run scripts/speech-setup.sh first." >&2; exit 1; }
done
command -v ffmpeg >/dev/null || { echo "Missing FFmpeg with libmp3lame." >&2; exit 1; }
app="$PWD/build/Tape.app"
if [ "${TAPE_VARIANT:-}" = preview ]; then app="$PWD/build/preview/Tape.app"; fi
dst="$app/Contents"
rm -rf "$app"
mkdir -p "$dst/MacOS" "$dst/Resources/.speech" "$dst/Resources/fixtures"
blood build -o "$dst/MacOS/Tape"
plutil -lint native/Info.plist
cp native/Info.plist "$dst/"
cp -R native/en.lproj native/ru.lproj "$dst/Resources/"
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
plutil -replace CFBundleShortVersionString -string "$version" "$dst/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$dst/Info.plist"
cp native/Tape.icns LICENSE THIRD_PARTY.md "$dst/Resources/"
scripts/copy-speech.sh macos "$dst/Resources/.speech"
if [ ! -s build/fixtures/mic.pcm ] || [ ! -s build/fixtures/remote.pcm ]; then
    scripts/fixtures.sh
fi
cp build/fixtures/mic.pcm build/fixtures/remote.pcm "$dst/Resources/fixtures/"
# Tape is arm64 only, the downloaded libraries are universal.
for file in "$dst/Resources/.speech/"*.dylib; do
    if lipo "$file" -verify_arch x86_64; then lipo "$file" -thin arm64 -output "$file"; fi
done
if [ -n "${TAPE_SIGN:-}" ]; then
    # Rust archive debug symbols can include absolute paths to the build tree.
    xcrun strip -S "$dst/Resources/.speech/tape-asr"
    if LC_ALL=C grep -rlaF "$HOME/" "$dst/MacOS" "$dst/Resources/.speech"; then
        echo "Release files contain a path inside the build user's home directory." >&2
        exit 1
    fi
fi
# Local builds are ad hoc. A release passes its Developer ID in TAPE_SIGN.
sign() {
    if [ -n "${TAPE_SIGN:-}" ]; then codesign --force --options runtime --timestamp --sign "$TAPE_SIGN" "$@"
    else codesign --force --sign - "$@"; fi
}
for file in "$dst/Resources/.speech/"*.dylib "$dst/Resources/.speech/"tape-*; do
    sign "$file"
done
sign --entitlements native/Tape.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "$app"
