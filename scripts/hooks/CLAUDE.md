# scripts/hooks — Claude Code hook scripts

Loads only when working in this subtree. The hook *inventory* (which hooks
fire when) and guardrail matrix live in the reference doc below; this file
is how to safely edit a hook.

## Editing conventions
- Most hooks have a paired smoke test `test-<name>.sh` (the suite is the
  spec). **Update it when you change such a hook; add one for new hooks.**
- **bash 3.2-compatible by default** (macOS ships 3.2). Avoid bash 4 features
  (`mapfile` — use a `while IFS= read -r` loop; associative arrays). All hooks
  here are 3.2-safe.
- **Never rely on `if ! . lib` / `. lib || …` to catch a MISSING lib under
  `set -e`**: bash 3.2 exits the shell (rc=1) on a failed `.` regardless of the
  guard, so a fail-closed hook silently fails open. Test readability first:
  `if ! { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then`.
- Hooks fail-closed; preserve that. A guard blocks with exit 2 or a JSON
  deny. Exit 1 is logged and lets the call run, except from a `--chain`
  member in `MUST_RUN_CHAIN_MEMBERS`, which the runner denies. What blocks
  (PreToolUse rows run 2026-11-29 on Claude Code 2.1.332 and on the Codex
  adapter's fixtures; `test-chain-exit-contract.sh` pins the exit 1 row):

  | event | harness | blocks | does not block |
  |---|---|---|---|
  | PreToolUse | Claude Code, a lone hook or any other `--chain` member | exit 2; a JSON deny on exit 0 | exit 1 or any other code: logged, the call runs |
  | PreToolUse | Claude Code, a `--chain` member in `MUST_RUN_CHAIN_MEMBERS` | exit 2, a JSON deny, and any other exit, signal or timeout (the runner denies) | nothing |
  | PreToolUse | Codex, through `.codex/codex-hook-adapter.sh` | exit 2 or a JSON deny, re-emitted as Codex's deny JSON | exit 1 or any other code: the adapter exits 0, the call runs |
  | UserPromptSubmit, Stop, SubagentStop | Claude Code | exit 2 (Stop and SubagentStop keep running) | any other code |
  | PostToolUse, SessionStart | Claude Code and Codex | nothing: exit 2 only hands stderr back | every code |
  | UserPromptSubmit, Stop, SessionEnd | Codex, through the adapter | nothing: the adapter exits 0 | every code |

  Exception: `auto-arm-on-cap.sh` is a WATCHDOG, deliberately fail-open
  (it must never block tool calls on its own bugs) — do not "fix" it
  back to fail-closed; see its header for the exit-semantics contract.
  Exception: `record-subagent-state.sh` is fail-open too: it always exits 0,
  because an exit 2 on SubagentStop or Stop would keep a child or the session
  running; `live-subagents.sh` keeps a missing or partial record safe instead.

## Adding a NEW hook (the non-obvious part)

**A misfiled hook is not inert — it INSTALLS.** A script listed in a wirer's
inventory with zero corresponding target entries is not "legitimately
missing": `installMissingEntries` adds the missing entry on the
next real wirer run. Filing a plugin-delivered hook into the wrong inventory
does not sit there doing nothing — it gets wired into BOTH targets, and the
hook then runs TWICE per session.

There are **TWO wirers**, with two separate, disjoint inventories. Pick the
one that matches how the hook is delivered — never assume there is only one:

| wirer | inventory | target | entries (2026-09-25) |
|---|---|---|---|
| `scripts/hooks/wire-hook-bash.mjs` | `EXPECTED_SCRIPT_ORDER` | `.claude/settings.json` | 46 |
| `scripts/hooks/wire-plugin-hook-bash.mjs` | `EXPECTED_HOOKS` (frozen; length-checked against `EXPECTED_COUNTS`) | `marketplace/plugins/himmel-ops/hooks/hooks.json` | 23 |

A `scripts/hooks/*.sh` file may also belong to **neither** inventory — a
support library sourced by a hook rather than dispatched as one (e.g.
`hook-integrity-lock.sh`). Neither wirer globs `scripts/hooks/`; both
inventories are hand-maintained, so don't "fix" an unlisted support script by
adding it to either list.

`.claude/settings.json` is **not** the source of truth for the PROJECT lane.
Hand-wiring it produces a hook that either never dispatches or breaks
`wire-hook-bash.test.mjs`. For a PROJECT-lane hook, three places must agree:

1. `scripts/hooks/<name>.sh` — the script.
2. `EXPECTED_SCRIPT_ORDER` in `wire-hook-bash.mjs` — the **frozen ordered
   inventory**, flattened over `--chain` entries, so a guardrail wired for
   several disjoint matchers is listed **once per chain it appears in**.
   A `scripts/hooks/*.sh` invocation under an owned event
   (`PreToolUse`/`PostToolUse`/`SessionStart`) that is *not* listed is an
   **impostor** and refused — deliberately: it is a command the
   wirer would otherwise route and execute.
3. `.claude/settings.json` — in the **same relative order** as the inventory.

For a PLUGIN-lane hook (delivered via `marketplace/plugins/himmel-ops`), the
equivalent three places are the script, `EXPECTED_HOOKS` in
`wire-plugin-hook-bash.mjs`, and `marketplace/plugins/himmel-ops/hooks/hooks.json`
— **not** `EXPECTED_SCRIPT_ORDER`. Filing it there is exactly the misfile this
section opens with.

Edit all three **in your own worktree** — the copy there is yours to change and
rides your PR. The LIVE copies (the primary checkout's `.claude/settings.json`
and the user-scope `~/.claude/settings.json`) stay guarded by
`block-edit-live-settings.sh`, since a change there takes effect unreviewed.

**A committed hook script is not the artifact; a registered, dispatching hook
is.** Confirm with `node scripts/hooks/wire-hook-bash.mjs --check`.

**Never assert a hardcoded hook COUNT in a test** — derive it from
`EXPECTED_SCRIPT_ORDER.length` (exported). Per-event counts are deliberately not
frozen because a second sanctioned writer (the trust ledger) adds entries. A
hardcoded count is a wall the next capability that adds a hook has to climb.

## Merging a hook addition — the silent-duplicate trap
A frozen ordered list is a **merge hazard**. Two branches that each add an entry
merge *textually clean, with no conflict markers*, and leave the entry
**duplicated**. This happened in both `wire-hook-bash.mjs` and
`.claude/settings.json` when two hook PRs landed in parallel.

**A clean auto-merge is not evidence of correctness here — check for duplicates
explicitly** after any merge that touches the inventory or settings.

Related: from inside a branch cut before a sibling hook PR merged, that PR's
hook looks exactly like un-inventoried drift. **Before concluding the repo is
broken, check whether your branch is behind main.** The wire suite only runs
when `scripts/hooks/**` changes, so a genuine inventory problem also surfaces on
whichever branch next touches this subtree — not necessarily the one that caused
it. Read the assertion before assuming it is yours.

The same hazard shape hits `scripts/himmel-doctor.sh`'s `check_cNN()` namespace:
two branches independently add a `check_cNN()` and pick the same next-free ID
(C32 collided twice in one afternoon), and a diff layout that
merges textually clean leaves one definition silently shadowing the other. It
has its own pre-commit gate (`check-doctor-check-ids.sh`) rather than relying
on this note alone — see that script's header for the two invariants it pins.

## Making a hook actually change behaviour
- **Deny + name the exact replacement.** A hook that only emits
  `additionalContext` is prose wearing a hook costume — `additionalContext` does
  **not** produce compliance. What works is refusing the call and printing the
  copy-pasteable command to run instead (`block-graphify-egress.sh`,
  `block-jira-compound-write.sh`, `block-destructive-commands.sh`).
- **Never silently rewrite the command.** Deny + name keeps an audit trail of
  what actually ran; a rewrite hides it.
- **Give every deny a documented single-run bypass** and name it in the message.

## Fail-open vs fail-closed — decide by failure DIRECTION
Default is fail-closed, but the right answer follows from what a false positive
costs:
- **Security fences** (secrets, destructive commands, egress) fail **closed**.
- **Watchdogs** fail **open** — must never block a tool call on their own bug.
- **Workflow nudges** fail **open** on their own infrastructure errors (missing
  `jq`, unparseable JSON). Failing closed there denies every call the hook could
  not parse, and an over-matching nudge becomes the next thing everyone
  bypasses. `require-quiet-run.sh` is this shape.

Scope tightly; for anything that is not a security fence, prefer a false
negative to a false positive.

## Bypass model (don't redesign)
PreToolUse bypass is a session env var set in the **launching shell**
(e.g. `EDIT_ON_MAIN_OK=1 claude`); a per-call prefix does NOT reach the
hook process.

## End-side hooks: enqueue, don't fan out
A `Stop`/`SessionEnd` hook must not spawn its own detached tree — that is the
unbounded fan-out that leaks kernel pool. Route it through
the bounded queue instead: wrap the wired command in
`stop-queue.mjs enqueue --key <name> -- <command>`, or, if the hook already
full-body-detaches itself, swap that one `detach_run` for `detach_queued <key>`.
Never enqueue a command whose ARGUMENTS carry a credential — an entry is a file.
Inspect with `node scripts/hooks/stop-queue.mjs status`, drain by hand with
`… work`. Layout + secrets model:
[`docs/internals/enforcement.md`](../../docs/internals/enforcement.md).
One named exception: `record-subagent-state.sh`'s `Stop` entry runs
synchronously, never through the queue, because its sweep line must land in
`~/.himmel/state/subagent-state/<session-id>.jsonl` before the next turn's
`open` lines, or it could close a child that is still running.

## Reference
- Hook + guardrail detail:
  [`docs/internals/enforcement.md`](../../docs/internals/enforcement.md).
