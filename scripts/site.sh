#!/bin/sh
# Assemble the landing page from its source and the current screenshots.
set -eu
cd "$(dirname "$0")/.."
out=${1:-build/site}
mkdir -p "$out"
cp site/index.html "$out/"
cp design/Tape-app-icon.svg "$out/icon.svg"
cp design/Tape-app-icon.png "$out/icon.png"
cp docs/screens/recording.png "$out/recording.png"
cp docs/screens/invited.png "$out/review.png"
echo "$out"
