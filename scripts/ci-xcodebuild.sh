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

BODY="$(printf '### Errors\n```\n%s\n```\n### Warnings\n```\n%s\n```\n### Log tail\n```\n%s\n```\n' \
  "${ERRORS:-none}" "${WARNINGS:-none}" "$(tail -25 "$LOG" | sed "s#$PWD/##g")")"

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
