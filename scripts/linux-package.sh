#!/bin/sh
# Build an Ubuntu .deb from the native build, with no install scripts, model
# weights, recordings or per-user data. List payloads explicitly.
set -eu
umask 022
cd "$(dirname "$0")/.."
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
test -n "$version"
version="$version-3"
arch=$(dpkg --print-architecture)
case "$arch:$(uname -m)" in
    amd64:x86_64|arm64:aarch64) ;;
    *) echo "Expected a native Ubuntu amd64 or arm64 build." >&2; exit 1 ;;
esac
scripts/copy-speech.sh linux --check
root=$(mktemp -d "$PWD/build/tape-deb.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
chmod 755 "$root"
app=$root/usr/lib/tape-recorder
share=$root/usr/share
mkdir -p "$root/DEBIAN" "$app/fixtures" "$share/doc/tape-recorder" "$root/usr/bin"
install -m 755 build/linux/Tape "$app/Tape"
ln -s ../lib/tape-recorder/Tape "$root/usr/bin/tape-recorder"
cp -R build/linux/.speech "$app/"
chmod 755 "$app/.speech" "$app"/.speech/tape-*
chmod 644 "$app"/.speech/*.so "$app"/.speech/*-LICENSE "$app"/.speech/*-NOTICE
for channel in mic remote; do
    file=build/linux/fixtures/$channel.pcm
    test "$(wc -c < "$file")" -eq 448000
    install -m 644 "$file" "$app/fixtures/"
done
install -Dm644 native/linux/local.tape.recorder.desktop "$share/applications/local.tape.recorder.desktop"
install -Dm644 design/Tape-app-icon.svg "$share/icons/hicolor/scalable/apps/local.tape.recorder.svg"
install -m 644 LICENSE "$share/doc/tape-recorder/copyright"
install -m 644 THIRD_PARTY.md docs/linux.md "$share/doc/tape-recorder/"
cat > "$root/DEBIAN/control" <<CONTROL
Package: tape-recorder
Version: $version
Architecture: $arch
Installed-Size: $(du -sk "$root/usr" | cut -f1)
Maintainer: Tape <region23@users.noreply.github.com>
Homepage: https://github.com/region23/tape
Section: sound
Priority: optional
Depends: libc6 (>= 2.39), libstdc++6, libgtk-3-0t64, adwaita-icon-theme, librsvg2-common, libsecret-1-0, libpulse0, libgstreamer1.0-0, gstreamer1.0-plugins-base, gstreamer1.0-plugins-good, gstreamer1.0-pulseaudio, ffmpeg, curl, ca-certificates, libecal-2.0-3, libedataserver-1.2-27t64, libical3t64, libjson-glib-1.0-0
Recommends: evolution-data-server
Description: Tape meeting recorder and local transcription
 Records a selected playback stream and microphone or imports local media.
 Speech models are downloaded separately on first launch.
CONTROL
out="build/tape-recorder_${version}_${arch}.deb"
dpkg-deb --root-owner-group -Zxz -z6 --build "$root" "$out"
sha256sum "$out"
