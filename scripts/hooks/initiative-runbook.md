# Initiative runbook

The text behind the `HIMMEL_INITIATIVE` / `HIMMEL_INITIATIVE_AFK` line at session start
(`scripts/hooks/inject-initiative.sh`). Only the steps on its `Active steps:` line apply.

## First — seed the tasklist

If you were started from a handover, put its ordered steps into your task list before
anything else and keep the list current.

## Steps

At a point where a piece of work is finished and checked, not after every edit:

- **plan** — reserved, does nothing.
- **execute** — a plan exists: carry it out step by step.
- **prcheck** — step 3 of `AGENTS.md`: the small checks, then the proof and the tests of the
  touched piece. Steps 5 and 6 (the reader, then the judge, fix what they name) come after **pr**,
  once GitHub's checks are green.
- **pr** — step 4: push and open the pull request with what `AGENTS.md` lists under "What you hand
  in".
- **ticket** — move the Jira ticket to where it stands now.
- **merge** — step 7, `gh pr merge --squash --auto`: GitHub merges when its checks are green. Close the
  ticket if this change completes it.
- **public** — retired, nothing to run.
- **handover** — write the handover.

## Limits

- Without `merge` on the `Active steps:` line, do not merge.
- A step gives no new rights: the guards that stop deleting data, showing secrets and sending
  private notes out still hold.

## Turning it off

Set the variable to `0` in the shell that starts the session and start it again. Unsetting it
falls back to the entry in the clone's `.env`, which only the operator edits. For single steps
give a list, like `HIMMEL_INITIATIVE=prcheck,pr`.
