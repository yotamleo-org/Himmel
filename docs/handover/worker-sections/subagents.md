# Worker preface section — SUBAGENTS

Read on demand: `worker-preface.md` names this file when your brief tells you to spawn a helper.

## Spawning a helper: the `Agent` call shape

`guard-subagent-model.sh` denies an `Agent` call that names no `model`: it would
inherit your session's model and bill the scarcer tier. Name the model on **every**
call, including a named agent such as `edit-runner`; add `effort` where the tool offers it.

```json
{"description": "Implement chunk 2", "subagent_type": "general-purpose", "model": "sonnet", "effort": "medium", "prompt": "ROUTE: implement\nRETASK CHANNEL: ...\n<the brief>"}
```

- **First prompt line `ROUTE: <kind>`.** `node scripts/lanes/route.mjs routes` lists each kind's
  model and effort (`implement` and `research` run on `sonnet` at medium, `review` on `sonnet`
  at high). A call off its kind's route is denied and the deny names the right model and effort.
- **Off-route on purpose:** add a line `REASON: <why>` to the prompt. A reason never lifts a budget
  or egress block.
- **`subagent_type: "fork"`** inherits your model and needs no `model`; it takes no `ROUTE:` line.
- **A model that is not Claude's** cannot run in process; ask your chief for a T3 thread.
- **Every dispatch carries a RETASK block** with a fresh nonce
  (`docs/internals/retask-channel.md`); `guard-retask-channel.sh` prints a ready one when it denies.
- A denied call is not retried unchanged: fix the field the deny names. Never set
  `SUBAGENT_MODEL_OK` or `ROUTE_GUARD_OK`; they are the operator's.
