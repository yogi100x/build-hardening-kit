#!/usr/bin/env bash
# Ratchet gate: the baseline violation total may shrink or stay flat, never grow.
# There is no opt-out: a PR that does not touch the baseline cannot grow it.
# BASE_REF defaults to origin/main.
set -euo pipefail

BASELINE="packages/eslint-plugin/src/baselines/raw-db-from.json"
BASE_REF="${BASE_REF:-origin/main}"

# Reads JSON on stdin. Malformed input is an error, never a count of 0.
count() {
  node -e '
    const b = JSON.parse(require("fs").readFileSync(0, "utf8"));
    const n = Object.values(b ?? {});
    if (b === null || typeof b !== "object" || Array.isArray(b) || !n.every((v) => Number.isInteger(v) && v >= 0)) throw new Error("bad baseline");
    console.log(n.reduce((a, v) => a + v, 0));'
}

if [ ! -f "$BASELINE" ]; then
  echo "FAIL: baseline missing at $BASELINE (fail-closed)"
  exit 1
fi
if ! git rev-parse --verify -q "$BASE_REF^{commit}" >/dev/null; then
  echo "FAIL: $BASE_REF not available, cannot compare (use fetch-depth: 0)"
  exit 1
fi

PR_TOTAL=$(count < "$BASELINE")

if [ -z "$(git ls-tree "$BASE_REF" -- "$BASELINE")" ]; then
  echo "OK: first baseline, seeding at $PR_TOTAL ($BASE_REF has none)"
  exit 0
fi
MAIN_TOTAL=$(git show "$BASE_REF:$BASELINE" | count)

echo "baseline total: main=$MAIN_TOTAL  pr=$PR_TOTAL"

if [ "$PR_TOTAL" -gt "$MAIN_TOTAL" ]; then
  echo "FAIL: baseline grew ($MAIN_TOTAL -> $PR_TOTAL). Fix the new violations."
  exit 1
fi

echo "OK: baseline did not grow"
