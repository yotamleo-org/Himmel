# Knowledge & steering: the post-merge index refresh finishes and never blocks searches

Impact
Workers and chiefs searching the notes index get "database busy" errors, and the post-merge refresh of the himmel search index never finishes, so new merged text is not searchable. The stuck refresh also burns about 0.4 of a CPU core all day.
What
Make the post-merge keyword refresh kill its whole process tree on timeout, index only what each merge changed in batches that advance the cursor, and skip while another index writer holds the lock.
Why
Every run since 2026-11-25 00:40Z (20 of 20) hit the 3,600 s timeout from the same base f443578bbb94, so the cursor never moves; the orphaned qmd update -c himmel (re-parented to pid 1, one ran 2,561 s on 2,316 CPU-s) holds the SQLite write lock and blocks every qmd CLI query. It costs CPU the fleet needs (audit row 3).
Plan
1. On timeout, kill the run's process group, not just the parent (post-merge-keyword cron step).
2. Index only the files the merged range changed, and advance the cursor per batch.
3. Skip the step while another qmd writer holds the index lock.
DoD
- A RED test where the step times out shows no surviving qmd update child; GREEN after step 1.
- One day with no SQLITE_BUSY from qmd queries caused by an orphaned post-merge writer.
Proof
RED: a stub qmd that sleeps past a short timeout leaves a child alive on the base; negative control: a fast stub exits clean on both. Then one live post-merge run on the station read from its log.
Agent detail
Source: audit specs/audits/HIMMEL-11041-fleet-ceilings-2026-11-26.md F3 (state repo bucket), found by N41041. Related mentions of the step: HIMMEL-10222, HIMMEL-10257. Out of scope: the daily qmd-reindex (256 s on 11-26, fine) and the graphify rebuild cost (audit F4).

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/luna/test-post-merge-refresh.sh`

The checks it must pass include:

- `scripts/luna/test-post-merge-refresh.sh`: deadline_kills_the_whole_tree: no qmd child outlives the refresh deadline
- `scripts/luna/test-post-merge-refresh.sh`: deadline_kills_the_whole_tree: the run is a deadline failure
- `scripts/luna/test-post-merge-refresh.sh`: deadline_kills_the_whole_tree: the watermark holds
- `scripts/luna/test-post-merge-refresh.sh`: fast_run_under_deadline_is_clean: the run is ok
- `scripts/luna/test-post-merge-refresh.sh`: fast_run_under_deadline_is_clean: the watermark moves
- `scripts/luna/test-post-merge-refresh.sh`: index_writer_lock_skips_keyword: no qmd call while another writer holds the lock
- `scripts/luna/test-post-merge-refresh.sh`: index_writer_lock_skips_keyword: skip logged
- `scripts/luna/test-post-merge-refresh.sh`: index_writer_lock_skips_keyword: the watermark holds
- `scripts/luna/test-post-merge-refresh.sh`: index_writer_lock_skips_keyword: the graph half is unaffected
- `scripts/luna/test-post-merge-refresh.sh`: index_writer_lock_skips_keyword: the next tick runs once the lock is free
- `scripts/luna/test-post-merge-refresh.sh`: busy_timeout_and_deadline_passed: the embed budget sits inside the 900 s deadline

Run the tests you touch before you finish. Report what you changed and what you checked.
