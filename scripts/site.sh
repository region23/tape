#!/bin/sh
# Refresh the images of the landing page. site/ opens and deploys as it is.
# Optional --smoke-llm folders: scripts/site.sh build/qa-ru build/qa-en.
# To update only the English screenshots use scripts/site.sh "" build/qa-en.
set -eu
cd "$(dirname "$0")/.."
if [ -n "${1:-}" ]; then
    for name in recording names meetings meeting; do cp "$1/site-$name.png" "docs/screens/$name.png"; done
fi
cp design/Tape-app-icon.svg site/icon.svg
cp design/Tape-app-icon.png site/icon.png
for name in recording names meetings meeting; do cp "docs/screens/$name.png" "site/$name.png"; done
if [ -n "${2:-}" ]; then
    for name in recording names meetings meeting; do cp "$2/site-$name.png" "site/en/$name.png"; done
fi
echo "site/index.html"
