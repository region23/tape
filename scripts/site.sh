#!/bin/sh
# Refresh the images of the landing page. site/ opens and deploys as it is.
# With a folder of --smoke-llm, take its new site-*.png first.
set -eu
cd "$(dirname "$0")/.."
if [ $# -gt 0 ]; then
    for name in recording names meetings meeting; do cp "$1/site-$name.png" "docs/screens/$name.png"; done
fi
cp design/Tape-app-icon.svg site/icon.svg
cp design/Tape-app-icon.png site/icon.png
for name in recording names meetings meeting; do cp "docs/screens/$name.png" "site/$name.png"; done
echo "site/index.html"
