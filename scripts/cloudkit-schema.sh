#!/usr/bin/env bash
#
# Create every SwiftData record type in the CloudKit Development environment,
# so the complete schema can be deployed to Production in one go.
# Run through `make cloudkit-schema`, which builds the signed Debug app first.
#
# Afterwards: CloudKit Console > iCloud.com.byisaacs.LangCoach >
# Deploy Schema Changes… (see docs/SETUP.md).
#
set -euo pipefail

APP="${1:?usage: cloudkit-schema.sh path/to/LangCoach.app}"
BIN="$APP/Contents/MacOS/LangCoach"
[ -x "$BIN" ] || { echo "error: $BIN not found" >&2; exit 1; }

LOG="$(mktemp -t cloudkit-schema)"
"$BIN" -InitializeCloudKitSchema YES 2> "$LOG" &
PID=$!
trap 'kill $PID 2>/dev/null || true' EXIT

echo "==> Creating record types in CloudKit Development (up to 2 minutes)…"
for _ in $(seq 1 120); do
  if grep -q 'CloudKitSchema:' "$LOG"; then break; fi
  kill -0 $PID 2>/dev/null || break
  sleep 1
done

RESULT="$(grep -o 'CloudKitSchema:.*' "$LOG" | head -1 || true)"
[ -n "$RESULT" ] || { echo "error: no result after 2 minutes — log: $LOG" >&2; exit 1; }
echo "    $RESULT"
case "$RESULT" in
  *OK*) echo "==> Now deploy it: CloudKit Console > iCloud.com.byisaacs.LangCoach > Deploy Schema Changes…" ;;
  *) exit 1 ;;
esac
