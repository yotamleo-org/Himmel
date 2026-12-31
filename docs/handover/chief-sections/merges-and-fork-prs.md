# Chief section — Merges and fork PRs

Read on demand from [`../running-a-chief.md`](../running-a-chief.md): read when a PR is ready to merge. Moved verbatim from the runbook; links rewritten for this directory.

## Merges

`READY <pr> <head> GREEN` → the chief verifies independently (all check-runs
green at that exact head, zero unresolved review threads, attestation trailers
in a non-merge commit) → `GO` → the worker merges and writes `WRAPPED`; the chief runs `wrap-merged.sh` (non-native lane: the chief merges and sends the worker `MERGED #<n> → <sha>`) and the next wake shows `merged=<n> (#<pr>)`.

<!-- mem:d21a0c8458ad -->
A worker's `READY`, or a predecessor's note that a PR is clean, is not
evidence: the chief is the reviewer of record, so it runs the checks before
every GO. A successor that takes over a PR mid-`READY` re-verifies it instead
of trusting the predecessor's GO.

The Jira close is the worker's call from the brief, not a default:
`merge-on-green.sh` transitions the ticket only on `--jira-transition`,
and the brief's Ship contract carries `completes-ticket: yes|no`:
`yes` → the worker passes the flag, `no` (the ticket spans further
PRs) → it omits it. After the merge (`merged=<n> (#<pr>)` in the wake digest, or the `MERGED #<n>` chief-doc bullet), re-read the ticket: the flag closes only the
first `[KEY]` of the PR title, so a multi-key PR needs its other ticket checked
by hand.

`scripts/handover/chief-kit/ready-check.sh <pr> <full-40-hex-head-sha>`
mechanizes that independent verification: it re-runs checks
1-6 (head match + clean merge state, statusCheckRollup all green, zero
unresolved review threads, an automated review ledger row for that head, attestation
trailers in a non-merge commit, a ticket ID on every commit subject) and
prints `READY-CHECK PASS|FAIL`. It is read-only (no ledger rows, GO files,
or PR comments) and it does **not** read the three-dot diff; that judgement
call stays the chief's own, which the script says on its last line. On a
PR that is already `MERGED`, GitHub reports `mergeStateStatus: UNKNOWN`
permanently, so check 1 always fails there; that is expected, not a bug, and
the script's domain is a PR that has not yet merged.

<!-- mem:220565770e67 -->
GitHub's own `gh pr view <n> --json mergeStateStatus` is the authority on
whether a PR can merge; never infer it from the check runs. The latest run of
each check is right for reporting that check's state, never for deciding
mergeability.

`scripts/handover/chief-kit/ready-go.sh [--to <worker> --token <nonce>] [--ledger <chief doc>] --contract yes|no <pr> <sha>`
is the whole mechanical READY turn in one call: the `ready-check.sh` output, the coverage line, the trust-path result, the ticket state and the exact GO line to send. `--contract` is the brief's `Completes ticket:` answer and goes into the `go.sh` command on the `NEXT:` line. It is read-only (no GO file, no message): `go.sh` and the SendMessage stay yours.

At each `READY`, run `scripts/handover/chief-kit/auto-go.sh --dry-run --doc <chief doc> --fleet <manifest> --worker <label> <pr> <head>` and record its one answer line (`WOULD-GO` or `ESCALATE auto-go <check#> <reason>`) in your own notes beside the GO you send by hand. The dry run acts on nothing: no GO file, no verdict record, no message. It writes one `auto-go.jsonl` row, so the record builds up the evidence of how often a script would have given the same GO.

<!-- mem:7aba121571b0 -->
The automated review ledger is keyed by head sha, so **every push needs its own review
round**, even a one-line fix after a judge's NO-GO. A ruling of "no new
`/pr-check` panel" leaves the head without a reading, and the marker-clear
script refuses when no critic answered at that head. Word the ruling as "one
`/pr-check` round at the new head; only Critical or Important findings block".

A PR on one of the five cost-reduction levers (the chief-launch autocompact
default and the four others) is READY only if its body cites the cost-reduction
program ticket's line `"GATE <previous lever> PASS <date>"` (for the autocompact
lever: `P0 EXIT <date>`; this line carries no separate status word, and its mere
presence, verbatim, is the pass signal for that lever). Open the program
ticket's comments (the one holding the measured baseline and the per-lever
acceptance rules) and find that citation's line verbatim: a missing citation or a line not
found is not READY; for the general `GATE ... <status> <date>` shape (every
lever except the autocompact lever), a found line whose status is not PASS is also not READY.
The chief pulls the primary and the worker wraps (closing its ticket only if the
brief's `completes-ticket: yes` says the PR completes it).
The chief sends the GO file (merge approval) by first running `bash scripts/handover/chief-kit/go.sh
--contract yes|no <pr> <full head sha>`, or `go.sh --contract yes|no --trust-reviewed <qid> <pr> <full head sha>`
on a trust path. `--contract` is the brief's `Completes ticket:` answer. The file IS the GO; the SendMessage is the
notification: a worker launched by `headed-arm-worker.sh` carries
`HIMMEL_CONSOLE_LEG=1`, and `merge-on-green.sh` refuses it (exit 17) without a
GO for the exact head it certifies, so a push after GO needs a fresh one.
`go.sh` runs `ready-check.sh` itself and writes nothing unless
it passes (exit 4); a PR titled with a ticket key and no `--contract` fails its item 17.
A `--trust-reviewed <qid>` GO also needs the
judge's ``**GO** for head `<sha>`.`` verdict under `verdicts/<qid>/` (exit 5).
A worker's `--go` merge that resolves no open PR merged nothing and exits 27.

An opt-in auto-merge stops at "awaiting approval" wherever branch protection requires
a review the automation identity cannot give. On a single-maintainer repo the
only path through is the admin bypass, which the merge script refuses by
design, so the chief hands the merge to the operator and sends `MERGED`
back when it lands.

### Fork PRs (himmel adapters)

A PR on a fork we own merges only when the repo is listed with `merge_allowed`
true in `scripts/guardrails/himmel-adapters.json` (read from the default branch,
so a worktree edit cannot widen it) and the PR targets the adapter's GO base
(`pin_branch` when set, else `himmel_branch`). Run the judge, then:

1. Before you ask for the GO, write the branch's author record in the clone that
   holds the PR's commit: `bash <primary checkout>/scripts/cr/set-impl-family.sh
   --model <id> --source <source> --actor chief --worktree <that clone's worktree>`,
   with the PR's branch checked out in that worktree.
   It names who really wrote the branch ([the chief override](t3-threads.md)).
2. Start the approval **in that worktree**, naming it again with `--checkout`, because
   the route check reads the author record from the repository of the folder
   `go.sh` is started in. The command is written from the primary checkout; in that
   worktree, put the primary checkout's full path before `scripts/`:
   `bash scripts/handover/chief-kit/go.sh --repo <owner/repo> --checkout <that worktree> --trust-reviewed <judge-qid> <pr> <head>`
   (exit 6 not allowlisted or the harness repo itself, 7 PR not OPEN, CLEAN and on the adapter branch at that head
   or a review thread still open, 5 no signed judge GO).
3. From the primary checkout: `bash scripts/handover/merge-fork-pr.sh [--jira-transition] <owner/repo> <pr> <head>`
   (chief only; a bare `gh pr merge --repo <fork>` stays refused; pass `--jira-transition` when the brief says `completes-ticket: yes`, and send the worker its `jira-transition=` line).

Both scripts require GitHub's `mergeStateStatus` CLEAN (every check at the head
passed, no conflict, up to date) and zero unresolved review threads, so a PR
with pending or red checks gets no GO and no merge. A push after the GO needs a
fresh GO.
