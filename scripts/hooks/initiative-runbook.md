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
- **prcheck** — steps 3 to 5 of `AGENTS.md`: run the proof and the tests of the touched piece,
  start your reader and your judge, fix what they name.
- **pr** — push and open the pull request with what `AGENTS.md` lists under "What you hand in".
- **ticket** — move the Jira ticket to where it stands now.
- **merge** — `gh pr merge --squash --auto`: GitHub merges when its checks are green. Close the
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
