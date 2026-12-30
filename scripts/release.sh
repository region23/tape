#!/bin/sh
# Build, sign and notarize a release. Publishes nothing: see docs/release.md.
set -eu
cd "$(dirname "$0")/.."
fail() { echo "$1" >&2; exit 1; }
profile=${TAPE_NOTARY_PROFILE:-tape}
version=$(sed -n 's/^priv const VERSION: str = "\(.*\)"$/\1/p' about.blood)
[ -n "$version" ] || fail "No version in about.blood"
[ -z "$(git status --porcelain)" ] || fail "Commit the changes first: a release must match its tag."
TAPE_SIGN=$(security find-identity -v -p codesigning | sed -n 's/.*\([0-9A-F]\{40\}\) "Developer ID Application:.*/\1/p' | head -1)
[ -n "$TAPE_SIGN" ] || fail "No Developer ID Application certificate in the keychain."
export TAPE_SIGN
xcrun notarytool history --keychain-profile "$profile" >/dev/null || fail "Run: xcrun notarytool store-credentials $profile"
TAPE_VARIANT=release scripts/macos.sh
actual=$(plutil -extract CFBundleShortVersionString raw build/Tape.app/Contents/Info.plist)
[ "$actual" = "$version" ] || fail "Bundle version $actual does not match $version."
out="build/release/$version"
mkdir -p "$out"
ditto -c -k --keepParent build/Tape.app "$out/notarize.zip"
xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$profile" --wait --timeout 30m | tee "$out/notary.log"
grep -q "status: Accepted" "$out/notary.log" || fail "Apple did not accept the build, see $out/notary.log"
xcrun stapler staple build/Tape.app
spctl --assess --type execute --verbose build/Tape.app
rm "$out/notarize.zip"
ditto -c -k --keepParent build/Tape.app "$out/Tape-$version.zip"
sha=$(shasum -a 256 "$out/Tape-$version.zip" | cut -d ' ' -f 1)
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$sha/" scripts/cask.rb.in > "$out/tape.rb"
echo "$out/Tape-$version.zip"
echo "$out/tape.rb"
