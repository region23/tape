#!/bin/bash
# Recommit the two reviewed builds, then sign the catalog and its index.
# Run on an offline Linux signing host. No private key goes into the archive.
set -euo pipefail
cd "$(dirname "$0")/.."
key=8A1BB70305F3B7D8DEDFF969FBB5FE833C34CC7A
id=io.github.region23.Tape
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
test -n "$version"
revision=${1:-1}
[[ "$revision" =~ ^[1-9][0-9]*$ ]] || { echo "Expected a positive Flatpak revision" >&2; exit 1; }
archive="Tape-$version-flatpak-repo-$revision.tar.gz"
out=$PWD/build/flatpak-repo
work=$(mktemp -d "$PWD/build/sign.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
gpg --batch --export "$key" > "$work/pubkey"
test -s "$work/pubkey"
sed -n 's/^GPGKey=//p' site/tape.flatpakref | base64 -d | cmp - "$work/pubkey"
ostree init --repo="$out" --mode=archive
for arch in aarch64 x86_64; do
    src=build/flatpak-$arch
    ref=app/$id/$arch/stable
    ostree fsck --repo="$src" --quiet
    ostree cat --repo="$src" "$ref" "/files/share/metainfo/$id.metainfo.xml" | cmp - "flatpak/$id.metainfo.xml"
    flatpak build-commit-from --src-repo="$src" --gpg-sign="$key" --no-update-summary "$out" "$ref"
done
flatpak build-update-repo --title=Tape --homepage=https://tape.makeitbeta.ru/ \
    --default-branch=stable --gpg-sign="$key" --gpg-import="$work/pubkey" \
    --generate-static-deltas --prune --prune-depth=1 "$out"
ostree fsck --repo="$out" --quiet
test -s "$out/summary.sig"
cd build
tar -czf "$archive" -C "$out" --exclude=.lock --exclude=tmp --exclude=state .
sha256sum "$archive" > "$archive.sha256"
cat "$archive.sha256"
