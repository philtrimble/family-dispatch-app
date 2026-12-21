#!/bin/bash
# Copies the packaged DayBoard.zip to another Mac over SSH and installs it there.
#
# Replaces walking a zip across the kitchen by AirDrop for every build. Requires Remote
# Login on the target Mac (System Settings > General > Sharing > Remote Login).
#
# Usage:
#   ./Tools/install-remote.sh kitchen@macmini.local
#   DAYBOARD_HOST=kitchen@macmini.local ./Tools/install-remote.sh
#   ./Tools/package-app.sh --deploy kitchen@macmini.local      # build and install in one
#
# The host is required rather than defaulted: this repo has no reliable way to know the
# board Mac's name, and a wrong default fails in a way that looks like the script is broken.
# Find it by running `hostname` on the target, or `scutil --get LocalHostName` and adding
# `.local`.
set -euo pipefail

cd "$(dirname "$0")/.."

HOST="${1:-${DAYBOARD_HOST:-}}"
if [ -z "$HOST" ]; then
  echo "Usage: $0 [user@]host    (or set DAYBOARD_HOST)" >&2
  exit 2
fi

ZIP="build/dist/DayBoard.zip"
if [ ! -f "$ZIP" ]; then
  echo "No $ZIP -- run ./Tools/package-app.sh first." >&2
  exit 1
fi

# The build number baked into this particular archive, so the check at the end compares what
# was actually installed against what was actually sent. Reading it from `git rev-list` would
# describe the working tree instead, and quietly pass on a stale zip.
EXPECTED="$(unzip -p "$ZIP" 'DayBoard.app/Contents/Info.plist' \
  | plutil -extract CFBundleVersion raw -o - -- -)"

# One connection, reused by the scp and both ssh calls below. Without multiplexing each of
# them authenticates separately, which means typing the account password three times per
# deploy on a Mac with no key installed. (`ssh-copy-id "$HOST"` once removes even this one.)
CTRL_DIR="$(mktemp -d)"
CTRL="$CTRL_DIR/cm"
cleanup() {
  ssh -o ControlPath="$CTRL" -O exit "$HOST" >/dev/null 2>&1 || true
  rm -rf "$CTRL_DIR"
}
trap cleanup EXIT

SSH_OPTS=(-o ControlMaster=auto -o ControlPath="$CTRL" -o ControlPersist=180
          -o ConnectTimeout=10)

echo "Connecting to $HOST..."
if ! ssh "${SSH_OPTS[@]}" "$HOST" true; then
  echo >&2
  echo "Could not reach $HOST over SSH. Check that:" >&2
  echo "  - Remote Login is on (System Settings > General > Sharing > Remote Login)," >&2
  echo "  - the account you named is allowed in its 'Allow access for' list," >&2
  echo "  - the hostname resolves from here (try: ping ${HOST#*@})." >&2
  exit 1
fi

echo "Copying $(du -h "$ZIP" | cut -f1) to $HOST..."
scp -q -o ControlPath="$CTRL" "$ZIP" "$HOST:/tmp/DayBoard-install.zip"

# Everything below runs on the target. `bash -s` with the expected build number as an
# argument, rather than interpolating into the heredoc: the remote side stays a plain
# readable script with nothing to quote wrongly.
echo "Installing..."
ssh "${SSH_OPTS[@]}" "$HOST" bash -s -- "$EXPECTED" <<'REMOTE'
set -euo pipefail
EXPECTED="$1"
APP="$HOME/Applications/DayBoard.app"

# ~/Applications, not /Applications: the board account is not an administrator, so it cannot
# write to /Applications and cannot sudo. LaunchServices indexes ~/Applications the same way.
mkdir -p "$HOME/Applications"

# pkill rather than `osascript -e 'quit app "DayBoard"'`: AppleScript from an SSH session
# needs an Apple Events TCC grant that has to be approved at the machine, which defeats the
# point of deploying remotely. The app only writes its settings file on change, so there is
# no in-flight state to lose.
if pkill -x DayBoard 2>/dev/null; then
  # Give it a moment to exit before its bundle is deleted out from under it.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x DayBoard >/dev/null || break
    sleep 0.3
  done
fi

# Delete before extracting. `ditto` merges into an existing bundle rather than replacing it,
# so a file the old build had and the new one does not survives -- and a stale file under
# Contents/Resources breaks the code signature seal, which then reports "a sealed resource is
# missing or invalid" on a bundle that was signed perfectly well.
rm -rf "$APP"
ditto -x -k /tmp/DayBoard-install.zip "$HOME/Applications"
rm -f /tmp/DayBoard-install.zip

# The zip arrived over SSH rather than from a browser, so it normally carries no quarantine
# flag -- but clear it rather than assume, since the symptom is a Gatekeeper dialog on a
# display nobody is standing in front of.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

INSTALLED="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
if [ "$INSTALLED" != "$EXPECTED" ]; then
  echo "ERROR: installed build $INSTALLED, expected $EXPECTED." >&2
  exit 1
fi
echo "Installed build $INSTALLED at $APP"

# `open` from an SSH session reaches the Aqua session only while that user is logged in at
# the machine. On a wall display that is the normal state, but a failure here is not an
# install failure -- the app is already in place -- so say so and exit clean.
if open "$APP" 2>/dev/null; then
  echo "Launched."
else
  echo "Installed, but could not launch it from this SSH session." >&2
  echo "That usually means nobody is logged in at the Mac. It will start on next login," >&2
  echo "or launch it from the Dock." >&2
fi
REMOTE

echo
echo "Done. $HOST is running build $EXPECTED."
