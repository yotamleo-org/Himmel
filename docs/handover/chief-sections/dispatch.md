# Chief section — dispatching a worker

Read on demand from the chief doc's `## On demand`, in the batch of your first dispatch. `<repo>` is the repo, `<kit>` the kit path (ACTION ZERO step 7) and `<state dir>` the bucket path, all named in the doc's preface. Moved verbatim from the template.

1. Write the brief from `<repo>/docs/handover/worker-brief-template.md` into
   `<state dir>`; a child inherits **nothing**. Search the topic (not salus):
   `bash <repo>/scripts/lib/qmd-bounded.sh query -c luna "prior art"`.
2. **Shared files:** `next-dispatchable.sh` prints them. A repo file written in separate worktrees never waits. Only a more important waiting change goes first. `gen-briefs.py` and `fill_plan.py` do not follow this yet and can still refuse or skip such work (`dispatching-workers.md`).
3. **Name an explicit model**; raise *effort* before tier.
4. Dispatch the brief as a T3 Code thread (`t3_thread_launch`, or `delegate_task` for a child), its first line
   `ROUTE: <kind>`. There is no terminal launcher.
5. Record the thread id.
6. File every follow-up with `jira create --follow-up-of <KEY>`.

**The build and parked caps** come from `node scripts/lanes/pool-budget.mjs plan --state <file> [--ceiling <n>]`
(its JSON is the decision; `room --build <n> --parked <n>` prints what is left of each). Neither cap has a built-in
value. The fill planner (`chief-kit/fill_plan.py`) reads them on every fill: a configured build cap limits the picks,
a full parked pool only warns (`WARN parked-pr-cap`). `next-dispatchable.sh --priority-pool-only` prints them as
`# pool-budget build=<n>/<cap> parked=<n>/<cap>`, with `blocked=<reasons>` at or over a cap: advice, it withholds no row.

Decision 850: only `ciguard=OVER:concurrent-jobs` holds a dispatch (`monitors.md`).
