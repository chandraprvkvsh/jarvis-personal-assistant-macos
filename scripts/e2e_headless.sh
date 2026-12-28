#!/bin/bash
# Headless end-to-end scenarios against the real pipeline (fake clock). Rules only; --live uses the live local model.
# Usage: scripts/e2e_headless.sh [--live]
set -u
cd "$(dirname "$0")/.."
swift build --product jarvisctl 2>&1 | grep -E "error:" && exit 2
S=$(mktemp -d /tmp/jh-XXXXXX); . scripts/e2e_isolate.sh; isolate "$S"; trap 'rm -rf "$S"' EXIT
BIN=.build/debug/jarvisctl
# A test run has no model unless it is given one: --live names the user's settings file to the app; this script never reads it.
OFFLINE="--offline"; ENVFILE=/dev/null
[ "${1:-}" = "--live" ] && { OFFLINE=""; ENVFILE="$HOME/.config/local-llm/local-llm.env"; }
export JARVIS_ENV_FILE="$ENVFILE"
EXTRA="$OFFLINE --allow-health"      # synthetic fixtures in throw-away folders; the real app routes such sentences to Vitalis
TZ_ARGS=(--tz Asia/Kolkata)
fail=0
run() { # name script clock [data-dir]
  local out
  if [ -n "${4:-}" ]; then out=$($BIN run --script "$2" --clock "$3" "${TZ_ARGS[@]}" --data-dir "$4" $EXTRA 2>&1); else out=$($BIN run --script "$2" --clock "$3" "${TZ_ARGS[@]}" $EXTRA 2>&1); fi
  local last; last=$(echo "$out" | tail -1)
  if echo "$last" | grep -q '^PASS'; then echo "PASS  $1  ($last)"; else echo "FAIL  $1"; echo "$out" | grep -E "FAIL|say  |      <" | head -20; fail=1; fi
}
for f in day-in-the-life ambiguity-and-delete quiet-hours-and-mercy recurring-and-slips injection memory; do
  run "$f" "Fixtures/e2e/$f.jsonl" "2026-12-20 14:00"
done
D=$(mktemp -d)
run restart-part1 Fixtures/e2e/restart-part1.jsonl "2026-12-20 14:00" "$D"
run restart-part2 Fixtures/e2e/restart-part2.jsonl "2026-12-20 17:00" "$D"
rm -rf "$D"
D=$(mktemp -d)
run memory-restart-part1 Fixtures/e2e/memory-restart-part1.jsonl "2026-12-20 14:00" "$D"
run memory-restart-part2 Fixtures/e2e/memory-restart-part2.jsonl "2026-12-20 17:00" "$D"
rm -rf "$D"
[ $fail -eq 0 ] && echo "ALL SCENARIOS PASSED" || echo "SOME SCENARIOS FAILED"
exit $fail
