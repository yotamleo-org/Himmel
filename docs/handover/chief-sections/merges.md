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

**Non-native-lane PRs: the chief merges.** A non-native-lane worker's brief
(openrouter, deepseek) ends its Ship step at `READY <pr> <head> GREEN` and never
runs `merge-on-green.sh`. On that READY run, from
the primary checkout and in this order: `bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>`, the
judge or trust review the PR needs, then
`bash scripts/handover/chief-kit/go.sh --contract yes|no [--trust-reviewed <qid>] <pr> <head>`, then
`bash scripts/handover/merge-on-green.sh <pr> --go <GO file> [--jira-transition] --worker-doc <worker doc>`.
`ready-check.sh` and `go.sh` read the himmel anchor (`HIMMEL_REPO`, else the
primary checkout of the script's own tree), never the caller's cwd, so from any
other directory (the luna bucket, `/tmp`) run them with `bash` before the absolute path
`"$HIMMEL_REPO/scripts/handover/chief-kit/ready-check.sh"` (likewise `go.sh`; a chief's
environment sets `HIMMEL_REPO`, otherwise write the primary checkout's absolute path out);
keep the relative spellings above at the primary root, which the project allow rules approve.
`--contract` is the worker doc's `Completes ticket:` answer: without it a PR titled
with a ticket key fails item 17 in both calls and `go.sh` writes nothing (exit 4).
Pass `--jira-transition` unless the GO or the worker doc's `Completes ticket:` line
says no; the `--worker-doc` line binds it either way. A missing line is never taken
as yes: you find the answer before the GO, and the `completes-ticket:` line of the PR
text is the worker's claim, which you confirm.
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
- `lane-<lane>`: a non-native or unknown-lane worker; you merge for it (above).
- `no-token <label>`: no usable token in your span or the brief; send the GO by hand.
- `no-session <label> (<n> live matches)` or `bus-failed <why>`: `go.sh` then prints a
  `SENDMESSAGE to=<worker> :: <message>` line; send it as printed.
- `no-library`: `go-deliver.sh` did not load; the GO stands, send it by hand.

A brief marked `Merge: chief` is GOed by hand through `go.sh`, which delivers it.
`chief-kit/verdict-go.sh` forwards `--doc` and prints `worker message: delivered (bus #<n>)`
after a `SENT`; otherwise it prints the worker message without a token: send it with
the token. Re-running `go.sh` sends again. A chief worker's
`merge-on-green.sh`, and for a himmel change anyone's, exits 17 without `--go`, or with the file of another PR or
head, and prints the verified GO evidence, so the merge command shows the
review it relies on (a merge with no visible review was denied as
Merge Without Review, intermittently). A `--go` merge that resolves no open PR
merged nothing and exits 27, never a silent 0. If the classifier still denies a
reviewed merge, the worker sends `BLOCKED`; do not run the denied merge for it
(that launders the denial) and do not loosen any rule. The fallback is the
non-native path above, tracked as a follow-up.

**Many green PRs at once: `go-batch.sh`.** For every open PR whose native worker's
newest bullet is `READY <pr> <head> GREEN`, run from the primary checkout by
absolute path (add `--dry-run` first to see the rows):
`bash <primary>/scripts/handover/chief-kit/go-batch.sh --doc <this chief doc> --fleet <fleet manifest>`
(`--jobs <n>`, default 4, bounds the parallel `go.sh` runs). Its header states which PRs it
holds and why (contract disagreement, an owed remainder, a judge NO-GO, a stale head, a
`merge-hold:` line), the judge qid it passes, the one fast-forward of the primary checkout, the
row shapes and the exit codes. It runs each `go.sh` with `--no-deliver` and sends each worker
its GO line itself, through `go-deliver.sh`, with its token: first the token record's (`worker-token.sh current <doc>`); only when the worker has
no usable record, the one in your `workers:` span when it is usable
(dash-joined parts such as `CJ-N1-b07851f7`, never `NONCE-UNKNOWN` or `@record`), else the first backticked value of
the last `> **RETASK:**` line of its brief above `## Results`. A record that cannot be read prints
`NO-TOKEN <pr> <label> (token record unreadable)` and never falls back. `auto-go.sh` follows the same rules: it
escalates at check 9 when no source is usable or the record cannot be read, and its GO carries `--jira-transition` only for a
contract-yes merge (a PR body that owes proof or lists `Remaining:` is contract no, and the GO message
says `contract no: <why>`). It never writes a
GO file itself: `go.sh` does, and re-runs `ready-check.sh` and every gate. A `GO-WRITTEN` row
with `bus-failed` (exit 11) is a GO that stands: send its `SENDMESSAGE` line yourself.
It does not read Jira labels. Check 7 records `pred-at-go` when no graph is passed (or the graph does not list the PR):
`go.sh` reads the ticket's predecessors at every merge GO (below), and a `go.sh` exit 12 escalates as
`ESCALATE auto-go 7 <the REFUSE-PAIR line>`. Neither scripted path can override the refusal.

**A red main and the merge gate.** A red main no longer stops a PR whose own CI
passed: `merge-on-green.sh` prints one `MAIN-RED advisory:` line,
audits `main-red-advisory ... via=advisory run=<red run id>` with the class and
failed suites, and merges. A run that is being re-run counts by its previous
attempt. It prints `main-red: <class> (<suites>)` on every red it
classifies (`cap-only`, `assertion`, `cap-overlap`, `cap-unverified`,
`unclassified`: defined in [`ci-merge-flow.md`](../../internals/ci-merge-flow.md),
section "Main red after a green merge"). A main CI state that cannot be read
(an unreadable run list, a full 50-run window with no completed run, or a re-run
whose previous attempt cannot be read) is advice too, audited `main-red=unknown`.
A red main never stops all merges: keep giving GOs, have one agent find the
cause, and read the `MAIN-RED advisory:` lines of the merges that land. The fix PR's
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
  for an S1 peer. It is procedural: `go.sh` runs the predecessor part of it only (below).
- **Every merge GO reads the ticket's predecessors.** After `ready-check.sh` and `cr-disposition.sh` pass,
  `go.sh` (plain or `--trust-reviewed`) runs `chain-plan-core.sh --pred-check <pr>`: every `[KEY]` of the PR
  title is checked for a predecessor ("X blocks KEY", read live from Jira) whose status is not a done name
  (done, closed, resolved, in public, won't do, won't fix, any case) or cannot be read. A refusal prints one
  `REFUSE-PAIR <KEY> <blocker> open|unreadable` line per pair (`<KEY> - unreadable` when a key's links cannot
  be read), records one `go-refused` row per pair (`scripts/eval/deps/deps.py event`) and exits **12**; no GO is
  written. A ticket that is another key of the same title does not count. A `--repo` GO and a
  `--fix-main-red` FIX-GO are not checked. If a link is wrong, fix the link, or type
  `go.sh --pred-override "<reason>" <pr> <head>`: it writes one `override` row per pair first and the GO after,
  and exits 12 when a row cannot be written. The override with `--no-deliver` is a usage error, so
  the scripted GOs can never carry it.
  An exit 12 from `verdict-go.sh` is passed on unchanged: type the override with the same verdict id, or fix
  the link.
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
(a `codex/*` branch, or a `lane=codex` worker launch record naming the PR's head
branch in this repo) also dispatch
the lane judge: a Claude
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

To cut a pre-release tag yourself, run `bash scripts/handover/chief-kit/cut-tag.sh <version> <sha>` (`--dry-run` first to see the plan): it creates the tag through the GitHub API, never `git tag`, so it needs no operator `!` step. Its header lists what it refuses and the `--version-override <reason>` case.
For the next pre-release in one go, run `bash scripts/handover/chief-kit/cut-next-pre.sh <mac-run program> <report file>` (`--dry-run` shows the tag and its notes): it takes the newest green full run of main, tries the install on throwaway Macs, cuts the tag and writes one line to the report file.

To drain the hosted CI queue on an operator order, run `bash scripts/handover/chief-kit/cancel-runs.sh --keep-pr <n>` (repeat the flag, or add `--keep-sha <sha>`): a dry run that prints the count; add `--live` to cancel. A keep is required (`--all` keeps nothing); protected runs, the per-call cap, the pacing (a 100-run drain takes about half an hour) and the exit codes are in its header. Run one drain at a time: two at once do not see each other's cancels live. It refuses (exit 3) in a worker
or relay. Never hand-roll a `gh run cancel` loop: the classifier denies it as
Interfere With Workloads.

To give open PRs a CI run on today's `main`, run `bash scripts/handover/chief-kit/fresh-ci.sh <pr>...` (`--dry-run` first to see the plan). It closes and reopens each PR, twice where GitHub's merge commit is behind `main`, and names the `main` commit the new run tests, or says that the run's checkout log is not readable yet. It refuses, without closing, a PR that is not open, not based on `main`, armed for auto-merge, in conflict, or already green or running on today's `main`. If GitHub refuses the reopen for about 10 minutes, it stops with `THE PR IS CLOSED` and the command that reopens it.

## Outside-PR full review (ready-check item 16)

On an outside PR (`ready-check.sh --outside <pr>` prints `outside-pr: yes`) `ready-check.sh` also runs item 16, checks 16b to 16i (its header lists them). An author not in `~/.himmel/outside-contributors.json` also needs 16h and 16i; a listed one prints `[SKIP] 16h/16i`. The operator's GitHub code-owner approval comes **last**, after item 16 passes at that head; until then `codeowner-review-gate` is red and item 2 FAILs, as expected.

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
