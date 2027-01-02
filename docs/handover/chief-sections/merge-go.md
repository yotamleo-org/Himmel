# Chief section — Merges: READY → your checks → merge

Read on demand from the chief doc's `## On demand`, in the batch of your first `READY`. `merges.md` stays the long detail (tag cuts, the merged-docs list, the staged outside-author path). Moved verbatim from the template.

A worker reports `READY <pr> <head> GREEN`. Verify:
`bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>` (`run_in_background`; all check-runs success
at that head, zero unresolved threads, trailers in a non-merge commit; the diff stays
your judgement). Where no judge is owed, read `## Proof` in the PR text yourself and accept only a proof that is the real thing, fits the change and could have failed. Two more reads belong to it:
`bash scripts/handover/chief-kit/cr-disposition.sh check <pr> <head> --trust-path yes|no` (no Critical or Important finding left without a decision; `yes` when the change touches a trust path, and then a follow-up needs the trust judge) and
`bash scripts/handover/chief-kit/chain-plan-core.sh --pred-check <pr>` (no open predecessor ticket). Nothing is signed after that:
GitHub merges a himmel change once its checks are green (`AGENTS.md`, step 6). The worker reports `MERGED #<n> → <sha>`; pull the primary.

Three things no program asks for you, so look before you let a change go: a hold stands (a held or operator label on a title key, a `merge-hold:` line in the chief doc), a judge sent out for this head has no verdict yet, or the change is marked `> **Merge:** chief`. Every READY is yours by hand.

The worker closes Jira per the brief's completes-ticket line (`> **Completes ticket:** yes|no`)
(`--jira-transition` only for `yes`). After `MERGED`, re-read the ticket — the flag closes only the first `[KEY]`
of the PR title; check a second key by hand. Never merge with open review
threads or on a handoff calling a PR clean: query it yourself. A worker's
`BLOCKED resolve`: verify, resolve, never the operator. **A PR whose diff
matches a pattern in `scripts/ci/ci-trust-paths.txt`** needs adversarial review
of the guards it touches. Tag cuts and the merged-docs list: `chief-sections/merges.md`.

**An unlisted outside author's PR walks a staged path** (five steps; a new head restarts it): `chief-sections/merges.md`.

**One more review round past the cap.** A PR that ran its three rounds and one delta round exits 8 on new work and asks the chief. Deciding that another round is worth it is yours (rule 17); writing a judge verdict for it is not. Run
`bash scripts/handover/chief-kit/grant-delta.sh <pr> <last-reviewed-head> <new-head> --reason "<one line>"`
(`<new-head>` is the PR's live head, or an unpushed local commit that descends from `<last-reviewed-head>` while that is still the live head, so the grant can come before the push). It writes a signed `round-grants/` record naming the PR, branch, both heads, your reason and your session, and **no verdict file**: the verdict ledger stays judge-only. The next `review-round.sh start` at exactly that `<from>..<to>` takes it as the delta-round unlock and marks it consumed, so one grant buys one round; a grant for another head pair buys nothing. A worker, judge, signer or relay session is refused (exit 3). Use a judge NO-GO (`write-verdict.sh`) when the head needs a ruling; use `grant-round.sh` when a signed judge record already exists.

## Stopping merges

The stop files are in `~/.himmel/state/cp/`; any path at that name counts. Set and lift a merge or PR stop with `bash scripts/handover/chief-kit/stop.sh` (`merge`, `pr <n>`, `ticket <KEY>`, `status`, `off`).
A `merge` stop tells running and waiting threads and the `--tell` targets and names the other open ones; a thread that waits for an answer to a question or an approval is never written to; threads started by other threads (sub-chiefs, workers) are not listed and not told.
The stop holds `merge-on-green.sh`. It does not hold `dependabot-go.sh --sweep`, `pr-merge.sh` or `merge-fork-pr.sh`:

| To stop | Use |
|---|---|
| Every merge (the freeze) | `off.merge`: every press through `merge-on-green.sh` |
| One PR | `off.pr-<n>`, created when you place the hold: every press. The number names no repository |
| One ticket | `stop.sh ticket <KEY>`: the open PRs whose branch names it |

To merge a held PR, remove the hold, then press. Lift another chief's hold only on that chief's word.

`merge-on-green.sh` exits 28 when it merged nothing because a stop file stands, another press holds the PR's lock, GitHub auto-merge is armed or cannot be read, or the stop-file check did not load. Clear the cause, then press again.
