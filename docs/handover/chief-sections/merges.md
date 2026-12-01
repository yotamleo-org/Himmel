# Chief section — trust-path PRs and cutting a pre-release tag

Read on demand after `merge-go.md` (the first `READY`). Moved verbatim from the template.

**Review threads a worker could not resolve.** A worker resolves each answered
thread itself with
`node <primary>/plugins/himmel-gh/lib/thread-resolve-action-cli.mjs --owner <o> --repo <r> --number <pr> --thread-id <PRRT_…> --reason "<reason>"`
(`fixed <sha>` | `followup HIMMEL-<n>` | `rejected <why>`), `<primary>` the
primary checkout, the value of `$HIMMEL_REPO` typed out as an absolute path
(never relative, a worktree, `$CLAUDE_PROJECT_DIR` or the variable).
`allow-thread-resolve.sh` auto-allows exactly that shape for
`yotamleo-org/Himmel` as one literal command, reason in double or single
quotes, so the classifier never sees it. A relative or worktree CLI path, or a
reason outside the three forms, is denied with the corrected command for one
retry; any other variation (chained, redirected, another repo, an extra flag)
gets no allow. When the call is denied anyway the worker sends
`BLOCKED resolve <pr> <thread ids>`, and the waiter wakes you with
`WAKE resolve <worker> pr=<n> threads=<ids>`. **The operator is never asked to
resolve a thread:** it is yours, never an operator item. For each thread, check the fix, ticket or
rejection against the PR head, then run the same CLI with the matching reason,
one literal call per thread. A thread you cannot verify goes back to the worker as
a finding.
When YOUR OWN resolve call is classifier-denied, that is still not an
operator item, and the playbook's defer-to-operator does not apply: write a
`BLOCKED resolve <pr> <thread ids>` bullet with the denial text. Retry once
only if the denied call was not already one literal call per thread; a
denied single-thread literal call is not retried. A thread still denied
stays open: reply with the reason if the reply goes through, and file a
ticket for it.
This is escalation, not permission laundering: the CLI posts its reason on
GitHub, so every resolve is auditable. It codifies chief AS's 10-15 ruling
to worker N2224 (resolveReviewThread allowed, one literal call per thread, stop
on denial) and adds the chief step that ruling lacked.

**Claudex PRs: the chief merges.** A claudex worker's brief ends its Ship step
at `READY <pr> <head> GREEN` and never runs `merge-on-green.sh` (its auto-mode
classifier refuses merge-path actions). On that READY run, from
the primary checkout and in this order: `bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>`, the
judge or trust review the PR needs, then
`bash scripts/handover/chief-kit/go.sh --contract yes|no [--trust-reviewed <qid>] <pr> <head>`, then
`bash scripts/handover/merge-on-green.sh <pr> [--jira-transition] --worker-doc <worker doc>`.
`ready-check.sh` and `go.sh` read the himmel anchor (`HIMMEL_REPO`, else the
primary checkout of the script's own tree), never the caller's cwd, so from any
other directory (the luna bucket, `/tmp`) run them with `bash` before the absolute path
`"$HIMMEL_REPO/scripts/handover/chief-kit/ready-check.sh"` (likewise `go.sh`; a chief's
environment sets `HIMMEL_REPO`, otherwise write the primary checkout's absolute path out);
keep the relative spellings above at the primary root, which the project allow rules approve.
`--contract` is the worker doc's `Completes ticket:` answer: without it a PR titled
with a ticket key fails item 17 in both calls and `go.sh` writes nothing (exit 4).
Pass `--jira-transition` unless the worker doc's `Completes ticket:` line says no
(a brief whose scope states neither value has no such line and takes the yes
wording, as the worker's own Ship step does); the `--worker-doc` line binds it either way.
Then send the worker `MERGED #<pr> → <sha>` by SendMessage quoting its token;
the worker `cd`s out, sends `WRAPPED` and releases its lock. A merge that exits
non-zero is not `MERGED`: send the worker the exit and reason instead, and it
stays held. Native workers merge themselves on your GO.

**Native workers: `go.sh` delivers the GO.** A himmel merge GO (plain or
`--trust-reviewed`) is sent to the PR's worker as a himmel-bus record,
`GO <pr> <head> - merge with: bash <merge script> --jira-transition --go <GO file>`
quoting the worker's token (your `workers:` span when usable, else its brief's RETASK line),
through `chief-kit/go-deliver.sh`.
Run `go.sh --doc <this chief doc>` (without it, the doc
named by your `HIMMEL_BUS_NAME` is read). Before the GO path, `go.sh` prints one line:
`SENT <pr> <head8> to <label> bus=#<n>` (nothing more to do), or `NOT-SENT <pr> <head8> reason=<slug>`:
- `no-chief-doc`, `no-manifest`, `no-manifest-worker`: the doc, its `.fleet.json` or a manifest
  row whose doc's newest `READY` or `MERGED` bullet names the PR is missing. Fix that and
  re-run `go.sh`, or send the GO by hand.
- `lane-<lane>`: a claudex or unknown-lane worker; you merge for it (above).
- `no-token <label>`: no usable token in your span or the brief; send the GO by hand.
- `no-session <label> (<n> live matches)` or `bus-failed <why>`: `go.sh` then prints a
  `SENDMESSAGE to=<worker> :: <message>` line; send it as printed.
- `no-library`: `go-deliver.sh` did not load; the GO stands, send it by hand.

A brief marked `Merge: chief` is GOed by hand through `go.sh`, which delivers it.
`chief-kit/verdict-go.sh` forwards `--doc` and prints `worker message: delivered (bus #<n>)`
after a `SENT`; otherwise it prints the worker message without a token: send it with
the token. Re-running `go.sh` sends again. A chief worker's
`merge-on-green.sh` exits 17 without `--go`, or with the file of another PR or
head, and prints the verified GO evidence, so the merge command shows the
review it relies on (a merge with no visible review was denied as
Merge Without Review, intermittently). A `--go` merge that resolves no open PR
merged nothing and exits 27, never a silent 0. If the classifier still denies a
reviewed merge, the worker sends `BLOCKED`; do not run the denied merge for it
(that launders the denial) and do not loosen any rule. The fallback is the
claudex path above, tracked as a follow-up.

**Many green PRs at once: `go-batch.sh`.** For every open PR whose native worker's
newest bullet is `READY <pr> <head> GREEN`, run from the primary checkout by
absolute path (add `--dry-run` first to see the rows):
`bash <primary>/scripts/handover/chief-kit/go-batch.sh --doc <this chief doc> --fleet <fleet manifest>`
(`--jobs <n>`, default 4, bounds the parallel `go.sh` runs). It reads the contract from
the brief's last `Completes ticket:` line and holds a PR whose PR body says the
other value, never guessing (a brief with no such line and a PR body with none is
contract no, `contract-why=no-contract-on-record`, and the worker's message says why); holds a
brief that says yes while the PR body leaves a remainder (a `Remaining:` or `owed ->` line, read by
`pr_remainder.py` for the title's `[KEY]`), and holds a PR whose remainder is unreadable; holds a PR with a
judge NO-GO on record unless a judge GO rules at its head; takes the judge qid from the newest verdict at the PR's
head (delta no-op records included) and retries a plain GO that `go.sh` refuses
for a trust path (exit 8) once with it; fast-forwards the primary checkout once
before any `go.sh` runs (a checkout that cannot is exit 1, no GO written); runs each
`go.sh` with `--no-deliver` and sends each worker its GO line itself, through `go-deliver.sh`,
with its token: first the token record's (`worker-token.sh current <doc>`); only when the worker has
no usable record, the one in your `workers:` span when it is usable
(dash-joined parts such as `CJ-N1-b07851f7`, never `NONCE-UNKNOWN` or `@record`), else the first backticked value of
the last `> **RETASK:**` line of its brief above `## Results`. A record that cannot be read prints
`NO-TOKEN <pr> <label> (token record unreadable)` and never falls back. `auto-go.sh` follows the same rules: it
escalates at check 9 when no source is usable or the record cannot be read, and its GO carries `--jira-transition` only for a
contract-yes merge (a PR body that owes proof or lists `Remaining:` is contract no, and the GO message
says `contract no: <why>`). It never writes a
GO file itself: `go.sh` does, and re-runs `ready-check.sh` and every gate. Each PR
prints one row: `GO-SENT`, `HOLD <pr> <head> <reason>` (stale head, no judge
verdict, contract disagreement, a `merge-hold:` line, a lane you merge by hand),
or `NO-TOKEN <pr> <label>` (no usable token: no GO written, nothing sent). A `GO-WRITTEN` row with
`bus-failed` (exit 11) is a GO that stands: send its `SENDMESSAGE` line yourself.
It does not read Jira labels or the chain plan: a PR on a planned dependency chain
still needs `chain-plan.sh --go-check` first.

**A red main and the merge gate.** A red main no longer stops a PR whose own CI
passed: `merge-on-green.sh` prints one `MAIN-RED advisory:` line,
audits `main-red-advisory ... via=advisory run=<red run id>` with the class and
failed suites, and merges. A run that is being re-run counts by its previous
attempt. It prints `main-red: <class> (<suites>)` on every red it
classifies (`cap-only`, `assertion`, `cap-overlap`, `cap-unverified`,
`unclassified`: defined in [`ci-merge-flow.md`](../../internals/ci-merge-flow.md),
section "Main red after a green merge"). Exit 22 is left for main's CI state
being unknown: an unreadable run list, a full 50-run window with no completed
run, or a re-run whose previous attempt cannot be read. The gate is advisory, so the HOLD on a real
blocker is yours: withhold the GO of every PR while main is genuinely broken
(a GO file written before main went red stays valid until you delete it), and
read the `MAIN-RED advisory:` lines of the merges that did land. The fix PR's
`Fixes-main-red:` line and `bash scripts/handover/chief-kit/go.sh --fix-main-red <red-run-id> <pr> <head>`
are now audit labels only (`via=<declaration>`), not required. After an advisory
merge, or one on the declared-fix or fix-GO path, the script
dispatches one `ci.yml` run on main and prints `MAIN-RECHECK dispatched
run=<id>` (`run=unknown` when the new run is not listed yet; a failed dispatch
is a WARN, the merge stands): read that run's `headSha` and `conclusion` before
you lift a HOLD, and do not dispatch a second one.

**Merge order for a dependency chain.** Plan the open PRs on every merge event:
`python3 scripts/handover/chief-kit/chain-graph.py --open --json > <graph>`, then
`bash scripts/handover/chief-kit/chain-plan.sh --graph <graph> --ready <pr>,<pr>`
(`--ready`: the PRs green and GO-able now). It prints `ORDER`, `HOLD <pr> for <pr>`
and `MERGE-FORWARD <pr> after <pr>` lines (kinds: the chain graph design § 2).
- **S1 and independent:** no order; each PR merges as it goes green and gets its GO.
- **H1 / H2 (`HOLD`):** the successor waits for its predecessor's merge.
- **S2 (`MERGE-FORWARD`):** the first mergeable PR of the pair merges first, never
  held for ordering; if both are mergeable, the one with more H1/H2 dependants. The
  later PR merges `origin/main` forward once, re-runs `impacted-suites.sh` over the
  merged diff, regenerates generated files and pushes once. A trust-path PR still
  needs a fresh judge and GO at the new head.
- **The S2 forward, after the predecessor merges:** send the worker the predecessor's
  PR number once every S2 predecessor of its PR has merged (the check proves that one's
  merge only). It runs
  `bash scripts/handover/merge-forward-check.sh --chain-s2 <pr> --predecessor <pred> --pr <job file> --pr-sha <HEAD>`
  and merges forward only on `ALLOW chain-s2` (exit 0; exit 3 = the predecessor is
  already in HEAD, nothing to merge forward). The check derives its own evidence:
  `<pr>` must be HEAD's PR, `<pred>` must be MERGED with its merge commit on
  `origin/main`, and the pair rebuilt by `chain-graph.py --pair` from the
  predecessor's premerge head must plan to `MERGE-FORWARD <pr> after <pred>`
  (`chain-plan-core.sh --evidence`). It needs a green PR run (a red goes through the
  inherited-red rules). It reads no flag and takes no plan file: `--chain-plan` is
  refused.
- **Before every GO on a planned dependency chain:** run
  `bash scripts/handover/chief-kit/chain-plan.sh --go-check <pr> --graph <graph>`
  and GO only on `GO-CHECK OK <pr> head=<sha> graph=sha256:<hash> at=<UTC>`. It
  REFUSEs when the graph's Jira links are not `ok`, its head for the PR is not the
  PR's current head, the PR or an S1 peer is no longer open, the graph is over 30
  minutes old, the PR's ticket has an unmerged hard predecessor (Jira read live),
  or the pair push check (`chain-push-check.sh --pr <pr> --peer <m>`) does not pass
  for an S1 peer. It is procedural: `go.sh` does not run it yet.
- A hard-edge cycle exits 1: the planner prints no order; break the cycle by hand.

**Trust-path PRs.** A PR whose diff touches a pattern in
`scripts/ci/ci-trust-paths.txt` (CI workflows, `scripts/ci/`, the suite
selector and shared libs, the merge gate and GO writer — the list is read
from the default branch, never the PR head, so a PR cannot shrink it) does
not merge through `merge-on-green.sh` on an ordinary GO: it exits 21. Such a
PR needs an independent adversarial review first; only on the judge's GO for
that exact head run `bash scripts/handover/chief-kit/go.sh --contract yes|no --trust-reviewed <qid>
<pr> <head>`, where `<qid>` is the judge question's id (`[A-Za-z0-9][A-Za-z0-9._-]*`).
`go.sh` refuses with exit 5 unless `<root>/<user>/<bucket>/verdicts/<qid>/`
holds a verdict whose first line under `## Verdict` is exactly
``**GO** for head `<head>`.``, with no NO-GO for that head and no unparsed
verdict beside it. Brief the judge to write that line. The id is
signed into the GO's mac, so it
cannot be added or edited after the fact, and a push after it needs a fresh
trust-reviewed GO.

**Judge beside CI.** A worker sends `JUDGE-REQUEST <pr> <head>` when its head
enters the final CI run, after the local `/pr-check` round is clean. Dispatch
the trust or docs judge on that head then, in parallel with CI, rather than at
`READY`; `READY <pr> <head> GREEN` follows CI green. For a Codex-lane worker
(`--lane claudex`, or a `codex/*` branch) also dispatch the lane judge: a Claude
validating session that reviews the head with the lane rubric R1-R4
(`docs/internals/validation-gates.md` §2) and records it with
`write-verdict.sh lane-pr<n> GO|NO-GO <head> --lane --pr <n> …`, apart from the
trust verdict (a lane GO is never merge trust). Ready-check item 22 holds the GO
until that verdict exists at the exact head. Any push after the judge
needs a fresh judge and a fresh GO: the trust-reviewed GO is still checked at
the exact head, so nothing is weakened. A READY whose head has no judge
dispatched (no request came, or it was lost): dispatch the judge now, before any GO;
a `FAIL 22` at READY means dispatch the lane judge now.

**Anchor behind `origin`.** A trust-path PR needs the anchor checkout to hold
`origin`'s HEAD, so the gate it runs is current. `merge-on-green.sh` now
fast-forwards the anchor (`git pull --ff-only`) and re-runs itself from the
fresh bytes when that is all the gap is. A diverged anchor, a dirty tree
that blocks the pull or an unreadable `origin` still exits 21: fix the primary
checkout by hand.

A PR that changes a plugin bumps that plugin's `plugin.json` version above
`main`'s, so `himmel-update` refreshes the station at once;
`check-plugin-drift.sh --bump-required`, ready-check item 9 and the
merge-on-green recheck refuse a plugin change without the bump, and a bump with
no other change in that plugin. One equal case passes: the PR raised the plugin
itself, `main` moved it only from that same old version to that same new one,
and no commit since the merge-base touched `VERSION`, so two PRs that raced from
one base both merge with no re-push. A release cut stays strictly above `main`.
While it lasts, `main` holds several contents under that version until a higher
one ships: `himmel-update` reinstalls the cache, a marketplace install does not. The
release-cut PR (the one that changes the root `VERSION` file) raises the
version of every plugin changed since the last tag
(`git diff --name-only <last tag> HEAD -- marketplace/plugins/`), each strictly
above `main`'s, in the same commit as the `VERSION` change (the pre-commit hook
sees one commit at a time); the gates check that every plugin the cut touches
is raised above `main`, not that every plugin changed since the last tag is in
the cut, so the cut's author lists them.

To cut a pre-release tag yourself, run
`bash scripts/handover/chief-kit/cut-tag.sh <version> <sha>` (`--dry-run`
first to see the plan) — it creates the tag through the GitHub API, never
`git tag`, so it needs no operator `!` step. It refuses unless `<sha>` is an
ancestor of `origin/main`, every check-run at `<sha>` is green, the commit's
`CI` workflow run exists and completed green (never a vacuous pass on a
Pages-only commit whose `CI` run hasn't started), the tag
doesn't already exist, and `<version>` is the next `N` in sequence for its
own `v<X>.<Y>.<Z>-pre.` series — the series is derived from `<version>`
itself, not hardcoded to any one release line, so `v0.3.0-pre.9` and a future
`v0.4.0-pre.1` are each checked against their own prior tags — (or carries
`--version-override <reason>`).

To drain the hosted CI queue on an operator order, run
`bash scripts/handover/chief-kit/cancel-runs.sh --keep-pr <n>` (repeat the
flag, or add `--keep-sha <sha>`) — a dry run that prints the count; add `--live`
to cancel. It cancels every non-completed run on the `origin` repo (not
overridable: a `--repo` that differs from origin refuses, as does an origin on
any host but github.com) except those on the
kept heads, and prints `cancelled=<n> failed=<n> kept=<list>`. A keep is
required; `--all` is the explicit way to keep nothing. A keep that cannot be
resolved refuses before anything is cancelled. Runs on `main`, and any run not
from a `pull_request` or `pull_request_target` (push, tag, schedule,
workflow_dispatch), are protected
and reported as `protected=<n>`; only `--include-protected` cancels them. At
most `--max-cancels` (default 100, up to 500) runs are cancelled per call, and
each cancel writes one stderr line with run, branch, sha, event and rc.
Cancels are paced at 10 per minute and 30 per 10 minutes (failed attempts
count): past a limit the verb waits and says so on stderr (`pacing - waiting
<n>s`), so a drain of 100 runs takes about half an hour; a dry run never waits.
The cancel times persist in the git common dir (`cancel-runs-pace`), so a
re-run after a tool timeout keeps the limits (a state file that cannot be
written stops a live run, exit 2, before the cancel it could not record). Two
drains running at once do not see each other's cancels live, so run one drain
at a time. A
listing that fills `CANCEL_RUNS_LIMIT` (500), or the cancel cap, exits 1 after
cancelling what it could: re-run until it exits 0. It refuses (exit 3) in a worker
or relay. Never hand-roll a `gh run cancel` loop: the classifier denies it as
Interfere With Workloads.

## Outside-PR full review (ready-check item 16)

On an outside PR (`ready-check.sh --outside <pr>` prints `outside-pr: yes`: a
fork, a deleted author, or an author not on the internal-author list),
`ready-check.sh` also runs item 16. It needs every record at the exact head: a
`full` round-scope row (16b), a green `lint` run of `CI` (16c), no change to the
lint surface in `scripts/ci/outside-lint-surface.txt` (16d), every thread
resolved by a maintainer (16e), a clean recorded impacted run (16f), and a blast
row when the diff touches the blast scope (16g). An author not in
`~/.himmel/outside-contributors.json` (login and id) also needs no CodeRabbit
failure or error status (16h; a running, missing or rate-limited one is a note) and a passed outside security audit (16i); a listed author prints
`[SKIP] 16h/16i`. No `CR_*` env widens 16e or 16h. The operator's GitHub
code-owner approval comes **last**, after item 16 passes at that head; until
then `codeowner-review-gate` is red and item 2 FAILs, as expected.

**An unlisted outside author's PR walks a staged path** at its exact head `H` (a new head restarts it; a listed
author starts at 3): 1. CodeRabbit `success` and CI green but the code-owner gate; 2. from the primary,
`outside-security-audit.sh --pr <n> --head <H>` (a `fail` is final at `H`); 3. `outside-approve-request` with the
CodeRabbit status, CI run ids, verdict, hard hits, counts, dropped bullets and report path; 4. `/pr-check --pr <n>`
to item 16; 5. the code-owner approval last. Detail: `docs/internals/validation-gates.md`.

## Docs PRs and the merged-docs list

Docs PRs do not wait on the operator (decision 286). The `docs-reviewer` skill
runs once per docs PR, by the docs judge dispatched on `JUDGE-REQUEST` (the
head that goes `READY`); the page list comes from `docs_remarks.py scope`, run by
that judge, and the docs worker quotes nothing and does not run the skill.
Keep a `## Merged docs changes` list in the chief doc, one line per merged docs
PR (`#<n> <sha> <page> — <one line>`), and show it in every operator report for
review after the fact. When the operator remarks on one, run the skill's learn
step: one `candidate` row in its `remarks.tsv`, the quote verbatim.
