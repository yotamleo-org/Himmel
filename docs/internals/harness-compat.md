# Harness compatibility — running himmel under Codex (and beyond)

> **Platform tier:** Windows is dropped and its PowerShell twins are
> removed. Linux is **Supported** and macOS is **Beta**, see the
> [README support matrix](../../README.md#support-matrix). New scripts
> target bash (still bash 3.2-safe, for macOS). Windows
> content below is kept as history.

himmel is built end-to-end around **Claude Code's** contract: PreToolUse
guardrail hooks, a plugin/marketplace system, skills, slash commands, and
`CLAUDE.md` as the always-loaded rule file. This doc records what carries over
to **other coding harnesses** — Codex first — so an operator can decide what to
*port*, what to *guard*, and what to *accept as Claude-only*.

> **Setting up himmel under Codex?** The operational step-by-step (prereqs,
> AGENTS.md, `config.toml`, hook trust, `.agents/skills`, and a guard-blocks
> verification) lives in [`docs/setup/codex.md`](../setup/codex.md). This doc is
> the *why*; that one is the *how*.

> **Per-lane parity?** The living lane-parity index (invariant guard set + lane x dimension table, the successor to this doc's Codex-centric frame) is in [`lane-parity.md`](lane-parity.md).

> **Status:** the **Codex** column was validated against the openai/codex
> source, context7 `/openai/codex` and the official docs. The **Grok Build /
> Copilot** columns come from the official docs and superpowers' shipped
> cross-harness manifests; a few cells with no authoritative source are marked
> *unverified* inline.
>
> **Cursor became Grok Build.** The station runs the same app renamed (its
> `product.json` keeps the old internal name, it installs to
> `/usr/share/cursor/` and it keeps `~/.cursor`). The Grok Build column and
> deep-dive below carry an earlier audit of that app, not re-run.

## Frame matrix

- Codex and trusted Grok share the root `AGENTS.md`. Trusted Grok also loads
  `CLAUDE.md` through Claude compatibility. Codex uses `~/.codex/AGENTS.md`
  for personal rules. Grok supports `~/.grok/AGENTS.md`.
- Antigravity loads `AGENTS.md` plus the short root `GEMINI.md`. In standalone
  Gemini CLI, the latter directs the agent to read the shared rules if they
  were absent at startup. With `--scope user --with-user-rules` adopters receive one managed user block in
  `~/.gemini/GEMINI.md`.

Tiers: Claude Code is the primary harness and Codex is supported through hooks
plus `AGENTS.md` (the README support matrix names only those two).
Antigravity (T3 Code), Grok Build and Copilot CLI are experimental: operator-run
with no support promise, and Copilot CLI is soft-deferred (see below). A cell
for them records what the harness does, not a tier.

| Surface | Claude Code | Codex | Antigravity (T3 Code) | Grok Build | Copilot CLI |
|---|---|---|---|---|---|
| **PreToolUse guardrail hooks** | native | ✅ Claude-compatible engine (`ClaudeHooksEngine`); same stdin schema, but blocks via JSON `permissionDecision:"deny"` **not exit 2** — himmel bridges via `.codex/run-hook.sh`→`codex-hook-adapter.sh` | ✅ `.agents/hooks.json` (single named spec, camelCase protojson stdin); **fails CLOSED** on error/timeout/`{}`; clean pass = empty stdout + exit 0, deny = `{"decision":"deny","reason":"..."}` + exit 0 — bridged via `scripts/hooks/antigravity-hook-adapter.sh` (primary-resolved, `*_OK` stripped) | ✅ `.cursor/hooks.json`; events **camelCase** (`preToolUse`, `beforeShellExecution`); **fails OPEN** unless `failClosed:true` | ✅ `.github/hooks/*.json`; camel/Pascal; **fails CLOSED**; ⚠️ headless `-p` disables repo hooks unless `GITHUB_COPILOT_PROMPT_MODE_REPO_HOOKS=true` |
| **pre-commit / pre-push git gates** | ✅ | ✅ harness-independent (git runs them) | ✅ harness-independent (git runs them) | ✅ | ✅ |
| **Plugins / marketplace** | native | ✅ marketplaces + `@himmel` plugins load (`config.toml`) | ⚠️ `.agents/` workspace customizations (no Claude marketplace) | ✅ marketplace exists (`.cursor-plugin/plugin.json`) — *corrects "no marketplace"* | ✅ `marketplace.json` registries (`copilot plugin marketplace add`) |
| **Skills** | native | ✅ native skill loading | ✅ `.agents/skills/*/SKILL.md` + `.agents/skills.json` (`exclude` supported; the agents-skills table in `docs/internals/harness-compat.md` §4 lists what is excluded, `pr-check` included) | ✅ `SKILL.md`; reads `.cursor/skills` **+ `.claude/skills` + `.codex/skills`** | ✅ `SKILL.md`; reads `.github/skills` **+ `.claude/skills`** |
| **Slash commands** | `.claude/commands/` | ⚠️ own slash surface; `.claude/commands/` don't auto-load | ⚠️ skills/prompts only | ✅ `.cursor/commands/*.md` | ⚠️ via plugins/skills/agents (`/name`); dedicated file unverified |
| **Instruction file** | `CLAUDE.md` (always loaded) | ⚠️ **`AGENTS.md` only** | **`AGENTS.md`** + `.agents/rules/*.md` (YAML `trigger: always_on` required) | `.cursor/rules/*.mdc` + **`AGENTS.md`** | **`AGENTS.md`** (also reads `CLAUDE.md`) |
| **Subagents** | `.claude/agents/*.md` | ⚠️ `.codex/agents/*.toml` | ✅ `invoke_subagent` (hooks fire inside children; `swarm`/`run_workflow`/`schedule` denied) | ✅ `.cursor/agents/*.md` (reads **`.claude/agents`**) | ✅ `*.agent.md` (`.github/agents/`) |
| **Interactive questions (`AskUserQuestion`)** | native tool | ❌ no equivalent question-tool → **degrades to a conversational prose question** | ✅ native `ask_question` tool | ❌ same | ❌ same |

> **Status (2026-06-21):** Cursor / Copilot columns are now
> audited (web + official docs). Several earlier hints were **stale** and are
> corrected above: Cursor **does** have a marketplace; both have blocking
> hooks, `SKILL.md` skills, subagents, and custom commands; `CURSOR_PLUGIN_ROOT`
> and `COPILOT_CLI` env vars are **unverified / non-existent** in current docs.

**Headline.** Two facts dominate the port decisions:
1. **The rule file is nearly free.** **Codex, Copilot CLI, and Grok Build read
   `AGENTS.md`**, which is maintained directly in the repository.
2. **Skills + subagents are near drop-in; hooks are not.** Grok Build and Copilot
   read `.claude/skills` and `.claude/agents` directly, so himmel's skills +
   subagents largely carry. But each harness's **hook schema differs** —
   event-name casing (camel vs Pascal), fail posture (Grok Build fails OPEN, Copilot
   fails CLOSED), and payload transport (Grok Build env vars incl. a `CLAUDE_PROJECT_DIR`
   alias; Copilot stdin JSON). himmel's guardrail *scripts* are reusable
   but the *wiring* is per-harness. As under Codex, the **git gates survive on
   every harness** — the safety net.

**Prioritization (operator, 2026-06-21).** **Codex is primary** (operator has
Codex-primary users; free OAuth usage via hermes). **Grok Build** is a reasonable
second (rule file already covered by AGENTS.md; skills/agents near drop-in).
**Copilot is soft-deferred** — no free usage tier, so the cost of
porting + running guardrails there is not yet justified; file the subtasks but
leave them low-priority until there's demand.

## Turn-0 load (probed 2026-12-01)

A scratch repo held one canary string per candidate file. Claude Code, Grok and
Antigravity were asked to repeat the canaries they already held; for Codex the
model-visible prompt input was searched instead. The machine-readable form is
[`policy/load-map.json`](../../policy/load-map.json). Paths are relative to the
launch directory unless they start with `~`. The user-level files held no canary
and rest on the harness naming the file, except Claude's project `MEMORY.md` and the
two rules files of the T3-shaped Antigravity home, which did. A `sub/` instruction file was not
loaded by any harness.

Per harness (files loaded, files not loaded, whether a SessionStart hook can return context, probe id and version): `harnesses` and `rows` in [`policy/load-map.json`](../../policy/load-map.json).

## T3 harness configuration paths

A T3 profile decides what a thread loads. The [path registry](../../scripts/t3/harness-homes.json) lists each harness's home, skills paths and MCP config paths.

## Hook-chain smoke demo — run after any hook/runner change

`scripts/codex/hook-smoke-demo.sh` is the end-to-end proof that
the *project* hook chain still fires clean in **both** harnesses. Run it after
any change to `.codex/hooks.json`, `.codex/run-hook.sh`, the adapter,
`.claude/settings.json` hook entries, `scripts/hooks/run-hook-with-bash.js`, or
any hook script — those are all ways to break a session's hooks **silently**, in
the fail-open direction where nothing in the transcript says so.

```bash
bash scripts/codex/hook-smoke-demo.sh                       # smoke main
bash scripts/codex/hook-smoke-demo.sh --from <worktree>     # smoke a branch BEFORE it merges
bash scripts/codex/hook-smoke-demo.sh --codex-only --keep   # one harness, keep the demo dir
```

`--from` runs hook code from that checkout, unsandboxed, with your permissions,
and a hook can write anywhere you can. The demo removes the checkout's
`.codex/config.toml` from the clone, so its own Codex settings do not load. Name
only a checkout you would open yourself.

It clones the checkout under test into a throwaway dir under the scratch root
and makes its own edits only there. That clone is not a sandbox: a hook can write
to any path you can write to. It runs three checks:

| check | what it proves |
|---|---|
| `codex-exec` | a real `codex exec` turn (a shell call plus a file read) exits 0, proves both tool calls, and emits no hook-failure banner in stdout/stderr or the session rollout. A project hook must also have fired: the runner adds a witness line, stamped with a per-run token, to the clone's `.codex/run-hook.sh`, and that line is the positive control. No witness, only another run's witness, or one naming no hook of `.codex/hooks.json` is a FAIL saying which |
| `claude-print` | the same turn under `claude -p --model haiku` (gated on the subscription usage budget via `usage-preflight.sh`; skips on `SKIPPED-BANK`/`BANK-STALE`) |
| `claude-replay` | every `run-hook-with-bash.js` PreToolUse entry in `.claude/settings.json` is fed a canned benign payload and must exit **0** |

`claude-replay` covers PreToolUse only — that is where the guardrails
live, and it is the one event whose payload can be synthesised without side
effects (a Stop/SessionEnd replay would drive `speak-reply` and the wiki writer
against a fabricated session). The other Claude events are still exercised:
`claude-print` is a real session, so SessionStart, PostToolUse, Stop and
SessionEnd all fire there and any banner is caught by the same scan.

**Tool calls are proven, not assumed.** A turn with no tool calls fires no
PreToolUse hooks, so "no banner" would be true of a run that tested nothing.
The runner plants two per-run secrets the agent can only produce by calling
tools — the clone's short HEAD (a shell call) and a random `SMOKE-TOKEN` written
only into `DEMO-PROJECT.md` (a file read) — and requires both in the reply. The
check does not care *which* tool did the read: Codex has no `Read` tool at all
(see the Codex deep-dive below), and either route fires the PreToolUse chain,
which is what is under test.

Exit 0 = all ran checks clean, 1 = a check failed, 2 = nothing ran, `claude-print`
ran without `claude-replay` (both vacuous-pass guards), or a usage or setup error.
`scripts/codex/test-hook-smoke-demo.sh` pins the runner's own contract with
stubbed `claude`/`codex`/`pwsh` — it never spends a token.

Three non-obvious things the runner depends on, in both directions:

<!-- mem:be914dcc9d8c -->
- **Codex hook trust is keyed to the absolute `hooks.json` path**
  (`~/.codex/config.toml` → `[hooks.state.'<abs path>:<event>:<i>:<j>']`), so a
  fresh clone at a fresh path is untrusted and its hooks would silently **not
  run** — a vacuous pass. That is why the codex check passes
  `--dangerously-bypass-hook-trust`: the hook source is one the runner just
  cloned itself from the checkout under test. Folder trust is separate: Codex
  lists no project hooks for an untrusted folder, so the runner also passes
  `-c projects={"<clone>"={trust_level="trusted"}}` on that one command line and
  saves nothing.
- **The Claude check's untrusted workspace is a feature.** Claude prints
  `Ignoring N permissions.allow entries … not been trusted` and runs with no
  allow-list, so the only thing left that can approve the `git log` call is
  `auto-approve-safe-bash` — a `DONE` reply *is* proof the PreToolUse chain
  fired. Do not "fix" the trust warning.
- **A deliberate guardrail block counts as a failure here.** The prompt is
  read-only and benign; a guardrail firing on it is itself a break.
- **`--from` smokes the COMMITTED state.** `git clone` takes the worktree's
  HEAD, so uncommitted hook edits are invisible to it — commit first, then
  smoke.
- **`--from` is a trust boundary.** Running the hook chain *is* the job, so
  every check executes the target checkout's hook commands unsandboxed on this
  host. The demo makes its own edits only in the disposable clone; it is not a
  sandbox, and a hook can write to any path you can write to. Point `--from` only
  at a branch you would open interactively. Two things the branch is deliberately *not* trusted with: the
  prompt names the runner-authored `DEMO-PROJECT.md` rather than a tracked file,
  and `AGENTS.md` / `CLAUDE.md` are stripped from the clone (both harnesses
  auto-load them, and they have nothing to do with the hook chain). The clone
  itself is `--no-hardlinks`, so nothing running in the demo can reach the real
  object store.

Side effects are held off two ways. The feature flags are documented opt-outs
only — `HIMMEL_INITIATIVE=` (empty), `HIMMEL_JIRA_NUDGE=0`,
`CLAUDE_END_SESSION_WIKI=0`, `AUTO_ARM_DISABLE=1`. On top of that the runner
blanks every ambient credential a hook could reach out with, by prefix/suffix
rule rather than a list (`TELEGRAM_*`, `JIRA_*`, `ATLASSIAN_*`, `OBSIDIAN_*`,
`*_API_KEY`, `*_API_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`) — `CLAUDE_*`/`ANTHROPIC_*`
excluded, since that family is `native-auth-pin.sh`'s job and blanking it would
break the lane the Claude check needs. `.env` and `scripts/jira/dist/` are
untracked, so the clone itself carries no credentials and no Jira CLI either.

## Codex deep-dive

### 1. Hooks — Claude-compatible; block-decision fixed

Codex implements a hook engine literally named `ClaudeHooksEngine`. The
PreToolUse contract mirrors Claude Code's:

- **stdin** (`pre-tool-use.command.input.schema.json`): `tool_name`,
  `tool_input`, `cwd`, `hook_event_name:"PreToolUse"`, `permission_mode`,
  `session_id`, `tool_use_id`, `transcript_path`.
- **output** (strict `deny_unknown_fields`): `decision:approve|block`,
  `hookSpecificOutput.permissionDecision:allow|deny|ask`,
  `permissionDecisionReason`, `updatedInput`, `additionalContext`.
- **events (11, codex-cli 0.149):** PreToolUse, PermissionRequest, PostToolUse,
  PreCompact, PostCompact, SessionStart, **SessionEnd** (added after the
  original 10; input-only, default timeout **1s, capped 3s**), UserPromptSubmit,
  SubagentStart, SubagentStop, Stop. No Notification / PostToolUseFailure.
  Unknown event keys in a `hooks.json` are ignored, not fatal (probed
  2026-08-21). Default command-hook timeout is **600s** for every event except
  SessionEnd — a hung hook without an explicit `timeout` stalls a turn 10 min.
- **config layers:** user / project / session / managed. A project
  `.codex/hooks.json` IS a recognized layer (admins can restrict to managed-only
  via `allow_managed_hooks_only` in `requirements.toml`). Each hook is
  trust-hashed in `config.toml` `[hooks.state]`.
- **env vars:** Codex injects `CLAUDE_PLUGIN_ROOT` **and** `PLUGIN_ROOT` for
  **plugin** hooks ("for OOTB compat with existing plugins"). It does **not**
  inject a project-dir var for project hooks — `cwd` arrives via stdin JSON.
- **execution:** Codex falls back to `$SHELL -lc` (Unix) when no shell is configured; on Windows (dropped) every hook was observed running as `pwsh -Command`, so see the
  Windows-runner subsection below for the two traps that follow. A hook entry may
  carry `commandWindows` (alias `command_windows`) as a per-platform override.

<!-- mem:ee5e4645b352 -->
**Why an adapter exists.** himmel's guardrails signal a block by **exiting 2**
(Claude convention), but **Codex does not act on exit 2** — it blocks a tool
call ONLY on a JSON `{"hookSpecificOutput":{"permissionDecision":"deny",…}}` on
stdout. A guardrail that merely exits 2 is reported as a *failed (non-blocking)*
hook and **the tool call proceeds**: the guardrails would *fire but never
block*. Separately, `$CLAUDE_PROJECT_DIR` is **unset** for project hooks, so a
hand-written `bash $CLAUDE_PROJECT_DIR/scripts/hooks/…` resolves to
`/scripts/hooks/…`.

**The fix.** Tracked
`.codex/hooks.json` routes `command` through `.codex/run-hook.sh --sandbox`,
which derives + exports `CLAUDE_PROJECT_DIR` from its own location. The wrapper
delegates to `.codex/codex-hook-adapter.sh`, which runs the guardrail and,
for PreToolUse/PermissionRequest exit 2, re-emits the block as Codex's JSON
`permissionDecision:"deny"` (the guardrail's stderr → reason) and exits 0.
**A guardrail that gives no verdict refuses the call too:** before a tool call
or a permission request, any exit code other than 0 and 2 becomes the same deny
JSON, after the rest of the chain has run. The reason names the guardrail ("no
verdict from X (exit 1); the call was not run. …"). A guardrail in the chain
that refuses gives its own reason instead. `auto-arm-on-cap.sh` and
`guard-worker-context-handoff.sh` only watch or steer and are excepted.
**An exit 0 is swallowed, not passed through:**
Codex 0.149 rejects a Claude `permissionDecision:"allow"`/`updatedInput`
envelope ("unsupported permissionDecision:allow"), so the adapter never
forwards guardrail stdout to Codex's stdout — an allow, a warn-only message, or empty
output is captured and re-emitted only on the adapter's OWN stderr, and
execution proceeds. The adapter always exits 0: the guardrail's own exit code is
never propagated. An explicit stdout `permissionDecision:"deny"` reaches Codex
as deny JSON like an exit 2.

**Lifecycle exit-2 contract.** Exit 2 on a **non-permission**
lifecycle event (PostToolUse, SessionStart, UserPromptSubmit) does NOT translate
to a permission deny — those events have no permission gate, and their
`*.command.output` schema (per the openai/codex *generated* schemas) carries
`hookSpecificOutput.additionalContext` (which Codex appends to the model's
context), not a `permissionDecision`. **Verification scope:** the schema shape is
confirmed against those generated schemas and the fixture proves the *adapter*
emits it; a live Codex runtime probe of the auto-relaunch path (does Codex honour
additionalContext on PostToolUse end-to-end) is still pending. The adapter's
`emit_context` re-emits such an exit 2 as `additionalContext` with the inbound
`hookEventName` (unrecognised events normalise to PostToolUse so the
`hookEventName` const stays valid), exit 0. `auto-arm-on-subagent-cap.sh` (the
lone PostToolUse guardrail) needs this: it schedules a resume and writes a snapshot
during execution, then exits 2 only to feed its "write a handover now" message
to the model.

**Warn-only SessionStart/UserPromptSubmit wiring.** Three warn-only
SessionStart hooks (`inject-initiative`, `inject-where-are-we`,
`inject-doc-freshness`) are wired into `.codex/hooks.json` SessionStart via
the platform wrappers with `--sandbox`, alongside `check-update-available`.
These hooks deliver their `<system-reminder>` on **stdout at exit 0** (not exit
2), so the adapter wraps such a hook's output into the SAME
`hookSpecificOutput.additionalContext` JSON channel. The wrap is **gated on the
event** (`hook_event_name ∈ {SessionStart, UserPromptSubmit}`), NOT on the exit
code: it captures the combined output and always exits 0 (there is no deny
path for these no-permission-gate events). It never touches the
PreToolUse/PostToolUse path, which does NOT pass a guardrail's stdout through
either: Codex rejects a Claude `permissionDecision:"allow"`/`updatedInput`
envelope outright, so an allow from `auto-approve-safe-bash` (or the
Claude-only `rtk-hook-guard`) is swallowed — a correct no-op, since Codex's own
approval/sandbox model already governs the call. Raw stdout is NOT a reliable
Codex context channel (the JSON `additionalContext` field is).
**Verification scope:** the fixture
(`scripts/hooks/test-codex-sessionstart-hooks.sh`) proves the adapter emits the
`additionalContext` JSON end-to-end through `run-hook.sh`; a **live Codex
SessionStart probe** (does Codex inject that additionalContext into the model at
session start?) remains pending. Two operational notes: (a) adding hooks
changes the trusted set, so the next Codex session re-trust-hashes
`.codex/hooks.json` (non-interactive `codex exec` needs
`--dangerously-bypass-hook-trust` until trusted); (b) `inject-where-are-we`'s
detached background ledger refresh likely won't survive Codex's hook sandbox, so
under Codex the synchronous render still fires but the ledger may not refresh
(known limitation; the render is the load-bearing half).

The guardrails stay single-sourced — they keep working verbatim under Claude
Code, which never invokes the adapter (only `.codex/hooks.json` does).
`scripts/hooks/test-codex-run-hook.sh` unit-tests the wrapper, exit-2→deny
translation, **exit-2→additionalContext for PostToolUse/SessionStart** and
explicit `--sandbox` mode parsing. Live Codex lifecycle probes of the auto-relaunch
path remain a follow-up.

**Setup options and caveats:**
- **Sandboxed project hooks are the supported setup.** The tracked
  `.codex/hooks.json` passes `--sandbox` to each wrapper invocation. Under
  `-s read-only` hook side effects are suppressed; a writable sandbox (the
  interactive default `workspace-write`) is needed for them to act. The adapter
  writes **no temp files** for this reason.
- **There is no no-sandbox mode.** `.codex/run-hook.sh` drops `--no-sandbox`
  the same way it drops `--sandbox` and always runs the adapter, so no path
  surfaces the raw child exit code.
- Run from a git **worktree**, Codex resolves the project root to the **main
  checkout** (the worktree's `.git` is a file, not a dir) and loads *its*
  `.codex/hooks.json` — so the live hook config is the main checkout's, not the
  worktree's. Edit/trust hooks in the primary checkout.
- New project hooks are **trust-hashed on first use**; non-interactive
  `codex exec` needs `--dangerously-bypass-hook-trust` to run not-yet-trusted
  hooks (interactive Codex prompts to trust them once).

**A fresh worktree's hooks are untrusted, so the exec lane refuses to start.** Codex keys hook trust to the absolute `.codex/hooks.json` path
(`[hooks.state."<abs path>:pre_tool_use:<group>:<hook>"]` + `trusted_hash` in
`$CODEX_HOME/config.toml`; for a git worktree codex resolves to the primary
checkout's path), so an untrusted tree runs `codex exec` with no himmel hooks: a VM audit saw an
in-workspace force push to a bare repo succeed under `workspace-write` /
`approval: never`, and the hook block it once trusted. `dispatch-codex-exec.sh`
(invariant 9) now refuses with exit 2, before the lock, ledger row and job
registry, unless every PreToolUse hook of the dispatched worktree has an enabled
trusted entry under the primary checkout the worktree resolves to (a worktree-path entry counts only
when the worktree is its own primary), and refuses a `hooks.json` with no hook at all. Remedy: open an interactive `codex` in that worktree and trust its
project hooks at the prompt, then re-dispatch. There is no bypass —
`--dangerously-bypass-hook-trust` stays refused by the arg filter. The check
tests presence of a `trusted_hash`, not its validity (Codex recomputes it and
drops a hook whose definition changed).

**Headless `codex exec` must fail LOUD.** Without the headed TUI nobody sees a
wedge, so four guards apply:
1. **Watchdog.** `scripts/codex/dispatch-codex-exec.sh` is timeboxed to
   `CODEX_EXEC_TIMEOUT` (default **1800**, the codex-exec lane's
   `timeoutSeconds` in `scripts/lanes/lanes.json`; the suite asserts the two
   match, since the dispatcher keeps it as a literal rather than reading JSON on
   its hot path). On expiry the process **tree** is killed through
   `scripts/lib/proc-tree.sh` and the dispatch exits **124** with a
   `codex-exec: TIMEOUT after Ns - killed tree` line on stderr. Start/end rows
   land in `~/.himmel/flow-runs.jsonl`, `outcome` ∈ `complete|timeout|error`,
   and the job-registry JSON is moved to `$CODEX_JOBS_DIR/failed/` on a timeout
   or nonzero exit — out of the live-jobs glob so `reap-mcp-fleet` does not
   re-report a dead job, but still on disk as evidence.
2. **stdin.** `codex exec` reads stdin to EOF even with an argv prompt, so the
   child gets `</dev/null` when stdin is a terminal; a genuinely piped brief
   still crosses on `<&0` (the lane's `briefDelivery: "stdin"` depends on it).
3. **Hook timeouts on EVERY event.** Every `.codex/hooks.json`
   PreToolUse/PostToolUse entry carries an explicit `timeout` (Codex otherwise
   defaults to 600 s, so one guardrail chain could stall a turn ten minutes);
   `test-codex-hook-parity.sh` asserts this for all events. Single-script
   entries mirror their `.claude/settings.json` twin (15, or 60 for
   `auto-arm-on-cap` / `block-edit-on-main`); multi-script **chains** get 60,
   because Codex runs the chain sequentially inside ONE command where Claude
   wires the same guards as N independent entries. A `timeout` field does
   **not** re-trust: the trust key is `<abs path>:<event>:<i>:<j>` (see above).
4. **Native rogue guard.** `scripts/hooks/block-rogue-codex-exec.sh` guards raw
   native `codex exec` (off switch `CODEX_EXEC_RAW_OK=1`), wired in the
   himmel-ops plugin `hooks.json`. Mirroring it into `.codex/hooks.json` remains
   open (a known gap).

**Alternative considered — plugin delivery.** Shipping via the `himmel-ops`
plugin (Codex injects `CLAUDE_PLUGIN_ROOT` for plugin hooks) would fix the *path*
bug but **not** the exit-2-vs-JSON one — the adapter translation is required
regardless of delivery mechanism. Project-file delivery + adapter was chosen as
the smaller change.

The converse also bit: two SECURITY guards that *do* ship via the `himmel-ops`
plugin `hooks.json` — `block-docker-privesc.sh` and `block-merged-pr-commit.sh`
— resolve their script via `$CLAUDE_PROJECT_DIR`, which Codex injects for
**neither** plugin nor project hooks (plugin hooks get `CLAUDE_PLUGIN_ROOT`
instead — see §1), so under Codex the wrapper's `[ -f "$h" ]` was false and the
guards silently no-op'd (root-equivalent docker mounts + merged-PR commits went
unguarded). Both are therefore mirrored into `.codex/hooks.json` via the
platform wrappers, which derive the root from their own location, and both
genuinely *block* (not just fire) at Codex runtime, each surfacing as a Codex
`PreToolUse Blocked` carrying the guard's verbatim reason. The non-security
plugin SessionStart hooks (`inject-where-are-we` / `inject-doc-freshness`)
shared the same root-resolution bug; himmel mirrors them (plus
`inject-initiative`) into `.codex/hooks.json` SessionStart with the exit-0
`additionalContext` wrap above (live Codex firing pending a probe).

**SessionEnd → Codex `Stop`.** himmel's three
SessionEnd hooks — `refresh-where-are-we-on-end` + `jira-nudge-on-end` (himmel-ops
plugin) and `end-session-wiki` (user-scope settings-template) — are now wired into
a `.codex/hooks.json` **`Stop`** key via the platform wrappers with `--sandbox`, the same
root-resolution fix. Stop is a real Codex event (one of 10); its **input** schema
(`stop.command.input`) carries `cwd` + `transcript_path` (both consumed by the
hooks; it has no `reason` field — `last_assistant_message`/`stop_hook_active`
instead — but `end-session-wiki` reads `.reason // "other"` harmlessly). Unlike
SessionStart, the Stop **output** schema (`stop.command.output`) has **no
`additionalContext` / `hookSpecificOutput`** — only a `continue`/`decision`/
`systemMessage` gate. So the adapter does NOT wrap Stop output as
`additionalContext`; it has a dedicated **`Stop` branch** that runs the hook for
its side effects, routes any output to the adapter's stderr as warn-only (never to
Codex's Stop *decision* parser, and never through the generic exit-2 path that
would emit a `hookSpecificOutput` shape Stop's strict `deny_unknown_fields` schema
rejects), and always exits 0 — a SessionEnd warn-only hook must never block
teardown. `jira-nudge`'s operator-reaching surface under Codex is its Telegram
relay, not stdout. Covered by the no-token fixture
`scripts/hooks/test-codex-stop-hooks.sh` (static wiring + behavioral, incl. a
gate-ON nudge case and the exit-2-protection case). `scripts/codex/test-codex-hook-parity.sh`
also asserts Claude→Codex inventory parity for end-side members, with every
non-mirrored basename listed in a declared exemption table.

**`telegram-session-end` is wired to Codex `SessionEnd`, NOT `Stop`.** It was the one unmirrored member with an operator-visible cost:
an unattended Codex session ended with no notification at all. It is the only
end-side member NOT on `Stop`, and that split is the point. Codex fires `Stop` at
the end of every assistant TURN, so a `Stop` wiring would relay a Telegram
message per turn, and the Stop queue cannot collapse them: `detach_queued`
drains stdin before enqueuing, so `entryKey` has no `session_id` to key on and
falls back to a random suffix — and even a shared key only merges entries still
PENDING, never two turns drained minutes apart. The three ledger/note hooks are
idempotent refreshes, so per-turn is merely wasteful for them; an operator ping
is not.

`SessionEnd` fires once, and its 1–3 s cap — the reason the other three could not
go there (`end-session-wiki` runs a synchronous transcript scan plus
an unbounded `curl`) — is not a constraint for this one, because it is
enqueue-and-exit: the hook writes one queue entry and returns, and the bounded
worker does the transcript scan and the relay afterwards, outside the event's
budget. Its entry carries `timeout: 3` (Codex's own cap for the event), a tight
budget, so keep that event's wiring to enqueue-and-exit hooks only.
`codex-hook-adapter.sh`'s `Stop` branch now also handles `SessionEnd` — same
contract, and required for the same reason: that event's output schema is
input-only, so a hook there must never emit a decision envelope.

Nothing about the relay is Codex-specific — it is the same
`scripts/hooks/telegram-session-end.sh` Claude's `SessionEnd` runs, reached
through the same enqueue seam. Two members stay exempt, both by choice, both
recorded in that file's `CLAUDE_END_ONLY` table: `speak-reply.sh` (cosmetic TTS,
gated off) and `session-run-hook.ts` (the session-runs census is Claude-scoped,
and the adapter resolves `scripts/hooks/<name>.sh` only — a `bun` `.ts`
entrypoint has no adapter shape).

**Session notes on Linux and macOS.** Claude Code captures assistant text and
shell commands from its JSONL transcript once per `SessionEnd`.
Codex captures assistant messages, literal commands in recorded
`tools.exec_command` calls, and older structured shell calls from its rollout
on each `Stop`. The Antigravity adapter forwards `Stop` and captures model
planner replies from the conversation transcript. The live transcripts sampled
during vault-capture review contained no `run_command` rows. A fixture covers
the expected `args.CommandLine` shape.
Both Stop paths refresh one raw note in place per session and leave
crystallization to a separate run. They use `python3` to serialize captures
for the same session.

**Backfill (`scripts/luna/backfill-sessions.sh`).** `--source` accepts
`claude` (default), `codex`, `antigravity`, `hermes`, or `all` (comma-separated or
repeatable) and prints per-harness counts (`backfill[<harness>]: ...`) plus the
aggregate summary on both `--dry-run` and real runs. Every harness shares
`scripts/lib/session-transcript.sh`, the same note path rules, the same
already-in-vault `session_id` dedup, and the same ledger (`source:` is
`<harness>-backfill`):

| Harness | Default store | `session_id` | Captures |
|---|---|---|---|
| **Claude Code** | `~/.claude/projects/<slug>/*.jsonl` (`--projects-dir`) | `<basename>` | assistant text, shell commands |
| **Codex** | `${CODEX_HOME:-~/.codex}/sessions/**/rollout-*.jsonl` (`--codex-sessions-dir`) | `session_meta.payload.id` | assistant messages, `tools.exec_command` and legacy shell calls |
| **Antigravity** | `${T3CODE_HOME:-~/.t3}/userdata/providers/antigravity/<hash>/antigravity-acp/brain/<conv-id>/.system_generated/logs/{transcript_full.jsonl,transcript.jsonl}` (`--antigravity-dir`, prefers `transcript_full.jsonl`) | `<conv-id>` | model `PLANNER_RESPONSE` replies, `run_command` `args.CommandLine`; real step transcripts carry no folder field (workspace lives in the profile SQLite/T3 store), so `--source antigravity` fails closed (`scope-skip`) until folder lookup is wired in a follow-up |
| **Hermes** | per-profile SQLite `<profile-dir>/state.db` (`~/.hermes/state.db` for `default`, `~/.hermes/profiles/<profile>/state.db` for named profiles) | `sessions.id` | last persisted assistant reply at `on_session_finalize` or from ended sessions with `--source hermes` |

Set the finalize shell-hook command to `bash /path/to/himmel/scripts/luna/backfill-sessions.sh --hermes-finalize --hermes-profile himmel_agent` for an approved `himmel_agent` profile. Use `--hermes-dir` for a non-default store root and provide the normal Luna vault configuration. The adapter checks the event's profile against Hermes' routed `HERMES_HOME` and uses the stored session folder for scope checks. On CLI `/new`, Hermes can fire finalize before flushing an interrupted turn, so capture uses the latest eligible reply it has already persisted.

For past sessions, run `bash scripts/luna/backfill-sessions.sh --source hermes --all --hermes-profile himmel_agent --dry-run` with the approved profile names. Repeat `--hermes-profile` for each approved profile. The Hermes summary counts a refused store once and counts refused rows in allowed stores individually. Sessions missing trustworthy owner or folder metadata are refused. Both routes use the shared note writer and ledger and produce mechanical notes.

Hermes store reads require POSIX directory-relative, no-follow opens (Linux and macOS). Each capture copies the approved database and WAL to private scratch within the Hermes shell-hook timeout. The snapshot rejects detected changes during the copy and skips stores with a retained rollback journal, including SQLite PERSIST and TRUNCATE journals. Scratch is removed on normal exit. A forced kill can leave a private copy of the profile store, including rows later excluded by folder checks.

The scope check runs first and fails closed (`scope-skip`): any session whose
folder (including linked git worktree primaries, symlinks, `turn_context.cwd`,
or `workspacePaths`) or profile is `salus`, PHI-marked (`.salus`,
`.salus-profile`, `phi-roots`, or `egress-denylist`), or unknown (missing or
relative `cwd`, unrecognized Antigravity profile hash, or unreadable PHI/profile
config) is skipped and writes no note.

**Caveats.** (1) The capture config path
(`$CLAUDE_PROJECT_DIR/.claude/end-session-wiki.json`)
may be Codex-blind (the Codex setup writes elsewhere), so it can capture to a
default/possibly-wrong vault rather than the configured one (separate gap). (2)
Side effects need a `workspace-write` sandbox (Codex suppresses hook writes under
`-s read-only`). (3) `end-session-wiki` runs synchronously (transcript scan + a
`curl` with no `-m` timeout) and can block teardown to its `timeout: 30`. (4)
**Probed 2026-08-21 (codex-cli 0.149.0, `codex exec`):** `Stop` DOES fire at the
end of the exec turn, followed by `SessionEnd` — see the event matrix below. Keep
the Stop wiring (SessionEnd's 1–3s cap cannot carry `end-session-wiki`).

#### Windows hook runner = `pwsh -Command` — the two traps

**Live finding (2026-08-21, codex-cli 0.149.0, native Windows, no WSL).** A
himmel Codex session stalled ~10 min per hook (`UserPromptSubmit hook timed out
after 600s`, `SessionStart … 180s`, plus a stream of `exit code 1`). The process
tree under `codex.exe` showed every hook running as
`pwsh.exe -NoProfile -Command "<hook command>"`. Two consequences:

1. **Bare `bash` = the WSL launcher.** PATH lookup from that pwsh resolves
   `bash` to `C:\Windows\System32\bash.exe` — the *machine* PATH lists System32
   before any Git dir, and `Git\usr\bin` lives only in the *user* PATH (appended
   after). With WSL wedged on the box (`wsl -l -v` itself hung) every bare-`bash`
   hook blocked until Codex's **600s default** (180s where the plugin set one).
   Culprits were not himmel's: the global `~/.codex/hooks.json` `rtk-hook-guard`
   (fires on **every** Bash tool call) and the `security-guidance` plugin (4
   events). Codex kills the `pwsh` tree on timeout, but immediately spawns the
   next hook — the session never recovers.
2. **A command that STARTS with a quoted path is a pwsh string expression.**
   `"C:\Program Files\nodejs\node.exe" "x.js"` and superpowers'
   `"${CLAUDE_PLUGIN_ROOT}/hooks/run-hook.cmd" session-start` yield
   `ParserError` → **rc=1 in 0.4s** (the "exit code 1" spam). Fix shape: a
   leading `& ` (`& "C:\…\bash.exe" "…"`), or Codex's `commandWindows` field.

himmel's own `.codex/hooks.json` entries were immune to both: a per-platform
override selected an unquoted relative wrapper that pinned its shell. **A/B replay
(same stdin per event; arm A = registry Machine+User
PATH as Codex inherits it, arm B = `Git\bin` prepended):** all 18 project hooks
ok (<1.4s) on both arms; arm A → `rtk-hook-guard` + 4× security-guidance
**TIMEOUT**, the response-compression plugin's 2 hooks + superpowers **rc=1**; arm B → every bash hook ok, the
quoted-path ones still rc=1 (PATH-independent). `& "C:\Program Files\Git\bin\bash.exe" …`
→ rc 0 / 0.45s on arm A. Operator-side fix applied the same night: global
hooks.json = rtk-hook-guard via `& "…Git\bin\bash.exe"` only (the
response-compression hooks dropped — they were OFF in Claude too, and the plugin
was removed outright); `security-guidance` + `hookify` `enabled = false` for
Codex (hookify is OFF in Claude; security-guidance is fatal under this runner);
`codex exec` in himmel went from 180s+600s of stalls to **13s** wall.

**Tooling (this ticket):** a Windows-only probe (removed with Windows)
enumerated the *effective* Codex hook set (global + project + enabled plugins,
with `${CLAUDE_PLUGIN_ROOT}` substituted), statically flagged `bare-bash` /
`quoted-path-start` / bash-without-timeout, and in replay mode re-ran each hook
exactly like Codex (per-event stdin, timeout) and printed the A/B table.

**Empirical event / tool-name matrix (codex-cli 0.149.0, Windows, `codex exec`
`--sandbox danger-full-access`, a recorder hook on every event, prompt = shell +
read + create + edit + search):**

| Fired | Event | `tool_name` seen | stdin keys worth knowing |
|---|---|---|---|
| ✅ | SessionStart | — | `source`, `model`, `permission_mode`, `cwd`, `transcript_path` |
| ✅ | UserPromptSubmit | — | `prompt`, `turn_id` |
| ✅ | PreToolUse / PostToolUse | **`Bash`** for *every* shell-shaped call — incl. file reads (`Get-Content -Raw -LiteralPath …`) and search (`rg -l …`); **`apply_patch`** for create/edit (`tool_input.command` = the patch text) | `tool_use_id`, `tool_response` (Post) |
| ✅ | Stop | — | `last_assistant_message`, `stop_hook_active` |
| ✅ | SessionEnd | — | `reason` |
| ⚪ not exercised | PermissionRequest, PreCompact/PostCompact, SubagentStart/Stop | — | no approvals / compaction / subagents in the probe run — not evidence of absence |
| ❌ not a Codex event | Notification, PostToolUseFailure | — | silently ignored in `hooks.json` |

Consequences for himmel's `.codex/hooks.json` matchers: **there is no
`Read`/`Edit`/`Write`/`Grep` tool under Codex**, so the Codex edit matcher is
`Edit|Write|MultiEdit|NotebookEdit|apply_patch`, and the edit guards
(`block-edit-on-main`, `block-lesson-enforcement-writes`,
`block-bank-lift-writes`, `block-himmel-config-writes`) read the target paths
from the patch's `*** Add/Update/Delete File:` lines. `Bash`-matched guards *do* fire, but the
command text is **PowerShell** (`Get-Content`, `Remove-Item`, …), so reader/
destructive token lists tuned for bash shapes under-match. The `Bash` tool name
is itself a Codex compat alias (Claude-engine), which is why the `PowerShell`
half of the project matchers of the time never matched.

**Same benchmark on the other two harnesses (2026-08-21, no finding):** Claude Code
runs hooks through Git Bash (`bash -c`) with `CLAUDE_PROJECT_DIR`/`CLAUDE_PLUGIN_ROOT`
set, so neither trap applies — replaying all 75 effective Claude hooks (user 7,
himmel project 24, enabled plugins 26 across superpowers / security-guidance /
himmel-ops / codex / qmd) on this Windows box: 51 replayed, **every one ≤1.0s**,
the only non-zero being `block-edit-on-main` rc=2 on a synthetic primary-checkout
Edit (= the guard working); 24 skipped as side-effecting (Stop/SessionEnd/
Notification, telegram, speak-reply, end-session-wiki, CR triggers, shadow-ledger,
session-run-hook). hermes has no hook runner of this kind — its `pre_tool_call`
hook, `parity_guard.py` (timeout 10), costs ~125ms per call.

#### hermes end-side hooks

hermes wires shell hooks from the `hooks:` block of a profile `config.yaml`;
`hermes_cli/plugins.py`'s `VALID_HOOKS` doubles as the allow-list, and it carries
`on_session_start` / `on_session_end` / `on_session_finalize` / `on_session_reset`.
So the end side was a **choice**, not a runtime limit: until this ticket
`install-himmel-profile.sh` produced exactly one hook (`pre_tool_call` →
`parity_guard.py`) and no installer path could produce an end hook at all.
`himmel_agent` is himmel's main-tier parent session, not just a one-shot critic
lane, so an interactive session there ended leaving no ledger refresh and no
operator notification.

What is wired now, and what is deliberately not:

| Claude member | hermes | why |
|---|---|---|
| `telegram-session-end.sh` | **wired** (`on_session_finalize`) | the operator-reaching relay; the same script Claude `SessionEnd` runs. `on_session_end` would relay every turn — see below |
| `refresh-where-are-we-on-end.sh` | **wired** (`on_session_finalize`) | leaves the next session's ledger current; gated on `HIMMEL_WHERE_ARE_WE` as everywhere else |
| `jira-nudge-on-end.sh` | NA by choice | its window is *a Claude session's* commits + breadcrumb; nothing under hermes writes those |
| Vault session notes | available for operator wiring (`on_session_finalize`) | the Hermes adapter looks up the session ID in the routed profile store and writes through the shared Luna note path |
| `session-run-hook.ts` | NA by choice | the session-runs census is Claude-scoped |
| `speak-reply.sh` | NA by choice | cosmetic TTS, gated off by default |
| `shadow-ledger.mjs notify`, `telegram-notification.sh` | NA — runtime | hermes has no notification event in `VALID_HOOKS` |

Three details that are not guessable:

- **`on_session_finalize`, never `on_session_end`.** Finalize is the
  once-per-identity teardown (CLI exit, `/new`, `/reset`, gateway session
  eviction); `on_session_end` fires from `agent/turn_finalizer.py` and is
  **turn-scoped**, so wiring the relay there would notify on every turn.
- **One entry, not one per member.** The hook command is a single
  `run-hook-with-bash.js --chain --lifecycle <member> <member>` launch.
  `--lifecycle` marks the chain warn-only: every member runs,
  stderr is forwarded, the chain always exits 0. It also resolves Git Bash
  itself, which a bare `bash` spawned by hermes on Windows would not (the
  `System32\bash.exe` WSL-stub trap).
- **hermes' payload is not Claude's.** `agent/shell_hooks.py` sends
  `{hook_event_name, tool_name, tool_input, session_id, cwd, extra}` — a `cwd`
  (the hermes process's, per `Path.cwd()`) but **no `transcript_path`**. Both
  wired members tolerate that: `refresh-where-are-we-on-end` drains stdin and
  ignores it, and `telegram-session-end` needs only `.cwd`, degrading to a
  status with no last-assistant summary rather than failing.

Both members are enqueue-and-exit through the Stop queue, so the
hook returns in well under its `timeout: 20` and one bounded worker does the
work. Registration is gated by hermes' first-use consent prompt
(`~/.hermes/shell-hooks-allowlist.json`, or `--accept-hooks` /
`HERMES_ACCEPT_HOOKS` for non-TTY callers), so a fresh install needs the
operator to approve the new hook once. `scripts/hermes/test-hook-inventory.sh`
asserts the produced inventory against a declared expected set, in both the full
and the degraded (no node on PATH) install shapes — a dropped hook type fails
loudly instead of silently.

**A parity_guard DENY is not terminal upstream.** hermes'
`agent/tool_executor.py` feeds a `pre_tool_call` block back to the model as an
ordinary tool result (`{"error": block_message}`) — it does not end the turn
or the run. `run_agent.py`'s `max_iterations` defaults to `sys.maxsize`, so a
headless run whose every tool call is denied can retry indefinitely,
burning the subscription usage budget silently with no verdict (found by an audit).
himmel bounds this at its own sanctioned script rather than upstream: `invoke.sh`
(the single shell-out point, `scripts/hermes/invoke.sh`) wraps every one-shot
in a hard wall-clock timebox (`HERMES_INVOKE_TIMEOUT`, default 1800s, matching
the `hermes-oneshot` lane's `timeoutSeconds`) and kills the process TREE on
expiry (rc 124), mirroring `dispatch-codex-exec.sh`'s watchdog.
Layered on top, `parity_guard.py` counts identical (same tool + args hash)
denies in a row and, at the Nth (`PARITY_GUARD_DENY_ESCALATE_N`, default 3),
writes an abort marker under `PARITY_GUARD_STATE_DIR` (a per-run dir
`invoke.sh` creates and exports) that the watchdog polls for, killing the run
early with a distinct rc (125) and the escalation reason on stderr + the
ledger row. Both land start/end rows in `~/.himmel/flow-runs.jsonl`. This is a
himmel-side bound, not an upstream fix — a hermes session launched OUTSIDE
`invoke.sh` (interactively, or via a future direct integration) gets neither
protection; the deny-counter state has no effect without
`PARITY_GUARD_STATE_DIR` set, so it fails open to hermes' pre-existing
(unbounded) behavior in that case.

**A hermes run can hit its OWN iteration budget and still exit 0.**
Separately from the deny-loop above, hermes' turn loop
(`agent/conversation_loop.py`) counts one iteration per model API call (not
per tool call — several tool calls can land inside one iteration's response)
against `agent.max_turns` (default 500 upstream; the installed `himmel_agent`
profile's `config.yaml` carries `max_turns: 150`, inherited from this
machine's hermes root `config.yaml` via `--clone-from default` at profile
creation, not a himmel-authored override). The budget is **shared across the
run**: parent + every subagent it spawns draw from the same
`agent.IterationBudget` (`agent/iteration_budget.py`), so it is per top-level
invocation of the agent loop, not per-session across separate CLI calls. When
it exhausts, `run_agent.py`'s max-iterations fallback asks the model for one
toolless summary and the CLI (`cli.py`) prints
`⚠ Iteration budget reached (N/max) — response may be incomplete` to
stdout — but still returns rc 0, because the process itself completed
normally. Knob priority (`cli.py` `_resolve_turn_limit`): CLI-level
`max_turns` arg (no invoke.sh flag exposes it) → `agent.max_turns` in the
profile `config.yaml` → legacy root-level `max_turns` (back-compat) →
`HERMES_MAX_ITERATIONS` env → default 500. himmel did **not** raise the
150 default for `himmel_agent` — no evidence yet that himmel's dispatch
shapes need more than 150 model turns, and raising it would let a genuinely
runaway task burn more budget silently before this detection fires — so
visibility came first: `scripts/hermes/invoke.sh` now tees hermes' stdout to
a capture file (reusing `--log`'s sink when given, else a scratch temp file)
and greps it for the banner after the process exits. A hit overrides rc to
**126** (a new code, distinct from the watchdog's 124/125), prints a
`TRUNCATED` advisory to stderr with the captured `(N/max)`, and logs a
`"truncated"` ledger row instead of `"complete"` — a truncated run can no
longer read as a clean pass anywhere downstream (`hermes-critic.sh` already
treats any non-zero `invoke.sh` rc as a failed route and falls back).
`scripts/hermes/test-invoke.sh` feeds a captured banner through a stub and
asserts rc 126 + the ledger outcome.

**hermes exposes no live agent cwd to that hook.** The payload's
`cwd` is `Path.cwd()` of the agent PROCESS (`agent/shell_hooks.py`
`_serialize_payload`) — the session launch dir, i.e. the primary checkout on
main — while the directory the agent actually works in after a `cd` lives in an
in-process registry (`tools/terminal_tool.py` `_session_cwd`, the anchor
`tools/file_tools.py` `_resolve_base_dir` resolves relative file-tool paths
against). Judging that process cwd made the edit-on-main lock refuse legitimate
worktree writes and commits. `parity_guard.py` now takes the agent cwd from an
explicit `workdir`/`cwd` tool arg → `$TERMINAL_CWD` (exported by `hermes -w`,
`/worktree new`, kanban workers) → the payload `cwd` when it is not merely the
guard's own, plus a `git -C` / `cd <dir> &&` / `pushd <dir>` parse for commits
(whichever sits NEAREST the commit verb wins); with none of those the target is
undeterminable and the branch checks are SKIPPED (fail-open) rather than
resolved against `os.getcwd()`. That command-text parse is unwrapped-only — a
`cd` inside a quoted wrapper payload (`sh -c "cd <dir> && git commit"`) or an
unquoted path with spaces is not parsed, the same best-effort limitation
`terminal_phi_egress_reason` carries, and it fails open (the agent cwd is judged
instead), as do `popd`-restored and subshell `( … )` `cd`s, which the walk
models. The PHI/egress fence is the exception that never fails open: it is
handed the same cwd-resolved target, and the raw path when the cwd is unknown.
**Residual:** `$TERMINAL_CWD` is a session-START signal, not a live one — after
a manual `cd` back into the primary checkout the guard still judges the
worktree, so an on-main write can pass. Not detectable from a hook (the live
cwd lives in hermes' in-process `_session_cwd` registry); the Claude-side
`block-edit-on-main` hook stays the enforcing layer for Claude sessions. Residual,
stated plainly: a RELATIVE write with no cwd signal at all (plain `hermes`
launched in the checkout, agent never `cd`-ed, no `-w`) is now allowed where it
used to be judged against the launch dir — launch with `hermes -w <dir>` or
use `/worktree new` so the guard sees the workspace; absolute paths are judged
exactly as before.

**Claude ↔ Codex hook alignment (2026-08-21 audit):** Claude-side hooks with no
Codex wiring and why — `shadow-ledger.mjs` ×7 + `session-run-hook.ts` ×4
(observability, Claude-only events/plumbing), `trigger-cr-on-pr-create/push`
(review-owed marker flow is Claude-driven), `block-jira-compound-write`,
`block-tail-pipe-on-gates`,
`block-chokepoint-env-prefix`, `guard-memory-capture`,
`orchestrator-inline-guard` (candidates to mirror through the platform wrappers — each
needs the tool-name audit above first), `graphify` hook-guards and
`speak-reply` (Claude-specific tooling), `qmd-staleness-notice` /
`graphify-freshness-advisory` (warn-only; cheap to mirror), and — the two the
original audit omitted — `telegram-notification.sh`, which is
**runtime-impossible** (Codex has no `Notification` event, see the matrix above),
and `telegram-session-end.sh`, which was the gap and is now **mirrored** onto
Codex `SessionEnd` (not `Stop` — see the paragraph above). Plugins: the
response-compression plugin was OFF both sides (Codex global file had stale
entries — removed) and is gone entirely; hookify ON only in
Codex (now off); security-guidance ON both, Codex side now off (runner-fatal);
superpowers ON both; himmel-ops ON both (Codex side inert by design, mirrored into the project file).

**Shell-surface guards mirrored.** `block-git-stash`,
`block-rogue-claude-schedule`, `require-quiet-run` and `block-edit-live-settings`
were wired for Claude only; they are now in the `.codex/hooks.json` `Bash` chain,
in the Claude chain's relative order. All four read `tool_input.command` (or `cmd`) on a shell
tool, which is the Codex shell payload too, so no hook script changed.
Declared gap: `block-edit-live-settings`' Edit/Write arm
reads `file_path`/`notebook_path`/`path`, and Codex edits through `apply_patch`,
whose target paths sit in the patch text in `tool_input.command`; the hook has no
`apply_patch` branch, so it is deliberately not wired on the edit matcher (it
would be a silent no-op). Closing it needs a hook-script change, tracked as a
follow-up ticket. Proved by the `chain_deny` rows in
`scripts/codex/test-codex-hook-parity.sh`, which drive the chain `hooks.json`
wires through the real adapter.

**Hook-set prune + the exit-code contract (2026-08-21).** The
follow-up symptom — 5 SessionStart timeouts (5/10/15s) and 2 UserPromptSubmit
`exit code 1` per session, on a box at 73% RAM with ~90 bash processes
— resolved into three separate causes, all re-probed post-reboot:

- **The Codex set was never a superset of Claude's**, it is a subset: SessionStart
  carries 4 of Claude's 9, and PreToolUse mirrors 12 of ~26. The one genuine
  drift was `improve-on-submit` — an earlier change un-wired that no-op hook from
  `.claude/settings.json` (#899) and the Codex copy stayed, so every prompt paid
  a pwsh→cmd→bash chain for a guaranteed `exit 0`. Now removed, and
  `scripts/codex/test-codex-hook-parity.sh` gates the inventory: every guardrail
  `.codex/hooks.json` wires must also be wired for Claude or sit on a short
  declared `CODEX_ONLY` allowlist (`block-terminal-write-fence`,
  `end-session-wiki`), every referenced script must exist, and every lifecycle
  entry must carry an explicit `timeout` (Codex's default is 600s).
- **`check-update-available` is NOT Claude-only** and stays wired: since its fix
  it reads local remote-tracking refs and detaches the fetch, replaying in 0.81s.
- **The timeouts were load, amplified by the wrapper chain.** Replayed on a
  healthy box (the hook-replay probe), every himmel-owned hook (project
  + plugin) runs **0.36–1.26s**; the only rc≠0 in the effective set is superpowers' quoted-path
  ParserError above. But sandbox-mode `run-hook.cmd` used to spawn a *separate*
  `bash -c "exit 0"` startup smoke test before the adapter — pwsh → cmd →
  bash(smoke) → bash(adapter) → bash(guardrail), five processes per hook, and
  under fork pressure the smoke spawn is itself what fails. It now runs the
  adapter directly and checks its code afterwards: the adapter exits 0 on every
  normal path (a block lives in its stdout JSON), so a nonzero code
  in sandbox mode means the adapter never ran → emit the fail-closed deny and
  `exit /b 0`. Propagating that code was strictly worse: Codex rendered
  "hook exited with code 1" *and* failed open. `--no-sandbox` surfaced the
  raw child rc for diagnostics. A **no-permission-gate** hook (SessionStart /
  Stop) instead carries `--lifecycle`: there is nothing to deny there and the
  event's own output schema rejects a PreToolUse deny envelope, so an adapter
  failure reports honestly (stderr + rc 1) rather than emitting a payload shaped
  for the wrong event. The wrapper also EXPORTS the intent as
  `HIMMEL_CODEX_HOOK_LIFECYCLE=1`, because the adapter has preconditions the
  wrapper does not (missing guardrail file, unset project dir) and reaches them
  before stdin is read — so the inbound event is unknown there too. Only the
  adapter's `fail_precondition` consults that flag, never `emit_deny`: a real
  guardrail BLOCK on a permission-gate event must not be downgradeable by a stray
  env var — and for the same reason both wrappers CLEAR any inherited value
  before parsing flags: the wrapper is the only authority on it. The parity gate requires the flag on every SessionStart/Stop entry
  **and forbids it on every permission-gate entry** — the direction that matters,
  since a mis-flagged gate hook would fail open.
  Batch trap found doing this: `exit /b <code>` from a **doubly nested**
  `if (…)` block returns 0 under cmd.exe — same family as the bare-`exit /b`
  trap — so the branches are flat.
- **Plugin-sourced copies stay inert under Codex** (confirmed, not assumed):
  Codex substitutes `${CLAUDE_PLUGIN_ROOT}` but **not** `$CLAUDE_PROJECT_DIR`, so
  himmel-ops' `--optional "$CLAUDE_PROJECT_DIR/scripts/hooks/x.sh"` resolves to
  `/scripts/hooks/x.sh`, misses, and exits 0 silently. The `.codex/hooks.json`
  entries that look like duplicates of the plugin's SessionStart/SessionEnd are
  therefore the *only* working copies — do not "de-duplicate" them.

**PreToolUse dispatcher (RAM program P0-2).** Codex launched a full
`pwsh → cmd.exe → Git Bash → adapter` stack **per hook entry**, so the nine
PreToolUse entries a Bash tool call matched cost nine of them (parallel
diagnostic batches peaked at 119–120 Git Bash processes). A `.codex/run-hook.sh`
argument may now be a **chain** — `a.sh+b.sh+c.sh` — that one adapter runs in
order. The guardrail set and order stayed the same; only the number of adapter
launches dropped. The table is a snapshot from when the dispatcher shipped:

| tool | before | after | chain |
|---|---|---|---|
| Bash | 9 entries / ~27 launches | 2 entries / ~11 | 8-chain + `.*` auto-relaunch |
| Read, Grep | 2 / ~6 | 2 / ~4 | 1 + `.*` auto-relaunch |
| Edit/Write family | 3 | 2 / ~5 | 2-chain + `.*` auto-relaunch |

Today `.codex/hooks.json` has a 20-member Bash chain, a 4-member Edit/Write
chain and a 2-member Read/Grep chain, and every tool also matches three `.*`
entries (`auto-arm-on-cap`, `guard-worker-context-handoff` and
`peer-taint-gate`). SessionStart is one 6-member chain.

- **The separator is `+`, never `,`.** cmd.exe treated `,` (like space, tab, `;`,
  `=`) as an argument delimiter, so `--sandbox a.sh,b.sh` arrived as `%2=a.sh`
  and the chain silently truncated to its first guardrail — every later guard
  quietly not running, with nothing downstream able to detect it. Measured on
  cmd.exe 10.0.26200; `test-codex-hook-parity.sh` refuses a comma outright.
- **First deny wins and short-circuits.** Codex ran every matched hook and then
  honoured the deny; the chain stops at the first. Safe because every himmel
  PreToolUse guardrail is a pure check — the one side-effecting hook,
  `auto-arm-on-cap`, deliberately keeps its own `.*` entry so it fires for every
  tool AND regardless of an earlier deny. That entry is the second, deliberate
  invocation in the table above.
- **A bad member denies before any member runs** — never a prefix of the chain
  with the rest skipped. Malformed chains (`++`, leading/trailing `+`, any
  character outside `[A-Za-z0-9._+-]`) fail closed.
- **Matchers had to become disjoint** for this to pay off: `Bash`,
  `Read|Grep`, the Edit/Write family and the atlassian MCP matcher now each match
  a tool at most once (`.*` exempt). The parity gate asserts that, because two
  matching blocks silently re-multiply the launches and would not stand out in a
  diff.
- `--lifecycle` semantics are untouched, and Stop stays one entry per hook.
  SessionStart is now chained too: ONE
  `.codex/run-hook.sh --sandbox --lifecycle a.sh+b.sh+c.sh+d.sh` entry, 4
  launches → 1 — so its positional trust keys shift 4→1 and the operator must
  **re-trust the hook once**, exactly as after #1804 (see the trap below).
- **The Claude wiring now mirrors this**: `.claude/settings.json`
  carries the same disjoint matchers and the same chains, dispatched by
  `run-hook-with-bash.js --chain` — see
  [`enforcement.md`](enforcement.md#claude-pretooluse-dispatcher).

**Trap:** Codex keys hook trust state positionally in `config.toml`
(`[hooks.state.'<file>:<event>:<block>:<hook>']` + `trusted_hash`). Editing
`.codex/hooks.json` shifts those indices, so entries re-prompt for trust on the
next interactive session — and an operator-set `enabled = false` follows the
*position*, not the hook it was aimed at.

**codex-cli 0.153's clamp is loud, not silent.** Beyond capping
SessionEnd hook timeouts to 3s, it now prints `⚠ clamping SessionEnd hook
timeout to 3s in <file>` once per over-declared entry at startup — an
over-declaration is both noise AND a hook killed mid-flight: on Windows the
launch chain alone measures 0.6-3s under load, the same
silent-no-run class as earlier timeout incidents. himmel-ops therefore declares `timeout: 3`
on every SessionEnd entry, and every SessionEnd hook full-body detaches
so the parent returns well inside the clamp — gate:
`scripts/hooks/test-session-end-timeout-budget.sh`. The plugin cache is
version-keyed, so a `hooks.json` change to SessionEnd needs a
`.claude-plugin/plugin.json` version bump to reach an installed codex (every PR that
changes a plugin bumps its version, so it arrives with that PR), plus the
one-time hook re-trust the Trap above already describes.

### 2. Instruction file — CLAUDE.md is invisible; AGENTS.md must carry the rules

**Codex does not read `CLAUDE.md`.** It reads `AGENTS.md`, checking
`AGENTS.override.md` then `AGENTS.md` from the global `~/.codex` scope down to
the project root, concatenating root→local (local wins), capped at
`project_doc_max_bytes` (32 KiB).

Edit the root `AGENTS.md` directly for portable instructions. Edit `CLAUDE.md` for Claude Code. The two files can change independently.

### 3. Plugins / marketplace — works

`config.toml` registers the himmel marketplace and enables `himmel-ops@himmel`,
`handover@himmel` and `obsidian-triage@himmel` by default. A few **external**
plugins' `hooks.json` (warp, hookify, ralph-loop, security-guidance) carry a
top-level `description` key that Codex **before `rust-v0.143.0`** rejects
("unknown field description") — Codex skips just those hooks and runs normally
(per-plugin isolation, verified). No himmel-owned plugin ships that
shape. **Fixed upstream:** codex PR #30229 added `description` to the `HooksFile`
schema, shipping in **`rust-v0.143.0`** — on that version or newer the key is
accepted and no sanitizing is needed. **Sanitize** (manual only):
`scripts/codex/sanitize-plugin-hooks.sh` strips the top-level `description` from
every `hooks.json` under `~/.codex/plugins/cache/` (idempotent; re-run after a
plugin update re-adds the field) for installs pinned below `rust-v0.143.0`.
`install-himmel-codex.sh` does not run it: it no longer rewrites third-party
plugin files, and prints no warning for older codex (the hook-failure detector
already recommends upgrading).

### 4. Skills / slash commands

Skills load natively under Codex. himmel's project-local **slash commands**
(`.claude/commands/*.md`) do **not** auto-load — Codex has its own
slash-command surface; the generator below publishes them as skills.

**Codex skill-discovery root = project-local `.agents/skills/<name>/SKILL.md`**
(live-verified codex-cli 0.142.0: a project-local probe skill
loaded + ran from the worktree). The `.gitignore` ignores only
`.agents/skills/source-command-*/` (the external-installer mirror that trips
`clean-garden`); every other `.agents/skills/<name>/` is tracked.

**Delivered:** `.agents/skills/` is generated by `scripts/agents-md/skills.mjs`
from the project commands and skills, as one manifest
(`scripts/agents-md/skills-manifest.json`) decides. Each folder is a pointer stub
that names its source and the source's sha256, so the Claude file stays the one
copy of the steps; a manual-only source also gets `agents/openai.yaml`, Codex's
switch for it. `.agents/skills.json` is checked against the manifest, never
written by it. A himmel-dev pre-commit gate (`agents-skills-fresh`) keeps the
folders, the table and that file current. The per-harness list is the agents-skills table
in `docs/internals/harness-compat.md` §4, just below, which `--write` renders. Two folders are hand-written and the manifest
names them: `pr-check` and `guard-fp-eval`. `pr-check` is the **panel-only** subset — it runs the pure-shell
critic panel (`scripts/cr/critic-panel.sh`) and clears the review-owed marker only when
the panel reports 0 Critical + 0 Important (retains on findings, panel
unavailable, or a `docs-audit` lane). It does **not** dispatch the Claude
`pr-review-toolkit` reviewer agents. Codex native `/review` participation is a
follow-up once the shared `cr-context.sh` assembler lands.

<!-- agents-skills:start -->
Generated by `node scripts/agents-md/skills.mjs --write` from `scripts/agents-md/skills-manifest.json`; edit the manifest, not this table.

Plugin skills this table does not list reach Codex only through a plugin named in `scripts/codex/himmel-plugin-set.conf` and installed by `scripts/codex/install-himmel-codex.sh`, and reach Antigravity only through a T3 profile whose entry in `scripts/t3/antigravity-profiles.json` resolves the plugin.

| skill | source | Codex | Antigravity | note |
|---|---|---|---|---|
| afk-shift | `.claude/commands/afk-shift.md` | no | no | claude-only (claude-tool): fans out one Agent-tool subagent per ticket; manual-only |
| backlog-reconcile | `.claude/commands/backlog-reconcile.md` | yes | no | an operator job |
| check-ci | `.claude/commands/check-ci.md` | yes | no | listing room; workers run `scripts/check-ci.sh` from the preface |
| chief | `.claude/commands/chief.md` | no | no | claude-only (chief-role): a chief runs only under Claude Code |
| claude-md-audit | `.claude/commands/claude-md-audit.md` | no | no | claude-only (claude-tool): runs a Claude Code plugin skill through the Skill tool |
| clean | `.claude/commands/clean.md` | yes | yes | manual-only |
| clean-garden | `.claude/commands/clean_garden.md` | yes | yes |  |
| clip-relevance-weekly | `.claude/commands/clip-relevance-weekly.md` | yes | no | an operator job; manual-only |
| context-hop | `.claude/commands/context-hop.md` | no | no | claude-only (claude-session): relaunches a Claude Code session near its context limit; manual-only |
| cr-learnings-refresh | `.claude/commands/cr-learnings-refresh.md` | yes | no | an operator job; manual-only |
| cr-scores | `.claude/commands/cr-scores.md` | yes | yes |  |
| cr-tune | `.claude/commands/cr-tune.md` | yes | no | an operator job; manual-only |
| drift-fix | `.claude/commands/drift-fix.md` | yes | no | an operator job |
| end-session-wiki-setup | `.claude/commands/end-session-wiki-setup.md` | no | no | claude-only (claude-session): points a Claude Code SessionEnd hook at a vault; manual-only |
| fork-resync | `.claude/commands/fork-resync.md` | yes | no | an operator job |
| gh-pr-comments | `plugins/himmel-gh/skills/gh-pr-comments/SKILL.md` | yes | yes |  |
| gh-pr-reply | `plugins/himmel-gh/skills/gh-pr-reply/SKILL.md` | yes | yes |  |
| graph-publish | `.claude/commands/graph-publish.md` | yes | no | an operator job; manual-only |
| graph-refresh | `.claude/commands/graph-refresh.md` | yes | no | an operator job; manual-only |
| guard-fp-eval | `.agents/skills/guard-fp-eval/SKILL.md` | yes | no | an operator job with no Claude command; its folder is its own source |
| handover | `marketplace/plugins/handover/skills/handover/SKILL.md` | yes | yes |  |
| handover-arm-resume | `.claude/commands/handover-arm-resume.md` | no | no | claude-only (claude-session): arms a timed Claude Code relaunch; manual-only |
| handover-commit | `.claude/commands/handover-commit.md` | yes | yes | manual-only |
| handover-flush | `.claude/commands/handover-flush.md` | yes | yes |  |
| handover-link | `.claude/commands/handover-link.md` | yes | yes |  |
| handover-pr-merge | `.claude/commands/handover-pr-merge.md` | yes | yes | manual-only |
| handover-pr-open | `.claude/commands/handover-pr-open.md` | yes | yes | manual-only |
| handover-resume | `.claude/commands/handover-resume.md` | yes | no | listing room; manual-only |
| handover-resume-armed | `.claude/commands/handover-resume-armed.md` | no | no | claude-only (claude-session): recovers a Claude Code session's stop point |
| lanes | `.claude/commands/lanes.md` | yes | yes |  |
| luna-backfill | `.claude/commands/luna-backfill.md` | yes | no | an operator job; manual-only |
| morning-report | `.claude/commands/morning-report.md` | yes | no | an operator job; manual-only |
| no-comments | `.claude/skills/no-comments/SKILL.md` | no | no | claude-only (claude-tool): its review step spawns the comment-sicko agent with the Agent tool; manual-only |
| pipeline-cadence | `.claude/commands/pipeline-cadence.md` | yes | no | an operator job; manual-only |
| plugin-eval | `.claude/commands/plugin-eval.md` | yes | yes | manual-only |
| pr-check | `.agents/skills/pr-check/SKILL.md` | yes | no | kept excluded; the Antigravity exclusion was never given a reason |
| profile | `.claude/commands/profile.md` | no | no | claude-only (claude-session): turns Claude Code plugins on and off; manual-only |
| prose-audit | `.claude/commands/prose-audit.md` | yes | no | an operator job |
| quiet-run | `.claude/commands/quiet-run.md` | yes | yes |  |
| retitle | `.claude/commands/retitle.md` | no | no | claude-only (claude-session): names a Claude Code session for its built-in `/rename` |
| shell-lint | `.claude/commands/shell-lint.md` | yes | yes |  |
| skill-find | `.claude/commands/skill-find.md` | yes | yes |  |
| stop | `.claude/commands/stop.md` | no | no | claude-only (claude-tool): halts an `/afk-shift` and stops its tasks with TaskStop; manual-only |
| stuck-playbook | `marketplace/plugins/himmel-ops/skills/stuck-playbook/SKILL.md` | yes | yes |  |
| technical-writing | `.claude/skills/technical-writing/SKILL.md` | yes | no | listing room; manual-only |
| test-audit | `.claude/skills/test-audit/SKILL.md` | yes | yes |  |
| unslop-prose | `.claude/skills/unslop/SKILL.md` | yes | no | listing room; manual-only |
| upstream-file | `.claude/commands/upstream-file.md` | yes | no | an operator job; manual-only |
| worktree | `.claude/commands/worktree.md` | yes | yes |  |
| writing-for-agents | `.claude/skills/writing-for-agents/SKILL.md` | yes | no | listing room; manual-only |
<!-- agents-skills:end -->

Tier-A skills split by **delivery mechanism**: the enabled himmel plugins
(`handover@himmel` and `obsidian-triage@himmel`) carry their own
skills/commands. The **himmel-ops** skills (minerva, stuck-playbook,
vm, himmel-doctor, himmel-update) require `himmel-ops@himmel` enabled in
user-global `~/.codex/config.toml` — provisioned **reproducibly** by
`scripts/codex/install-himmel-codex.sh` (the codex-CLI half of
the install split, counterpart of the hermes `scripts/hermes/install-himmel-profile.sh`).
The installer drives the `codex` CLI (`codex plugin marketplace add` /
`codex plugin add`), idempotent + non-destructive. Independent of plugin-skill
loading, the **verified** Codex skill-discovery path is project-local
`.agents/skills/<name>/SKILL.md`; guaranteed wrappers for the
minerva and vm skills are a planned follow-up (`stuck-playbook` already has a stub in the table).

### 5. Subagents

Codex uses `.codex/agents/*.toml` (`name`, `description`,
`developer_instructions`); Claude uses `.claude/agents/*.md` with frontmatter.
himmel subagents don't auto-carry, and himmel ships no `.codex/agents/`
files. **Port selectively** if Codex-side
subagents are needed.

### 6. config.toml

Codex's config surface (`~/.codex/config.toml`) ≠ `.claude/settings.json`:
`notify`, `[marketplaces.*]`, `[plugins."x@y"]`, `[hooks.state]` (trust hashes),
`[mcp_servers.*]`, `[projects.*]` trust levels, `[windows] sandbox`. Permissions
and hook wiring live here, not in `.claude/`.

### 7. Status context — statusLine is Claude-only

Claude's `statusLine.command` is wired to the hud node renderer `marketplace/plugins/claude-hud/dist/index.js`, with the bash bar `scripts/where-are-we/statusline.sh` retained as the rollback fallback;
Codex has no equivalent visual statusline surface. The Codex port should inject
the same advisory context through a Codex-native context path (likely
SessionStart/UserPromptSubmit additional context), not by porting the rendered
bar. Reuse the existing status ledgers as the source of truth:
`.where-are-we/ledger.jsonl` via `scripts/where-are-we/{dock,provision}.mjs`,
and the CR score/usage ledger (`cr-critic-scores.jsonl`, `CR_USAGE_LOG=1`,
`scripts/cr/cr-scores.sh`) for review status. The context path must stay
offline/fail-open and must not widen guardrail permissions.

### 8. Flow-audit follow-ups

After the Codex hook-wrapper port landed, the completed multi-harness audit left
follow-up work rather than another broad implementation pass. The internal matrix classifies each high-value
flow as works under Codex, needs a Codex adapter, Claude-only by
design, a separate feature request, or unknown pending evidence.
Public/reference docs should point to the owner tickets rather than duplicate
that working matrix.

- **PR flow:** design a Codex `pr-check` skill. It should
  reuse the shell critic panel, define how explicit external-diff approval is
  captured, decide whether Codex native `/review` participates, and clear the review-owed
  marker only after adjudication.
- **Status context:** keep Codex where-are-we/status work as its own track.
  Reuse ledgers; do not emulate Claude's visual statusline.
- **Hook confidence:** file an owner ticket for no-token fixture coverage of
  individual guardrails and lifecycle events before any live Codex probe. The
  first lifecycle case — PostToolUse auto-relaunch's exit-2 contract — is **resolved**: exit 2 on non-permission events now emits `additionalContext`,
  not a bogus PreToolUse deny (see §1). Live auto-relaunch lifecycle probe still
  pending.
- **Install/update confidence:** file an owner ticket for disposable VM or
  temp-config checks covering setup, update, hook trust, and uninstall before
  live harness probes.

Do not start command ports or Codex status-context wiring from the audit chunk
itself. A live Codex probe should run only after the matrix row names the exact
question it answers and the no-token preconditions that must pass first.

### 9. Interactive questions (`AskUserQuestion`) — Claude-only, graceful prose degradation

`AskUserQuestion` is a **Claude-Code-only interactive multiple-choice tool**, not
a lifecycle hook event — so unlike the SessionStart/Stop ports (596/599) there is
**nothing to wire** in `.codex/hooks.json`; Codex's 10-event set (and
Grok Build/Copilot) has no question-tool equivalent. When a skill that says
"ask via `AskUserQuestion`" runs under Codex, the tool is simply absent and the
model **degrades to asking the same question as plain conversational prose**. What
is lost is the structured-choice UI, **not** the question/answer exchange — no
*functional* capability is lost and nothing silently does the wrong thing (the
562 audit's "functional breakage" label overstates it).

**The one real risk** is a model that, seeing "use `AskUserQuestion`", tries to
*call a tool that does not exist* and stalls/errors at a **confirm/disambiguation
gate** instead of narrating. himmel mitigates this on the **3 gates where
failing to ask would matter** with a one-line "if `AskUserQuestion` is unavailable,
ask the same question as plain text and act on the typed answer" guard:
`/afk-shift` dispatch confirm (`.claude/commands/afk-shift.md`),
handover repo-resolution (`…/handover/SKILL.md` + `…/references/routing.md`). The
handover **bucket** prompt (`…/references/buckets.md`) already shipped a
degradation-aware line (its safe default is the *opposite* pattern — auto-apply
default and skip, because it *has* a safe default; the gates above must still ask).

**Cosmetic sites are intentionally left untouched** — they self-degrade to prose
with no gate semantics: `jira-init|create|comment`;
`gh-pr-review|resolve|reply`; `handover-setup`; handover `init`/`register`
(`references/init-register.md`, already self-documents "or text"); handover
slug/hygiene prompts. `luna-upgrade`/`luna-upgrade-all` already confirm via prose
(they never used the tool) and needed no change.

**Follow-up (deferred by operator 2026-06-30):** the *complete* Codex
treatment — measure the actual usage gap on the cosmetic sites under real Codex
runs, and consider a harness-agnostic structured-confirm convention/helper so a
skill expresses "ask a multiple-choice question" once and it renders as
`AskUserQuestion` under Claude and a numbered prose prompt elsewhere (with
input-format validation/retry on the typed answer), instead of per-skill fallback
prose. "The content isn't lacked, just rough around the edges."

### 10. Cheap-lane branch provenance — the `codex/*` convention

Hermes-Codex work branches are named `codex/<slug>`. This prefix is one of the Codex lane's two
positive cheap-lane provenance markers; the other is the launch line
`headed-arm-worker.sh` writes for a `role=worker` launch on `--lane codex`, which names the worker's `branch=` and `repo=`. A Codex thread in T3 is marked by its
signed author lineage, family `openai`. `lane_classify_record` in
`scripts/cr/lane-classify.sh` reads the first two, and ready-check item 22 routes such a PR
through the cheap-lane gate (see
[`docs/internals/validation-gates.md`](validation-gates.md)). Codex work with
none of these markers is unmarked and rides the Claude chain unless manually
flagged into the cheap lane by the operator/validating session (recorded as the
lane verdict, `write-verdict.sh … --lane`). Absence is never inferred as cheap-lane: an unmarked
branch is indistinguishable from ordinary Claude work. For a marked himmel PR,
item 22 requires a signed lane verdict for the exact head before the chief's GO.

<a id="cursor--copilot-deep-dive"></a>

## Grok Build / Copilot deep-dive

Audited 2026-06-21 (official docs + superpowers' shipped `hooks-cursor.json`,
`.cursor-plugin/`, `.codex-plugin/`). Per-harness
port/guard/accept:

<a id="cursor-priority-second-after-codex"></a>

### Grok Build (priority: second after Codex)
- **Rule file — ACCEPT (covered by `AGENTS.md`).** Grok Build reads
  `AGENTS.md`, so the root file works as-is. Optional upside: a
  `.cursor/rules/*.mdc` variant for glob-scoped rules (defer).
- **Skills / subagents — ACCEPT.** Grok Build reads `.claude/skills` and
  `.claude/agents` directly → near drop-in.
- **Hooks — PORT.** `.cursor/hooks.json`, **camelCase** events
  (`preToolUse`/`beforeShellExecution`), and **fails OPEN** by default — himmel's
  fail-closed posture needs explicit `failClosed:true`. Reuse the guardrail
  scripts; new wiring file. Grok Build injects `CURSOR_PROJECT_DIR` (+ a
  `CLAUDE_PROJECT_DIR` alias) so the project-dir resolution is easier than Codex's.
- **Marketplace — ACCEPT** (exists, contrary to the earlier "no marketplace" note).

### Copilot CLI (SOFT-DEFER — no free usage)
- **Rule file — ACCEPT.** Reads `AGENTS.md` (the root file covers it);
  also reads `CLAUDE.md`.
- **Skills — ACCEPT** (reads `.claude/skills`). **Subagents** `*.agent.md` — port selectively.
- **Hooks — PORT, with a gotcha.** `.github/hooks/*.json`, fails CLOSED, BUT
  **headless `-p` disables repo hooks** unless `GITHUB_COPILOT_PROMPT_MODE_REPO_HOOKS=true`
  — himmel's auto-mode guardrails would silently not fire. Note `COPILOT_CLI` env
  var (superpowers reference) does **not** exist in current docs.

### CR reviewer under non-Claude harnesses (answers "pr-review-toolkit for codex?")
The **cross-model critic panel** (`scripts/cr/critic-panel.sh` + hermes) is pure
shell → already runs under any harness. Only the **Claude-subagent** layer
(`/pr-check`'s `pr-review-toolkit:*` Agent dispatches) does not auto-carry. The
audit identified brooks-lint as a possible analog, but the deeper Hermes review-skill
integration was later rejected as redundant and unsafe for himmel's
guardrails. **Current decision:** a thin Codex `pr-check` skill
over the existing shell panel, with the Codex native `/review` role decided once
the shared context assembler lands.

### CR gate in an adopter's own repo
An adopter installs the gate on one repo, run from himmel's **primary checkout**, with
`bash <primary-checkout>/scripts/cr/install-cr-gate.sh --target <path>`, then
reviews by starting a session whose cwd IS that repo and running a bare
`/pr-check` there — `/pr-check` takes no argument, ever (operator
ruling 2026-08-31); cwd alone selects the repo under review. The installed
`pre-push` hook has himmel's gate path **baked in at install time**, so the
himmel checkout must stay reachable at
that path for the hook to fire — move or delete it and every gated repo's push
gate fails closed with a message naming the remedy (re-run the installer);
`--status` reports `stale`. GitHub-hosted repos only. Detail:
[`enforcement.md`](enforcement.md#cr-gate-outside-the-himmel-checkout-adopters--upstream-prs).

## Port / guard / accept decisions

| Item | Decision |
|---|---|
| Git gates (pre-commit/push) | **Accept** — fire on every harness |
| PreToolUse guardrails (Codex) | **Ported** — tracked `.codex/hooks.json` through `run-hook.sh` + adapter |
| Rule file (CLAUDE.md → AGENTS.md) | **Port** — covers Codex **+ Copilot + Grok Build** |
| Hooks → Grok Build (`.cursor/hooks.json`, fail-open) | **Port** (priority 2) |
| Hooks → Copilot | **Port, SOFT-DEFER** (no free usage) |
| Skills / subagents (Grok Build, Copilot) | **Accept** — read `.claude/*` directly |
| Driver commands → Codex skills | **Ported (delivered)** — `.agents/skills/` pointer stubs generated from the project commands and skills, as the agents-skills table in `docs/internals/harness-compat.md` lists; live-verified under codex-cli 0.142.0 |
| Automated review skill for Codex | **Ported (panel-only)** — Codex `pr-check` skill runs the shell panel + clears the review-owed marker on clean; native `/review` participation deferred until the shared context assembler lands |
| where-are-we / status context for Codex | **Port** — use Codex-native advisory context, not Claude `statusLine.command` |
| Marketplace (all) | **Accept** — each has one |
| `AskUserQuestion` (interactive tool) | **Accept (degrades to prose) + guard the 3 gates** — Claude-only tool, no equivalent elsewhere; minimal conversational-fallback line on the confirm/disambiguation gates; complete treatment deferred |

## Prompt anatomy — why rules must be *adapted*, not copied

For current Codex briefs, see
[Prompting GPT-6.3 Astra](lane-calibration.md#prompting-gpt-63-astra) first, and
[Prompting GPT-6.2 Sol and Astra](lane-calibration.md#prompting-gpt-62-sol-and-astra)
for Sol. The recommendations below are historical: they cover the earlier GPT-5
harness migration.

Mirroring `CLAUDE.md` verbatim into `AGENTS.md` would misfire. Validated
differences (GPT-5 prompting guide + the `everything-codex` migration):

- **Contradictions are expensive for GPT-5** ("surgical precision" wastes
  reasoning tokens reconciling conflicts). CLAUDE.md hedges ("use judgement",
  "deviate only for a concrete reason") read as conflicts → **resolve precedence
  explicitly**.
- **Clarity > volume.** Caps/`IMPORTANT` matter less than for Claude; structured
  sections win. XML spec tags help both.
- **Steerability is param-level** for GPT (`reasoning_effort`, `verbosity`,
  persistence prompting) — not prose.
- **Migration rule:** "remove Claude-Code-specific references; convert tool
  constraints to behavioral text." References to `.claude/settings.json`, "the
  Skill tool", or "PreToolUse hook" must be reworded as behavior.

The same per-model adaptation applies to the CR critic panel:
GPT/codex critics get contradiction-resolution + spec tags; open models
(qwen) need stronger JSON-obedience scaffolding; Claude adjudicators get
XML/`IMPORTANT`. When reviewing prompt behavior, use the status ledgers too:
`CR_USAGE_LOG=1` records estimated prompt/response usage, and
`scripts/cr/cr-scores.sh` summarizes availability, agreement, drop advice, and
usage without coupling the prompt contract to one harness.

## Sources

- openai/codex hook source + generated schemas: `codex-rs/hooks/` (input/output
  schemas, `engine/discovery.rs` env vars, `engine/command_runner.rs`).
- context7 `/openai/codex` (v0.75.0): event list, `deny_unknown_fields`, TOML
  `[hooks.state]` model.
- [Codex AGENTS.md discovery](https://developers.openai.com/codex/guides/agents-md)
- [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- context7 `/luohaothu/everything-codex` (everything-claude-code → Codex migration).
- **Cursor/Copilot audit (2026-06-21):** cursor.com/docs (hooks,
  rules, plugins, skills, subagents, slash-commands) · docs.github.com/copilot
  (hooks-configuration/reference, custom-instructions, CLI plugins + marketplace,
  skills, custom agents) · superpowers v6.0.3 shipped
  `hooks-cursor.json` / `hooks-codex.json` / `.cursor-plugin`.
- **CR-under-Codex:** `ComposioHQ/awesome-codex-skills` (~14k★ live 2026-06-21) +
  `hyhmrright/brooks-lint` (921★, MIT) — vault clip
  `luna/30-Resources/Tech/composiohq-awesome-codex-skills.md`.
