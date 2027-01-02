#!/bin/sh
# Never activate a real Background portal, even in the missing-service test.
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d /tmp/tape-login.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
${CC:-cc} -Wall -Wextra -Werror "$dir/login.c" "$dir/../login.c" \
    $(pkg-config --cflags --libs gtk+-3.0) -o test-login
cat > bus.conf <<EOF
<busconfig>
  <type>session</type>
  <listen>unix:tmpdir=$tmp</listen>
  <policy context="default">
    <allow own="org.freedesktop.portal.Desktop"/>
    <allow send_destination="*"/>
    <allow receive_sender="*"/>
  </policy>
</busconfig>
EOF
env -i HOME="$tmp" XDG_RUNTIME_DIR="$tmp" XDG_CONFIG_HOME="$tmp/config" \
    PATH=/usr/bin:/bin LANG=C.UTF-8 FLATPAK_ID=io.github.region23.Tape \
    dbus-run-session --config-file="$tmp/bus.conf" -- timeout 12s ./test-login
test ! -e "$tmp/config/autostart"
