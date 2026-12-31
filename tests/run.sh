#!/usr/bin/env bash
# Tests for the kit. Each guard is shown passing AND failing. Needs git, node, go.
set -euo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset BASE_REF CHECKS_FILE
BAD=0 N=0

expect() { # name wanted_exit output_regex command...
  local name="$1" want="$2" re="$3" got=0
  shift 3
  "$@" > "$TMP/log" 2>&1 || got=$?
  N=$((N + 1))
  if [ $got -eq "$want" ] && { [ -z "$re" ] || grep -Eq -- "$re" "$TMP/log"; }; then echo "ok   $name"
  else echo "BAD  $name (exit $got, wanted $want, /$re/)"; sed 's/^/     /' "$TMP/log"; BAD=1; fi
}
repo() { rm -rf "$TMP/r"; mkdir "$TMP/r"; cd "$TMP/r"; git init -q -b main; mkdir scripts; cp "$KIT"/core/scripts/*.sh scripts/; }
commit() { git add -A; git commit -qm x; }
checks() { # test command, expect regex
  printf '[. %s]\nformat = true\nlint = true\ntypes = none: n/a\ntest = %s\ntest_expect = %s\naudit = none: no deps\n' "$1" "$2" "$3" > .checks
}
V=scripts/verify.sh

echo "# verify: any language"
repo; echo hi > a.cob; checks cobol 'echo "1 passed"' '[1-9][0-9]* passed'; commit
expect "unknown language passes" 0 'verify: passed' $V
expect "waiver is visible" 0 'WAIVED: \. \(cobol\) types: n/a' $V
checks cobol 'echo "0 passed"' '[1-9][0-9]* passed'; expect "zero tests fails" 1 'no passing test' $V
checks cobol 'echo "1 passed"; exit 3' passed; expect "failing test fails" 1 'exit 3' $V
checks cobol 'false | echo "1 passed"' passed; expect "broken pipe stage fails" 1 'test: exit 1' $V
checks cobol 'nosuchtool' passed; expect "missing tool fails" 1 'exit 127' $V
checks cobol 'echo 1 passed' passed; sed -i.b '/^lint/d' .checks; rm .checks.b
expect "undeclared stage fails" 1 'lint: not declared' $V
checks cobol 'echo 1 passed' passed; sed -i.b 's/^lint.*/lint = none:/' .checks; rm .checks.b
expect "waiver without reason fails" 1 'needs a reason' $V
checks cobol 'echo 1 passed' passed; echo 'lnt = x' >> .checks; expect "typo in stage fails" 2 'unknown stage' $V
checks cobol 'echo 1 passed' passed; echo 'lint = x' >> .checks; expect "duplicate stage fails" 2 'duplicate lint' $V
echo 'mutation = nightly: exit 5' >> .checks; sed -i.b '/^lint = x/d' .checks; rm .checks.b
expect "nightly is deferred, visibly" 0 'NIGHTLY: . \(cobol\) mutation' $V
expect "nightly runs with --only" 1 'mutation: exit 5' $V --only mutation
checks cobol 'nightly: true' passed; expect "tests cannot be nightly" 1 'can be nightly' $V
checks cobol "echo 1 passed" passed; echo "mutation = nightly:" >> .checks; expect "empty nightly fails" 1 "nightly needs a command" $V
checks cobol "echo 1 passed" passed; echo 'mutation = echo "base=$BASE_REF"; exit 5' >> .checks; expect "mutation gets BASE_REF" 1 "base=main" $V --only mutation
rm .checks; expect "no manifest fails" 2 'verify.sh --init' $V
expect "init writes TODOs" 0 'TODO' $V --init
expect "TODO fails" 1 'still TODO' $V
expect "init never overwrites" 2 'already exists' $V --init
checks cobol 'echo 1 passed' passed; echo 'setup = exit 4' >> .checks
expect "setup failure fails" 1 'setup: exit 4' $V --setup
checks cobol 'echo 1 passed' passed; mkdir svc; echo 'module x' > svc/go.mod
expect "uncovered project fails" 1 'go project in svc' $V
printf '\n[svc go]\nskip = demo\n' >> .checks; expect "skip works and is visible" 0 'SKIPPED: svc \(go\): demo' $V
git switch -qc ws; printf 'bad  \n' > ws.txt; commit; expect "trailing whitespace fails" 1 'whitespace' $V
BASE_REF=nope expect "bad base fails" 2 'BASE_REF not found' $V

echo "# verify: init on real projects"
repo; mkdir api web web/pkg "my app"
printf 'module x\n\ngo 1.21\n' > api/go.mod; printf 'package x\n\nfunc F() int { return 1 }\n' > api/x.go
echo '{"workspaces":["pkg"],"scripts":{"lint":"true","typecheck":"true","format:check":"true","test":"node --test"}}' > web/package.json
echo '{}' > web/pkg/package.json; echo 'require("node:test")("t",()=>{})' > web/a.test.js
echo '[project]' > "my app/pyproject.toml"; echo '[package]' > Cargo.toml
commit; $V --init > /dev/null
expect "finds each project once" 0 '^5$' bash -c 'echo $(($(grep -c "^\[.* .*\]" .checks) + 1))'
expect "workspace member not listed" 1 '^0$' grep -c 'web/pkg' .checks
expect "node scripts used" 0 'format = npm run format:check' cat .checks
printf '[api go]\nformat = test -z "$(gofmt -l .)"\nlint = none: x\ntypes = go vet ./...\ntest = go test -v ./...\ntest_expect = ^--- PASS\naudit = none: x\n[web node]\nformat = npm run format:check\nlint = npm run lint\ntypes = npm run typecheck\ntest = npm test\ntest_expect = [1-9][0-9]* pass(ed|ing)?|pass [1-9]\naudit = none: x\n[my app python]\nskip = x\n[. rust]\nskip = x\n' > .checks
expect "go without tests fails, node passes" 1 'api \(go\) test: exited 0 but no passing' $V
printf 'package x\n\nimport "testing"\n\nfunc TestF(t *testing.T) {\n\tif F() != 1 {\n\t\tt.Fatal()\n\t}\n}\n' > api/x_test.go
expect "go and node pass" 0 'verify: passed' $V
rm web/a.test.js; expect "node without tests fails" 1 'web \(node\) test' $V

echo "# prove-test"
fixrepo() { repo; echo 'exports.f=(a)=>a>18' > f.js; mkdir test
  echo 'const t=require("node:test"),a=require("node:assert");t("a",()=>a.ok(require("../f").f(20)))' > test/a.test.js
  checks node 'node --test' 'pass [1-9]'; echo '{}' > package.json; commit; git switch -qc fix; echo 'exports.f=(a)=>a>=18' > f.js; }
fixrepo; echo 'const t=require("node:test"),a=require("node:assert");t("b",()=>a.ok(require("../f").f(18)))' > test/b.test.js; commit
expect "real regression test accepted" 0 'prove-test: passed' scripts/prove-test.sh main
fixrepo; echo 'require("node:test")("b",()=>{require("../f").f(18)})' > test/b.test.js; commit
expect "useless test rejected" 1 'do not catch the bug' scripts/prove-test.sh main
fixrepo; commit; expect "fix without test rejected" 1 'no test file changed' scripts/prove-test.sh main
expect "worktree cleaned up" 0 '^1$' bash -c 'git worktree list | wc -l | tr -d " "'

echo "# check-gates"
G="scripts/check-gates.sh main"
gate() { fixrepo; git checkout -q f.js; eval "$2"; commit; expect "$1" "$3" "$4" $G; }
gate "normal change is clean" 'echo "x.skip(1); model.fit(x)" > g.js; echo "assert(1)" > test/n.test.js' 0 clean
gate "edited gate" 'echo "#" >> .checks' 1 'configuration changed: .checks'
gate "deleted test" 'git rm -q test/a.test.js' 1 'deleted or moved'
gate "test moved out" 'git mv test/a.test.js old.js' 1 'deleted or moved'
gate "skipped test" 'echo "it.skip(1)" >> test/a.test.js' 1 'skipped'
gate "removed assertion" 'echo 1 > test/a.test.js' 1 'fewer assertions'
gate "deleted manifest" "git rm -q package.json" 1 "project file deleted"
gate "bare test.js skipped" "echo 'it.skip(1)' > test.js; echo x" 1 skipped
gate "suppression" 'echo "// eslint-disable-next-line" > g.js' 1 'suppressed'
gate "neutered npm script" 'echo "{\"scripts\":{\"lint\":\"true\"}}" > package.json' 1 'settings changed'
fixrepo; git checkout -q main; echo 'gates = ci/ build.zig' >> .checks; mkdir ci; echo 1 > ci/t.sh; commit; git switch -qc g2
echo 2 > ci/t.sh; sed -i.b '/^gates/d' .checks; rm .checks.b; commit
expect "custom gate path, even if delisted" 1 'changed: ci/t.sh' $G
gate "odd file name" 'echo "it.only(1)" > "test/a b
c.test.js"' 1 'skipped'

echo "# shared scripts"
S="$KIT/shared/.github/scripts"; B=packages/eslint-plugin/src/baselines/raw-db-from.json
repo; mkdir -p "$(dirname $B)" src; echo '{"a":2}' > $B; commit; export BASE_REF=main
expect "ratchet flat" 0 'did not grow' bash "$S/check-baseline-shrinkage.sh"
echo '{"a":3}' > $B; PR_TITLE='[skip-ratchet]' expect "ratchet growth fails, no opt-out" 1 'grew' bash "$S/check-baseline-shrinkage.sh"
echo '{bad' > $B; expect "malformed baseline fails" 1 'SyntaxError' bash "$S/check-baseline-shrinkage.sh"
echo true > $B; expect "scalar baseline fails" 1 "bad baseline" bash "$S/check-baseline-shrinkage.sh"
BASE_REF=nope expect "ratchet without base fails" 1 'not available' bash "$S/check-baseline-shrinkage.sh"
unset BASE_REF
expect "no env vars, no example" 0 OK bash "$S/check-env-schema.sh"
echo 'process.env.SECRET' > src/a.js; expect "env var without example fails" 1 SECRET bash "$S/check-env-schema.sh"
echo 'SECRET=' > .env.example; expect "declared env var passes" 0 OK bash "$S/check-env-schema.sh"

echo "# install"
for v in any ts js go python rust polyglot; do
  rm -rf "$TMP/i"; mkdir "$TMP/i"
  expect "install $v" 0 'installed' "$KIT/install.sh" $v "$TMP/i"
  expect "  $v has verify and CI" 0 yes bash -c "test -x '$TMP/i/scripts/verify.sh' && test -f '$TMP/i/docs/CHECKS.md' && grep -rq scripts/verify.sh '$TMP/i/.github/workflows' && echo yes"
done
rm -rf "$TMP/i"; mkdir "$TMP/i"
expect "install google" 0 'installed' "$KIT/install.sh" google "$TMP/i"
expect "  google files exist" 0 "" test -f "$TMP/i/.github/workflows/codeql.yml"
rm -rf "$TMP/i"; mkdir "$TMP/i"; "$KIT/install.sh" rust "$TMP/i" > /dev/null; echo old > "$TMP/i/semgrep/rules.yml"
FORCE=1 "$KIT/install.sh" rust "$TMP/i" > /dev/null
expect "FORCE replaces directories" 0 yes bash -c "cmp '$KIT/polyglot/semgrep/rules.yml' '$TMP/i/semgrep/rules.yml' && test ! -e '$TMP/i/semgrep/semgrep' && echo yes"

echo; [ $BAD -eq 0 ] && echo "all $N passed" || { echo "FAILURES"; exit 1; }
