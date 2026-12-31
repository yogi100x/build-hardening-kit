#!/usr/bin/env bash
# One verification contract for any language. Local, CI and the lander all run this.
#
#   verify.sh --init         detect projects and write .checks (never overwrites)
#   verify.sh --setup        run each section's `setup` command (install dependencies)
#   verify.sh                every declared stage
#   verify.sh --fast         format, lint, types, test only
#   verify.sh --only STAGE   one stage, e.g. test or mutation
#
# Fails closed: a missing manifest, undeclared stage, TODO, missing tool,
# uncovered project, or a test run that shows no passing tests is a failure.
# Env: CHECKS_FILE (default .checks), BASE_REF (default: the remote's main branch).
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
CHECKS_FILE="${CHECKS_FILE:-$ROOT/.checks}"
REQUIRED="format lint types test audit"
FAST="format lint types test"
KNOWN="$REQUIRED build mutation e2e setup test_expect skip gates"
export CI="${CI:-1}" NO_COLOR=1

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
FAILED=0
fail() { echo "FAIL: $*" >&2; FAILED=1; }
die() { echo "FAIL: $*" >&2; exit 2; }

# --- project detection -------------------------------------------------------

# Prints "dir<TAB>lang" for every project marker in the repo.
detect() {
  git ls-files -co --exclude-standard | while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "${f##*/}" in
      package.json) lang=node ;;
      pyproject.toml | setup.py | requirements.txt) lang=python ;;
      go.mod) lang=go ;;
      Cargo.toml) lang=rust ;;
      pom.xml | build.gradle | build.gradle.kts) lang=java ;;
      Gemfile) lang=ruby ;;
      composer.json) lang=php ;;
      *.csproj | *.fsproj | *.sln) lang=dotnet ;;
      mix.exs) lang=elixir ;;
      Package.swift) lang=swift ;;
      pubspec.yaml) lang=dart ;;
      CMakeLists.txt) lang=cpp ;;
      *) continue ;;
    esac
    dir="$(dirname "$f")"
    printf '%s\t%s\n' "$dir" "$lang"
  done | sort -u
}

# Does a project at $1 also build its nested projects of language $2?
is_workspace() {
  case "$2" in
    node) [ -f "$1/pnpm-workspace.yaml" ] || grep -Eq '"workspaces"[[:space:]]*:' "$1/package.json" 2>/dev/null ;;
    rust) grep -q '^\[workspace\]' "$1/Cargo.toml" 2>/dev/null ;;
    java) [ -f "$1/settings.gradle" ] || [ -f "$1/settings.gradle.kts" ] || grep -q '<modules>' "$1/pom.xml" 2>/dev/null ;;
    dotnet) compgen -G "$1/*.sln" > /dev/null ;;
    cpp) grep -qi 'add_subdirectory' "$1/CMakeLists.txt" 2>/dev/null ;;
    *) false ;;
  esac
}

# Is project $1/$2 covered by a "dir<TAB>lang" line in file $3?
covered() {
  local dir="$1" lang="$2" list="$3"
  grep -qxF "$dir	$lang" "$list" && return 0
  while [ "$dir" != "." ]; do
    dir="$(dirname "$dir")"
    if grep -qxF "$dir	$lang" "$list" && is_workspace "$dir" "$lang"; then return 0; fi
  done
  return 1
}

# --- --init ------------------------------------------------------------------

node_script() { # stage command for the first package.json script that exists
  local dir="$1" pm="$2" s
  shift 2
  for s in "$@"; do
    if node -e 'process.exit((require(process.argv[1]).scripts||{})[process.argv[2]]?0:1)' \
      "$ROOT/$dir/package.json" "$s" 2>/dev/null; then
      echo "$pm run $s"
      return
    fi
  done
  echo "TODO add a package.json script ($1) or a command"
}

preset() {
  local dir="$1" lang="$2" pm install run=""
  case "$lang" in
    node)
      pm=npm install="npm ci"
      for d in "$dir" .; do
        if [ -f "$d/pnpm-lock.yaml" ]; then pm=pnpm install="pnpm install --frozen-lockfile"; break; fi
        if [ -f "$d/yarn.lock" ]; then pm=yarn install="yarn install --immutable"; break; fi
        if [ -f "$d/bun.lock" ] || [ -f "$d/bun.lockb" ]; then pm=bun install="bun install --frozen-lockfile"; break; fi
      done
      echo "setup = $install"
      echo "format = $(node_script "$dir" $pm format:check)"
      echo "lint = $(node_script "$dir" $pm lint)"
      echo "types = $(node_script "$dir" $pm typecheck type-check types)"
      echo "test = $(node_script "$dir" $pm test)"
      echo "test_expect = [1-9][0-9]* pass(ed|ing)?|pass [1-9]"
      case $pm in
        npm | pnpm) echo "audit = $pm audit --audit-level=high" ;;
        *) echo "audit = TODO dependency audit command" ;;
      esac
      ;;
    python)
      if [ -f "$dir/uv.lock" ]; then
        run="uv run "
        echo "setup = uv sync --locked"
      else
        echo "setup = TODO install dependencies plus ruff, mypy, pytest, pip-audit"
      fi
      echo "format = ${run}ruff format --check ."
      echo "lint = ${run}ruff check ."
      echo "types = ${run}mypy ."
      echo "test = ${run}pytest -q"
      echo "test_expect = [1-9][0-9]* passed"
      echo "audit = ${run}pip-audit"
      ;;
    go)
      echo "setup = go mod download"
      echo "format = test -z \"\$(gofmt -l . | tee /dev/stderr)\""
      echo "lint = golangci-lint run"
      echo "types = go vet ./... && go build ./..."
      echo "test = go test -race -v ./..."
      echo "test_expect = ^--- PASS"
      echo "audit = govulncheck ./..."
      ;;
    rust)
      echo "setup = cargo fetch --locked"
      echo "format = cargo fmt --all --check"
      echo "lint = cargo clippy --workspace --all-targets --locked -- -D warnings"
      echo "types = cargo check --workspace --all-targets --locked"
      echo "test = cargo test --workspace --locked"
      echo "test_expect = test result: ok\\. [1-9][0-9]* passed"
      echo "audit = cargo audit"
      ;;
    *)
      for s in $REQUIRED; do echo "$s = TODO $lang $s command"; done
      echo "test_expect = TODO regex that only matches when at least one test passed"
      ;;
  esac
}

init() {
  [ ! -e "$CHECKS_FILE" ] || die "$CHECKS_FILE already exists; edit it instead"
  detect > "$TMP/found"
  [ -s "$TMP/found" ] || printf '.\tother\n' > "$TMP/found"
  # shellcheck disable=SC2094 # found is only read here
  {
    echo "# Verification contract, run by scripts/verify.sh. Format:"
    echo "#   [directory language]"
    echo "#   stage = shell command          required: $REQUIRED"
    echo "#   stage = none: reason           waive a stage, visibly"
    echo "#   stage = nightly: command       audit, e2e, mutation: run only with --only"
    echo "#   gates = path path              extra files check-gates.sh protects"
    echo "#   test_expect = regex            must match the test output"
    echo "#   skip = reason                  exclude a whole project"
    echo "# Optional stages: setup, build, e2e, mutation. TODO always fails."
    while IFS='	' read -r dir lang; do
      grep -vxF "$dir	$lang" "$TMP/found" > "$TMP/others" || true
      if covered "$dir" "$lang" "$TMP/others"; then continue; fi
      echo
      echo "[$dir $lang]"
      preset "$dir" "$lang"
    done < "$TMP/found"
  } > "$TMP/checks"
  mv "$TMP/checks" "$CHECKS_FILE"
  echo "wrote $CHECKS_FILE"
  grep -n 'TODO ' "$CHECKS_FILE" || true
}

# --- manifest ----------------------------------------------------------------

# Writes "dir<TAB>lang<TAB>key<TAB>value" rows to $TMP/rows, sections to $TMP/sections.
parse() {
  [ -f "$CHECKS_FILE" ] || die "no $CHECKS_FILE. Run: scripts/verify.sh --init"
  local line dir="" lang="" key value n=0
  : > "$TMP/rows"
  : > "$TMP/sections"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line="$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    case "$line" in
      '' | '#'*) continue ;;
      '['*' '*']')
        line="${line#\[}"
        line="${line%\]}"
        lang="${line##* }"
        dir="${line% *}"
        [ -d "$dir" ] || die "$CHECKS_FILE:$n: no such directory: $dir"
        grep -qxF "$dir	$lang" "$TMP/sections" && die "$CHECKS_FILE:$n: duplicate section"
        printf '%s\t%s\n' "$dir" "$lang" >> "$TMP/sections"
        ;;
      *=*)
        [ -n "$dir" ] || die "$CHECKS_FILE:$n: entry before any [directory language]"
        key="$(printf '%s' "${line%%=*}" | tr -d '[:space:]')"
        value="$(printf '%s' "${line#*=}" | sed 's/^[[:space:]]*//')"
        case " $KNOWN " in *" $key "*) ;; *) die "$CHECKS_FILE:$n: unknown stage: $key" ;; esac
        [ -n "$value" ] || die "$CHECKS_FILE:$n: empty value for $key"
        [ -z "$(get "$dir" "$lang" "$key")" ] || die "$CHECKS_FILE:$n: duplicate $key"
        printf '%s\t%s\t%s\t%s\n' "$dir" "$lang" "$key" "$value" >> "$TMP/rows"
        ;;
      *) die "$CHECKS_FILE:$n: cannot parse: $line" ;;
    esac
  done < "$CHECKS_FILE"
  [ -s "$TMP/sections" ] || die "$CHECKS_FILE declares no projects"
}

get() {
  local prefix="$1	$2	$3	" row
  while IFS= read -r row; do
    case "$row" in "$prefix"*) printf '%s' "${row#"$prefix"}"; return ;; esac
  done < "$TMP/rows"
}

resolve_base() {
  local ref
  if [ -n "${BASE_REF:-}" ]; then
    git rev-parse --verify -q "$BASE_REF^{commit}" > /dev/null || die "BASE_REF not found: $BASE_REF"
    echo "$BASE_REF"
    return
  fi
  for ref in refs/remotes/origin/HEAD origin/main main origin/master master; do
    if git rev-parse --verify -q "$ref^{commit}" > /dev/null; then echo "$ref"; return; fi
  done
  die "cannot find a base branch; set BASE_REF"
}

run_stage() {
  local dir="$1" lang="$2" stage="$3" cmd expect label start rc=0
  label="$dir ($lang) $stage"
  cmd="$(get "$dir" "$lang" "$stage")"
  case "$cmd" in
    '')
      case " $REQUIRED " in *" $stage "*) fail "$label: not declared in .checks" ;; esac
      return 0
      ;;
    TODO*) fail "$label: still TODO"; return 0 ;;
    none:*[![:space:]]*) echo "WAIVED: $label:${cmd#none:}"; return 0 ;;
    nightly:*[![:space:]]*)
      case $stage in audit | e2e | mutation) ;; *) fail "$label: only audit, e2e and mutation can be nightly"; return 0 ;; esac
      cmd="${cmd#nightly:}"
      if [ $MODE != only ]; then echo "NIGHTLY: $label: not run here:$cmd"; return 0; fi
      ;;
    nightly*) fail "$label: nightly needs a command"; return 0 ;;
    none*) fail "$label: a waiver needs a reason (none: why)"; return 0 ;;
  esac
  expect="$(get "$dir" "$lang" test_expect)"
  if [ "$stage" = test ]; then
    case "$expect" in '' | TODO*) fail "$label: test_expect is not declared"; return 0 ;; esac
  fi
  echo "RUN:  $label: $cmd"
  RAN=$((RAN + 1))
  start=$SECONDS
  (cd "$dir" && bash -eo pipefail -c "$cmd") < /dev/null > "$TMP/out" 2>&1 || rc=$?
  if [ $rc -ne 0 ]; then
    cat "$TMP/out"
    fail "$label: exit $rc"
  elif [ "$stage" = test ] && ! sed $'s/\033\\[[0-9;]*m//g' "$TMP/out" | grep -Eq -- "$expect"; then
    cat "$TMP/out"
    fail "$label: exited 0 but no passing test matched: $expect"
  else
    echo "OK:   $label ($((SECONDS - start))s)"
  fi
}

# --- main --------------------------------------------------------------------

MODE=full ONLY=""
case "${1:-}" in
  '') ;;
  --init) init; exit 0 ;;
  --fast) MODE=fast ;;
  --setup) MODE=only ONLY=setup ;;
  --only)
    MODE=only ONLY="${2:-}"
    case " $REQUIRED build mutation e2e " in *" $ONLY "*) [ -n "$ONLY" ] ;; *) false ;; esac ||
      die "--only needs one of: $REQUIRED build mutation e2e"
    ;;
  *) die "unknown option: $1" ;;
esac

parse
RAN=0
case $MODE in
  full) STAGES="$REQUIRED build e2e mutation" ;;
  fast) STAGES="$FAST" ;;
  only) STAGES="$ONLY" ;;
esac

if [ $MODE != only ] || [ "$ONLY" = mutation ]; then
  BASE_REF="$(resolve_base)"
  export BASE_REF
fi
if [ $MODE != only ]; then
  git diff --check "$BASE_REF...HEAD" || fail "whitespace errors or conflict markers in commits"
  git diff --check HEAD || fail "whitespace errors or conflict markers in working tree"
  detect > "$TMP/found"
  while IFS='	' read -r dir lang; do
    covered "$dir" "$lang" "$TMP/sections" || fail "$lang project in $dir has no section in .checks"
  done < "$TMP/found"
fi

while IFS='	' read -r dir lang <&3; do
  reason="$(get "$dir" "$lang" skip)"
  if [ -n "$reason" ]; then echo "SKIPPED: $dir ($lang): $reason"; continue; fi
  for stage in $STAGES; do run_stage "$dir" "$lang" "$stage"; done
done 3< "$TMP/sections"

if [ $FAILED -ne 0 ]; then echo "verify: FAILED" >&2; exit 1; fi
if [ "$RAN" -eq 0 ] && [ "$ONLY" != setup ]; then die "no check ran"; fi
echo "verify: passed ($RAN commands)"
