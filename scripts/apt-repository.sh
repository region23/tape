#!/usr/bin/env bash
# Build the public Ubuntu archive in a local checkout. Never publish or copy
# the signing key into it. The caller provides an isolated GnuPG home.
set -euo pipefail
export LC_ALL=C
umask 022
shopt -s nullglob dotglob globstar

fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ $# == 3 ]] || fail "Usage: $0 APT_CHECKOUT DEBS VERSION"
: "${GNUPGHOME:?Set GNUPGHOME outside the archive}" "${APT_SIGNING_FINGERPRINT:?Set the signing key fingerprint}"
repo=$(realpath -e -- "$1")
input=$(realpath -e -- "$2")
version=$3
GNUPGHOME=$(realpath -e -- "$GNUPGHOME")
[[ -d $repo && -d $input && -d $GNUPGHOME && $repo != / ]] || fail "Expected existing directories"
[[ $GNUPGHOME/ != "$repo/"* ]] || fail "GNUPGHOME must be outside the public checkout"
[[ $APT_SIGNING_FINGERPRINT =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]] || fail "Provide a full signing fingerprint"
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Expected a version like 0.2.1"

# Lock the directory itself, without leaving a lock file in the checkout.
exec 9<"$repo"
flock -n 9 || fail "Another repository update is in progress"
for tree in "$repo/pool" "$repo/dists"; do
    [[ -e $tree || -L $tree ]] || continue
    [[ -d $tree && ! -L $tree ]] || fail "Invalid archive directory $tree"
    special=$(find "$tree" ! -type f ! -type d -print -quit)
    [[ -z $special ]] || fail "Unexpected link or special file in archive: $special"
done

validate() {
    local file=$1
    [[ -f $file && ! -L $file ]] || fail "Missing regular package $file"
    [[ $(dpkg-deb -f "$file" Package) == tape-recorder ]] || fail "Wrong package name in $file"
    [[ $(dpkg-deb -f "$file" Version) == "$2" ]] || fail "Wrong package version in $file"
    [[ $(dpkg-deb -f "$file" Architecture) == "$3" ]] || fail "Wrong package architecture in $file"
}

debs=("$input"/*.deb)
[[ ${#debs[@]} == 2 ]] || fail "Provide exactly two .deb files"
[[ ${debs[0]##*/} =~ ^tape-recorder_([0-9.]+-[1-9][0-9]*)_amd64\.deb$ ]] || fail "Expected the amd64 package"
release=${BASH_REMATCH[1]}
[[ ${release%-*} == "$version" ]] || fail "The package does not match $version"
pool=pool/main/t/tape-recorder
dist=dists/noble
stage=$(mktemp -d /tmp/tape-apt.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
cd "$stage"
mkdir -p "$pool"
for arch in amd64 arm64; do
    file="tape-recorder_${release}_${arch}.deb"
    [[ -f $input/$file && ! -L $input/$file ]] || fail "Expected a matching $file"
    install -m644 "$input/$file" "$pool/$file"
    validate "$pool/$file" "$release" "$arch"
done

# Re-index all published versions. Fail before signing if the pool no longer
# matches its package metadata or the proposed release would roll it back.
for old in "$repo/pool"/**/*.deb; do
    file=${old##*/}
    [[ $old == "$repo/$pool/$file" && $file =~ ^tape-recorder_([0-9.]+-[1-9][0-9]*)_(amd64|arm64)\.deb$ ]] ||
        fail "Unexpected package in archive: $old"
    previous=${BASH_REMATCH[1]}
    arch=${BASH_REMATCH[2]}
    validate "$old" "$previous" "$arch"
    dpkg --compare-versions "$release" ge "$previous" || fail "Refusing downgrade from $previous to $release"
    if dpkg --compare-versions "$release" eq "$previous"; then
        [[ $release == "$previous" ]] || fail "Duplicate version $file"
        cmp -s "$old" "$pool/$file" || fail "Refusing to replace $file"
    else
        cp --reflink=auto "$old" "$pool/"
    fi
done

for arch in amd64 arm64; do
    dir="$dist/main/binary-$arch"
    mkdir -p "$dir"
    apt-ftparchive --arch "$arch" packages pool > "$dir/Packages"
    grep -Fxq "Filename: $pool/tape-recorder_${release}_${arch}.deb" "$dir/Packages"
    gzip -n -9 -c "$dir/Packages" > "$dir/Packages.gz"
done
apt-ftparchive --no-md5 --no-sha1 --no-sha512 \
    -o APT::FTPArchive::Release::Origin=Tape \
    -o APT::FTPArchive::Release::Label=Tape \
    -o APT::FTPArchive::Release::Suite=noble \
    -o APT::FTPArchive::Release::Codename=noble \
    -o APT::FTPArchive::Release::Architectures="amd64 arm64" \
    -o APT::FTPArchive::Release::Components=main \
    -o APT::FTPArchive::Release::Acquire-By-Hash=yes \
    release "$dist" > Release

gpg=(gpg --no-options --batch --no-tty --local-user "$APT_SIGNING_FINGERPRINT" --digest-algo SHA256)
"${gpg[@]}" --clearsign --output InRelease Release
"${gpg[@]}" --armor --detach-sign --output Release.gpg Release
"${gpg[@]}" --export "$APT_SIGNING_FINGERPRINT" > public.gpg
gpgv --keyring "$stage/public.gpg" InRelease
gpgv --keyring "$stage/public.gpg" Release.gpg Release

# Keep earlier by-hash objects available to clients with a cached Release.
# Write the new signed manifests last. Only public archive files leave staging.
for file in "$pool"/tape-recorder_"${release}"_*.deb; do
    [[ -e $repo/$file ]] || install -Dm644 "$file" "$repo/$file"
done
for index in "$dist"/main/binary-*/Packages{,.gz}; do
    digest=$(sha256sum "$index")
    install -Dm644 "$index" "$repo/${index%/*}/by-hash/SHA256/${digest%% *}"
    install -Dm644 "$index" "$repo/$index"
done
install -m644 Release Release.gpg InRelease "$repo/$dist/"
echo "Built signed Tape $release archive in $repo/$dist"
