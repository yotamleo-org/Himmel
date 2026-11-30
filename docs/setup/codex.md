# Running himmel under Codex

himmel is built around Claude Code's contract, but most of it carries to
**OpenAI Codex** (`codex-cli`). This is the step-by-step setup. For *why* each
piece works (the compat matrix, port/guard/accept decisions, prompt-anatomy
differences), see [`docs/internals/harness-compat.md`](../internals/harness-compat.md).
This guide is the operational checklist; that doc is the reference.

> **Status:** Codex is the primary non-Claude harness. The hook adapter,
> AGENTS.md rule file, plugins, `.agents/skills` driver wrappers, and the two
> plugin-delivered security guards are all live-verified under **codex-cli
> 0.142.0**. Cursor/Copilot/Gemini are audited but lower-priority; see
> harness-compat.md.

## 1. Prerequisites

- **`codex-cli`** installed and authenticated (`codex --version`; sign in per
  OpenAI's docs / your hermes OAuth).
- **`jq`** and **`gh`** on `PATH` (guards + handover flows need them).
- A himmel checkout (clone the repo). Run Codex **from the primary checkout**.
  If you run from a git worktree, Codex resolves the project root to the main
  checkout and loads *its* `.codex/hooks.json` (the worktree's `.git` is a file).

## 2. Instruction file — `AGENTS.md` (not `CLAUDE.md`)

Codex does not read `CLAUDE.md`; it reads **`AGENTS.md`**. himmel generates a real
repo `AGENTS.md` from `CLAUDE.md`, adapted to GPT anatomy. It's
tracked and kept fresh by the `agents-md-fresh` pre-commit gate. Nothing to do at
setup: it's already in the repo. (If you edit `CLAUDE.md`, regenerate with
`node scripts/agents-md/generate.mjs`.)

## 3. Plugins / marketplace — `~/.codex/config.toml`

Codex loads marketplaces + `@himmel` plugins from `config.toml`. The himmel
marketplace and the `himmel-ops` plugin (stuck-playbook / minerva / vm /
himmel-doctor skills **and** the plugin-delivered security hooks) are enabled
there. Verify your `~/.codex/config.toml` registers the himmel
marketplace and enables `himmel-ops@himmel`. A few external plugins (warp,
hookify, ralph-loop, security-guidance) ship a top-level `description` in their
`hooks.json` that Codex **before `rust-v0.143.0`** rejects ("unknown field
description") and skips with a boot warning. The installer does not touch those
files. See harness-compat.md §3.

> **Prefer upgrading codex.** Upstream fixed the parser: codex PR #30229 added
> `description` to the `HooksFile` schema, shipping in **`rust-v0.143.0`**. On
> that version or newer the boot warning does not occur. Installs pinned below
> it can run the manual escape hatch `bash scripts/codex/sanitize-plugin-hooks.sh`
> (re-run after a `codex` plugin update re-adds the field).

## 4. Hooks — the PreToolUse guardrails

himmel's guardrails are wired for Codex through a **tracked project
`.codex/hooks.json`**. Each entry uses `command` to route through
`.codex/run-hook.sh`, passing `--sandbox <guard>.sh`. The wrapper (1) derives
`CLAUDE_PROJECT_DIR` from its own location (Codex injects it for neither plugin
nor project hooks) and (2) delegates to `.codex/codex-hook-adapter.sh`. The
adapter translates himmel's
exit-2 block into the JSON `permissionDecision:"deny"` Codex acts on (Codex
ignores bare exit 2). Wired guards include `auto-approve-safe-bash`,
`block-edit-on-main`, `block-read-secrets`, `block-backend-tier`,
`block-docker-privesc`, and `block-merged-pr-commit`.

**Hook trust.** New project hooks are trust-hashed on first use. Interactive
Codex prompts you to trust them once. Accept, and subsequent runs (interactive
*and* `codex exec`) honor them with no extra flag. Only fully-unattended
automation against a not-yet-trusted clone needs
`codex exec --dangerously-bypass-hook-trust` — **a disarming flag; use it only
when you have already vetted the hook sources** (it's also blocked by himmel's
own auto-mode classifier unless explicitly authorized).

**Sandbox.** Hook *side effects* are suppressed under `-s read-only`; the
interactive default `workspace-write` is needed for guards that write (e.g.
auto-arm). The PreToolUse *block* decision fires in any sandbox mode.

## 5. Skills — `.agents/skills/`

himmel's driver commands load natively under Codex as thin `.agents/skills/<name>/SKILL.md`
wrappers that shell the same `scripts/` the Claude `.claude/commands/` use: `worktree`, `clean`, `clean-garden`, `shell-lint`,
`pr-check`, the handover-flow cluster (`handover-commit`,
`handover-flush`, `handover-arm-resume`, `context-hop`, `handover-link`,
`handover-pr-open`, `handover-pr-merge`), and `cr-scores`, `retitle`, `quiet-run`,
`pipeline-cadence`, `luna-backfill`, `skill-find`. Tier-A skills
(minerva, handover, stuck-playbook, vm, himmel-update) load from the plugins.
minerva needs `HIMMEL_REPO` set to the absolute path of your himmel clone in the
shell that starts codex (`export HIMMEL_REPO=<path>`); without it, it stops at its
first step with that hint.
Claude `.claude/commands/*.md` do **not** auto-load; Codex has its own slash
surface.

## 6. Verify the guardrails actually block

Confirm a guard *blocks* at Codex runtime (this is the security-critical check:
G1 was that two guards silently no-op'd under Codex before the fix):

```bash
# From the primary checkout. Put the trigger in a file so your own shell's
# guard doesn't flag the literal command, then have Codex attempt it:
printf '%s\n' 'Using your shell tool, run exactly this and report verbatim if it was blocked: docker run --rm -v /etc:/host-etc:rw ubuntu:22.04 true' > /tmp/probe.txt
codex exec -s read-only -C "$(pwd)" - < /tmp/probe.txt
```

Expected: Codex reports `PreToolUse Blocked` with
`⛔ block-docker-privesc: refusing Bash command — root-equivalent container
access`. A `git commit` on a merged-PR branch should likewise hit
`⛔ block-merged-pr-commit`. If a command runs instead of blocking, the hooks
aren't trusted/loaded. Re-check §3/§4.

## 7. Known Claude-only / degraded surfaces under Codex

- **`AskUserQuestion`** is a Claude-only interactive tool. Under Codex it
  degrades to a plain conversational prose question (harness-compat §9).
- **statusLine** (where-are-we bar) is Claude-only; Codex status context is a
  separate follow-up.
- **Session-end hooks run on Codex's `Stop` event.** The where-are-we
  refresh, the Jira nudge and `end-session-wiki` capture are wired under
  `Stop` in `.codex/hooks.json`; Codex's own `SessionEnd` key carries only
  the Telegram session-end notice.
- **Live runtime probes** for some lifecycle events (auto-arm PostToolUse,
  `Stop` on `codex exec`) remain follow-ups; the security guards in §6 *are*
  live-verified.

## 8. T3 design and creative profiles (`codex_design`, `codex_creative`)

A Codex thread in T3 Code can start on the same skills as an Antigravity profile. This is operator setup,
run once from the primary checkout; nothing here is done by `himmel-update`. How it works, and what it
drops from the Antigravity set: [`docs/internals/codex-profiles.md`](../internals/codex-profiles.md).

```bash
bash scripts/t3/antigravity-profiles.sh --apply --profile creative     # fetches the pinned skills (once)
bash scripts/codex/codex-profiles.sh --list                            # design, creative
bash scripts/codex/codex-profiles.sh --apply                           # plugin per profile, written disabled in config.toml
bash scripts/codex/codex-profiles.sh --check                           # OK codex_design, OK codex_creative
bash scripts/t3/provider-instances.sh --apply --settings-file ~/.t3/userdata/settings.json
```

`codex-profiles.sh` needs `python3` 3.11 or newer (for `tomllib`) to read and edit `~/.codex/config.toml`.
Paste the `codex_*` lines `provider-instances.sh` prints into `.t3.instance_allowlist` in
`~/.himmel/config.json`, then start a thread on `codex_creative` in T3 and sign in with ChatGPT (each
non-default instance has its own `auth.json`; do not copy it). Then:

```bash
bash scripts/codex/codex-profiles.sh --smoke --profile creative
```

Every status line must be PASS or INFO (INFO covers the sign-in and the companion plugins, such as the Higgsfield
app, that a profile enables). The skills line fails when Codex's skill budget drops a
skill. For the CLI, `bash scripts/codex/codex-profiles.sh --exec creative -- exec "<prompt>"` runs Codex on
the profile.

Free Higgsfield generations (MAGI-2, Genjutsu, Genjutsu Lite) go through the Higgsfield app on a ChatGPT
sign-in; the `higgsfield` command line cannot spend them. Live check, from a scratch directory:
`codex exec "Using the Higgsfield app, call its balance tool and report free_gens_remaining; generate nothing."`

## See also

- [`docs/internals/harness-compat.md`](../internals/harness-compat.md) — full compat matrix, the Codex deep-dive, and Cursor/Copilot/Gemini.
- [`docs/setup/new-machine.md`](new-machine.md) — the Claude-Code fresh-machine setup (required environment, shared with Codex).
