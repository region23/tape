#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
clang -mmacosx-version-min=26.0 -fobjc-arc -Wall -Wextra -Werror scripts/call_fixture.m \
    -framework AppKit -framework CoreAudio -framework Security -o build/call-fixture
build/call-fixture
blood test -k "automatic capture"
