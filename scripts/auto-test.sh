#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
node --check extension/action.js
node --check extension/session.mjs
node --test scripts/bridge_test.mjs
clang -mmacosx-version-min=15.0 -fobjc-arc -Wall -Wextra -Werror scripts/bridge_fixture.m \
    -framework AppKit -framework ApplicationServices -framework CoreAudio -framework Security \
    -o build/bridge-fixture
build/bridge-fixture
scripts/bridge.sh build/bridge-test
result=0
build/bridge-test chrome-extension://aimbokoelmpgkedcdpiemkobebllelkj/ </dev/null || result=$?
[ "$result" = 1 ] || { echo "Expected non-Chrome caller rejection" >&2; exit 1; }
blood test -k "automatic capture"
