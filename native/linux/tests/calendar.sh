#!/bin/sh
# A fresh session bus starts its own EDS registry and local backend. Neither
# the services nor the test process inherit accounts, HOME or a user bus.
set -eu
dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -gt 0 ]; then bin=$(realpath "$1"); fi
tmp=$(mktemp -d /tmp/tape-calendar.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
${CC:-cc} -Wall -Wextra -Werror "$dir/calendar.c" "$dir/../calendar.c" \
    $(pkg-config --cflags --libs libecal-2.0 json-glib-1.0) -o test-calendar
mkdir -p config/evolution/sources
calendar() {
    mkdir -p "data/evolution/calendar/$1"
    cat > "config/evolution/sources/$1.source" <<SOURCE
[Data Source]
DisplayName=Tape $1
Enabled=$2
Parent=local-stub
[Calendar]
BackendName=local
Selected=$3
SOURCE
    cat > "data/evolution/calendar/$1/calendar.ics"
}
calendar tape-test true true <<'ICS'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//Tape//EN
BEGIN:VEVENT
UID:series@example.invalid
SUMMARY:Встреча
DTSTART;TZID=America/New_York:20240309T090000
DTEND;TZID=America/New_York:20240309T093000
RRULE:FREQ=DAILY;COUNT=4
EXDATE;TZID=America/New_York:20240311T090000
URL:https://MEET.Example.org:443/private?token=secret#fragment
DESCRIPTION:secret
LOCATION:secret
ATTENDEE;CN=Вера:mailto:vera@example.invalid
ATTENDEE;CN=ВЕРА:mailto:vera@example.invalid
ATTENDEE;CN=secret;CUTYPE=ROOM:mailto:room@example.invalid
ATTENDEE;CN=secret;CUTYPE=RESOURCE:mailto:laptop@example.invalid
ATTENDEE;CN=secret;PARTSTAT=DECLINED:mailto:away@example.invalid
ATTENDEE;CN=secret@example.invalid:mailto:no-name@example.invalid
ATTENDEE:mailto:no-name@example.invalid
ORGANIZER;CN=Ann:mailto:ann@example.invalid
END:VEVENT
BEGIN:VEVENT
UID:floating@example.invalid
SUMMARY:Floating
DTSTART:20240310T090000
DTEND:20240310T100000
URL:https://login:secret@example.invalid/token
END:VEVENT
BEGIN:VEVENT
UID:utc@example.invalid
SUMMARY:UTC
DTSTART:20240310T130000Z
DTEND:20240310T140000Z
URL:http://example.invalid/secret
END:VEVENT
BEGIN:VEVENT
UID:allday@example.invalid
SUMMARY:secret
DTSTART;VALUE=DATE:20240310
DTEND;VALUE=DATE:20240311
END:VEVENT
BEGIN:VEVENT
UID:cancelled@example.invalid
SUMMARY:secret
DTSTART:20240310T130000Z
DTEND:20240310T140000Z
STATUS:CANCELLED
END:VEVENT
END:VCALENDAR
ICS
calendar tape-hidden true false < data/evolution/calendar/tape-test/calendar.ics
calendar tape-disabled false true < data/evolution/calendar/tape-test/calendar.ics
isolated() {
    env -i HOME="$tmp" PATH=/usr/bin:/bin LANG=C.UTF-8 TZ=America/New_York GSETTINGS_BACKEND=memory \
        XDG_CONFIG_HOME="$tmp/config" XDG_RUNTIME_DIR="$tmp" XDG_DATA_HOME="$tmp/data" \
        XDG_CACHE_HOME="$tmp/cache" DBUS_SYSTEM_BUS_ADDRESS="unix:path=$tmp/no-bus" \
        dbus-run-session -- timeout 18s "$@"
}
isolated "$tmp/test-calendar"
if [ "$#" -gt 0 ]; then isolated xvfb-run -a "$dir/calendar-ui.sh" "$bin"; fi
