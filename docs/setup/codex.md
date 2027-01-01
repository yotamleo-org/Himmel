# Running himmel under Codex

himmel is built around Claude Code's contract, but most of it carries to
**OpenAI Codex** (`codex-cli`). This is the step-by-step setup. For *why* each
piece works (the compat matrix, port/guard/accept decisions, prompt-anatomy
differences), see [`docs/internals/harness-compat.md`](../internals/harness-compat.md).
This guide is the operational checklist; that doc is the reference.

This page is about the himmel checkout itself. For Codex in a project of your
own, see [Which agents are checked in your project](install.md#which-agents-are-checked-in-your-project).

> **Status:** Codex is the primary non-Claude harness. The hook adapter,
> AGENTS.md rule file, plugins, the `.agents/skills` pointer stubs, and the two
> plugin-delivered security guards are all live-verified under **codex-cli
> 0.142.0**. Grok Build/Copilot/Gemini are lower-priority; see harness-compat.md.
> Grok Build's compatibility claims carry the 2026-06-21 audit under its former
> name; the installed Grok Build version was not re-audited.

## 1. Prerequisites

- **`codex-cli`** installed and authenticated (`codex --version`; sign in per
  OpenAI's docs).
- **`jq`** and **`gh`** on `PATH` (guards + handover flows need them).
- A himmel checkout (clone the repo). Run Codex **from the primary checkout**.
  If you run from a git worktree, Codex resolves the project root to the main
  checkout and loads *its* `.codex/hooks.json` (the worktree's `.git` is a file).

## 2. Instruction file — `AGENTS.md` (not `CLAUDE.md`)

Codex loads the repository’s `AGENTS.md`. Edit that file directly when changing portable instructions. Claude Code has its own `CLAUDE.md`.

## 3. Plugins / marketplace — `~/.codex/config.toml`

Codex loads marketplaces + `@himmel` plugins from `config.toml`. The himmel
marketplace and the `himmel-ops` plugin (stuck-playbook / minerva / vm /
himmel-doctor skills **and** the plugin-delivered security hooks) are enabled
there. Run `bash scripts/codex/install-himmel-codex.sh` from the himmel checkout.
It registers the himmel marketplace and the plugins for every Codex session on this
machine. The first time Codex starts in the checkout it asks you to trust the
hooks: accept, or no guard runs. A few external plugins (warp,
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
`.codex/hooks.json`**. It has one entry per moment (before and after a tool call,
at the start and end of a session, at the end of a turn). Each uses `command` to
route through `.codex/run-hook.sh`, passing `--sandbox chain:<moment>`. The wrapper (1) derives
`CLAUDE_PROJECT_DIR` from its own location (Codex injects it for neither plugin
nor project hooks), (2) looks up the guards for that moment and tool in
`.codex/hook-chains.conf` and (3) delegates to `.codex/codex-hook-adapter.sh`. The
adapter translates himmel's
exit-2 block into the JSON `permissionDecision:"deny"` Codex acts on (Codex
ignores bare exit 2).

Checks before a tool call: `auto-approve-safe-bash`, `block-read-secrets`,
`block-destructive-commands`, `block-git-stash`, `block-docker-privesc`,
`block-infra-destroy`, `block-whole-disk-search`, `block-graphify-egress`,
`mcp-policy` and `peer-taint-gate`.

None of them refuses a file edit on `main`, or a commit to a branch whose pull
request is already merged. Under Codex, work in a worktree yourself.

**Hook trust.** New project hooks are trust-hashed on first use. Interactive
Codex prompts you to trust them once, and again only when the text or time limit
of an entry changes. An update that adds a guard changes
neither, so your approval covers how the guards start, not which guards run. Accept, and subsequent runs (interactive
*and* `codex exec`) honor them with no extra flag. Only fully-unattended
automation against a not-yet-trusted clone needs
`codex exec --dangerously-bypass-hook-trust` — **a disarming flag; use it only
when you have already vetted the hook sources** (it's also blocked by himmel's
own auto-mode classifier unless explicitly authorized).

**Sandbox.** Hook *side effects* are suppressed under `-s read-only`; the
interactive default `workspace-write` is needed for guards that write (e.g.
auto-relaunch). The PreToolUse *block* decision fires in any sandbox mode.

## 5. Skills — `.agents/skills/`

himmel's project commands and skills load under Codex as `.agents/skills/<name>/SKILL.md`
pointer stubs. Each stub names the Claude file that holds the steps; Codex reads it and follows it.
The folders are generated, and the agents-skills table in `docs/internals/harness-compat.md` lists
which skills Codex gets. After a command or skill changes, run `node scripts/agents-md/skills.mjs --write`.
Tier-A skills
(minerva, handover, stuck-playbook, vm, himmel-update) also load from the plugins.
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
access`. If the command runs instead of blocking, the hooks aren't
trusted/loaded. Re-check §3/§4.

### Optional: a floor Codex itself enforces

Hooks can only judge the command text they see. To stop
`danger-full-access`, `approval_policy = "never"` and disabled hooks no matter
how Codex is launched, install himmel's `requirements.toml`. It applies to every
Codex run on the host and moves `codex exec` from `never` to `on-request`, so test
your lanes before installing. A full-access Codex thread in T3 Code no longer
starts with it: switch those threads to a narrower access mode first.
If `/etc/codex/requirements.toml` already exists, merge by hand. From the repo root:

```bash
sudo install -d -m 0755 /etc/codex && sudo install -m 0644 scripts/codex/codex-requirements.toml /etc/codex/requirements.toml
```

`scripts/machine-setup/macos.sh` and `ubuntu.sh` report whether the floor is
installed and print that command; neither runs `sudo` or writes `/etc/codex`.
After you install it, prove it holds on this host, on macOS (seatbelt) and Linux
(bwrap) alike:

```bash
bash scripts/codex/verify-codex-floor-live.sh
```

That runs the real `codex` under a throwaway `HOME` and asks for
`danger-full-access` through a variable, `eval`, an absolute path and an `env`
wrapper, and for hooks off. It also checks that `workspace-write` still writes in
its workdir and `read-only` still refuses. It makes no model request. The
approval policy is not probed. A file that differs from himmel's, as a hand
merge does, gets a warning and the rows decide. It exits 0 only when every row
holds, 1 on an escape, hooks off, a broken normal sandbox or a floor that is
missing or unreadable, and 3 when nothing was proved (no `codex`, no scratch
directory, or a row did not run and none failed), so a host that cannot be
probed never reads as passing.

Details and limits:
[`scripts/codex/README.md`](../../scripts/codex/README.md#sandbox-approval-and-hooks-floor-install-codex-floorsh).

### Design and creative profiles in T3 Code

T3 Code can start a Codex thread on `codex_design` or `codex_creative`, with the design, motion, 3D,
diagram, slide and video skills of the Antigravity profiles. Plain Codex and both roles
share one home and sign-in. A role enables its managed copies by their `SKILL.md` paths.
See the setup and commands in [`docs/internals/codex-profiles.md`](../internals/codex-profiles.md).

## 7. Known Claude-only / degraded surfaces under Codex

- **`AskUserQuestion`** is a Claude-only interactive tool. Under Codex it
  degrades to a plain conversational prose question (harness-compat §9).
- **statusLine** (where-are-we bar) is Claude-only; Codex status context is a
  separate follow-up.
- **Session-end hooks run on Codex's `Stop` event.** The where-are-we
  refresh, the Jira nudge and `end-session-wiki` capture are wired under
  `Stop` in `.codex/hooks.json`; Codex's own `SessionEnd` key carries only
  the Telegram session-end notice.
- **Live runtime probes** for some lifecycle events (auto-relaunch PostToolUse,
  `Stop` on `codex exec`) remain follow-ups; the security guards in §6 *are*
  live-verified.

## See also

- [`docs/internals/harness-compat.md`](../internals/harness-compat.md) — full compat matrix, the Codex deep-dive, and Grok Build/Copilot/Gemini.
- [`docs/setup/new-machine.md`](new-machine.md) — the Claude-Code fresh-machine setup (required environment, shared with Codex).
