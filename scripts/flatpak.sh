#!/bin/bash
# Export one native Ubuntu 24.04 build to Tape's own staging repository.
set -euo pipefail
cd "$(dirname "$0")/.."
id=io.github.region23.Tape
arch=$(flatpak --default-arch)
case "$arch" in x86_64|aarch64) ;; *) echo "Unsupported architecture $arch" >&2; exit 1 ;; esac
test -x build/linux/Tape || { echo "Run scripts/linux.sh first" >&2; exit 1; }
scripts/copy-speech.sh linux --check
work=$(mktemp -d "$PWD/build/flatpak.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
stage=$work/stage
app=$stage/files
# The executable is already built. Only the platform is needed here.
flatpak build-init --arch="$arch" "$stage" "$id" org.gnome.Platform org.gnome.Platform 51
mkdir -p "$app/bin" "$app/lib/tape-recorder/fixtures"
install -m755 build/linux/Tape "$app/lib/tape-recorder/"
cp -R build/linux/.speech "$app/lib/tape-recorder/"
for file in build/linux/fixtures/{mic,remote}.pcm; do
    test "$(wc -c < "$file")" -eq 448000
    install -m644 "$file" "$app/lib/tape-recorder/fixtures/"
done
ln -s ../lib/tape-recorder/Tape "$app/bin/tape-recorder"
install -Dm644 LICENSE "$app/share/licenses/$id/LICENSE"
install -Dm644 THIRD_PARTY.md "$app/share/licenses/$id/THIRD_PARTY.md"

# GNOME provides GTK, libsecret, GStreamer, PulseAudio, curl and FFmpeg.
# Include only the missing EDS client libraries and their ABI dependencies.
lib=/usr/lib/$(dpkg-architecture -qDEB_HOST_MULTIARCH)
for so in libecal-2.0.so.3 libedataserver-1.2.so.27 libcamel-1.2.so.64 \
          libical-glib.so.3 libical.so.3 libxml2.so.2 libicu{data,i18n,uc}.so.74; do
    install -m644 "$lib/$so" "$app/lib/$so"
    pkg=$(dpkg-query -S "$(readlink -f "$lib/$so")" | cut -d: -f1)
    install -Dm644 "/usr/share/doc/$pkg/copyright" "$app/share/licenses/$pkg/copyright"
    dpkg-query -W -f='${source:Package} ${source:Version}\n' "$pkg" >> "$work/sources"
done
sort -u "$work/sources" > "$app/share/licenses/sources.txt"
install -d "$app/share/glib-2.0/schemas"
cp /usr/share/glib-2.0/schemas/org.gnome.Evolution.DefaultSources.gschema.xml "$app/share/glib-2.0/schemas/"
install -Dm644 /usr/share/doc/evolution-data-server-common/copyright "$app/share/licenses/evolution-data-server-common/copyright"
cp /usr/share/common-licenses/{GPL-2,LGPL-2,LGPL-2.1} "$app/share/licenses/"
glib-compile-schemas --strict "$app/share/glib-2.0/schemas"
install -Dm644 flatpak/"$id".desktop "$app/share/applications/$id.desktop"
install -Dm644 flatpak/"$id".metainfo.xml "$app/share/metainfo/$id.metainfo.xml"
install -Dm644 design/Tape-app-icon.svg "$app/share/icons/hicolor/scalable/apps/$id.svg"
desktop-file-validate "$app/share/applications/$id.desktop"
appstreamcli validate --no-net "$app/share/metainfo/$id.metainfo.xml"
appstreamcli compose --no-net --prefix=/ --origin="$id" \
    --data-dir="$app/share/app-info/xmls" --icons-dir="$app/share/app-info/icons/flatpak" "$app"
test -s "$app/share/app-info/xmls/$id.xml.gz"
flatpak build-finish --command=tape-recorder --share=ipc --share=network \
    --socket=wayland --socket=fallback-x11 --socket=pulseaudio \
    --talk-name=org.gnome.evolution.dataserver.Sources5 \
    --talk-name=org.gnome.evolution.dataserver.Calendar8 "$stage"
flatpak build-export --arch="$arch" "build/flatpak-$arch" "$stage" stable
