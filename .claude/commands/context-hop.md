---
description: Hop to a fresh session, keeping state.
disable-model-invocation: true
argument-hint: '[--message "what to pick up"] [--print] [--dry-run]'
---

Operator-invoked context-hop: writes a snapshot to the handover root and prints the command that picks it up. Nothing is scheduled; you run the command yourself.

Use this when you want to /exit + pick up cleanly without losing state. Nothing of ours asks for a hop at any context fill: a session compacts at its provider's own summary point. `bash scripts/context-fill.sh` prints the current session's window fill if you want to read it.

## Snapshot

Written to `<handover-root>/context-hop-<UTC-timestamp>.md`. Body:

- Operator message (if `--message` passed) — short text describing what the hopped session should pick up.
- Origin context: cwd, git branch + HEAD short, pointer to `<handover-root>/next-session-resume.md` for the persistent next-session plan.
- Cold-start prompt block (used by the spawned claude on relaunch).

The snapshot is **not** a substitute for `next-session-resume.md` — it's a thin point-in-time pin so the hopped session knows what the immediately-prior session was doing. For long-running state, edit `next-session-resume.md` directly before hopping.

## Common invocations

```bash
# Write the snapshot and print the command for a fresh terminal
/context-hop --message "continuing PR #137 review; pick up at the cwd-fix verification step"

# Dry-run — show what would be written + the command, touch nothing
/context-hop --message "..." --dry-run
```

Run:

```bash
bash scripts/handover/hop.sh $ARGUMENTS
```

## Scope

Spike covers the operator-invoked path. Firing the hop is an operator action.

## Prior stop-point (shared resolver)

Before writing the snapshot, surface the immediately-prior armed session's stop-point so the hop carries it forward (same resolver as `/handover-resume-armed`):

```bash
bash scripts/handover/resume-armed.sh || true
```

Paste the one-line "Stopped at question / Agreed answer" into the snapshot's operator-message block when present. Non-fatal if it finds nothing.
