#!/usr/bin/env bash
#
# Build the Mac app the way a release is built — signed with Developer ID and
# syncing with CloudKit's Production environment, the same database TestFlight
# builds on iPhone/iPad use — and install it in /Applications. Nothing is
# notarized, tagged or published; use `make release` for that.
#
# Development builds (`make run-signed`) keep a separate library file and sync
# with CloudKit Development, so the two can be run side by side.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="LangCoach/LangCoach.xcodeproj"
SCHEME="LangCoach"
BUILD_DIR="build/install-mac"
DEST="/Applications/LangCoach.app"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

IDENTITY_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application' | head -1 || true)"
[ -n "$IDENTITY_LINE" ] || die "no 'Developer ID Application' certificate in your keychain"
TEAM_ID="$(echo "$IDENTITY_LINE" | sed -E 's/.*\(([A-Z0-9]{10})\).*/\1/')"

LAST_TAG="$(git tag --list 'v[0-9]*' --sort=-v:refname | head -1)"
VERSION="${VERSION:-${LAST_TAG#v}}"
VERSION="${VERSION:-0.0.1}"

bold "==> Archiving LangCoach $VERSION for macOS (team $TEAM_ID)"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
ARCHIVE="$BUILD_DIR/LangCoach.xcarchive"
LOG="$BUILD_DIR/archive.log"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$BUILD_DIR/DerivedData" \
  -archivePath "$ARCHIVE" -allowProvisioningUpdates archive \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$TEAM_ID" > "$LOG" 2>&1 \
  || { grep -E 'error:' "$LOG" | sort -u >&2; die "archive failed — full log: $LOG"; }

bold "==> Exporting with Developer ID (iCloud Production)"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>$TEAM_ID</string>
	<key>iCloudContainerEnvironment</key>
	<string>Production</string>
</dict>
</plist>
PLIST
LOG="$BUILD_DIR/export.log"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$BUILD_DIR/export" \
  -exportOptionsPlist "$EXPORT_OPTIONS" -allowProvisioningUpdates > "$LOG" 2>&1 \
  || { grep -E 'error' "$LOG" | sort -u >&2; die "export failed — full log: $LOG"; }

APP="$BUILD_DIR/export/LangCoach.app"
codesign --verify --strict --deep "$APP" || die "code signature verification failed"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q '<string>Production</string>' \
  || die "the exported app isn't set to iCloud Production — refusing to install it"

bold "==> Installing to $DEST"
osascript -e 'quit app "LangCoach"' 2>/dev/null || true
sleep 1
rm -rf "$DEST"
ditto "$APP" "$DEST"
echo "    Installed. Open it from /Applications (or: open $DEST)."
