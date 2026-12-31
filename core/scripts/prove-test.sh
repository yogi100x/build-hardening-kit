#!/usr/bin/env bash
# Proves a bug fix has a test that catches the bug.
#   prove-test.sh BASE [TEST_FILE...]
# Runs the test stage three times in a throwaway worktree:
#   1. BASE as is                  must pass (otherwise a failure proves nothing)
#   2. BASE + the new tests        must FAIL
#   3. HEAD                        must pass
# Test files default to test-looking files changed since BASE. Only commits count.
# Limit: a test that fails to compile on BASE also counts as failing, so read step 2.
set -euo pipefail

[ $# -ge 1 ] || { echo "usage: prove-test.sh BASE [TEST_FILE...]" >&2; exit 2; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
HEAD_SHA="$(git rev-parse HEAD)"
BASE="$(git merge-base "$1" HEAD)"
shift
TEST_RE='(^|/)(tests?|__tests__|specs?|e2e)/|(^|/)test_[^/]*$|[._-](test|spec)s?\.[^/]+$|(Test|Tests|Spec)\.[A-Za-z]+$|(^|/)(tests?|spec)\.[^/]+$'

TMP="$(mktemp -d)"
WT="$TMP/wt"
trap 'git worktree remove --force "$WT" >/dev/null 2>&1 || true; rm -rf "$TMP"' EXIT

if [ $# -gt 0 ]; then
  printf '%s\n' "$@" > "$TMP/tests"
else
  git diff --no-renames --name-only --diff-filter=AM "$BASE" HEAD | grep -E "$TEST_RE" |
    grep -Ev '^scripts/(verify|check-gates|prove-test)\.sh$' > "$TMP/tests" || true
fi
[ -s "$TMP/tests" ] || { echo "FAIL: no test file changed since $BASE" >&2; exit 1; }

# Use HEAD's committed contract for every run.
git show "HEAD:.checks" > "$TMP/checks"
export CHECKS_FILE="$TMP/checks"
git worktree add -q --detach "$WT" "$BASE"
cd "$WT"

echo "== 1/3 base must pass"
"$HERE/verify.sh" --setup
"$HERE/verify.sh" --only test || { echo "INCONCLUSIVE: tests already fail on base" >&2; exit 2; }

echo "== 2/3 base plus new tests must fail"
while IFS= read -r f; do git checkout -q "$HEAD_SHA" -- "$f"; done < "$TMP/tests"
if "$HERE/verify.sh" --only test; then
  echo "FAIL: new tests pass without the fix, so they do not catch the bug" >&2
  exit 1
fi

echo "== 3/3 head must pass"
git checkout -q --force "$HEAD_SHA"
"$HERE/verify.sh" --setup
"$HERE/verify.sh" --only test || { echo "FAIL: tests fail on head" >&2; exit 1; }
echo "prove-test: passed"
