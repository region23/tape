#!/bin/sh
# Only calendar.sh provides the private session bus, Xvfb and local EDS fixtures.
set -eu
case "$HOME" in /tmp/tape-calendar.*) ;; *) exit 2 ;; esac
test "$HOME" = "$PWD"
test "$HOME" = "$XDG_RUNTIME_DIR"
test "$XDG_DATA_HOME" = "$HOME/data"
test "$XDG_CONFIG_HOME" = "$HOME/config"
test "$DBUS_SYSTEM_BUS_ADDRESS" = "unix:path=$HOME/no-bus"
test -n "$DBUS_SESSION_BUS_ADDRESS"
test -f data/evolution/calendar/tape-test/calendar.ics
export PULSE_SERVER="unix:$HOME/no-audio" GDK_BACKEND=x11 NO_AT_BRIDGE=1

# No model downloads. Only the Saturday occurrence overlaps this recording.
mkdir -p data/tape/models meetings/sample
printf 999999 >data/tape/models/active
cat >data/tape/settings.json <<EOF
{"root":"$HOME/meetings","ui_language":"en","updates":false,
 "automatic":false,"linux_rules":true,"calendar_match":false}
EOF
cat >meetings/sample/meeting.json <<'EOF'
{"id":"sample","source":"capture","status":"no_speech","frames":16000,
 "start":"2024-03-09T14:00:00Z","start_unix":1709992800,"offset_seconds":-18000,
 "title":"Sample","calendar_event":""}
EOF
ffmpeg -loglevel error -f lavfi -i anullsrc=r=16000:cl=mono -t 1 meetings/sample/sample.mp3
cp meetings/sample/meeting.json original.json
"$1" &
app=$!
trap 'kill "$app" 2>/dev/null || true; wait "$app" 2>/dev/null || true' EXIT
window=$(xdotool search --sync --onlyvisible --all --pid "$app" --name '^Tape$' | head -1)
click() {
    xdotool mousemove --window "$window" "$1" "$2" click 1 sleep 0.4
}
prompt() {
    xdotool search --sync --onlyvisible --all --pid "$app" --name '^Allow Tape to read events[?]$'
}
click 85 215    # Privacy
click 715 370
xdotool windowfocus --sync "$(prompt)" key Escape sleep 0.4
grep -Eq '"calendar_match": *false' data/tape/settings.json
click 715 370
xdotool windowfocus --sync "$(prompt)" key Tab Return sleep 0.4
grep -Eq '"calendar_match": *true' data/tape/settings.json
# Checking availability and granting consent must not open the calendar.
gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
    --method org.freedesktop.DBus.ListNames >services
if grep -q org.gnome.evolution.dataserver services; then exit 1; fi
click 85 36     # Meetings
click 440 122   # Sample
click 665 374   # Calendar → Find
sleep 1
cmp original.json meetings/sample/meeting.json
click 440 118   # Confirm the suggested event
linked=meetings/2024-03-09_09-00_Встреча/meeting.json
for i in $(seq 1 50); do
    test -f "$linked" && break
    kill -0 "$app"
    sleep 0.1
done
test -f "$linked"
grep -Eq '"title": *"Встреча"' "$linked"
# SHA-256 of source, UID and the specific occurrence time.
id=f8b5d9c7efc669c8428ad46f9875d04d953712fb4f881bce6e2584e1c27f2b47
grep -Eq "\"calendar_event\": *\"$id\"" "$linked"
if grep -Eq 'secret|token|fragment|private|@|https?://' "$linked"; then exit 1; fi
click 85 215
click 715 370
grep -Eq '"calendar_match": *false' data/tape/settings.json
echo "Calendar event linked only after selection, private fields absent"
