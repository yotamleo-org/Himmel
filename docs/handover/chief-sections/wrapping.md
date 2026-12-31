# Chief section — wrapping a worker by hand, and the digest line

Read on demand from the chief doc's `## On demand` (a WRAPPED the waiter did not finish).

## Wrapping a worker

**The waiter wraps workers; do not run `worker-event` / `wrap-merged.sh` by hand;
run any other bounded script as `timeout 90` in the foreground.** A waiter started
with `--doc` and `--workers-from` runs `worker-event.sh` itself on every new `WRAPPED`
or `MERGED` worker (`waiter.md`, the script relay) and wakes you only with
`WAKE worker-event <line> out=<file>` when it could not. A `worker-event.sh` re-run on a
worker already closed prints `HANDLED noop <label>`. The paths below are for that
wake, or a chief started without `--workers-from`.

**One call per message.** Write the worker's `WRAPPED` bullet line (or a
`MERGED` line you wrote yourself) to a file and run
`bash scripts/handover/chief-kit/worker-event.sh --doc <chief doc> --fleet <manifest> <message-file>`.
It finds the worker doc by the message's `N<k>` label and runs
`chief-kit/wrap-merged.sh` (PR state, retire, pull, Results bullet, board). `HANDLED ...`
means done; `ESCALATE <reason>` means do the steps below by hand. After a merged PR, on a `MERGED` or `WRAPPED` line, it
also starts `chief-kit/station-sync.sh --pr <n>` detached: the
`himmel-update.sh --only` steps for the paths the PR touched (a PR touching `scripts/config-ui/` runs `--only config_ui`: it rebuilds the UI bundle and restarts `himmel-ui.service` if active, because the pull above leaves the full update no range to see; a failed or bun-less rebuild leaves `~/.himmel/state/config-ui-rebuild-pending`, so the next sync, whatever it merges, retries it and the verdict reads `BEHIND:config_ui-failed` until it clears; a full update run with no sync rebuilds a bundle built from an older `scripts/config-ui` tree by itself), then `--versions`. The line
ends `station=pending log=<file>` at once; the tick carries the verdict as `station=`
(`BEHIND:pending` while it runs, `BEHIND:<components>` when behind, nothing when current)
until the next sync. A station-local edit against the shipped version is printed in the
log as `LOCAL-DIFF <component> <file>` and the template apply is refused for it:
upstream the edit or drop it, never discard it silently. You can run
`wrap-merged.sh --doc <chief doc> --fleet <manifest> <worker doc> [--pr <n>]`
directly when you already hold the worker doc. The hand sequence below is the
fallback, not the default: a measured chief spent 7 to 9 full-context turns
per MERGED/WRAPPED on it.

A WRAPPED worker with no merged PR is retired with
`wrap-merged.sh --doc <chief doc> --fleet <manifest> --unmerged <worker doc>`; it refuses while the lock is held
or the last Results marker is not `WRAPPED` or `HALTED`. After either form, settle the worker's thread
(`t3_thread_organize`).

### One-line forms for operator commands

When the operator has to run a command for you, hand them one literal line,
never a chain or a `VAR=` prefix:

| Instead of | Hand the operator |
|---|---|
| `HANDOVER_DIR=… JIRA_PROJECT_KEY=… node …/dist/index.js <op> …` | `! node <primary>/scripts/jira/dist/index.js <op> …`, run from any himmel checkout: the CLI resolves both keys itself from the primary checkout's config (its `.env` today) |
| `for id in …; do gh run cancel $id; done` | `! bash scripts/handover/chief-kit/cancel-runs.sh --keep-pr <n> --live` (or `--all --live`; a dry run without `--live`) |
| `pkill -f <path>` or a `kill` loop over a runaway worker's scratchpad processes | `! bash scripts/handover/chief-kit/stop-worker-processes.sh <scratchpad dir> --live` (one literal `<root>/claude-<uid>/<project>/<session>/scratchpad` path; a dry run without `--live` lists the processes first) |
| `cd <worktree> && bash scripts/<x>.sh …` | `! bash <worktree>/scripts/<x>.sh …` (the script finds its own checkout) |
| a scratchpad prune script for merged worktrees | `! bash scripts/clean.sh` |

A chain that skips a gate, such as a vault commit with `SKIP=gitleaks`, gets no
wrapper: hand the operator the steps and the reason the gate refused.

Never run the bare `clean.sh` sweep for one worker: it is fleet-wide and removes every merged
worktree, including another worker's that has merged but not yet wrapped. `worktree.sh prune --only` takes one
tree and exits non-zero when the target is not a prune candidate.

Retiring a worker digests nothing by itself. By hand,
`bash scripts/handover/chief-kit/worker-digest-step.sh --doc <worker-doc>` writes the worker's session into the
failure-loop ledgers: it finds the sessions by name, `resume_cwd` and the doc's LIVE..WRAPPED window and prints one
`<session> digest=…` line per session, or `digest=skipped:no-chain`. The `traj=` fields are recorded only:
`rbg` and `vbc` are unreliable, never act on them.

| `digest=` line | Meaning |
|---|---|
| `digest=ok fails=<n> classes=<k> traj=rbg:<0\|1\|->,dr:<x\|->,idr:<n\|->,vbc:<0\|1\|->` | rows written (or already present: a re-run writes none) |
| `digest=partial …` | same, but the session never settled; the row says `partial` |
| `digest=failed:<timeout\|crash\|no-journal\|bad-json>` | an `inconclusive` row with `meta.digest_error` was written |
| `digest=failed:inconclusive` | the digest itself said inconclusive (e.g. too big) |
| `digest=failed:ledger` / `digest=failed:step` | the ledger writer, or the step itself, did not complete; nothing to act on |
| `digest=skipped:no-session` | no session id could be read; nothing written |

Start the graph pass with `bash scripts/handover/chief-kit/graph-pass-detached.sh start`, never with `run_in_background`: it survives your window, and the next chief reads `bash scripts/handover/chief-kit/graph-pass-detached.sh status` (running, finished or none) instead of re-running the pass. A pass that stops at the chunk cap (exit 4) is a capped, resumable stop, not a failure: the series resumes it until it promotes, continues across the hand-over, and the next chief reads `status` (`resumable, continuing`) and starts nothing while it reads `running` or `resumable, continuing`, and starts a new series only on `none` or `finished` (`promoted`, `exhausted` or `failed rc=<n>`) when the graph is stale again. Read the log it prints as `pass_log=` (`~/.claude/graphmap-cadence/graphmap-himmel.log`): the pass writes its promote line there, and the launcher log named `log=` stays nearly empty.
