# CI (`scripts/ci/`)

Helpers for the public-CI workflow (`.github/workflows/ci.yml`).

**Do a change's tests show anything?** `test-proof.yml` runs `scripts/quality/testproof.py` beside the checks of a pull
request, at most three minutes, and stops nothing. Only the new and changed tests run: each must be green on the new code
and red on the code from before, and the older version of a changed test runs on the new code. The result stands in the
summary of its run. It says "shown" or "not shown" with the reason, and names the checks that went out of older tests. The
judge decides about those; `testproof.py lines --base <commit> --head <commit>` lists them without starting a test.
`run-one-test.sh` is how it starts one test file of Himmel.

**Two lines the check before the upload wants.** `scripts/cr/pr-check-prepublish.sh` runs `testproof.py lines --refuse` and
refuses a change whose commit messages lack a line that it needs. Run it yourself before the reviews.

`Unit test, because <reason>` is for a new case in a test file that loads
the project's code and nowhere starts a program or a server, asks an address or opens a page. Show the thing with the real
command, hook or page instead. Where nothing else can, write the line; the chief approves it, or the user where there is no
chief. Three things it does not see:

- a unit case in a file that also has real tests;
- a unit test written in shell, because Himmel's shell tests nearly always run the real script;
- a unit test in a language other than JavaScript, TypeScript, Python and Go.

`Weaker test, because <reason>` is for a change whose tests have fewer lines with a check than before, or that skips an
older test. Checks that went need no line when the change also removes a program file; a skipped test always does. On 200
merged changes this rule stopped 14: five had weakened a test, nine (4.5 %) had not. It does not see a check that is only
looser, a check that went while another one came or while a program file was removed, or a shell test that skips itself;
the judge reads the list for those.

---

## Trigger

A pull request starts `pr.yml`: `secret-scan`, `leak-classes`, `security-scan`,
`lint` (the lints of the changed lines, `scripts/ci/lint-changed.sh`), and
`tests`, which runs what `scripts/ci/pick-tests.sh` names for the changed files, split over several runners
when the list is long (`pick-parts.sh`). Outside the shell and Go jobs, the picker assigns the longest
tests first to the least loaded runner, using `other-durations.tsv` (10 seconds for unlisted entries).
It uses the fewest runners up to `CI_MAX_SHARDS` that fit the longer of two minutes and the longest test.
The scans read the changed files only (`scan-scope.sh`): the whole tree
when a scan's own rules change, and in every full run on main. The package checks run when a lock file or
a `package.json` changes; a new weakness in an unchanged package shows in the full run on main.

The picker starts changed tests, nearby tests named for a changed file, package and Go tests,
and the checks listed in `pick-tests.tsv`. It reads `tree-invariant-suites.txt` too (its rows
marked `added` count for new, deleted, renamed and type-changed files, seen against `PICK_BASE`), without the slow suites that `main-tree-checks.yml` leaves out. It also starts tests that mention a changed or deleted
file by its path from the repository root. A file name alone counts only in the same folder
or its `test/` or `tests/` folder. This local rule also applies to files at the root.

`pr.yml` calls it with `PICK_WIDE=<seconds>`. Then it also starts

- the tests that read or copy a changed file without naming its path: by a relative path, behind a variable (`"$DOCS/page.md"`), through a library or a
  copied folder, around a program that loads it, or around one that reads a moved file (`linked-tests.py`);
- the `long` scans of `final-check-scans.txt` that take no longer than those seconds; the `run` rows run in the `lint` job.

`linked-tests.py --unclear ""` lists the places where a test builds a path from its own folder in a way this cannot follow.
`test-pick-tests.sh` is red when there is one. It covers shell tests. A JavaScript test outside a package starts when the changed file is
reached through its relative imports, unless more than 20 tests reach that file. `--unclear` does not see an ending that several files
share, a variable that a function or program fills without naming the test's own folder, or a test that takes all files of a
folder with more than 30 of them.

A linked test over 5 minutes starts only when it reads, copies or names the changed file itself; otherwise the log of
the pick says that it runs only in the full run. The check before an
upload starts neither group.

`ci.yml` is the full run on main. `main-full.yml` starts it after every merge, and once a night
if main moved, one run at a time; its summary lists the merges it covers.
By hand: `gh workflow run ci.yml --ref main`.
The full guard-corpus replay (about 143 minutes) runs at night in `proofs-nightly.yml`; the run on main
has its fast subset.

`pr.yml` runs the code of the pull request, so it must never start by `pull_request_target`: a fork gets
its own read-only token and no secret. Every job is ubuntu-only. The `ci-gate` job aggregates the required
jobs into one result.

---

## Jobs

| Job | What it runs |
|-----|-------------|
| `secret-scan` | `scripts/ci/check-no-secrets.sh` — asserts no `${{ secrets.* }}` interpolation appears in `.github/workflows/` beyond the six lines it allows (`snyk-weekly.yml`, `socket-scan.yml`, `model-nightly.yml`, three in `jira-live.yml`). Enforces the secret-free rail (see below). Also `scripts/ci/check-actions-pinned.sh` — every non-local `uses:` must be pinned to a full 40-hex commit SHA (a trailing `# vX.Y.Z` comment is the convention Dependabot maintains; the check enforces only the SHA). |
| `secret-scan` (feature flags) | The same step group also runs `scripts/ci/check-flags.sh`: every row of `scripts/lib/flags.tsv` is well formed, has a reader, and is inside its 14-day expiry (an expired flag turns main red too). |
| `lint` | The pre-commit `shellcheck` hook itself (pinned `shellcheck-py`, default severity, `.shellcheckrc`, the hook's own excludes): over every tracked file (`scripts/ci/shellcheck-pr-range.sh`), and it runs only there: a commit starts no ShellCheck, the check before the upload does. On a pull request the `lint` job of `pr.yml` runs the lints of the changed lines, among them ShellCheck on the changed shell files; the check of every file runs on main. They are one list, `scripts/ci/lint-changed.sh`; it shows every finding at once. The list itself and the lints that a change must not weaken (history comments, ticket ids, new comments, Go comments, fixed values, dropped platforms, scratch folder, test tools, pip hashes) come from the base; the others run from the change, as before. |
| `node-suites` | Matrix of package suites, each installed with `npm ci --ignore-scripts`: `scripts/{jira,himmel-run}`, `plugins/himmel-{gh,jira}`, the `luna-mcp` plugin, and a Node 22 floor run of `scripts/jira`. |
| `bun-suites` / `bun-suites-result` | Two Bun parts: telegram; config-ui + luna-vitals, vault, luna-correlate, telegram-himmel and observability. Each part first runs the sandbox witness. The aggregate preserves the required `bun-suites (ubuntu-latest)` check. |
| `shell-unit` | `scripts/ci/run-shell-tests.sh` — discovers and runs all hermetic `test-*.sh` suites under `scripts/`, skipping the SKIP_LIST entries (see below). |
| `shell-unit` (honeytoken HOME) | Each shard runs through `scripts/ci/home-canary.sh`: `HOME` points at a temp dir holding a honeytoken `.env`, and the shard fails if the token reaches the output or the file's access time moves (a suite read `$HOME/.env`). Ceiling: a hard-coded real-home path is not seen. |
| `shell-unit` (decoy station home) | Under that canary the runner moves each suite's `HOME` to a decoy laid out like the station (`scripts/ci/live-witness.sh`: seeded `~/.himmel/himmel.conf`, `config.json`, `~/.claude/settings.json`, `~/.claude.json`, `~/.codex/config.toml`, `~/.config/go/telemetry/mode` (`off`), a decoy handover root) and unsets `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`. A suite that writes, edits or deletes in a watched root fails, with the suite and path named, unless `scripts/ci/live-write-exempt.txt` quarantines it (`<glob> <reason>`). On a GitHub-hosted runner each shard also fails if a suite wrote the runner account's passwd home (`.himmel`, `.claude`, `.local/share/himmel`, `.local/state/himmel`). Every shard prints `live-witness: on, <n> suites watched, <h> hard, <w> warn`; home-canary fails a shard without it. |
| read sinks (no job) | `scripts/handover/merge-on-green.sh` and `scripts/ci/dev-contract.sh` run `scripts/ci/check-host-file-read-sinks.sh`, which flags newly added shell that reads an argv/env-named file with no allowlist (escape: `# read-sink-ok: <why>`). |
| `lint` (test ratchet) | `scripts/ci/lint-changed.sh` also runs `scripts/ci/check-test-ratchet.sh`: a PR that adds a test file, or raises the total in `suite-durations.tsv` (read, never edited), needs a `Promise:` line of three or more words in the new file's first 20 lines or in a commit message. A move or a delete never trips it. |
| `lint` (swallowed errors) | `scripts/ci/lint-changed.sh` also runs `scripts/lint/check-swallowed-errors.sh --range` with the copy of the rule on main: in a shell, JavaScript or TypeScript program under `scripts/` that the PR touches, no line that was not there before may hold a failed read whose empty answer the next lines take for "nothing there". A line that is right as it stands carries `swallow-ok: <reason>`; a note may go from an old line. Tests, fixtures and the folders `evidence`, `eval` and `testing` are not judged. |
| `lint` (measured seconds in a test, JavaScript tests without an end) | `scripts/ci/lint-changed.sh` also runs `scripts/lint/check-timed-test-row.py --range` with the copy of the rule on main: a new row in a test (`test-*.sh`, `*.test.ts` and the like) may not hold measured time against a limit under two minutes, because a slow runner then turns it red for a change that did nothing wrong. Wait for the event instead. Where speed is the subject, give the row a shell test of its own with the tier `daily` in `suite-tiers.tsv`; those run in the timing pipeline and are not judged. A limit around a wait loop is fine. There is no exception by comment. The same program refuses a new `node --test` or `bun test` in a shell test that does not go through `scripts/lib/js-tests-end.sh`, because a test file that stops halfway with exit code 0 stays green there. The few tests that must start them plainly stand in `OWN_START` in that program, each with its reason. |

---

## Reading a shell suite failure

`run-shell-tests.sh` prints `START` when a suite begins, so the one that hangs
is named while the job still runs. That line has no brackets: a mark in brackets
is a verdict to the programs that read this log. The runner shows the last 100 lines of a failed suite's output.
Failing lines further up (`FAIL`, `FAILED`, `not ok`, 40 at most) stand above them, under `----- earlier failing lines -----`.
In this shortened example, `test-fail.sh` printed `1 FAILURES`. The row
of dashes ends its log. The next verdict belongs to `test-pass.sh`.

```text
[FAIL] test-fail.sh
----- last 100 lines -----
    ...
    1 FAILURES
--------------------------
START test-pass.sh
[PASS] test-pass.sh
```

---

## Secret-free rail

The jobs run with **zero `${{ secrets.* }}` interpolation** in `ci.yml`.
No credentials, no `.env`, no API keys. The `secret-scan` check enforces this
over `.github/workflows/` (six named lines in `snyk-weekly.yml`,
`socket-scan.yml`, `model-nightly.yml` and `jira-live.yml` are allowed) — its step group runs inside `ci-quick`, and the
`secret-scan` job reports that result and fails the run if any
interpolation beyond those six appears.

The `shell-unit` job reflects this constraint: suites that need a live agent
or network credentials are excluded via the SKIP_LIST.

---

## SKIP_LIST — the runner-gap ledger

`run-shell-tests.sh` maintains a built-in `SKIP_LIST` of suites that cannot
run on a bare runner. Current entries:

The entries themselves are NOT duplicated here. This table used to list them
and had already drifted — it named `test-e2e-symmetry.sh`, which is not an
entry, while omitting eight that are, and it spelled them in the old
scan-root-relative form that the rule below now forbids. A second copy of a
ledger is exactly what goes stale, so read the live one:

```bash
sed -n '/^SKIP_LIST="/,/^"$/p' scripts/ci/run-shell-tests.sh
```

The per-entry reasons (the text a `[SKIP]` line prints) live beside it in
`scripts/ci/suite-reasons.tsv`, one `skip<TAB>path<TAB>reason` row per entry.
That file also holds the `tier` and `tool` rows for the `SUITE_TIER` and
`SUITE_REQUIRE_TOOL` tables.

**Write entries repo-root-relative, and they are scan-root invariant.** An entry is spelled from the repo root —
`scripts/cr/test-failure-classify.sh`, the same convention `SUITE_TIER`
already used — and is matched on a `/` boundary against each suite's full
path under the *resolved* scan root. Two properties follow:

- **Root-invariance.** The entry holds its suite back identically in a full
  `scripts` run, in a scoped `scripts/handover` run, and under any nested,
  absolute, `./`-spelled, trailing-slashed or symlinked spelling of either.
  Before the fix the entry was compared against the *scan-root-relative* path,
  so every directory-qualified entry went inert the moment a run scoped into
  its own directory — the runner executed suites this ledger said could never
  run here, which is exactly the false evidence the ledger exists to prevent.
- **No basename over-reach.** Spelling the full path is what stops a bare
  `test-adopt.sh` from also matching some future `scripts/foo/test-adopt.sh`
  and silently skipping it. The `/` boundary bounds a match; it cannot recover
  specificity the entry never carried. **Qualify every new entry the same
  way.**

**This applies to EVERY built-in suite table, not just SKIP_LIST.**
`SUITE_CONDITIONAL`, `SUITE_TIER` and `SUITE_REQUIRE_TOOL` share the same
predicate and the same repo-root-relative entry spelling, so a namesake under
another directory can never inherit another suite's conditional rule or tool
gate. `--skip-extra` is the deliberate exception: it stays scan-root-relative
and is compared exactly, because the caller supplies it per run against a scan
root they just named, and every match prints a loud `[SKIP]` line.

**Graduating a suite out of SKIP_LIST:** remove its entry once the runner
provides the missing capability (e.g. a VM, a runtime, network access). If
a suite is skipped for a reason that can be resolved without a real VM — for
example by stubbing the binary — fix the suite first, then remove the entry.
A suite that stays in SKIP_LIST indefinitely without a realistic path to
graduation is a bug to track, not a permanent skip.

---

## Each test file starts once per run, except the listed ones

`ci.yml` has jobs that run JS test files themselves. It sets
`HIMMEL_JS_JOBS_RUN=1`, and then the shell shards skip the suites listed in
`run-by-js-job.txt`, which only start such a file. A suite that checks more than
that stays, and leaves the one start out on the same setting. Without the
setting (a test machine, your machine, the macOS run) everything runs as before.

`check-double-start.py`, a step of the `lint` job, fails when one run would
start a test file twice and names every starter, or when a suite leaves out a
start that no job runs on every event. A wanted second start is a row of
`double-start-allow.txt` with its reason.

---

## SUITE_REQUIRE_TOOL — capability-conditional suites

A suite whose only blocker is a host TOOL (not a VM, not credentials) belongs
in `SUITE_REQUIRE_TOOL`, not `SKIP_LIST`: it **runs on every
host that has the tool** and is `[SKIP]`ped loudly with its reason where the
tool is absent — a SKIP_LIST entry would make it dead weight on exactly the
hosts whose coverage it exists to add. Entries are repo-root-relative, one per
line, `<repo-root-relative suite path>  <tool>  # <reason>` — e.g.
`scripts/telegram/test-phi-egress-guard-parity.sh  bun` (the cross-language
parity check). The suite's own runtime guard remains as the second layer for direct
invocation. Env-overridable (`SUITE_REQUIRE_TOOL`) so the runner self-test can
drive the skip branch deterministically.

---

## SUITE_TIER — declarative corpus reduction

A second, orthogonal axis from SKIP_LIST/SUITE_REQUIRE_TOOL: `SUITE_TIER`
marks a suite `extended` when it is heavy/slow enough that
running it on every per-PR/agent invocation is not worth the wall-clock —
without ever dropping it from the corpus the way SKIP_LIST would. Grammar,
one entry per line:

```text
<repo-root-relative suite path>  extended  # <reason>
```

`SUITE_TIER_MODE` (env) selects which tier(s) actually run:

| Mode | Behavior |
|------|----------|
| unset / `all` | Runs every suite regardless of the `extended` tier (a `daily`-tier suite still runs only under `daily`). This is the full non-daily corpus: use it pre-release / nightly. |
| `fast` | Runs everything NOT `extended`-listed; `extended`-listed suites are `[SKIP]`ped loudly with their reason. For local agent/operator runs. |
| `extended` | Runs ONLY the `extended`-listed suites; everything else is `[SKIP]`ped loudly. |
| `pr` | Skips a `local`-tier suite of `scripts/ci/suite-tiers.tsv` unless the impacted selection reaches it. |
| `impacted` | Runs only the suites the diff selects; what pull requests use in CI. |
| `daily` | Runs only the `daily`-tier suites (the timing suites). |
| `flow` | Runs only the `flow`-tier suites of `scripts/ci/suite-tiers.tsv`; every other mode filters a `flow` suite like a `pr` suite. |
| anything else | Loud misconfiguration, not a silent fallback: exit 2 immediately. |

Filter precedence (r2 F12): **SKIP_LIST → tier → SUITE_CONDITIONAL →
SUITE_REQUIRE_TOOL**. A suite both `extended`-listed and SKIP_LISTed never
runs (SKIP_LIST wins); an `extended`-listed suite whose required tool is
absent still loud-skips on the tool, even in `extended` mode — tier only
decides whether a suite is *offered* to the later filters, not whether it
ultimately runs.

The production table currently carries three `extended` entries
(`SUITE_TIER_DEFAULT` in `run-shell-tests.sh`, reasons in `suite-reasons.tsv`),
assigned from measured cost under the >300s rule: `scripts/test-check-ci.sh`
and its parts `-b` and `-c` (together 442s). Env-overridable
(`SUITE_TIER`), the same seam `SUITE_REQUIRE_TOOL` exposes, so the runner
self-test can drive fast/extended deterministically without touching the
production table.

**Scope note:** the per-suite tiers live in `scripts/ci/suite-tiers.tsv`. The
runner reads `local` rows only in `pr` mode, and `quarantine` and `daily` rows
in every mode (a `daily` suite runs only under `SUITE_TIER_MODE=daily`). A red
run on main opens or refreshes the one `main-red` issue.

## Flow suites

A flow suite runs several scripts together with real git, hooks or installers,
and goes through a whole path with stand-ins only for outside services. These
count, and none of them is a candidate for a test cut. The tier is the suite's
row in `scripts/ci/suite-tiers.tsv`. The two suites with a `.` row in
`tree-invariant-suites.txt` run on every pull request.

| Suite | Tier | Path |
|-------|------|------|
| `scripts/handover/test-workflow-chain-e2e.sh` | `flow`, `.` row | ticket to merge |
| `scripts/testing/test-flow-commit-push.sh` | `flow`, `.` row | commit and push checks |
| `scripts/config-ui/tests/test-status-page-flow.sh` | `flow` | the Status page server's answers from a state folder |
| `scripts/test-adopt-sequences.sh` and its parts `-b` and `-d` to `-l` | `local` | install, doctor and uninstall chained |
| `scripts/test-adopt-sequences-c.sh` | `local` | install against the Claude Code version floor |
| `scripts/test-adopt-hooks-gates.sh` | `local` | commit and push through the hooks `adopt.sh` installs |
| `scripts/hooks/test-check-commit-msg-precommit.sh` | `pr` | commit-message check through `pre-commit` |
| `scripts/hooks/test-fork-precommit-core.sh` | `local` | commits through the fork `pre-commit` core |
| `scripts/testing/test-documented-commands.sh` | `pr` | documented commands through the wired Bash hook chain |
| `scripts/test-worktree-prune-unified.sh` | `local` | worktree clean-up |
| `scripts/handover/chief-kit/test-chief-kit-e2e.sh`, `scripts/handover/test-worker-lifecycle.sh` | `local` | worker round trip |

The faults a path suite must catch are listed in `scripts/ci/path-faults.tsv`.

---

## Applying test cuts — `apply-test-cuts.py`

A test cut is applied from a list by `scripts/ci/apply-test-cuts.py`, never by hand. The
list is tab-separated: `suite<TAB>WHOLE-FILE`, or `suite<TAB>row label or test title[<TAB>occurrence]`.
A line number is never a target. The run is a dry run unless `--apply` is given, and it prints
every file it would delete, every row or test it would remove, every list entry it would
drop, every surviving place that still names a deleted suite (the list must be empty), and the
helpers that look unused afterwards (listed only, never deleted).

- Every cut (whole file, row or test) refuses a trust-path suite, whether by pattern, by sibling
  or by the tier table's `trust-path` mark. Whole-file cuts also refuse the paired suite of a wired
  hook, and any file not named like a test.
- A shell row is cut only when it is one complete line with a label that appears once, holds no
  command or substitution, and calls a helper the suite defines that only compares and reports.
- JS/TS tests are matched through `@babel/parser` (the pinned install in `scripts/lint/landmines`,
  or `CUT_TOOL_PARSER_DIR`) and Python tests through `ast`, by exact title and occurrence. A call
  through a binding the file defines itself, a title under a suite whose own title is not a plain
  string, a cut that would join the statements around it, and a same-name Python test cut
  without all its twins are refused.
- A plan report is never written over a checkout file, a file edited after the plan read it is
  never overwritten, and an apply that cannot write every target writes none.
- `--verify-suite` runs each trimmed suite on a scratch copy before and after: green both times,
  pass count down by exactly the rows cut, or nothing is written.
- `--regret-manifest FILE --batch ID` writes the cuts file `standing-table.py regret --cuts` reads,
  one row per cut suite with the files it names. The commit and date default to `PENDING`; fill them
  after the merge (`regret` refuses a row still holding `PENDING`).

Suite: `scripts/ci/test-apply-test-cuts.sh`.

---

## Standing test-history table

GitHub keeps CI run history for a short while. `python3 scripts/measurements/standing-table.py`
keeps every red event of `ci.yml` in a state directory so the record grows past that window:

- `collect --state DIR --since D --until D --repo OWNER/NAME --repo-dir .` reads the window,
  fetches only runs not seen before, sorts each red event (catch candidate, test-only, rerun,
  flake, main red, no next push) and merges it in. Run it daily with `--since` about 7 days back (a
  day already read costs list calls only); a `--since` past the recorded window is refused. A rerun of
  a run older than the read window, and a next push more than 21 days late, are not seen.
  A run already read is looked at again only when its branch has a later run.
  A call that gets a 5xx or no answer (120 seconds) is tried three times. A collect stops reading
  after 45 minutes so that the state is saved. Runs that could not be read (that, the call cap, or
  a rate limit) are left out and listed in the state until a later collect has read them, however
  old they are; until then each collect exits 4 and the table's
  first line says how many runs it is missing. A run whose next-push comparison fails that way
  keeps its events as compare-failed and is listed too.
- `table --state DIR --repo-dir .` prints one row per test file with its red counts and whether
  it was never a catch candidate in the recorded window.
- `regret --cuts FILE --repo OWNER/NAME` lists later `fix(` PRs that touch the product files a
  recorded cut was about, for a reader to class.
- `local-reds` lists the suites that went red on this machine (the ledger `suite-ledger.sh`
  writes) and whether a later run went green.

`standing-table.py` runs when you start it; it is not a merge gate.

---

## Triaging a red `shell-unit` suite

`shell-unit` is part of the full run on main. When a suite fails:

- It needs a runner capability the runner lacks → add it to SKIP_LIST with a reason.
- It exposes a real bug → fix the bug (do not skip to hide it).
