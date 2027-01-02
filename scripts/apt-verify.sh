#!/usr/bin/env bash
# Exercise the exact public key and archive layout before pushing to Pages.
# Keep the host's sources, lists, package status and installed packages intact.
set -euo pipefail
export LC_ALL=C
repo=$(realpath -e "$1")
input=$(realpath -e "$2")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir lists empty
touch status
# Do not inherit host post-update hooks.
printf 'Dir::Etc::parts "%s/empty";\n' "$work" > apt.conf
export APT_CONFIG="$work/apt.conf"
sed "s|^URIs: .*|URIs: file:$repo|" "$repo/tape.sources" > tape.sources
options=(-o Dir::Etc::sourcelist="$work/tape.sources" -o Dir::Etc::sourceparts=-
         -o Dir::State::lists="$work/lists" -o Dir::State::status="$work/status"
         -o Dir::Cache="$work" -o Acquire::By-Hash=force -o Acquire::Languages=none
         -o APT::Architectures::=amd64 -o APT::Architectures::=arm64)
apt-get "${options[@]}" --error-on=any update
for arch in amd64 arm64; do
    apt-get "${options[@]}" download "tape-recorder:$arch"
    cmp tape-recorder_*_"${arch}".deb "$input"/tape-recorder_*_"${arch}".deb
done
