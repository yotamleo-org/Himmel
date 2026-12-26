# Chief section — dispatching a worker

Read on demand from the chief doc's `## On demand`, in the batch of your first dispatch. `<repo>` is the repo, `<kit>` the kit path (ACTION ZERO step 7) and `<state dir>` the bucket path, all named in the doc's preface. Moved verbatim from the template.

1. Write the brief from `<repo>/docs/handover/worker-brief-template.md` into
   `<state dir>`; a child inherits **nothing**. Search the topic (not salus):
   `bash <repo>/scripts/lib/qmd-bounded.sh query -c luna "prior art"`.
2. **Shared files:** `next-dispatchable.sh` prints them. A repo file written in separate worktrees never waits. Only a more important waiting change goes first. `gen-briefs.py`, `fill_plan.py` and `headed-arm.sh` do not follow this yet and can still refuse or skip such work (`dispatching-workers.md`).
3. **Name an explicit model**; raise *effort* before tier.
4. Launch: `since=$(date +%s)`, then `setsid nohup bash "<kit>/headed-arm-worker.sh" --profile worker-impl --fleet "<this file's stem>.fleet.json"
   <session-name> "<brief>" <signal-file> <deadline-epoch> <log> <model>
   >>"<log>.launcher.out" 2>&1 &`. Touch `<signal-file>`, run
   `bash "<kit>/launch-confirm.sh" --since "$since" <session-name> <log>` (tool timeout 250000 ms).
   Report it running only on `LAUNCH-CONFIRMED`. A refusal is a
   `LAUNCH-REFUSED` line in `<log>` and this inbox. `--no-profile` replaces `--profile` when the brief pastes the preface.
5. Record the launch log path.
6. File every follow-up with `jira create --follow-up-of <KEY>`.

Decision 850: only `ciguard=OVER:concurrent-jobs` holds a dispatch (`monitors.md`).
