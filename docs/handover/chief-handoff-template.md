# {{PREDECESSOR_LETTER}} → {{LETTER}} handoff state

> **This file wins over the {{PREDECESSOR_LETTER}} Results tail**; use that tail
> only where a section here is empty.

**Head:** {{HEAD_LINE}}
**Usage at write:** {{BANK_LINE}}
**Operator:** `<at the station / away / asleep>`.

## How {{LETTER}} starts

Run ACTION ZERO from `{{SUCCESSOR_DOC}}` unchanged; expect at the root sweep
`<the locks the successor should find>`. Kit: `{{KIT}}`. Its `workers:` line holds
the predecessor's workers and tokens; a worker is yours only once it has quoted back.
A relay MAY keep a worker's token (a `{{LETTER}}-<worker>-<hex>` rotation is optional).
Ask `{{PREDECESSOR}}` (minus `.md`) to re-brief each worker from its own socket,
naming you and quoting the worker's token (and your fresh one, if issued).
Arm `chief-wait.sh --succession <your session name>` before you wait (ACTION
ZERO step 9); a quote-back is the worker's `SUCCESSION accepted` bullet. That
session wraps right after its `RELAYED <n> of <m>`: send it no LIVE. The message
names each worker it could not relay; send each the token-chain form yourself.
The tally is informational: on `WAKE succession partial` name each
worker that did not quote back, and why, in a Results bullet.
Then re-arm without `--succession`.

If this note has a `## Start, plan and design in flight` section, read its
pointers at takeover and name them in your first status; open an item only when you act on it.

## Current direction

{{CURRENT_DIRECTION}}

## In flight

> Facts cap at ~1.5k tokens (`over the HANDOFF size budget — run: …` is a
> pointer); rulings are never trimmed.

{{LIVE_STATE}}; never retype a worker's nonce, lock token or pid. A worker not on its
`workers:` line is not alive (confirm with ListAgents).

**Workers** (fleet manifest, last Results marker of each):

{{WORKER_SESSION_LIST}}

**Open PRs:**

{{OPEN_PRS}}

**Held queue:** {{QUEUE_LINE}}
**Last GO:** {{LAST_GO}}

**Open judge subagents** (running when `chief.sh next` ran):

{{JUDGE_CALLS}}

<Per qid: `<qid> — pending | GO | NO-GO` from `verdicts/<qid>/` (no file =
pending); never re-run a written verdict.>

## This shift (last Results bullets)

{{SHIFT_SUMMARY}}

## Rulings and judgement notes — the only part the chief writes

<Standing rulings and notes as "- " bullets, one line each: binding rulings,
each worker's model, brief and debt, the queue's tiers and owned files. Owed
work as numbered items, each naming its owed.jsonl row (the o<N> that owe.sh
add prints) or ending (closed): chief.sh wrap refuses any other numbered item.
One Edit replaces this block.>

## Wrapped this shift

<Closed workers (locks free) and their PRs.>

## Open operator items

<What only the operator can do: a merge, a credential, a dashboard flip.>

<!-- digest-template: everything below renders the -DIGEST.md, never the HANDOFF -->
# {{PREDECESSOR_LETTER}} → {{LETTER}} successor digest

> Read this digest at startup. Budget: `DIGEST_BUDGET_BYTES` (default 8000).

**Head:** {{HEAD_LINE}}
**Usage at write:** {{BANK_LINE}}
**Start:** run ACTION ZERO from `{{SUCCESSOR_DOC}}`; the predecessor `{{PREDECESSOR}}` relays once (relay-on-live) and wraps right after its `RELAYED <n> of <m>`; you send it no LIVE.
**Workers** (a worker is yours only once it has quoted back):

{{WORKER_SESSION_LIST}}

**Open PRs:**

{{OPEN_PRS}}

**Held queue:** {{QUEUE_LINE}}
**Last GO:** {{LAST_GO}}
**Open judge subagents:**

{{JUDGE_CALLS}}

**Rulings:** in `{{SUCCESSOR_DOC}}` `## Current direction` (read the files it names).
**Chain order:** {{CHAIN_ORDER}}

**READ BEFORE YOUR FIRST DISPATCH.** Follow the section pointers below.

Wrapped with open PR (disposition each: relaunch, GO or close):

{{WRAPPED_PRS}}

Owed — for any overflow or unreadable preview below, including a HANDOFF pointer, run `python3 scripts/handover/chief-kit/successor-owed.py "<absolute path to your chief doc>"`. Add `--id o<N>` for a full row. On failure read `{{HANDOFF_REF}}` § Owed.

```text
{{OWED}}
```

Start, plan and design in flight (open an item only when you act on it):

{{INFLIGHT}}

Orphan gate: {{ORPHAN_NOTE}}

The predecessor fills three sections by hand in `{{HANDOFF_REF}}`: `## Rulings and judgement notes`, `## Wrapped this shift`, `## Open operator items`. Read those three before your first dispatch.
**Predecessor doc** `{{PREDECESSOR}}`: open only for the one thing a pointer names.
