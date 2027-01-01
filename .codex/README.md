# `.codex/` — himmel guardrails under Codex

Wires himmel's PreToolUse / PostToolUse / SessionStart / UserPromptSubmit
guardrails so they fire when himmel runs under **Codex** (which implements a
Claude-compatible hook engine). See `docs/internals/harness-compat.md` for the
full compat matrix.

## Files
- **`hooks.json`** — the project hook config (Codex recognises a project
  `.codex/hooks.json` layer). It has one entry per
  moment (before and after a tool call, session start, end of a turn, end of a
  session), and each runs `run-hook.sh --sandbox chain:<moment>` from the top
  folder of the checkout (`sh -c`, so any shell Codex picks can run it; git is
  asked only when the session's folder is not that top folder), because Codex runs a hook command in the folder the
  session started in, which can be a subfolder or a linked worktree (read in
  the codex-cli 0.172.0 source, `hooks/src/engine/command_runner.rs`). When git
  finds no checkout with the launcher (not a checkout, git missing, a
  `safe.directory` refusal, or `GIT_DIR` set in a subfolder), a PreToolUse entry
  blocks the tool call, a PostToolUse entry hands the reason back to the model,
  and a SessionStart, Stop or SessionEnd entry reports a hook failure.
  Kept to the strict schema (only a top-level `hooks` key — Codex's parser uses
  `deny_unknown_fields`, so an extra key like `description`/`_comment` would make
  it skip the hooks).
  Includes `block-docker-privesc.sh`:
  this SECURITY guard ships via the `himmel-ops` plugin `hooks.json` using
  `$CLAUDE_PROJECT_DIR`, which Codex leaves unset for plugin hooks — so it
  silently no-ops under Codex unless mirrored here, where the wrapper
  derives the repo root from its own location.
  Also wires the three advisory **SessionStart** hooks `inject-initiative.sh`,
  `inject-where-are-we.sh`, `inject-doc-freshness.sh` for the same
  root-resolution reason. These are advisory (always exit 0) and emit their
  `<system-reminder>` on stdout, so `codex-hook-adapter.sh` wraps a
  SessionStart/UserPromptSubmit hook's output into the
  `hookSpecificOutput.additionalContext` JSON channel (raw stdout is not a
  reliable Codex context channel). The wrap is gated on the **event**, not the
  exit code (any exit code → additionalContext; these events have no deny path).
  Codex approves an entry by a hash over its command text and time limit, so a
  changed or new entry costs every user a new approval. Adding or removing a
  check, its tools or its time limit does not: it changes only
  `hook-chains.conf`. So the approval covers how the checks start, not which
  checks run; who may change the list is what guards that.
  `scripts/codex/test-codex-hook-chains.sh` pins the text of every entry.
- **`hook-chains.conf`** — the checks, one chain per line:
  `<moment> <seconds> <tools>: <check> <check>`. `<tools>` is a tool pattern as
  in `hooks.json`. All lines of the moment that fit the tool run side by side;
  the checks of one line run in order, and a refusal of any line wins. A check is
  a file in `scripts/hooks`. `run-hook.sh` reads the list for every call; programs
  that need the checks read it through `scripts/codex/hook-chains.mjs`, which
  shows each line as an entry of its own. A missing list, a line or a tool pattern
  that cannot be read, a tool that no line covers and a line that does not finish
  in its seconds each refuse a tool call before it runs; on a lifecycle entry they
  report a hook failure. `timeout` keeps the seconds, or `perl` where that
  is missing (plain macOS); with neither, no check runs and the call is refused. Keep the seconds of every line below
  the limit of its entry. `himmel-doctor` (C148) warns when a file in this folder
  was changed in the checkout and is not the one of main.
- **`run-hook.sh`** — the shell wrapper every entry invokes. Codex injects no
  `CLAUDE_PROJECT_DIR` for project hooks (plugin hooks get
  `CLAUDE_PLUGIN_ROOT`), so the wrapper derives the repo root from its **own**
  location (`.codex/..`) and exports `CLAUDE_PROJECT_DIR` for the guardrail
  scripts. It starts the lines of `hook-chains.conf` that fit `chain:<moment>` and the tool
  (file names, `a.sh+b.sh`, work in place of a chain as well), owns the `--lifecycle` contract, takes `--permission-request` from
  an entry for permission requests (no entry has it today), and delegates to
  `codex-hook-adapter.sh` (below), because Codex blocks a tool call on a JSON
  decision on stdout (`permissionDecision:"deny"`, or the older
  `{"decision":"block"}` the entries' own fallback uses), and codex-cli 0.141.0
  ignored the exit 2 himmel guardrails block with (seen live). The codex-cli
  0.172.0 source blocks a PreToolUse call on exit 2 and lets any code other
  than 0 or 2 through (`hooks/src/events/pre_tool_use.rs:268-291`, a source read,
  not run live); the adapter's JSON deny blocks on both.
- **`codex-hook-adapter.sh`** — the exit-code→JSON-decision bridge. Runs the
  named guardrail with the hook JSON on **stdin** (inherited untouched) and, when
  it exits 2 (block), re-emits the block as Codex's JSON
  `permissionDecision:"deny"` with the guardrail's stderr as the reason, exiting
  0. A refused permission request gets the form of Codex's own schema for it,
  `decision: {behavior: "deny", message}`. Before a tool call or a permission
  request, any exit code other than 0 and 2 is a refusal as well, and its reason
  names the guardrail; `auto-arm-on-cap.sh` and
  `guard-worker-context-handoff.sh` are excepted. An exit 0 lets the call run,
  unless the output holds a JSON deny or, before a tool call or a permission
  request, `{"decision":"block"}`. There an answer on stdout that begins like a
  JSON object (a brace, then a quote) and is not exactly one whole object counts as no verdict; the
  adapter reads it with `node`, so without `node` on `PATH` it counts as none too. A refusal
  that prints nothing gets a fixed
  reason with the guardrail's name; for the two excepted ones an exit 2 counts
  only with a reason. This keeps the guardrails single-sourced: they run
  verbatim under
  Claude Code, which never invokes the adapter.

- **`verify-hooks.js`** — the pin check. The SessionStart entry records the
  session's pins (`record-hook-integrity.sh`); for a session with a record or a
  recorder marker the adapter runs only the members that
  `scripts/hooks/hook-integrity.js` vouches for, with the Claude launcher's
  bypass rules (`HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1`). Codex has no in-session
  git repair, as before for any payload that names a lane. A drifted
  member refuses a tool call and is skipped on a lifecycle event. It needs
  `node` on `PATH`. Codex asks for the changed SessionStart entry to be trusted
  once; until then no pins are recorded.

## Setup modes
- **Sandboxed project hooks (recommended):** use the tracked `.codex/hooks.json`
  as-is. Every entry passes `--sandbox`, which `run-hook.sh` accepts and
  ignores. Codex needs a writable sandbox (`workspace-write` or wider); `read-only` can suppress hook
  side effects.

## codex-cli 0.142.0 note
Once the project hooks are **already trusted** (persisted from a prior
interactive trust, or this checkout's hooks already hashed), plain
`codex exec "<prompt>"` runs **without** `--dangerously-bypass-hook-trust` — the
flag is only the first-run / still-untrusted non-interactive path. (The flag
still exists in 0.142.0; the first-check section above is 0.141.0.)
Skill discovery: Codex reads **project-local `.agents/skills/<name>/SKILL.md`**
from the run cwd — live-verified under 0.142.0 (himmel ships its
driver skills there).
