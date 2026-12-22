# Chief section — Merges: READY → GO → merge

Read on demand from the chief doc's `## On demand`, in the batch of your first `READY`. `merges.md` stays the long detail (tag cuts, the merged-docs list, the staged outside-author path). Moved verbatim from the template.

A worker reports `READY <pr> <head> GREEN`. Verify:
`bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>` (`run_in_background`; all check-runs success
at that head, zero unresolved threads, trailers in a non-merge commit; the diff stays
your judgement), then `bash scripts/handover/chief-kit/go.sh --contract yes|no <pr> <head>`: that write IS the GO
(`gh pr merge` needs the file; a messaged `GO` only notifies). The worker merges and reports `MERGED #<n> → <sha>`; pull the primary.

With the `auto_go` flag on (the default, `scripts/lib/flags.tsv`), the waiter hands each new READY of a manifest worker to `worker-event.sh`, which runs `auto-go.sh` live: it repeats these checks and, when all pass, signs the GO through `go.sh` (model `auto-go`) and sends it. A refusal prints `ESCALATE auto-go <check#> <reason>` and you act: first clear what the refused check names, lifting a hold only on its owner's word. `auto-go.sh` stops at the first failed check and `go.sh` reads none of the holds check 4 reads, so before you sign with `go.sh` check those holds yourself (a held or operator label on a title key, a `merge-hold:` line naming the PR, a key or `all`) and hold the PR while one stands. A `> **Merge:** chief` brief is no hold: it only keeps the GO and the merge with you. A T3 thread worker's READY (`t3`) and an `ask` row are never auto-GOed; you read the READY, then sign and merge. With the flag off, every READY is yours by hand.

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

**19. suite evidence.** Every impacted suite of `origin/main..<head>` needs proof at the
exact head: `local_pass` or a ruled SKIP in the head's `impacted` ledger row, or a `ran 0 <path>`
line in the CI manifests (`docs/internals/validation-gates.md`). Read each ruled SKIP the
PASS line names before a hand GO (`auto-go.sh` does not stop on one). No row: run pr-check step 3.6 for that head yourself.
