---
description: Hop to a fresh session near context limit.
disable-model-invocation: true
argument-hint: '[--message "what to pick up"] [--delay <minutes>] [--print] [--dry-run] [--force]'
---

Operator-invoked context-hop: writes a snapshot to the handover root then either prints the command to run manually (`--print`) or schedules a relaunch via `arm-resume.sh` (default).

Use this when the current session is approaching ~75–80% of its context window and you want to /exit + pick up cleanly without losing state. **Measure that threshold, do not eyeball it** — `bash scripts/context-fill.sh` prints the current session's window fill, and `--percent` gives the bare integer. Branch on its EXIT STATUS, not on the number alone: a stale or unknown reading prints nothing and exits 3/4, so a bare `[ "$(…)" -ge 75 ]` collapses into a false comparison indistinguishable from "below threshold". Note it reports **context-window fill**, not the `<total_tokens>` spend budget. Sibling of `/handover-arm-resume`:

```bash
if fill=$(bash scripts/context-fill.sh --percent); then
  [ "$fill" -ge 75 ] && echo "hop now: ${fill}% of the context window used"
else
  echo "fill is STALE or UNKNOWN (exit $?) — do not read that as low"
fi
```

- `/handover-arm-resume` is **cron-armed at a chosen future time** (typical usage: arm overnight when you stop work for the night, expecting to pick up tomorrow morning).
- `/context-hop` is **operator-invoked NOW** with a short delay (default 2 minutes) so the relaunch fires just after you /exit the current session. Same dedup safeguard + cd-into-repo contract (inherits from `arm-resume.sh`, PRs #137 + #139).

## Snapshot

Written to `<handover-root>/context-hop-<UTC-timestamp>.md`. Body:

- Operator message (if `--message` passed) — short text describing what the hopped session should pick up.
- Origin context: cwd, git branch + HEAD short, pointer to `<handover-root>/next-session-resume.md` for the persistent next-session plan.
- Cold-start prompt block (used by the spawned claude on relaunch).

The snapshot is **NOT** a substitute for `next-session-resume.md` — it's a thin point-in-time pin so the hopped session knows what the immediately-prior session was doing. For long-running state, edit `next-session-resume.md` directly before hopping.

## Common invocations

```bash
# Default — schedule a relaunch in 2 minutes via arm-resume.sh
/context-hop --message "continuing PR #137 review; pick up at the cwd-fix verification step"

# Schedule sooner (1 min) and replace any existing HIMMEL-Resume-* job
/context-hop --message "..." --delay 1 --force

# Print mode — don't schedule, just write the snapshot + print the
# command to run in a fresh terminal manually
/context-hop --message "..." --print

# Dry-run — show what would be written + the command, touch nothing
/context-hop --message "..." --dry-run
```

Run:

```bash
bash scripts/handover/hop.sh $ARGUMENTS
```

## Scope

Spike covers the operator-invoked path. The DETECT half is no longer blind: a session can read its own context-window fill via `scripts/context-fill.sh`, so a 75/80% auto-trigger is now a mechanical follow-up rather than an unmeasurable one. Firing the hop is still an operator action.

## Prior stop-point (shared resolver)

Before writing the snapshot, surface the immediately-prior armed session's stop-point so the hop carries it forward (same resolver as `/handover-resume-armed`):

```bash
bash scripts/handover/resume-armed.sh || true
```

Paste the one-line "Stopped at question / Agreed answer" into the snapshot's operator-message block when present. Non-fatal if it finds nothing.
