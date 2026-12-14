#!/bin/bash
# Archives the iOS Release build and uploads it to App Store Connect, where it
# appears under TestFlight after Apple finishes processing it (a few minutes).
#
# Usage:
#   chmod +x testflight.sh
#   ./testflight.sh            # build number = current date/time
#   ./testflight.sh 7          # or choose the build number yourself
#
# Needs: Xcode 26.2+ signed in to your Apple Developer account (Xcode >
# Settings > Accounts), the app created in App Store Connect with bundle ID
# com.sp.meshchat, and MeshChat/GoogleService-Info.plist in place.

set -euo pipefail

cd "$(dirname "$0")"

BUILD_NUMBER="${1:-$(date +%y%m%d%H%M)}"
ARCHIVE="build/MeshChat-iOS.xcarchive"
EXPORT_DIR="build/export-ios"

if [ ! -f MeshChat/GoogleService-Info.plist ]; then
  echo "MeshChat/GoogleService-Info.plist is missing — the build would have no analytics."
  echo "Add it (see the Analytics section of MeshChat/README.md) and run again."
  exit 1
fi

echo "Archiving MeshChat (Release, build $BUILD_NUMBER)…"
xcodebuild archive \
  -project MeshChat.xcodeproj \
  -scheme MeshChat \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

echo "Uploading to App Store Connect…"
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportOptionsPlist ExportOptions-iOS.plist \
  -exportPath "$EXPORT_DIR" \
  -allowProvisioningUpdates

echo "Done. In App Store Connect, open your app > TestFlight; the build shows up after processing."
