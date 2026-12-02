#!/usr/bin/env bash
# Build one platform unsigned and surface compiler errors where CI can show them.
#
# Usage: scripts/ci-xcodebuild.sh <macOS|iOS>
#
# xcodebuild's raw log is tens of thousands of lines; this keeps the full log as
# an artifact, prints only the diagnostics, and (on GitHub Actions) publishes
# them as a check run + job summary so a failure is readable without the log.
set -uo pipefail

PLATFORM="${1:?usage: ci-xcodebuild.sh <macOS|iOS>}"
case "$PLATFORM" in
  macOS) DEST='platform=macOS' ;;
  iOS)   DEST='generic/platform=iOS Simulator' ;;
  *) echo "unknown platform: $PLATFORM" >&2; exit 2 ;;
esac

LOG="build-$PLATFORM.log"
set +e
xcodebuild -project LangCoach/LangCoach.xcodeproj -scheme LangCoach \
  -configuration Debug -destination "$DEST" -derivedDataPath "build/ci-$PLATFORM" build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  > "$LOG" 2>&1
STATUS=$?
set -e

# Unique compiler / linker / project diagnostics, repo-relative.
ERRORS="$(grep -E '(: error: |^error: |^xcodebuild: error|^ld: |Undefined symbol)' "$LOG" \
  | sed "s#$PWD/##g" | awk '!seen[$0]++' | head -220 || true)"
WARNINGS="$(grep -E ': warning: ' "$LOG" | sed "s#$PWD/##g" | awk '!seen[$0]++' | head -60 || true)"

if [ "$STATUS" -eq 0 ]; then
  echo "✅ $PLATFORM build succeeded"
  CONCLUSION=success
  TITLE="$PLATFORM build succeeded"
else
  echo "❌ $PLATFORM build failed (exit $STATUS)"
  echo "$ERRORS"
  [ -n "$ERRORS" ] || tail -40 "$LOG"
  CONCLUSION=failure
  TITLE="$PLATFORM build failed"
fi

# Launch smoke test (macOS): there is no UI test target, so at least prove the
# app starts — the SwiftData schema loads, every scene finds its environment
# objects — and stays up for a few seconds.
SMOKE="not run"
if [ "$STATUS" -eq 0 ] && [ "$PLATFORM" = "macOS" ] && [ "${SKIP_LAUNCH_SMOKE:-}" != "1" ]; then
  APP="build/ci-macOS/Build/Products/Debug/LangCoach.app"
  "$APP/Contents/MacOS/LangCoach" > launch.log 2>&1 &
  APP_PID=$!
  sleep 12
  if kill -0 "$APP_PID" 2>/dev/null; then
    SMOKE="launched and stayed up for 12s"
    kill "$APP_PID" 2>/dev/null || true
  else
    wait "$APP_PID" 2>/dev/null; CODE=$?
    SMOKE="app exited during launch (status $CODE)"
    STATUS=1; CONCLUSION=failure; TITLE="macOS launch smoke test failed"
  fi
  echo "Launch smoke test: $SMOKE"
  # Surface storage/schema complaints even when the app survives them.
  SMOKE="$SMOKE
$(grep -iE 'fatal|error|couldn.t be opened|CoreData|SwiftData' launch.log | head -25 || true)"
fi

# Launch smoke test (iOS): install the build in a simulator and check it is
# still running after 20 seconds.
if [ "$STATUS" -eq 0 ] && [ "$PLATFORM" = "iOS" ] && [ "${SKIP_LAUNCH_SMOKE:-}" != "1" ]; then
  APP="build/ci-iOS/Build/Products/Debug-iphonesimulator/LangCoach.app"
  BUNDLE_ID="com.byisaacs.LangCoach"
  DEVICE="$(xcrun simctl list devices available -j \
    | jq -r '[.devices[][] | select(.name | startswith("iPhone"))][0].udid // empty')"
  if [ -z "$DEVICE" ]; then
    SMOKE="skipped: no iPhone simulator available on this runner"
  else
    {
      xcrun simctl boot "$DEVICE" 2>&1 || true
      xcrun simctl bootstatus "$DEVICE" -b 2>&1 | tail -1
      xcrun simctl install "$DEVICE" "$APP" 2>&1
      xcrun simctl launch "$DEVICE" "$BUNDLE_ID" 2>&1
    } > launch.log || true
    sleep 20
    if xcrun simctl spawn "$DEVICE" launchctl list 2>/dev/null | grep -q "$BUNDLE_ID"; then
      SMOKE="launched in the simulator and stayed up for 20s"
    else
      SMOKE="app is not running 20s after launch in the simulator
$(tail -15 launch.log)"
      STATUS=1; CONCLUSION=failure; TITLE="iOS launch smoke test failed"
    fi
    xcrun simctl shutdown "$DEVICE" >/dev/null 2>&1 || true
  fi
  echo "Launch smoke test: $SMOKE"
fi

BODY="$(printf '### Errors\n```\n%s\n```\n### Warnings\n```\n%s\n```\n### Launch smoke test\n```\n%s\n```\n### Log tail\n```\n%s\n```\n' \
  "${ERRORS:-none}" "${WARNINGS:-none}" "$SMOKE" "$(tail -25 "$LOG" | sed "s#$PWD/##g")")"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '## %s\n%s\n' "$TITLE" "$BODY" >> "$GITHUB_STEP_SUMMARY"
fi

# Publish diagnostics as a check run so they're visible on the commit/PR.
if [ -n "${GITHUB_TOKEN:-}" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
  jq -n --arg name "Diagnostics ($PLATFORM)" --arg sha "${HEAD_SHA:-$GITHUB_SHA}" \
        --arg conclusion "$CONCLUSION" --arg title "$TITLE" --arg text "${BODY:0:60000}" \
    '{name:$name, head_sha:$sha, status:"completed", conclusion:$conclusion,
      output:{title:$title, summary:$title, text:$text}}' \
  | curl -fsS -X POST "https://api.github.com/repos/$GITHUB_REPOSITORY/check-runs" \
      -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" \
      -d @- > /dev/null || echo "warning: could not publish check run"
fi

exit "$STATUS"
