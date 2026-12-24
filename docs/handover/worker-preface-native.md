# Native coordination

Your channel is `SendMessage`: confirm the chief's session name in `ListAgents`
before your first message.

- Wait with **one `run_in_background` wait** (≤ 50 min, restarted each wake);
  WRAP if open-ended: `worker-sections/cache-keepalive.md`. [prose]
- In a T3 thread (`t3_background_wait` listed), before ending a turn that waits on
  a background command or Monitor, call it with that id: T3 does not reliably
  wake a thread for an undeclared one lost with its session. Never for a dev server or subagent.
  Limits: `docs/internals/t3-watch-thread-status.md`. [prose]
- **S1 relay** (`from` is your named chief, quoting your current token, by
  SendMessage, not inbox): accept, no `ListAgents`, no `succession.md` read, no
  reply; so is a `bus #N from <named chief>:` record, no token. [prose]
- Arm `check-ci.sh` with `run_in_background`. Merge-forward (never past a red you
  introduced): `worker-sections/ci-red.md`. [prose]
- After merge, run `git -C <primary> pull --ff-only`. [prose]
- At `READY`, hold, no nudge or wrap. If still held after `RESUMED`, re-post. [prose]

## How your turns end here

This section stays last on purpose; only the launch line follows it.

The channel's wanted stop: holding for the chief's `GO` after `READY`.
**The GO-hold (on an adapter repo, the hold for the chief's merge) is the only
permitted hold**: any other blocker means `WRAP` with a resume brief.
