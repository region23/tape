#!/bin/sh
# Cross-compile Tape's two isolated C adapters for Windows x64 on macOS.
# Reuses the local CPU models. No rustup install or global writes.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
target=x86_64-pc-windows-gnullvm
rust=rust-std-1.99.1-$target
sherpa=sherpa-onnx-v1.12.29-win-x64-shared-MT-Release-no-tts
asr=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
if [ -z "${CC_WINDOWS:-}" ] && [ -x build/windows-probe/llvm/bin/x86_64-w64-mingw32-clang ]; then
    CC_WINDOWS=$project/build/windows-probe/llvm/bin/x86_64-w64-mingw32-clang
fi
cc=$(command -v "${CC_WINDOWS:-x86_64-w64-mingw32-clang}") || {
    echo 'Set CC_WINDOWS to the x86_64 LLVM-MinGW clang path.' >&2; exit 1
}
bin=$(cd "$(dirname "$cc")" && pwd)
cc=$bin/$(basename "$cc")
windres=$bin/x86_64-w64-mingw32-windres
[ -x "$windres" ] || { echo "Missing $windres" >&2; exit 1; }
rustc=${RUSTC:-rustc}
case "$("$rustc" --version)" in
    "rustc 1.99.1 "*) ;;
    *) echo 'Use rustc 1.99.1 to match the pinned Windows standard library.' >&2; exit 1 ;;
esac
[ -d .speech ] || { echo 'Missing local models. Run scripts/speech-setup.sh first.' >&2; exit 1; }
(cd .speech && shasum -a 256 --strict -c "$project/scripts/asr-model.sha256")
shasum -a 256 --strict -c - <<'MODELS'
f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  .speech/silero_vad.onnx
fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc  .speech/tinylid.bin
220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079  .speech/segment.onnx
6928c40c3b5c695352998c261cb6f2250c4e52a991e324c0f63c2e10fe7c31f8  .speech/speaker.onnx
MODELS
cache=$project/build/windows-ml-cache
out=$project/build/windows-ml
mkdir -p "$cache/src/lid" "$cache/include" "$out"
work=$(mktemp -d "$project/build/tape-win-ml.XXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$cache"
awk '$2 ~ /^(src\/|include\/|Cargo.toml$|LICENSE$)/' "$project/scripts/speech.sha256" > "$work/files"
cat >> "$work/files" <<HASHES
8ddc26705e13c46530c898524b0d2657b7d416a25e8d9ffe369a97b23a619bf6  $rust.tar.xz
d3611fea7c9d54ad44e36a0a0c2c7177b0d2e511bc8ad60a6bd8754da640a25b  $sherpa.tar.bz2
HASHES
while read -r hash file; do
    if [ -f "$file" ] && printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c - >/dev/null 2>&1; then
        continue
    fi
    case "$file" in
        "$rust.tar.xz") url="https://static.rust-lang.org/dist/2026-10-15/$file" ;;
        "$sherpa.tar.bz2") url="https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.29/$file" ;;
        *) url="https://raw.githubusercontent.com/dkaraush/tinyasr/$asr/$file" ;;
    esac
    printf 'url = "%s"\noutput = "%s"\n' "$url" "$file" >> "$work/downloads"
done < "$work/files"
if [ -f "$work/downloads" ]; then
    curl -fsSL --parallel --parallel-max 4 --retry 2 --max-time 300 --proto '=https' -K "$work/downloads"
fi
shasum -a 256 --strict -c "$work/files"

cd "$work"
tar -xJf "$cache/$rust.tar.xz" "$rust/rust-std-$target/lib"
tar -xjf "$cache/$sherpa.tar.bz2" "$sherpa/include" "$sherpa/lib/sherpa-onnx-c-api.lib" \
    "$sherpa/lib/sherpa-onnx-c-api.dll" "$sherpa/lib/onnxruntime.dll" "$sherpa/lib/onnxruntime_providers_shared.dll"
# TinyASR has no Cargo dependencies. Use the same feature flags and release
# settings as its pinned Cargo.toml, with a private target sysroot.
"$rustc" --edition 2024 --sysroot "$work/$rust/rust-std-$target" --target "$target" \
    --crate-name tinyasr --crate-type staticlib --cfg 'feature="std"' --cfg 'feature="c-api"' \
    --remap-path-prefix "$cache=tinyasr" --remap-path-prefix "$work=build" \
    -C opt-level=3 -C codegen-units=1 -C panic=abort -C lto=thin \
    "$cache/src/lib.rs" -o libtinyasr.a

# Both libraries expect UTF-8 filenames in argv, including Cyrillic names.
cat > utf8.manifest <<'XML'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
    </windowsSettings>
  </application>
</assembly>
XML
echo '1 24 "utf8.manifest"' > utf8.rc
"$windres" utf8.rc -O coff -o utf8.o
# Avoid a console flashing on each subprocess. The parent supplies pipes.
"$project/scripts/echo.sh" "$cache/echo"
# The archive has no import library for ONNX Runtime. One function is enough.
printf 'LIBRARY onnxruntime.dll\nEXPORTS\nOrtGetApiBase\n' > onnxruntime.def
"$bin/llvm-dlltool" -m i386:x86-64 -d onnxruntime.def -l libonnxruntime.a
"$cc" -O2 -Wall -Wextra -Werror -static -s -mwindows -I"$cache/include" -I"$sherpa/include" \
    -isystem "$cache/echo/onnxruntime/include/onnxruntime/core/session" \
    "$project/native/speech_asr.c" "$project/native/speech_echo.c" utf8.o libtinyasr.a libonnxruntime.a \
    "$sherpa/lib/sherpa-onnx-c-api.lib" -Wl,--gc-sections \
    -lkernel32 -lntdll -luserenv -lws2_32 -ldbghelp -lunwind -o tape-asr.exe
"$cc" -O2 -Wall -Wextra -Werror -static -s -mwindows -I"$sherpa/include" \
    "$project/native/speech_speakers.c" utf8.o "$sherpa/lib/sherpa-onnx-c-api.lib" -o tape-speakers.exe
cp -p tape-asr.exe tape-speakers.exe "$sherpa"/lib/*.dll "$out/"
cp -p "$cache/LICENSE" "$out/TinyASR-LICENSE"
cp -p "$cache/echo/FastAEC/NOTICE" "$out/FastAEC-NOTICE"
cp -p "$cache/LICENSE" "$out/Apache-2.0-LICENSE"
cp -p "$cache/echo/FastAEC/fastaec/models/fastaec_16k.onnx" "$out/echo.onnx"
rm -f "$out/echo.gguf" "$out/LocalVQE-LICENSE"
if [ ! -f "$out/tape-nemotron.exe" ]; then rm -f "$out/ggml-LICENSE"; fi
if [ "${TAPE_VOICE_MODELS:-0}" = 1 ]; then
    "$project/scripts/redim.sh"
    cp -p "$project/build/redim/redimnet2-b2.onnx" "$project/build/redim/ReDimNet2-LICENSE" "$out/"
    "$cc" -O2 -Wall -Wextra -Werror -static -s -mwindows -municode \
        -isystem "$cache/echo/onnxruntime/include/onnxruntime/core/session" \
        "$project/native/speech_redim.c" libonnxruntime.a -o "$out/tape-redim.exe"
    CC_WINDOWS="$cc" "$project/scripts/nemotron.sh" windows "$out"
fi
for file in Pyannote-LICENSE TinyASR-RU-IT-LICENSE en-ru-uk.tzf silero_vad.onnx tinylid.bin segment.onnx speaker.onnx; do
    cp -p "$project/.speech/$file" "$out/"
done
echo "Ready: $out. Copy its contents into .speech next to Tape.exe."
