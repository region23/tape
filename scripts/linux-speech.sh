#!/bin/sh
# Native glibc build. The model manager supplies the weights on first use.
set -eu
cd "$(dirname "$0")/.."
project=$PWD
if [ -z "${RUSTC:-}" ] && command -v rustc-1.97 >/dev/null; then RUSTC=rustc-1.97; fi
asr=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
weights=https://huggingface.co/alesha-pro/TinyASR-RU-IT/resolve/f485418f3326d2b9c07fa233f4f529b9678b3b40
case "$(uname -sm)" in
    "Linux x86_64")
        version=v1.12.29
        sherpa=sherpa-onnx-$version-linux-x64-shared-no-tts
        header=7eb1b528e125c730c36036d2df0d663d7ca2bdbadbc1c172a5611ee687907534
        digest=5fd7b105d58df9c65cbfc126afb85a7bbde2c809b5142c2c0c9661349241403b ;;
    "Linux aarch64")
        # With 1.12.29, ONNX Runtime 1.23.2 intermittently crashes when
        # releasing the diarizer on ARM64. Use Tape's tested 2.0.4 pair.
        version=v2.0.4
        sherpa=sherpa-onnx-$version-linux-aarch64-shared-cpu-lib
        header=584fab7e0a2e5efc2655fcf181f5949bf2fb506fbec0994c042cdf57b3ed277b
        digest=1d2aa0aa974438cca101bb7cbf54995bf305ac0f6992d058f2b3fe29b5c2008c ;;
    *) echo "Use a Linux x86_64 or aarch64 host." >&2; exit 1 ;;
esac
cache=$project/build/linux-ml-cache
out=$project/build/linux-ml
mkdir -p "$cache/src/lid" "$cache/include" "$cache/models" "$out"
work=$(mktemp -d "$project/build/tape-linux-ml.XXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$cache"
awk '$2 ~ /^(src\/|include\/|LICENSE$|models\/TinyASR-RU-IT-LICENSE$)/' "$project/scripts/speech.sha256" > "$work/files"
printf '%s  %s.tar.bz2\n' "$digest" "$sherpa" >> "$work/files"
# The aarch64 release contains only the shared libraries.
printf '%s  sherpa-%s.h\n' "$header" "$version" >> "$work/files"
while read -r hash file; do
    if [ -f "$file" ] && printf '%s  %s\n' "$hash" "$file" | sha256sum -c --status -; then
        continue
    fi
    if [ -n "${TAPE_SPEECH_ARCHIVES:-}" ]; then
        cp "$TAPE_SPEECH_ARCHIVES/$file" "$file"
        continue
    fi
    case "$file" in
        "$sherpa.tar.bz2") url="https://github.com/k2-fsa/sherpa-onnx/releases/download/$version/$file" ;;
        "sherpa-$version.h") url="https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/$version/sherpa-onnx/c-api/c-api.h" ;;
        models/TinyASR-RU-IT-LICENSE) url="$weights/LICENSE" ;;
        *) url="https://raw.githubusercontent.com/dkaraush/tinyasr/$asr/$file" ;;
    esac
    printf 'url = "%s"\noutput = "%s"\n' "$url" "$file" >> "$work/downloads"
done < "$work/files"
if [ -f "$work/downloads" ]; then
    curl -fsSL --parallel --parallel-max 4 --retry 2 --max-time 300 --proto '=https' -K "$work/downloads"
fi
sha256sum --strict -c "$work/files"
"$project/scripts/echo.sh" "$cache/echo" --runtime-only

# Apply Tape's ARM fix only in the temporary tree. TinyASR has no Cargo
# dependencies. Use the same feature flags and release profile as on Windows.
cd "$work"
mkdir -p src/lid include/sherpa-onnx/c-api
cp "$cache/sherpa-$version.h" include/sherpa-onnx/c-api/c-api.h
while read -r hash file; do
    case "$file" in src/*|include/*) cp "$cache/$file" "$file" ;; esac
done < files
if [ "$(uname -m)" = aarch64 ]; then
    patch -p1 -F 0 < "$project/scripts/tinyasr-i8mm.patch"
    echo 'd66c817ca507b1874881e31711cdfff279e9f5f7cba15fe629091cbdbc72c4da  src/kernels.rs' | sha256sum --strict -c -
fi
"${RUSTC:-rustc}" --edition 2024 --crate-name tinyasr --crate-type staticlib \
    --cfg 'feature="std"' --cfg 'feature="c-api"' --remap-path-prefix "$work=tinyasr" \
    -C opt-level=3 -C codegen-units=1 -C panic=abort -C lto=thin src/lib.rs -o libtinyasr.a

tar -xjf "$cache/$sherpa.tar.bz2" "$sherpa/lib/libsherpa-onnx-c-api.so" "$sherpa/lib/libonnxruntime.so"
# Blood clears the child environment. Resolve the libraries beside each ELF.
set -- -O2 -Wall -Wextra -Werror -s -Iinclude \
    -isystem "$cache/echo/onnxruntime/include/onnxruntime/core/session" \
    -L"$sherpa/lib" '-Wl,-rpath,$ORIGIN' -Wl,--gc-sections
cc=${CC:-cc}
"$cc" "$@" "$project/native/speech_asr.c" "$project/native/speech_echo.c" libtinyasr.a \
    -lsherpa-onnx-c-api -lonnxruntime -ldl -lpthread -lm -o tape-asr
"$cc" "$@" "$project/native/speech_speakers.c" -lsherpa-onnx-c-api -lm -o tape-speakers
"$cc" "$@" "$project/native/speech_redim.c" -lonnxruntime -lm -o tape-redim
cp tape-asr tape-speakers tape-redim "$sherpa"/lib/*.so "$out/"
cp "$cache/LICENSE" "$out/TinyASR-LICENSE"
cp "$cache/LICENSE" "$out/Apache-2.0-LICENSE"
cp "$cache/echo/FastAEC/NOTICE" "$out/FastAEC-NOTICE"
# The two notices normally come from extracting the segmentation model
# and exporting ReDimNet2. Linux needs neither download to build the runtime.
cp "$project/scripts/licenses/Pyannote-LICENSE" "$project/scripts/licenses/ReDimNet2-LICENSE" \
    "$cache/models/TinyASR-RU-IT-LICENSE" "$out/"
"$project/scripts/nemotron.sh" linux "$out"
echo "Ready: $out. Run scripts/copy-speech.sh linux to stage the runtime."
