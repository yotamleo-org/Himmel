# Chief section — Merges: READY → GO → merge

Read on demand from the chief doc's `## On demand`, in the batch of your first `READY`. `merges.md` stays the long detail (tag cuts, the merged-docs list, the staged outside-author path). Moved verbatim from the template.

A worker reports `READY <pr> <head> GREEN`. Verify:
`bash scripts/handover/chief-kit/ready-check.sh --contract yes|no <pr> <full-head-sha>` (`run_in_background`; all check-runs success
at that head, zero unresolved threads, trailers in a non-merge commit; the diff stays
your judgement), then `bash scripts/handover/chief-kit/go.sh --contract yes|no <pr> <head>`: that write IS the GO
(`gh pr merge` needs the file; a messaged `GO` only notifies). For a T3 worker add `--worker-doc <its brief>`. A line `go: brief - ... says Completes ticket: no` is a note, not a stop: act on it before the worker merges. The worker merges and reports `MERGED #<n> → <sha>`; pull the primary.

With the `auto_go` flag on (the default, `scripts/lib/flags.tsv`), the waiter hands each new READY of a manifest worker to `worker-event.sh`, which runs `auto-go.sh` live: it repeats these checks and, when all pass, signs the GO through `go.sh` (model `auto-go`) and sends it. A refusal prints `ESCALATE auto-go <check#> <reason>` and you act: first clear what the refused check names, lifting a hold only on its owner's word. `auto-go.sh` stops at the first failed check. `go.sh` itself refuses with exit 13 while a hold stands (a held or operator label on a title key, a `merge-hold:` line naming the PR, a key or `all`), while a judge sent out for this head, or for another head of the PR with no judge's GO since, has no verdict, or when `--contract` contradicts the PR text: `yes` while the text says no or leaves work, `no` while it says yes, either one while it says both. It reads the `merge-hold:` lines from `--doc`, else from `$HIMMEL_BUS_NAME.md`, else from the document of the registered chief; so give `--doc <your chief doc>` on the first call when you are not registered with a document. The note that no chief document is known comes after the GO is written and sent. Run `go.sh` again with `--doc <your chief doc>` then: when that ends with exit 13, the first GO file still stands and a merge can use it. Delete `<handover root>/.locks/go/<pr>.<head>` at once, tell the worker that the GO is withdrawn, and check that the PR is not merged yet. A GO with `--fix-main-red` or `--repo` skips all three: before you sign one, check the holds, a running judge and the PR text yourself. No other flag skips them: lift the hold, get the verdict or correct the text. A `> **Merge:** chief` brief is no hold: it only keeps the GO and the merge with you. A T3 thread worker's READY (`t3`) and an `ask` row are never auto-GOed; you read the READY, then sign and merge. With the flag off, every READY is yours by hand.

**Several signed PRs at once.** `bash scripts/handover/merge-list.sh <pr> [<pr> ...]` merges them in that order: for each it takes the GO file at the PR's present head and runs `merge-on-green.sh --go`, which reads `contract=` from that file itself. It stops at the first refusal and prints `merged`, `refused with code` or `not started` per number.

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

## The merge timer

A systemd user timer, `himmel-merge-runner`, merges an ordinary green PR that has a signed GO at its head. It is Linux only, and off until armed. It never signs a GO and never merges a trust-path PR.

**After you sign.** This step is for the registered chief, and only for a PR whose GO you have just signed. After `go.sh` run:

```bash
systemctl --user is-active himmel-merge-runner.timer
bash scripts/handover/chief-kit/silent-go-merge.sh --go-scan --dry-run --pr <n> --state ~/.himmel/state/cp/merge-runner.log
```

End your turn only when the timer is `active` and the answer is `WOULD-MERGE` or `HELD ... reason=worker-busy`: these clear without you, and a later refusal, or a merge whose owed lines were not all recorded (exit 29), is reported to you. At any other answer, or none, press or act as today. A PR with no GO never ends your turn by this rule. Pressing a second time is safe. For a `> **Merge:** chief` brief, run `bash scripts/handover/chief-kit/stop.sh pr <n> "<reason>"` before you sign and `bash scripts/handover/chief-kit/stop.sh off pr <n> "<reason>"` when you press.

**Classes.** The timer checks trust paths first. For ordinary PRs, `MERGE_CLASSES` in `scripts/lib/go-gate.sh` admits `tests` when every file is test material outside `docs/` and `code` for everything else, including docs. Both names of a renamed file count.

**To stop it** (files in `~/.himmel/state/cp/`; any path at that name counts). Set and lift a merge or PR stop with `bash scripts/handover/chief-kit/stop.sh` (`merge`, `pr <n>`, `ticket <KEY>`, `status`, `off`).
A `merge` stop tells running and waiting threads and the `--tell` targets and names the other open ones; a thread that waits for an answer to a question or an approval is never written to; threads started by other threads (sub-chiefs, workers) are not listed and not told.
The stop holds `merge-on-green.sh` and the merge runner. It does not hold `dependabot-go.sh --sweep`, `pr-merge.sh` or `merge-fork-pr.sh`:

| To stop | Use |
|---|---|
| Every merge (the freeze) | `off.merge`: the timer, and every press through `merge-on-green.sh` |
| One class | `off.tests` or `off.code` stops the timer for that class only |
| One PR | `off.pr-<n>`, created when you place the hold: the timer and every press. The number names no repository |
| One ticket | the `held` label (or an operator label), or a `merge-hold:` line under `## Live state` in the live chief's doc |

To merge a held PR, remove the hold, then press. Lift another chief's hold only on that chief's word.

`merge-on-green.sh` exits 28 when it merged nothing because a stop file stands, another press holds the PR's lock, GitHub auto-merge is armed or cannot be read, or the stop-file check did not load. Clear the cause, then press again.

**Arming** (once; merging the timer arms nothing):

1. On a test VM, `bash scripts/station-ops/periodic-state.sh arm --unit merge-runner`, see two passes end 0 or 1 in `journalctl --user -u himmel-merge-runner`, then `disarm --unit merge-runner`.
2. The operator registers the live chief, with its doc, from a session launched with `CHIEF_CTL_ROLE_OK=1`: `bash scripts/handover/chief-kit/chief-target.sh register --chief <id> --nwo <owner/name> --mode t3 --thread <threadId> --doc <chief doc> --primary`.
3. Inside the unit's own environment (`systemd-run --user --wait --pipe`, carrying over the installed unit's `WorkingDirectory=` as `--working-directory=`, each `Environment=` value with `%h` written out as your home directory as `--setenv=`, and its `UnsetEnvironment=` as `--property=`), run `merge-on-green.sh <pr> --dry-run`, the scan's `--dry-run`, one test message to the chief and one test page.
4. Arm only when all three hold: the suite rows for the branch-owner check and the judge-pending read pass (`gs7`, `gs6`); the chief has created and removed a stop file from its own session and seen the scan's answer change; and a real worker whose command monitor was still running read `HELD worker-busy`, then `WOULD-MERGE` after it ended.
5. `bash scripts/station-ops/periodic-state.sh arm --unit merge-runner`. `disarm --unit merge-runner` removes it.

**Start with tests.** Create `~/.himmel/state/cp/off.code` before merging the change that admits code. Keep it through the first unattended tests merge. Check the runner log for a start and an end with exit 0 and the merge log for a single MERGED entry. Only then lift `off.code` for the first unattended code or docs merge and check both logs again.

**19. suite evidence.** Every impacted suite of `origin/main..<head>` needs proof at the
exact head: `local_pass` or a ruled SKIP in the head's `impacted` ledger row, or a `ran 0 <path>`
line in the CI manifests (`docs/internals/validation-gates.md`). Read each ruled SKIP the
PASS line names before a hand GO (`auto-go.sh` does not stop on one). No row: run pr-check step 3.6 for that head yourself.
A list that grew after the final check through a new `scripts/ci/tree-invariant-suites.txt` row
is read live here, and a listed suite with neither local proof nor a CI run refuses the merge.
