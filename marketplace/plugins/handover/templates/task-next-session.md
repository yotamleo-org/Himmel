---
template_version: 3
resume_cwd: <repo-root>
---
# Next Session — Task #N <Name>

**Last updated:** YYYY-MM-DD

## Chief Rulings

A claudex worker (`scripts/claude-codex`) has no `ListAgents`/`SendMessage` reach
— its rulings arrive via the inbox hook instead
(`scripts/hooks/claudex-inbox-hook.sh`, fed by `inbox-send.sh`), delivered as
`additionalContext` on the next tool result, no operator paste. A native worker
gets rulings the normal way, via a direct `SendMessage`. Either way, this
doc's own **## Chief Rulings** section (appended below as rulings land) is
the record — check it, don't wait on it.

report at MILESTONES only (LIVE, FINDING, RESOLVED, READY, BLOCKED, HALTED, WRAPPED); no progress chatter; acks to a rotation are one line.

## Session Size

Nothing hands over, compacts or restarts a session for its context fill: it
compacts at its provider's own summary point. A reminder only, which refuses
nothing:

```bash
bash scripts/context-fill.sh --warn-at 45
```

When it warns, write your state into this doc and carry on.

## Progress

- Done: ...
- Remaining: ...

## Resume Point

[Exact next step — one sentence]

## Cold-Start Prompt

Paste into new Claude Code session to resume:

---
Continue task #N <name> (epic #M <epic-name>) in repo <repo-name>.

Load context:
- <state-root>/epics/#M-<epic-slug>/context.md
- <state-root>/epics/#M-<epic-slug>/tasks/#N-<slug>/brief.md

Load latest session: <state-root>/epics/#M-<epic-slug>/tasks/#N-<slug>/next-session-<latest>.md

[Any extra critical context here]
---

## Operator-Gated Wrap

If your only remaining dependency is an operator action, **wrap at once** — do
not idle-wait. Append a RESUME BRIEF to this file (worktree, branch, base SHA,
dirty paths, the verbatim operator block, the ordered remaining steps), release
the queue lock, message the chief `OPERATOR-GATED, wrapped, safe to close`,
and end the turn. **Never idle-wait for the operator** — an idle worker holds the
queue lock, burns its prompt cache and emits no signal, so it is
indistinguishable from a crashed one. The chief resumes it from that brief
(`bash scripts/handover/worker-resume-brief.sh <this file>` regenerates the
skeleton from git) instead of waking a cold session to ask.

"End the turn" means the session actually **ends** — the harness exits. A
message announcing that you are closing is not closing: a worker that says
"safe to close" and stays resident holds its RAM, keeps its queue lock, and
still reads as live in `ListAgents`. If you cannot end your own session,
say exactly that in your final message so the chief can list you for the
operator instead of assuming you are gone.

## Lessons

For each lesson ask: **which check or guardrail would have caught this, and does it exist?** Write the answer on the lesson as `check: <name>` or `check: none`.

## Overnight Mode Trigger

If the user prompt includes the phrase **"overnight mode"** alongside this file path, run the full autonomous pipeline end-to-end without pausing for confirmation between phases.

Standing instructions for the autonomous run: apply `docs/handover/afk-mode.md` § Launch preamble — the single copy of the launch-preamble text. Do not inline it here.

See [`docs/handover/afk-mode.md`](../../../../docs/handover/afk-mode.md) for the 11-phase pipeline, budget, block criteria, and lessons learned from the proof-of-concept run.
