#!/bin/sh
# Blood sanitizes CPATH. Resolve the host's multiarch GTK paths at compile
# time, without hard-coding the distro or architecture in package.blood.
set -eu
flags=$(pkg-config --cflags gtk+-3.0 libsecret-1 gstreamer-1.0 libpulse libecal-2.0 json-glib-1.0)
if command -v clang-18 >/dev/null; then compiler=clang-18; else compiler=clang; fi
# pkg-config produces the separate -I and -D arguments for system headers.
# shellcheck disable=SC2086
exec "$compiler" $flags "$@"
