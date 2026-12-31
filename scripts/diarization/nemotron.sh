#!/bin/sh
# Install only the benchmark's C ABI and Q8 weights under ignored build/.
set -eu
cd "$(dirname "$0")/../.."
src=$PWD/scripts/diarization
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
mkdir -p build/diarization
cd build/diarization

fetch() {
    if [ ! -f "$1" ]; then
        curl -fsSL --proto '=https' --retry 2 --max-time 300 "$3" -o "$1.part"
        echo "$2  $1.part" | shasum -a 256 --strict -c -
        mv "$1.part" "$1"
    else
        echo "$2  $1" | shasum -a 256 --strict -c -
    fi
}

release=speech-0.20.3
zip=$release-macos-arm64-metal.zip
hf=https://huggingface.co/sakasegawa/Nemotron-3-Diarization-GGUF/resolve/9096d41cb78bba7ac882b96d453e25239eac692b
model=Nemotron-3-Diarization-99M-Q8_0.gguf
fetch "$zip" 5e572f8b8fa0c000ada1bebea43a8afb4155fc99d570368375d26d4fe4d8ed22 \
    "https://github.com/nyosegawa/speech.cpp/releases/download/v0.20.3/$zip"
fetch speech-LICENSE 688f8aca0abe167966d277ed00bd594a5a51b028a4fbc1516ff9de7ef05c521a \
    https://raw.githubusercontent.com/nyosegawa/speech.cpp/5397d2bc8bd61063ac279468cf1a88ce381746e6/LICENSE
fetch ggml-LICENSE 94f29bbed6a22c35b992c5c6ebf0e7c92f13b836b90f36f461c9cf2f0f1d010d \
    https://raw.githubusercontent.com/nyosegawa/ggml/2e0321200c448d94b3528ff69e432125967a8430/LICENSE
fetch LICENSE.OpenMDW-1.1 2ab44b68365473c112f5092211a38f231cb23e50de68b75a13369adbd76a74df \
    "$hf/LICENSE.OpenMDW-1.1"
fetch "$model" 336df6350dce2ea5ff06aa6e2b249d331a859ced13305fbb45c44bdb3c0abe20 "$hf/$model"

unzip -qo "$zip" speech.h libspeech.4.dylib -d "$release"
clang -O2 -Wall -Wextra -Werror -I"$release" "$src/nemotron.c" "$release/libspeech.4.dylib" \
    -Wl,-rpath,@loader_path/"$release" -o nemotron
