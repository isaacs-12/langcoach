#!/usr/bin/env bash
#
# Archive the iOS app and upload it to TestFlight.
#
# Usage:
#   make testflight             # archive, export and upload
#   make testflight DRY_RUN=1   # archive and export an .ipa locally, no upload
#
# Each upload gets a fresh build number (UTC timestamp), so it can be run as
# often as you like; with "Automatic Updates" on in the TestFlight app, the
# phone installs every new build over the old one and keeps its data.
#
# One-time setup (docs/SETUP.md, "TestFlight"):
#   - Xcode signed in to the developer account (Xcode > Settings > Accounts).
#   - An app record in App Store Connect for bundle ID com.byisaacs.LangCoach.
#   - The CloudKit schema deployed to Production (TestFlight builds use it).
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="LangCoach/LangCoach.xcodeproj"
SCHEME="LangCoach"
BUILD_DIR="build/testflight"
DRY_RUN="${DRY_RUN:-}"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

bold "==> Preflight"
command -v xcodebuild >/dev/null || die "xcodebuild not found (install Xcode)"

# The team ID comes from the Developer ID certificate, as in release.sh, so it
# never has to be committed to the project file.
IDENTITY_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Distribution' | head -1 || true)"
TEAM_ID="${TEAM_ID:-$(echo "$IDENTITY_LINE" | sed -E 's/.*\(([A-Z0-9]{10})\).*/\1/')}"
[ ${#TEAM_ID} -eq 10 ] || die "couldn't determine your team ID — run with TEAM_ID=XXXXXXXXXX"

# Marketing version: the newest vX.Y.Z tag (matches the Mac release), else 0.0.1.
LAST_TAG="$(git tag --list 'v[0-9]*' --sort=-v:refname | head -1)"
VERSION="${VERSION:-${LAST_TAG#v}}"
VERSION="${VERSION:-0.0.1}"
BUILD_NUMBER="$(date -u +%Y%m%d%H%M)"

[ -z "$(git status --porcelain -- LangCoach)" ] \
  || echo "    note: uncommitted changes under LangCoach/ will be included in this build"

bold "==> Archiving LangCoach $VERSION ($BUILD_NUMBER) for iOS, team $TEAM_ID"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
ARCHIVE="$BUILD_DIR/LangCoach.xcarchive"
LOG="$BUILD_DIR/archive.log"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$BUILD_DIR/DerivedData" \
  -archivePath "$ARCHIVE" -allowProvisioningUpdates archive \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGN_STYLE=Automatic \
  DEVELOPMENT_TEAM="$TEAM_ID" > "$LOG" 2>&1 \
  || { grep -E 'error:' "$LOG" | sort -u >&2; die "archive failed — full log: $LOG"; }

DESTINATION="upload"
[ -n "$DRY_RUN" ] && DESTINATION="export"

bold "==> Exporting for App Store Connect ($DESTINATION)"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>$DESTINATION</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>$TEAM_ID</string>
	<key>iCloudContainerEnvironment</key>
	<string>Production</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
PLIST
LOG="$BUILD_DIR/export.log"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$BUILD_DIR/export" \
  -exportOptionsPlist "$EXPORT_OPTIONS" -allowProvisioningUpdates > "$LOG" 2>&1 \
  || { grep -E 'error' "$LOG" | sort -u >&2; die "export/upload failed — full log: $LOG"; }

if [ -n "$DRY_RUN" ]; then
  bold "==> Dry run: exported $(ls "$BUILD_DIR"/export/*.ipa), nothing uploaded"
else
  bold "==> Uploaded build $BUILD_NUMBER"
  echo "    It appears in TestFlight after Apple finishes processing (usually 5–15 minutes)."
fi
