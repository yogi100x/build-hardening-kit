#!/usr/bin/env bash
# Flags changes that could weaken verification: edited gates, deleted or skipped
# tests, fewer assertions, new lint/type suppressions.
#   check-gates.sh BASE [HEAD]
# Exit 0 = nothing found, 1 = a human must approve, 2 = error.
# This only reads git objects; it never executes code from HEAD.
set -euo pipefail

[ $# -ge 1 ] || { echo "usage: check-gates.sh BASE [HEAD]" >&2; exit 2; }
HEAD_REF="${2:-HEAD}"
BASE="$(git merge-base "$1" "$HEAD_REF")" || { echo "no merge base for $1 and $HEAD_REF" >&2; exit 2; }

TEST_RE='(^|/)(tests?|__tests__|specs?|e2e)/|(^|/)test_[^/]*$|[._-](test|spec)s?\.[^/]+$|(Test|Tests|Spec)\.[A-Za-z]+$|(^|/)(tests?|spec)\.[^/]+$'
GATE_RE='^\.checks$|(^|/)\.github/|(^|/)CODEOWNERS$|(^|/)\.husky/|(^|/)semgrep/|(^|/)packages/eslint-plugin/|(^|/)baselines/|(^|/)scripts/(verify|check-gates|prove-test)\.sh$|(^|/)(\.gitleaks\.toml|\.gitleaksignore|\.semgrepignore|\.pre-commit-config\.yaml|\.golangci\.ya?ml|rules\.go|ruff\.toml|\.ruff\.toml|mypy\.ini|pytest\.ini|setup\.cfg|tox\.ini|conftest\.py|clippy\.toml|rustfmt\.toml|Makefile|[tj]sconfig[^/]*\.json|\.prettierrc[^/]*|\.prettierignore|\.eslintrc[^/]*|\.oxlintrc\.json|biome\.jsonc?|(eslint|vitest|vite|jest|playwright|stryker)\.conf(ig)?\.[a-z]+)$'
SKIP_RE='(it|test|describe|suite|context)(\.[a-z]+)*\.(skip|todo|only|failing)|(^|[^a-zA-Z.])(xit|xdescribe|xtest|fdescribe|fit)\(|mark\.(skip|skipif|xfail)|(pytest|unittest)\.skip|[tb]\.Skip|#\[ignore|@(Disabled|Ignore)'
SUPPRESS_RE='eslint-disable|oxlint-disable|biome-ignore|@ts-(ignore|nocheck|expect-error)|type: *ignore|# *noqa|nolint|nosemgrep|gitleaks:allow|#!?\[allow\(|pragma: no (cover|mutate)|Stryker disable'
ASSERT_RE='assert|expect\(|\.should|require\.|t\.(Error|Fatal)'
MANIFEST_RE='"(pre|post)?(lint|test|typecheck|type-check|types|format:check|build)"[[:space:]]*:|^.\[tool\.|^.(select|extend-select|ignore|extend-ignore|exclude|strict|addopts|disallow_|warn_|testpaths)|^.\[(workspace\.)?lints'

# Extra protected path prefixes, from BASE so the change under review cannot drop them.
EXTRA="$(git show "$BASE:.checks" 2>/dev/null | sed -n 's/^[[:space:]]*gates[[:space:]]*=[[:space:]]*//p' | tr -s '[:space:]' '\n' || true)"
is_extra() {
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$1" in "$p" | "${p%/}"/*) return 0 ;; esac
  done <<< "$EXTRA"
  return 1
}

FOUND=0
flag() { echo "GATE: $*"; FOUND=1; }
lines() { git diff --no-ext-diff --no-textconv -U0 "$BASE" "$HEAD_REF" -- ":(top,literal)$1" | grep -v '^\(+++\|---\) ' || true; }

LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT
git diff --no-ext-diff --no-renames --name-status -z "$BASE" "$HEAD_REF" > "$LIST"

while IFS= read -r -d '' status && IFS= read -r -d '' file; do
  if printf '%s\n' "$file" | grep -Eq "$GATE_RE" || is_extra "$file"; then flag "check configuration changed: $file"; fi
  diff="$(lines "$file")"
  added="$(printf '%s\n' "$diff" | grep '^+' || true)"
  if printf '%s\n' "$file" | grep -Eq "$TEST_RE"; then
    if [ "$status" = D ]; then flag "test file deleted or moved: $file"; continue; fi
    plus="$(printf '%s\n' "$added" | grep -Ec "$ASSERT_RE" || true)"
    minus="$(printf '%s\n' "$diff" | grep '^-' | grep -Ec "$ASSERT_RE" || true)"
    if [ "$minus" -gt "$plus" ]; then flag "fewer assertions (-$minus +$plus): $file"; fi
  fi
  case "$file" in *.md) continue ;; esac
  if printf '%s\n' "$added" | grep -Eq "$SKIP_RE"; then flag "test skipped or narrowed: $file"; fi
  if printf '%s\n' "$added" | grep -Eq "$SUPPRESS_RE"; then flag "check suppressed inline: $file"; fi
  case "${file##*/}" in
    package.json | pyproject.toml | Cargo.toml)
      if [ "$status" = D ]; then flag "project file deleted: $file"; fi
      if [ "$status" = M ] && printf '%s\n' "$diff" | grep -Eq "$MANIFEST_RE"; then
        flag "check settings changed: $file"
      fi
      ;;
  esac
done < "$LIST"

if [ $FOUND -ne 0 ]; then echo "check-gates: human approval required"; exit 1; fi
echo "check-gates: clean"
