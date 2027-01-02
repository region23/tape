#!/bin/sh
# Build the offline Sortformer subset of speech.cpp, including ggml. No
# model catalog, speech CLI, network code, GPU redistributables or Python.
# Usage: scripts/nemotron.sh macos|windows|linux [output-directory]
set -eu
project=$(cd "$(dirname "$0")/.." && pwd)
cache=$project/build/nemotron-cache
platform=${1:-}
case "$platform:$(uname -sm)" in
    'macos:Darwin arm64') out=${2:-"$project/build/nemotron"}; exe=tape-nemotron ;;
    'windows:Darwin arm64') out=${2:-"$project/build/nemotron-windows"}; exe=tape-nemotron.exe ;;
    'linux:Linux aarch64'|'linux:Linux x86_64') out=${2:-"$project/build/nemotron-linux"}; exe=tape-nemotron ;;
    *) echo "Unsupported build host or target: $0 macos|windows|linux [out]" >&2; exit 2 ;;
esac
mkdir -p "$cache" "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "$cache/work.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

fetch() {
    dest=$cache/$1
    if [ ! -f "$dest" ]; then
        if [ -n "${TAPE_SPEECH_ARCHIVES:-}" ]; then
            cp "$TAPE_SPEECH_ARCHIVES/$1" "$work/$1"
        elif [ -f "$project/build/diarization/$1" ]; then
            cp "$project/build/diarization/$1" "$work/$1"
        else
            curl -fsSL --proto '=https' --retry 2 --max-time 300 "$3" -o "$work/$1"
        fi
        printf '%s  %s\n' "$2" "$work/$1" | shasum -a 256 --strict -c -
        mv "$work/$1" "$dest"
    else
        printf '%s  %s\n' "$2" "$dest" | shasum -a 256 --strict -c -
    fi
}
cmake=${CMAKE:-cmake}
if ! command -v "$cmake" >/dev/null; then
    [ "$platform" != linux ] || { echo 'Install CMake 3.20 or newer.' >&2; exit 1; }
    # Kitware's CLI stays in this temporary workspace.
    fetch cmake-4.5.2-macos-universal.tar.gz 55d0cc30ab949dfa074a84cce5b90b45554ed035e032cd6470bc8dae09e86778 \
        https://github.com/Kitware/CMake/releases/download/v4.5.2/cmake-4.5.2-macos-universal.tar.gz
    tar -xzf "$cache/cmake-4.5.2-macos-universal.tar.gz" -C "$work"
    cmake=$work/cmake-4.5.2-macos-universal/CMake.app/Contents/bin/cmake
fi
ggml=2e0321200c448d94b3528ff69e432125967a8430
hf=https://huggingface.co/sakasegawa/Nemotron-3-Diarization-GGUF/resolve/9096d41cb78bba7ac882b96d453e25239eac692b
model=Nemotron-3-Diarization-99M-Q8_0.gguf
fetch speech-0.20.3.tar.gz e7620eb8c03286db61ee9ca8a6fc20be3b22de622a6eee8d339b754248944a08 \
    https://codeload.github.com/nyosegawa/speech.cpp/tar.gz/refs/tags/v0.20.3
fetch "ggml-$ggml.tar.gz" a3f6c98374cc0a2ccb006998fb07e1ad905d955f860c7355d897c43fc0e1ee14 \
    "https://codeload.github.com/nyosegawa/ggml/tar.gz/$ggml"
fetch LICENSE.OpenMDW-1.1 2ab44b68365473c112f5092211a38f231cb23e50de68b75a13369adbd76a74df \
    "$hf/LICENSE.OpenMDW-1.1"
if [ "$platform" != linux ]; then
    fetch "$model" 336df6350dce2ea5ff06aa6e2b249d331a859ced13305fbb45c44bdb3c0abe20 "$hf/$model"
fi

src=$work/speech.cpp-0.20.3
tar -xzf "$cache/speech-0.20.3.tar.gz" -C "$work"
tar -xzf "$cache/ggml-$ggml.tar.gz" -C "$src/ggml" --strip-components=1
# Reuse upstream family selection, compile flags and library dependencies.
# Stop after speech-static, before the shared library, CLI and checks.
sed -e 's/^set(SPEECH_ALL_FAMILIES .*/set(SPEECH_ALL_FAMILIES sortformer)/' \
    -e '/^add_library(speech SHARED/,$d' "$src/CMakeLists.txt" > "$work/subset"
# ggml assertions use __FILE__. Do not embed the build user's home directory.
{
    echo 'add_compile_options("-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=speech.cpp")'
    cat "$work/subset"
} > "$src/CMakeLists.txt"
cp "$project/native/speech_nemotron.c" "$src/"
cat >> "$src/CMakeLists.txt" <<'CMAKE'
add_executable(tape-nemotron speech_nemotron.c)
target_compile_options(tape-nemotron PRIVATE -Wall -Wextra -Werror)
target_link_libraries(tape-nemotron PRIVATE speech-static)
if(WIN32)
    target_link_options(tape-nemotron PRIVATE -static -mwindows -municode -Wl,--gc-sections -s)
elseif(APPLE)
    target_link_options(tape-nemotron PRIVATE -Wl,-dead_strip)
else()
    target_link_options(tape-nemotron PRIVATE -Wl,--gc-sections -s)
endif()
CMAKE
if [ "$1" = macos ]; then
    set -- -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON
elif [ "$1" = linux ]; then
    set -- -DGGML_METAL=OFF -DGGML_ACCELERATE=OFF -DGGML_BLAS=OFF
else
    cc=${CC_WINDOWS:-"$project/build/windows-probe/llvm/bin/x86_64-w64-mingw32-clang"}
    if [ ! -x "$cc" ]; then cc=$(command -v x86_64-w64-mingw32-clang); fi
    bin=$(cd "$(dirname "$cc")" && pwd)
    target=$bin/x86_64-w64-mingw32
    set -- -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$target-clang++" \
        -DCMAKE_AR="$target-ar" -DCMAKE_RANLIB="$target-ranlib" -DCMAKE_RC_COMPILER="$target-windres" \
        -DGGML_METAL=OFF -DGGML_ACCELERATE=OFF -DGGML_BLAS=OFF \
        -DGGML_AVX=OFF -DGGML_AVX2=OFF -DGGML_F16C=OFF -DGGML_FMA=OFF -DGGML_BMI2=OFF
fi
"$cmake" -S "$src" -B "$work/build" -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=OFF \
    -DGGML_OPENMP=OFF -DGGML_VULKAN=OFF -DGGML_CCACHE=OFF -DBUILD_SHARED_LIBS=OFF "$@"
"$cmake" --build "$work/build" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-6}" --target tape-nemotron
cp "$src/LICENSE" "$out/speech-LICENSE"
cp "$src/ggml/LICENSE" "$out/ggml-LICENSE"
cp "$cache/LICENSE.OpenMDW-1.1" "$out/Nemotron-LICENSE"
if [ "$platform" != linux ]; then cp "$cache/$model" "$out/nemotron-q8.gguf"; fi
cp "$work/build/$exe" "$out/$exe"
cat > "$out/Nemotron-NOTICE" <<EOF
NVIDIA Nemotron 3 Diarization, 99M. https://huggingface.co/nvidia/Nemotron-3-Diarization
Q8_0 GGUF by sakasegawa. $hf/$model
OpenMDW-1.1. The model file is unmodified.
speech.cpp v0.20.3, https://github.com/nyosegawa/speech.cpp (MIT, Sortformer subset)
ggml $ggml, https://github.com/nyosegawa/ggml (MIT)
EOF
