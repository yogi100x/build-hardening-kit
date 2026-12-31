#!/usr/bin/env bash
# build-hardening-kit installer.
# Copies a hardening variant into a target repo, wires hooks, prints next steps.
#
# Usage:
#   ./install.sh <any|ts|js|go|python|rust|polyglot|google> [target-dir]
#
#   target-dir defaults to the current directory.
#   `any` installs only the language-neutral checks (scripts/verify.sh; its --init writes .checks).
#   Every language variant includes them.
#   `google` installs the governance layer (CODEOWNERS, Dependabot, CodeQL,
#   branch-protection + Google-grade docs) — layer it on top of a language variant.
#   Existing files are NOT overwritten unless you pass FORCE=1.
set -euo pipefail

KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VARIANT="${1:-}"
TARGET="${2:-$(pwd)}"
FORCE="${FORCE:-0}"

if [ -z "$VARIANT" ]; then
  echo "usage: install.sh <any|ts|js|go|python|rust|polyglot|google> [target-dir]" >&2
  exit 2
fi
if [ ! -d "$TARGET" ]; then
  echo "target dir not found: $TARGET" >&2
  exit 2
fi

yellow() { printf "\033[33m%s\033[0m\n" "$1"; }
green() { printf "\033[32m%s\033[0m\n" "$1"; }

# copy SRC -> DST (relative to TARGET). Skip if exists unless FORCE=1.
copy() {
  local src="$1" dst="$TARGET/$2"
  if [ -e "$dst" ] && [ "$FORCE" != "1" ]; then
    yellow "skip (exists): $2   [FORCE=1 to overwrite]"
    return
  fi
  mkdir -p "$(dirname "$dst")"
  # Copy into an existing directory, not inside it as a nested copy.
  if [ -d "$src" ]; then mkdir -p "$dst" && cp -R "$src/." "$dst/"; else cp "$src" "$dst"; fi
  green "copied: $2"
}

# The language-neutral contract. Every variant except `google` gets it.
install_core() {
  local s
  for s in verify check-gates prove-test; do
    copy "$KIT/core/scripts/$s.sh" "scripts/$s.sh"
  done
  copy "$KIT/core/workflows/gate-guard.yml" ".github/workflows/gate-guard.yml"
  copy "$KIT/docs/CHECKS.md" "docs/CHECKS.md"
}

install_semgrep_gitleaks() {
  copy "$KIT/polyglot/.pre-commit-config.yaml" ".pre-commit-config.yaml"
  copy "$KIT/polyglot/semgrep" "semgrep"
  copy "$KIT/polyglot/.gitleaks.toml" ".gitleaks.toml"
}

install_shared_node() {
  install_core
  copy "$KIT/shared/.prettierrc.json" ".prettierrc.json"
  copy "$KIT/shared/.prettierignore" ".prettierignore"
  copy "$KIT/shared/.husky" ".husky"
  copy "$KIT/shared/.github/workflows/ci.yml" ".github/workflows/ci.yml"
  copy "$KIT/shared/.github/scripts/check-env-schema.sh" ".github/scripts/check-env-schema.sh"
  copy "$KIT/shared/.github/scripts/check-baseline-shrinkage.sh" ".github/scripts/check-baseline-shrinkage.sh"
  copy "$KIT/shared/eslint-plugin-template" "packages/eslint-plugin"
  chmod +x "$TARGET/.husky/"* "$TARGET/.github/scripts/"*.sh 2>/dev/null || true
}

install_governance() {
  copy "$KIT/.github/CODEOWNERS" ".github/CODEOWNERS"
  copy "$KIT/.github/dependabot.yml" ".github/dependabot.yml"
  copy "$KIT/.github/workflows/codeql.yml" ".github/workflows/codeql.yml"
  copy "$KIT/docs/BRANCH_PROTECTION.md" "docs/BRANCH_PROTECTION.md"
  copy "$KIT/GOOGLE_GRADE.md" "GOOGLE_GRADE.md"
  copy "$KIT/DAL_POLICY.md" "DAL_POLICY.md"
}

INIT='scripts/verify.sh --init, replace every TODO in .checks, then scripts/verify.sh. See docs/CHECKS.md'

case "$VARIANT" in
  any)
    install_core
    copy "$KIT/core/workflows/verify.yml" ".github/workflows/verify.yml"
    NEXT="$INIT"
    ;;
  rust)
    install_core
    copy "$KIT/core/workflows/verify.yml" ".github/workflows/verify.yml"
    install_semgrep_gitleaks
    NEXT="pre-commit install --hook-type pre-commit --hook-type pre-push. Then: $INIT"
    ;;
  ts)
    install_shared_node
    copy "$KIT/ts/eslint.config.mjs" "eslint.config.mjs"
    copy "$KIT/ts/tsconfig.json" "tsconfig.json"
    copy "$KIT/ts/package.snippet.json" "package.snippet.json"
    NEXT="Merge package.snippet.json into package.json, then: npm install && npm run baseline:generate. Then: $INIT"
    ;;
  js)
    install_shared_node
    copy "$KIT/js/eslint.config.mjs" "eslint.config.mjs"
    copy "$KIT/js/jsconfig.json" "jsconfig.json"
    copy "$KIT/js/package.snippet.json" "package.snippet.json"
    NEXT="Merge package.snippet.json into package.json, then: npm install && npm run baseline:generate. Then: $INIT"
    ;;
  go)
    install_core
    copy "$KIT/core/workflows/verify.yml" ".github/workflows/verify.yml"
    copy "$KIT/go/.golangci.yml" ".golangci.yml"
    copy "$KIT/go/rules.go" "rules.go"
    copy "$KIT/go/ci.snippet.yml" ".github/ci.go.snippet.yml"
    install_semgrep_gitleaks
    NEXT="Set your module path in .golangci.yml (prefix(...)). go get github.com/quasilyte/go-ruleguard/dsl. Then: pre-commit install --hook-type pre-commit --hook-type pre-push. Then: $INIT"
    ;;
  python)
    install_core
    copy "$KIT/core/workflows/verify.yml" ".github/workflows/verify.yml"
    copy "$KIT/python/pyproject.snippet.toml" "pyproject.snippet.toml"
    copy "$KIT/python/ci.snippet.yml" ".github/ci.python.snippet.yml"
    install_semgrep_gitleaks
    NEXT="Merge pyproject.snippet.toml into pyproject.toml. Then: pipx install pre-commit && pre-commit install --hook-type pre-commit --hook-type pre-push. Then: $INIT"
    ;;
  polyglot)
    install_core
    copy "$KIT/core/workflows/verify.yml" ".github/workflows/verify.yml"
    install_semgrep_gitleaks
    copy "$KIT/polyglot/ci.yml" ".github/workflows/ci.yml"
    NEXT="pipx install pre-commit && pre-commit install --hook-type pre-commit --hook-type pre-push. Then: $INIT"
    ;;
  google)
    install_governance
    NEXT='Edit .github/CODEOWNERS, then enforce: see docs/BRANCH_PROTECTION.md. Layer this on top of a language variant (run install.sh <any|ts|js|go|python|rust|polyglot> too).'
    ;;
  *)
    echo "unknown variant: $VARIANT (use any|ts|js|go|python|rust|polyglot|google)" >&2
    exit 2
    ;;
esac

echo
green "== $VARIANT hardening installed into $TARGET =="
echo
yellow "DAL policy: raw DB queries are blocked outside dal/ — see DAL_POLICY.md."
echo "Next: $NEXT"
