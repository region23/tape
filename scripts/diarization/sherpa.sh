#!/bin/sh
# Isolate both C ABIs. The release runtimes use different ONNX Runtime
# versions and the same sherpa-onnx dylib name.
set -eu
cd "$(dirname "$0")/../.."
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
out=build/diarization
mkdir -p "$out"
shasum -a 256 --strict -c - <<'HASHES'
220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079  .speech/segment.onnx
6928c40c3b5c695352998c261cb6f2250c4e52a991e324c0f63c2e10fe7c31f8  .speech/speaker.onnx
42e48bba07af02192c32cc293b1fd0a99c6e9ebfb48f97e8df5ce00e892db3ca  .speech/libsherpa-onnx-c-api.dylib
b7b762db4fe82fbc681e7c738bc9dfb686f61f7da5d1c903f0bdba1a62641c5c  .speech/libonnxruntime.1.20.1.dylib
HASHES

fetch() {
    if [ ! -f "$out/$1" ]; then
        curl -fsSL --retry 2 --max-time 180 --proto '=https' -o "$out/$1.part" "$3"
        mv "$out/$1.part" "$out/$1"
    fi
    printf '%s  %s\n' "$2" "$out/$1" | shasum -a 256 --strict -c -
}

src=https://raw.githubusercontent.com/k2-fsa/sherpa-onnx
fetch sherpa-v1.12.29.h 7eb1b528e125c730c36036d2df0d663d7ca2bdbadbc1c172a5611ee687907534 \
    "$src/v1.12.29/sherpa-onnx/c-api/c-api.h"
fetch sherpa-v2.0.4.h 584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b \
    "$src/v2.0.4/sherpa-onnx/c-api/c-api.h"
release=sherpa-onnx-v2.0.4-osx-universal2-shared-lib
fetch "$release.tar.bz2" d8d86685fdc42ee5b335d7bf1192b17d07a40bb53171d4dd9422b121befabce5 \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/$release.tar.bz2"
tar -xjf "$out/$release.tar.bz2" -C "$out" "$release/lib/libsherpa-onnx-c-api.dylib" \
    "$release/lib/libonnxruntime.dylib"

runner() {
    clang -O2 -Wall -Wextra -Werror -DSHERPA_VERSION="\"$1\"" -include "$out/sherpa-v$1.h" \
        scripts/diarization/sherpa.c -L"$out/$2" -lsherpa-onnx-c-api \
        -Wl,-rpath,@loader_path/"$2" -o "$out/$3"
}
runner 1.12.29 ../../.speech sherpa
runner 2.0.4 "$release/lib" sherpa-2.0.4
