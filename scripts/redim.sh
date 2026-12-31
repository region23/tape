#!/bin/sh
# Prepare the shared CPU model for macOS and Windows. Python is only
# needed to export the weights once, never to load them in Tape.
set -eu
scripts=$(cd "$(dirname "$0")" && pwd)
mkdir -p "${1:-$scripts/../build/redim}"
out=$(cd "${1:-$scripts/../build/redim}" && pwd)
verify() {
    (cd "$1" && shasum -a 256 --strict -c "$scripts/redim.sha256")
}
if verify "$out" >/dev/null 2>&1; then exit 0; fi
archives=${TAPE_SPEECH_ARCHIVES:-}
if [ -n "$archives" ] && [ -f "$archives/redimnet2-b2.onnx" ]; then
    verify "$archives"
    cp -p "$archives/redimnet2-b2.onnx" "$archives/ReDimNet2-LICENSE" "$out/"
    exit 0
fi

[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Export requires macOS arm64" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/tape-redim.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
revision=c5bbe0b76e37df698c403f8844e41304ceab6307
if [ -n "$archives" ]; then
    cp "$archives/redimnet2.tar.gz" "$archives/b2-vox2-lm.pt" .
    set -- --no-index --find-links "$archives/redim-wheels"
else
    curl -fsSL --retry 2 --max-time 300 --proto '=https' \
        -o redimnet2.tar.gz "https://codeload.github.com/PalabraAI/redimnet2/tar.gz/$revision" \
        -o b2-vox2-lm.pt https://github.com/PalabraAI/redimnet2/releases/download/v1.0.0/b2-vox2-lm.pt
    set --
fi
shasum -a 256 --strict -c - <<'HASHES'
dcd287948a327e9432357045485b11f2b2c787603d8fbe30b8b02dc7a927ff77  redimnet2.tar.gz
0545a29679a87fe1c662d2bbd05e3b3fe0d1b392832729abaa135e4079a2f77a  b2-vox2-lm.pt
HASHES
mkdir src
tar -xzf redimnet2.tar.gz --strip-components=1 -C src "redimnet2-$revision/LICENSE" "redimnet2-$revision/redimnet2"
python3.12 -I -m venv env
env/bin/python -I -m pip --isolated --disable-pip-version-check --no-cache-dir install \
    --quiet --require-hashes --only-binary=:all: "$@" -r "$scripts/redim-requirements.txt"
env/bin/python -I "$scripts/redim-export.py"
verify "$work"
cp -p redimnet2-b2.onnx ReDimNet2-LICENSE "$out/"
