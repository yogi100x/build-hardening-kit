# Checks for any language

Every repo gets one command, `scripts/verify.sh`. It reads `.checks`, so people, agents, CI and whatever lands to main all run the same thing.

## Set up

1. `scripts/verify.sh --init` finds projects and writes `.checks`. Node, Python, Go and Rust get real commands. Other languages get `TODO` lines.
2. Replace every `TODO`. They fail until you do.
3. `scripts/verify.sh`

```ini
[backend python]
setup = uv sync --locked
format = uv run ruff format --check .
lint = uv run ruff check .
types = uv run mypy .
test = uv run pytest -q
test_expect = [1-9][0-9]* passed
audit = uv run pip-audit

[tools shell]
format = shfmt -d .
lint = shellcheck *.sh
types = none: shell has no type checker
test = bats test
test_expect = ^ok [1-9]
audit = none: no dependencies

[examples/demo node]
skip = sample code, never shipped
```

Any language works: a section is a directory, a label, and one shell command per stage. For auto-detected languages keep the label `--init` wrote (TypeScript is `node`), or the project counts as uncovered. Languages without a project file (such as loose shell scripts) are not auto-detected, so add those sections by hand.

| Key                                    | Meaning                                                                                                                               |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| `format` `lint` `types` `test` `audit` | Required. Use `none: reason` to waive one                                                                                             |
| `test_expect`                          | Regex the test output must match. Stops "0 tests ran" counting as a pass                                                              |
| `setup`                                | Install dependencies. Runs only with `--setup`                                                                                        |
| `build` `e2e` `mutation`               | Optional. Run in full mode                                                                                                            |
| `gates`                                | Extra paths from the repo root that `check-gates.sh` protects. List every script your stages call, such as `ci/test.sh` or `justfile` |
| `skip`                                 | Exclude the whole project, with a reason                                                                                              |

`audit`, `e2e` and `mutation` accept `nightly: command`, which runs only with `--only STAGE`. Use it for `audit` if a newly published advisory should not block unrelated changes, and add a scheduled CI job that runs `scripts/verify.sh --only audit`.

It fails on: no `.checks`, an undeclared stage, a missing tool, a project with no section, or no passing tests.

## When to run what

| When                   | Command                              |
| ---------------------- | ------------------------------------ |
| Before push            | `scripts/verify.sh --fast`           |
| Bug fix, before review | `scripts/prove-test.sh origin/main`  |
| Before review          | `scripts/check-gates.sh origin/main` |
| CI and before landing  | `scripts/verify.sh`                  |

**`prove-test.sh`** runs your new tests against the old code and requires them to fail, then against the new code and requires them to pass. Tests inside source files (common in Rust) cannot be separated from the fix, so move the regression test to `tests/`.

**`check-gates.sh`** flags changed check configuration, deleted or skipped tests, fewer assertions, and new suppressions such as `eslint-disable` or `# type: ignore`. It matches text, so it can miss tricks and can flag harmless edits. In CI, `gate-guard.yml` blocks these changes until a user in the `GATE_APPROVERS` repository variable approves that exact commit.

## Mutation testing (planted bugs)

This tests your tests. It is slow, so limit it to changed code, or run it nightly with `scripts/verify.sh --only mutation`. `BASE_REF` is only set for full and fast runs.

**Stryker and mutmut exit 0 by default even when planted bugs survive.** Turn on failure, or the check does nothing:

| Language        | Command                                                                            | Make it fail                                                                     |
| --------------- | ---------------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| TypeScript / JS | `npx stryker run --incremental`                                                    | set `thresholds` with a `break` number in the Stryker config (default is `null`) |
| Python          | `mutmut run && r="$(mutmut results)" && echo "$r" && test -z "$r"`                 | the `test -z` part: `results` lists what survived (checked on mutmut 3.10.0)     |
| Rust            | `git diff "$BASE_REF...HEAD" > /tmp/d.diff && cargo mutants --in-diff /tmp/d.diff` | default                                                                          |

## Test the checks

Take 10-20 past bugs from git history, reintroduce each on a branch, and run `scripts/verify.sh`. The ones that pass show which check to add next. Each bug that reaches main should add a check that would have caught it.

## What this cannot do alone

- **Scripts cannot protect themselves.** Without branch protection (`docs/BRANCH_PROTECTION.md`), anyone can push past them.
- **Agents need their own GitHub account or App.** If they use yours, they can approve as you.
- **Passing checks do not mean the right thing was built.** Write the requirement as a test first.
