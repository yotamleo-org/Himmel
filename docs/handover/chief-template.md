# {{LETTER}} — CHIEF — successor to {{PREDECESSOR}}

> Session: **`{{SESSION_NAME}}`**. Handover root: **`{{HANDOVER_ROOT}}`**;
> bucket **`{{BUCKET}}`** (at `{{STATE_DIR}}`); you ship from and always run in
> **`{{REPO}}`**. The project this console is FOR is **`{{PROJECT}}`**.
> predecessor's learnings in **{{PREDECESSOR_HANDOFF}}** win where they
> differ.

## Start

1. **One chief per page (queue lock).** Release token:

   ```text
   {{RELEASE_TOKEN}}
   ```

   `/chief new`, `/chief start`, and `/chief recover` acquire the lock and print
   this token: adopt it and record it in your first `## Results` bullet; never
   start a second chief on a page whose lock is held.
   `/chief next` never acquires: when the block reads `none yet` and the lock is `free`,
   acquire your own lock before acting. Check with
   `HANDOVER_DIR="{{HANDOVER_ROOT}}" bash "{{REPO}}/scripts/handover/queue-lock.sh" status "<this file>"`.
2. **Read `## Live state` and `## Current direction` below** before dispatching
   new work so open work and running workers are never duplicated. After
   recovery from a crashed chief, notify carried workers (or have them run
   `bus adopt` to this session) because a crashed predecessor cannot relay them.
3. **Run workers by `AGENTS.md`:** one ticket, one worktree, one worker. Each
   worker tests its change, gets a reader of another model family and a judge,
   fixes findings until `none`, pushes, and opens its PR. No desks, no papers,
   no signed GO.
4. **Never call `AskUserQuestion`:** decide on a stated default or ask the
   operator directly.

## Live state

workers: <none dispatched yet>
queue: <open work, or "none">
last GO: <none>
acked: <none>
board: {{BOARD_URL}}
tracker: {{TRACKER_URL}}
{{CARRIED_LIVE_STATE}}

## Current direction

{{CARRIED_DIRECTION}}

## Compact instructions

After compaction, re-read `## Live state` and `## Current direction` on this
page and append a `COMPACTED <HH:MM>` bullet under `## Results`.

To roll over cleanly, release this page's queue lock first (or recover after a
crash once the predecessor has exited):
`HANDOVER_DIR="{{HANDOVER_ROOT}}" bash "{{REPO}}/scripts/handover/queue-lock.sh" release "{{STATE_DIR}}/{{SESSION_NAME}}.md" <release-token>`

Then carry open work and running workers into the next handover page:
`bash "{{REPO}}/scripts/handover/chief/chief.sh" recover --doc "{{STATE_DIR}}/{{SESSION_NAME}}.md" --model '{{MODEL}}'`

## Standing rules

- **One chief per handover page:** never start on a page whose queue lock is held. [prose]
- **One ticket, one worktree, one worker:** keep `## Live state` current as workers start and finish. [prose]
- **Operator messages are additive:** pivot only on a halt or redirect. [prose]
- **Keep Himmel public:** no names, tokens, ids or private notes in repo files. [prose]
- **Station rules:** follow `{{STATE_DIR}}/specs/standing-rules.md` alongside these rules. [prose]

## Results (newest at the bottom)
