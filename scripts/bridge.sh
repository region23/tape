#!/bin/sh
set -eu
binary=$1
clang -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror -DTAPE_NATIVE_HOST \
    native/bridge.m -framework Foundation -framework Security -o "$binary"
codesign --force --sign - "$binary"
