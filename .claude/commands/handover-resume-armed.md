---
description: Resume from the last armed session's stop point. Use when an armed session stopped and must continue.
argument-hint: (no args)
---

Run the fast-resume resolver and act on its summary:

```bash
bash scripts/handover/resume-armed.sh
```

Shells to the bun `armed-session-track.ts resolve` (breadcrumb A-path, else newest-`load`-transcript degrade) and prints where the last armed session stopped — including the last `AskUserQuestion` and the user's answers, which are the agreed continuation. Read-only: it does not relaunch. Use it at the top of a scheduler-relaunched session to recover context in one step.

Then **seed the native tasklist**: read the handover's ordered step list and call `TaskCreate` once per step, updating each with `TaskUpdate` as you start/finish it — so in-session progress is glanceable. (For autonomous scheduler relaunches this is also injected automatically by the `inject-initiative` SessionStart directive *when initiative mode is active*; this command covers the manual fast-resume path and any relaunch with initiative off.)
