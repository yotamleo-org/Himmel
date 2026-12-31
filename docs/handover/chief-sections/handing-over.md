# Chief section — handing over

Read on demand from the chief doc's `## On demand`, once the hand-over threshold is crossed (the doc's `/chief next` line carries this chief's own document, bucket, prefix and model). Moved verbatim from the template.

## Handing over

1. The `/chief next --arm --doc "<your doc>" --bucket <bucket> --prefix <prefix> --model '<model>'` line in the doc
   writes the successor stub and this chief's `-HANDOFF.md` skeleton and launches
   the successor. **Name your own document, bucket, prefix and model** (continue on
   your own model).
   **Every local branch with unshipped work needs an owner who runs.** `next` writes the branches
   without one into the HANDOFF and the successor's doc, as its first task, and every name into
   `<doc>-BRANCHES.tsv`. The operator's `register` (step 4; not for a `--nwo` that is another
   repository) prints the same section; `pass-on` only names the command that prints it. The list never refuses a hand-over. Three files in the handover root, read by both:
   - `branch-owners.tsv`: `branch<TAB>owner`, and a date after another tab if you like. A line holds at any commit.
   - `branch-teams.tsv`: `owner<TAB>thread id`. An owner runs while one of its threads is in the T3 thread list and not settled.
   - `branch-owners-proposed.tsv`: `branch<TAB>owner`, a proposal for a branch without an owner.

   A branch whose row in the state database names a running thread (the thread that made its work tree) needs no line
   in these files.

   The station pulse makes the list once a day. When it is missing or over 26 hours old, the section says so and
   a new one is started. A source that could not be read is named with its last good reading and the command that
   reads it again; the last good list stays. By hand (about 3 minutes):
   `python3 scripts/handover/chief-kit/branch-owners.py collect --repo <checkout>`, then `report` with the same `--repo`.
2. `next` seeds `## Live state` into the successor doc. Fill the HANDOFF by hand:
   head, rulings made today, what wrapped. **The HANDOFF wins over this file's
   Results tail.** The waiter mutes while you hand over: `chief-sections/waiter.md`.
3. The successor starts itself once no `` `<...>` `` is left in the HANDOFF, or
   in 5 min; a `touch` of the `armed:` signal path only starts it sooner.
4. **Re-brief every live worker before you release, never by hand.**
   `ListAgents` finds the successor; `WAKE relay-on-live` (set by `next` unless
   `--no-relay-on-live`) is the waiter's batch, else run
   `relay-batch.sh <this doc> --successor <it>` once: a bus record relays each native
   worker, an inbox relay plus a bus notice each claudex one. A failed or absent
   record prints `SENDMESSAGE` (successor, worker's token) for a Live-state
   worker, `NOT-IN-LIVE-STATE` for one not in it: relay each **yourself**.
   `FAILED-INBOX` and `UNRESOLVED` too; on `relay-failed`, any undelivered.
   Quote only the token its row prints. Never re-run it (it resends). It carries
   no fresh token: native and claudex workers are not rotated; `--fresh` hands one. Then send the successor
   `RELAYED <n> of <m>` naming any still unrelayed: your last relay (the
   successor sends those the token-chain form; this list beats the block's
   `AFTER RELAYED` line).
   **Keep the registration with the office** (`chief-sections/merge-go.md`). First
   way: go on in your own thread with a fresh memory; the entry stays valid and
   nothing is registered. Where that does not do (another provider or profile, a
   thread grown too large), pass it on once your successor's thread has started:
   `bash scripts/handover/chief-kit/chief-target.sh pass-on --chief <new id> --thread <threadId> --doc <successor doc> --from <your own chief id>`.
   It works for a successor you launched as a T3 thread and for one the operator
   opened in T3 (step 1's `next --arm` starts a terminal session instead). It also
   sets the thread the line wakes and moves the Telegram names, as `register
   --primary --mode t3` does for this checkout's repository; a warning names the
   command for a step that failed. Moving to a second thread of your own is a
   changeover too: pass on to it, or the list names the old thread and the next
   successor is refused. Way back, and for a chief that ended without passing on:
   the operator's `register`.
5. **Wrap at once**, then stop: **one** command (writes `WRAPPED`, releases the lock):
   `bash scripts/handover/chief/chief.sh wrap "<your doc>" <release-token> '<one line>'`.
   Exit 4 means a subagent of yours runs: persist its verdict with
   `write-verdict.sh` once it returns, then re-run. A worker's later bus record goes to your successor once it is live.
