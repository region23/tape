#!/bin/sh
# Rebuild the committed app icons after an edit of design/Tape-app-icon.svg.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/tape-icon.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
set="$work/Tape.iconset"
mkdir "$set"
sips -s format png design/Tape-app-icon.svg --out "$work/full.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z $size $size "$work/full.png" --out "$set/icon_${size}x$size.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) "$work/full.png" --out "$set/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns "$set" -o native/Tape.icns
# Windows accepts PNG images inside an ICO container.
python3 -I - "$set" native/windows/Tape.ico <<'PY'
import struct, sys
sizes = [(16, "16x16"), (32, "32x32"), (64, "32x32@2x"), (256, "256x256")]
images = [(n, open(f"{sys.argv[1]}/icon_{name}.png", "rb").read()) for n, name in sizes]
offset = 6 + 16 * len(images)
head = struct.pack("<HHH", 0, 1, len(images))
for n, data in images:
    head += struct.pack("<BBBBHHII", n % 256, n % 256, 0, 0, 1, 32, len(data), offset)
    offset += len(data)
open(sys.argv[2], "wb").write(head + b"".join(data for _, data in images))
PY
cp "$set/icon_256x256@2x.png" design/Tape-app-icon.png
echo "native/Tape.icns, native/windows/Tape.ico"
