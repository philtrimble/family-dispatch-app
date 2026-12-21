#!/bin/bash
# Builds a Mac Catalyst .xcarchive for App Store submission.
#
# Separate from package-app.sh, which produces a *development*-signed zip for the kitchen
# Mac. That build cannot be submitted: it carries a development provisioning profile tied
# to registered device UDIDs. This one is for the Organizer.
#
# The reason this script exists rather than "just use Product > Archive":
# CURRENT_PROJECT_VERSION is a literal "1" in project.yml, so an archive made from the
# Xcode UI uploads as build 1 every single time, and App Store Connect rejects the second
# upload for reusing a build number. Passing the commit count on the command line is the
# same trick package-app.sh uses, and it means the build number is always derivable from
# the history rather than remembered and bumped by hand.
#
# Usage:
#   ./Tools/archive-app.sh
#
# Then: Xcode > Window > Organizer > Archives > Validate App / Distribute App.
# Validation is deliberately left to the Organizer: it signs interactively with the
# distribution certificate, which a script cannot do without storing credentials.
set -euo pipefail

cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "xcodegen not found -- brew install xcodegen" >&2; exit 1; }
xcodegen generate >/dev/null

# A UTC timestamp, matching package-app.sh. See the long comment there for why this is not
# the commit count any more: a squash merge rewrote history and drove the number backwards,
# from 88 to 6, and App Store Connect rejects an upload whose build number is not higher
# than the previous one.
BUILD_NUM="$(date -u +%y%m%d%H%M)"
if [ -n "$(git status --porcelain)" ]; then
  echo "WARNING: working tree is dirty. This archive contains uncommitted changes, so its" >&2
  echo "         build number ($BUILD_NUM) records when it was built and says nothing about" >&2
  echo "         which commit it corresponds to." >&2
  echo >&2
fi

OUT="build/archive"
mkdir -p "$OUT"
ARCHIVE="$OUT/DayBoard-$BUILD_NUM.xcarchive"
rm -rf "$ARCHIVE"

# 'generic/platform=macOS,variant=Mac Catalyst' rather than a concrete destination: a
# concrete one pins ARCHS to this Mac's own architecture and would ship an Intel-only or
# arm64-only binary. Same reasoning as package-app.sh.
xcodebuild -project DayBoard.xcodeproj -scheme DayBoard -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUM" \
  archive

APP="$ARCHIVE/Products/Applications/DayBoard.app"
PLIST="$APP/Contents/Info.plist"

echo
echo "Archive:       $ARCHIVE"
echo "Version:       $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"
echo "Architectures: $(lipo -info "$APP/Contents/MacOS/DayBoard" | sed 's/.*: //')"

# The privacy manifest is required for submission and is easy to lose: it reaches the
# bundle only because XcodeGen happens to classify .xcprivacy as a resource. If a future
# refactor moves it out of Sources/, the upload is rejected with a message that does not
# name the file. Checking here turns that into a failure at archive time instead.
if [ -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ]; then
  echo "Privacy manifest: present"
else
  echo "ERROR: PrivacyInfo.xcprivacy is missing from the archive. App Store Connect will" >&2
  echo "       reject the upload. Check that Sources/App/PrivacyInfo.xcprivacy still" >&2
  echo "       exists and lands in the target's Copy Bundle Resources phase." >&2
  exit 1
fi

echo
echo "Next: Xcode > Window > Organizer > Archives, then Validate App before Distribute App."
