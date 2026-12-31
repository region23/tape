#!/bin/sh
# Cross-link the Windows IR produced by Blood, using a local LLVM-MinGW UCRT toolchain.
set -eu
cd "$(dirname "$0")/.."
if [ -z "${CC_WINDOWS:-}" ] && [ -x build/windows-probe/llvm/bin/x86_64-w64-mingw32-clang ]; then
    CC_WINDOWS=$PWD/build/windows-probe/llvm/bin/x86_64-w64-mingw32-clang
fi
: "${CC_WINDOWS:=x86_64-w64-mingw32-clang}"
command -v "$CC_WINDOWS" >/dev/null || { echo "Set CC_WINDOWS to the x86_64 LLVM-MinGW clang path." >&2; exit 1; }
mkdir -p build/windows
ir=$(mktemp -d "$PWD/build/tape-win-ir.XXXXXX")
trap 'rm -rf "$ir"' EXIT
BLOOD_CPU=generic blood build --slot windows-cross --target windows-x64 --emit ir -o "$ir"
# Preserve Blood's UTF-8/long paths manifest and opt in to Common Controls 6.
windres=$(dirname "$(command -v "$CC_WINDOWS")")/x86_64-w64-mingw32-windres
"$windres" native/windows/Tape.rc -O coff -o "$ir"/Tape.o
"$CC_WINDOWS" -O1 -Wno-override-module -ffp-contract=off -ffunction-sections -fdata-sections \
    "$ir"/*.ll "$ir"/Tape.o native/windows/*.c -o build/windows/Tape.exe \
    -Wl,--stack,8388608 -Wl,--gc-sections -mwindows -lsynchronization -lbcrypt -lws2_32 \
    -luser32 -lgdi32 -lshell32 -ladvapi32 -lcomctl32 -lcomdlg32 -lole32 -luuid -lwinmm -lwindowscodecs -lmmdevapi
if [ -f build/fixtures/mic.pcm ] && [ -f build/fixtures/remote.pcm ]; then
    mkdir -p build/windows/fixtures
    cp -p build/fixtures/mic.pcm build/fixtures/remote.pcm build/windows/fixtures/
fi
if [ -f build/windows-ml/tape-speakers.exe ] && [ -f build/windows-ml/tape-asr.exe ]; then
    scripts/copy-speech.sh windows
elif [ "${TAPE_VOICE_MODELS:-0}" = 1 ]; then
    echo "Prepare speech adapters with TAPE_VOICE_MODELS=1 scripts/windows-ml.sh first." >&2
    exit 1
fi
