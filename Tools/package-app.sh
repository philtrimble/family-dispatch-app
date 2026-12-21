#!/bin/bash
# Builds a universal, signed DayBoard.app and zips it for copying to another Mac.
#
# The app carries a *development* provisioning profile, so it launches only on Macs whose
# Provisioning UDID is registered in the developer portal. That is not a shortcut worth
# routing around: HomeKit cannot be signed for Developer ID, so a notarized copy-anywhere
# build is not available to this app at all.
#
# The device list is therefore printed on every run -- a target Mac that was never
# registered shows up here, rather than as an unexplained launch failure in the kitchen.
#
# With --deploy it also installs onto a Mac over SSH; see Tools/install-remote.sh.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="build/dist"
DD="build/dd-dist"

# Parsed before the build so a typo in the host fails in a second rather than after a
# five-minute compile. The host itself is checked by install-remote.sh.
DEPLOY_HOST=""
case "${1:-}" in
  --deploy)
    DEPLOY_HOST="${2:-${DAYBOARD_HOST:-}}"
    if [ -z "$DEPLOY_HOST" ]; then
      echo "--deploy needs a host: $0 --deploy [user@]host    (or set DAYBOARD_HOST)" >&2
      exit 2
    fi
    ;;
  "") ;;
  *)
    echo "Usage: $0 [--deploy [user@]host]" >&2
    exit 2
    ;;
esac

command -v xcodegen >/dev/null || { echo "xcodegen not found -- brew install xcodegen" >&2; exit 1; }
xcodegen generate >/dev/null

# A concrete -destination pins ARCHS to the building Mac's own architecture. 'generic/' is
# what actually yields arm64 + x86_64, so one zip covers an Intel Mac as well.
# -allowProvisioningUpdates is required for a newly registered device to appear: without
# it xcodebuild signs with the cached profile and silently produces a package that will not
# launch on the new Mac.
# -project is explicit: a stray .xcodeproj in the working tree (Xcode leaves husks behind
# after a rename) makes xcodebuild refuse to guess, and the packaging run dies at that point
# rather than where anyone would look for it.
# Build number is a UTC timestamp, so the About box can answer "is this the build I just
# made?". Left at a hard-coded 1 every build looked identical once installed, and the only
# way to tell an old copy from a new one was to go hunting for a behavior difference.
#
# It used to be $(git rev-list --count HEAD). That broke: squash-merging a long branch
# collapsed 88 commits into one, main went from 88 commits to 6, and the next deploy
# installed "build 6" OVER build 88. A build number must never go backwards -- App Store
# Connect rejects an upload whose number is not higher than the last one for that version --
# and anything derived from mutable history can be rewritten under it. A clock cannot.
#
# yymmddHHMM, not YYYYmmddHHMM: a CFBundleVersion component must fit in a uint32
# (4294967295), and the four-digit-year form (202612211716) does not. The two-digit form
# stays legal until 2042 and carries no leading zero until 2100.
BUILD_NUM="$(date -u +%y%m%d%H%M)"
if [ -n "$(git status --porcelain)" ]; then
  echo "Note: working tree is dirty -- this build contains uncommitted changes." >&2
fi

xcodebuild -project DayBoard.xcodeproj -scheme DayBoard -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUM" \
  -derivedDataPath "$DD" build >/dev/null

APP="$DD/Build/Products/Release-maccatalyst/DayBoard.app"
# Only this script's own output is replaced. Wiping the whole directory also destroys
# anything else staged for the same transfer -- the exported config archive, for one.
mkdir -p "$OUT"
ZIP="$OUT/DayBoard.zip"
rm -f "$ZIP"
# ditto rather than `zip`: it preserves the code signature and extended attributes, which a
# plain zip strips, leaving an app the target Mac refuses to launch.
#
# No --sequesterRsrc: it writes AppleDouble sidecars into a __MACOSX folder, and extracting
# that into /Applications produces a screen of "Permission denied" errors for files that do
# not matter. Apple's own guidance for archiving a signed app omits the flag.
ditto -c -k --keepParent "$APP" "$ZIP"

# Round-trip the archive and confirm the binary comes back executable. Losing the execute
# bit is invisible to `codesign --verify` -- the seal stays intact and only the permission is
# wrong -- and it surfaces on the target Mac as "Launchd job spawn failed" with POSIX 111,
# which reads like a signing or Gatekeeper problem and is not one.
RT="$(mktemp -d)"
ditto -x -k "$ZIP" "$RT"
if [ -x "$RT/DayBoard.app/Contents/MacOS/DayBoard" ]; then
  echo "Executable bit:  survives the archive"
else
  echo "ERROR: the archive lost the execute bit on the binary." >&2
  rm -rf "$RT"
  exit 1
fi
rm -rf "$RT"

echo "Version:         $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist") ($BUILD_NUM)  -- shown in About; built $(date -u -j -f %y%m%d%H%M "$BUILD_NUM" "+%Y-%m-%d %H:%M UTC" 2>/dev/null || echo "$BUILD_NUM")"
echo "Architectures:   $(lipo -info "$APP/Contents/MacOS/DayBoard" | sed 's/.*: //')"
codesign --verify --strict "$APP" && echo "Signature:       valid"

PROF="$OUT/.profile.plist"
security cms -D -i "$APP/Contents/embedded.provisionprofile" > "$PROF" 2>/dev/null
echo "Profile expires: $(/usr/libexec/PlistBuddy -c 'Print :ExpirationDate' "$PROF")"
echo "Launches only on these registered Macs:"
/usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "$PROF" | sed -n 's/^ *\([0-9A-Fa-f][0-9A-Fa-f-]*\)$/  \1/p'
rm -f "$PROF"

echo
echo "Package: $ZIP"
echo "On the target Mac, confirm its UDID is in that list:"
echo "  system_profiler SPHardwareDataType | awk '/Provisioning UDID/{print \$NF}'"

if [ -n "$DEPLOY_HOST" ]; then
  echo
  exec ./Tools/install-remote.sh "$DEPLOY_HOST"
fi
