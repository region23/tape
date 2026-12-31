#!/bin/sh
# macOS-only benchmark. Build the Diarizer configuration from pinned sources.
set -eu
cd "$(dirname "$0")/../.."
src=$PWD/scripts/diarization
[ "$(uname -sm)" = "Darwin arm64" ] || { echo "Requires macOS arm64" >&2; exit 1; }
mkdir -p build/diarization/fluid-src build/diarization/fluid-model
cd build/diarization

fetch() {
    if [ ! -f "$1" ]; then
        curl -fsSL --proto '=https' --retry 2 --max-time 300 --create-dirs "$3" -o "$1.part"
        echo "$2  $1.part" | shasum -a 256 --strict -c -
        mv "$1.part" "$1"
    else
        echo "$2  $1" | shasum -a 256 --strict -c -
    fi
}

rev=07346bf506b60968f88054d58d21e2e0fd66417a
fetch fluid-src/source.tar.gz 79cd67eb4f1718ffb691a7b501e9bbdf2b101e58604435841ce64f623e7930e8 \
    "https://codeload.github.com/FluidInference/FluidAudio/tar.gz/$rev"
hf=https://huggingface.co/FluidInference/nemotron-3-diarization-coreml/resolve/25a90f97f254428d4b30374b76af9c74fdee8327
bundle=Nemotron3Diarizer_c128_split_w8a8.mlmodelc
fetch fluid-model/learnable_sil_emb.bin d4417b3c0eabdf7c47032fac2b5b5a7ee83d819a6ddda8fd8eaf74e2b5cc4ac7 "$hf/learnable_sil_emb.bin"
fetch fluid-model/pre_encode_proj_t.bin eb15b89e7af9813331a7d8db02e83e30bf97463d272c748e72086bafd4e81c60 "$hf/pre_encode_proj_t.bin"
fetch "fluid-model/$bundle/analytics/coremldata.bin" 9522ac23edf90deb9bc4d3ef97ca435a90df499d346c4806351784b5a8decb60 "$hf/split/$bundle/analytics/coremldata.bin"
fetch "fluid-model/$bundle/coremldata.bin" 777c6c6240baef5973b99b6984e9bb3a1f6a4812de28d3c65317be8911491421 "$hf/split/$bundle/coremldata.bin"
fetch "fluid-model/$bundle/model.mil" fdc429dae043fd0e10c9c91408a6002df6b90c71ef5c30877c56f7796abb6c53 "$hf/split/$bundle/model.mil"
fetch "fluid-model/$bundle/weights/weight.bin" 9a4c5de6ba011560713206b76c357d99ee596d1f1a58c66368b82834f9e12f95 "$hf/split/$bundle/weights/weight.bin"

# SwiftPM resolves the upstream text-processing binary even when TTS is off.
# Package just the source targets needed for the library and our C test helpers.
mkdir -p fluid-package/Bench fluid-package/Sources/fluid
cd fluid-package
tar xzf ../fluid-src/source.tar.gz --strip-components=1 "FluidAudio-$rev/LICENSE" \
    "FluidAudio-$rev/ThirdPartyLicenses" \
    "FluidAudio-$rev/Sources/FluidAudio" "FluidAudio-$rev/Sources/FastClusterWrapper" \
    "FluidAudio-$rev/Sources/MachTaskSelfWrapper"
cp "$src/bench.h" Bench/
cp "$src/fluid.swift" Sources/fluid/main.swift
echo 'module Bench { header "bench.h" export * }' > Bench/module.modulemap
cat > Package.swift <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "fluid", platforms: [.macOS(.v15)],
    targets: [
        .systemLibrary(name: "Bench", path: "Bench"),
        .target(name: "FastClusterWrapper"),
        .target(name: "MachTaskSelfWrapper"),
        .target(name: "FluidAudio", dependencies: ["FastClusterWrapper", "MachTaskSelfWrapper"],
                exclude: ["ASR/Parakeet/Unified/benchmark.md"], swiftSettings: [.define("Diarizer")]),
        .executableTarget(name: "fluid", dependencies: ["Bench", "FluidAudio"])
    ], cxxLanguageStandard: .cxx17)
SWIFT
export CLANG_MODULE_CACHE_PATH="$PWD/ModuleCache"
swift build -c release -j 3 --product fluid --cache-path "$PWD/cache" --manifest-cache local \
    --config-path "$PWD/config" --security-path "$PWD/security"
cp .build/release/fluid ../fluid
