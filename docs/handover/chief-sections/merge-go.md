# Chief section — Merges: READY → GO → merge

Read on demand from the chief doc's `## On demand`, in the batch of your first `READY`. `merges.md` stays the long detail (tag cuts, the merged-docs list, the staged outside-author path). Moved verbatim from the template.

A worker reports `READY <pr> <head> GREEN`. Verify:
`bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>` (`run_in_background`; all check-runs success
at that head, zero unresolved threads, trailers in a non-merge commit; the diff stays
your judgement). Where no judge is owed, read `## Proof` in the PR text yourself and sign only a proof that is the real thing, fits the change and could have failed. Then `bash scripts/handover/chief-kit/go.sh --contract yes|no <pr> <head>`: that write IS the GO
(`gh pr merge` needs the file; a messaged `GO` only notifies). The worker merges and reports `MERGED #<n> → <sha>`; pull the primary.

`go.sh` itself refuses with exit 13 while a hold stands (a held or operator label on a title key, a `merge-hold:` line naming the PR, a key or `all`), while a judge sent out for this head, or for another head of the PR with no judge's GO since, has no verdict, or when `--contract` contradicts the PR text: `yes` while the text says no or leaves work, `no` while it says yes, either one while it says both. It reads the `merge-hold:` lines from `--doc`, else from `$HIMMEL_BUS_NAME.md`, else from the document of the registered chief; so give `--doc <your chief doc>` on the first call when you are not registered with a document. The note that no chief document is known comes after the GO is written and sent. Run `go.sh` again with `--doc <your chief doc>` then: when that ends with exit 13, the first GO file still stands and a merge can use it. Delete `<handover root>/.locks/go/<pr>.<head>` at once, tell the worker that the GO is withdrawn, and check that the PR is not merged yet. A GO with `--fix-main-red` or `--repo` skips all three: before you sign one, check the holds, a running judge and the PR text yourself. No other flag skips them: lift the hold, get the verdict or correct the text. A `> **Merge:** chief` brief is no hold: it only keeps the GO and the merge with you. Every READY is yours by hand: you read it, then sign.

The worker closes Jira per the brief's completes-ticket line (`> **Completes ticket:** yes|no`)
(`--jira-transition` only for `yes`). After `MERGED`, re-read the ticket — the flag closes only the first `[KEY]`
of the PR title; check a second key by hand. Never merge with open review
threads or on a handoff calling a PR clean: query it yourself. A worker's
`BLOCKED resolve`: verify, resolve, never the operator. **A PR whose diff
matches a pattern in `scripts/ci/ci-trust-paths.txt`** needs adversarial review and
`bash scripts/handover/chief-kit/go.sh --trust-reviewed <qid> <pr> <head>`. Tag cuts and the
merged-docs list: `chief-sections/merges.md`.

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
| One ticket | the `held` label (or an operator label), or a `merge-hold:` line under `## Live state` in the live chief's doc |

To merge a held PR, remove the hold, then press. Lift another chief's hold only on that chief's word.

`merge-on-green.sh` exits 28 when it merged nothing because a stop file stands, another press holds the PR's lock, GitHub auto-merge is armed or cannot be read, or the stop-file check did not load. Clear the cause, then press again.
