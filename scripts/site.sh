#!/bin/sh
# Refresh the images of the landing page. site/ opens and deploys as it is.
set -eu
cd "$(dirname "$0")/.."
cp design/Tape-app-icon.svg site/icon.svg
cp design/Tape-app-icon.png site/icon.png
cp docs/screens/recording.png site/recording.png
cp docs/screens/invited.png site/review.png
echo "site/index.html"
