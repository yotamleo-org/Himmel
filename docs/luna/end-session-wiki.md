# End-Session Wiki Hook — User Guide

Once the hook is wired and enabled, captures each eligible Claude Code session (not an empty husk, and at least `min_duration_seconds` long if you set that) as a structured note in the Luna Obsidian vault. For the on-disk note shape, see [`end-session-wiki-schema.md`](./end-session-wiki-schema.md).

## Quickstart — multi-vault in 30 seconds

- **Default (zero config):** sessions capture into `~/Documents/luna` **if that's a real Obsidian vault** (the luna template creates it). With no configured vault and no real `~/Documents/luna`, the hook skips rather than creating a phantom vault.
- **One command:** run `/end-session-wiki-setup` from the code repo whose sessions you want captured; it walks the options and writes the config for you.
- **The four targeting options** (first match wins):
  1. **`vault_path`:** an absolute path, this repo only (machine-specific; don't commit on a shared repo).
  2. **`vault`:** a vault *name*, distributable and safe to commit; resolves per-machine via `~/.claude/luna-vaults.json`, else the `~/Documents/<name>` convention. **Recommended for shared repos.**
  3. **`LUNA_VAULT_PATH`:** an env var, your global default for every repo.
  4. **default** → `~/Documents/luna` (only if it's a real vault; otherwise the hook skips, so no phantom vault).

The registry (`~/.claude/luna-vaults.json`) is **optional**: use it for [chosen projects](#capture-only-chosen-projects) or a vault outside `~/Documents/<name>`. Full detail + examples: [Choosing the target vault](#choosing-the-target-vault).

Your first capture in a vault is an *orphan* (no inbound links) until you build the index, so run `scripts/sessions-reindex.sh` once afterward (see [Connecting notes into the graph](#connecting-notes-into-the-graph)).

## What it does

On every `SessionEnd` event, a hook runs `scripts/hooks/end-session-wiki.sh`. It reads the session transcript + git metadata, renders a session note matching the schema, and writes it into the Luna vault at `sessions/YYYY/MM/YYYY-MM-DD-HHMM-<repo>-<branch>.md`. The hook is silent on success and never blocks session end.

**Enabled once wired.** Once a vault install has wired the hook, it runs automatically on every session end it covers, with no other setup, and a stock install writes into `~/Documents/luna`. Opt out per-session or per-repo (see [How to opt out](#how-to-opt-out)); to leave short sessions out, set `min_duration_seconds`. A session in a folder marked to stay out of the notes gets no note either, and the hook says so in one line, unless the session is already captured, names no folder or is shorter than your minimum.

**What the note contains.** Frontmatter (repo, branch, worktree, timestamps, `duration_minutes`, `files_touched`, tags) plus six fixed sections: Summary, Decisions, Files Touched, Commands, Follow-ups, Raw Conversation (full shape: [`end-session-wiki-schema.md`](./end-session-wiki-schema.md)). Two things to expect, so a sparse note doesn't read as a bug:

- Empty sections are written as `_None._` instead of being dropped, so the six-section shape is always present.
- `## Decisions` / `## Follow-ups` are **scaffolding**, only as complete as the transcript made parseable, so fill them in yourself when a session mattered; and `files_touched` counts the files the session itself edited. Neither is a failure.
- `## Summary` is the first lines of the session's **final assistant turn**, so it says how the session ended. When the final turn has no text, the Summary falls back to the last assistant prose, then to the command activity.
- `## Files Touched` lists the paths the session edited through its `Edit`, `Write`, `MultiEdit` and `NotebookEdit` tool calls (repo-relative where the path is inside the repo), then the first-parent commits made on the checked-out branch since the session started (``- commit `<hash>` `<subject>` ``, at most 20). Files someone else left dirty in the checkout are not listed, and `files_touched` counts only the paths. A commit made by another session in the same checkout during the window is listed too. A path the session tried to edit but the tool refused is listed as well.
- Codex and Antigravity sessions keep the old Files Touched: the working-tree diff against `HEAD` at session end, with no commit lines, because the parser reads no edit calls from those transcripts. Their Summary is still the final turn.

The hook writes the note straight into the vault folder on disk. It makes no HTTP call and reads no API key.

## Sessions in T3 Code and in a terminal

The `t3-notes` job writes these notes, the same way for every agent that runs in T3 Code: Claude Code, Codex, Antigravity, Grok, OpenCode and any other. It does the same for Codex, Gemini (the Antigravity command line, `agy`) and Grok Build when you start them in a terminal. Setup offers the job when you have a vault; to switch it on or off yourself:

```bash
bash scripts/luna/t3-notes-cadence.sh arm      # or: disarm, status, run
```

- Every five minutes it asks T3 Code which threads have finished a turn. There is one note per thread, updated after each turn. T3 Code has to be running; a turn that ends while the job is off is picked up later.
- For a terminal it reads the session files that the three agents keep themselves, in `~/.codex/sessions`, `~/.gemini/antigravity-cli` and `~/.grok/sessions`. T3 Code is not needed for that, and nothing has to be approved in Codex. A session counts for the project it was started in, also in one of its worktrees or subfolders. Runs of a script (`codex exec`, `agy -p`, Grok in headless mode) get no note.
- It reads only projects Himmel is set up in and that have a vault (`LUNA_VAULT_PATH` in the project's or your own Claude settings).
- No note: sub-agents, sessions that have not run since the job was switched on, sessions in a folder marked to stay out of the notes, and, if you set `min_duration_seconds`, those that are shorter from their start to their last turn. For those folders the job does not ask T3 Code for the thread's text.
- A session that only touched such a folder keeps its note. Every line that names the folder, in any spelling, is replaced by `(folder left out)`, and the note says once: "This session also worked in a private folder. Its name is left out here on purpose."
- The note is the one described above, with the same secret scan and opt-outs, and no model is called. `CLAUDE_END_SESSION_WIKI` counts from `~/.himmel/himmel.conf`, from the `env` block of Claude Code's settings, and from the shell that armed the job (arm it again after a change there). `## Files Touched` lists the working-tree diff against `HEAD` and, for T3 Code and Grok Build, the commits made since the session began. `## Commands` is empty for T3 Code and for Grok Build; for Codex and Gemini in a terminal it lists the commands.
- While the job runs, the hooks of Claude Code and Codex leave their T3 Code sessions to it, so no session gets two notes. Claude Code in a terminal keeps its hook.

## Flow — three separate pipelines (don't conflate them)

Session capture is **one of three independent lanes** that touch the vault.
They're often confused; only the first writes `sessions/`:

```mermaid
flowchart TD
    subgraph L1["Lane 1 — Session capture (this hook + /luna-backfill)"]
        A1["SessionEnd hook (live)"] --> H{"husk-skip gate<br/>(no salvageable content?)"}
        A2["/luna-backfill (historical)"] --> H
        H -- "content-free" --> SKIP["skip (no note)"]
        H -- "has content" --> M["mechanical note<br/>crystallized: false"]
        M --> C{"crystallize?"}
        C -- "live: auto-spawn now<br/>backfill: later, via --recrystallize" --> X["LLM crystallizer<br/>→ crystallized: true"]
        C -- "crystallize: false (this repo) / no claude / capped<br/>(plain backfill stops here)" --> KEEP["mechanical note stands"]
        X --> S["&lt;vault&gt;/sessions/YYYY/MM/"]
        KEEP --> S
        S -. "sessions-reindex.sh (on demand)" .-> G["session graph<br/>(_index.md + repo hubs)"]
    end
    subgraph L2["Lane 2 — Clip pipeline (pipeline-cadence)"]
        CL["Clippings/ only"] --> CLP["harvest → triage → synthesize → archive"]
    end
    L1 ~~~ L2
    L2 ~~~ L3
    subgraph L3["Lane 3 — Memory-compound"]
        MEM["agent project_* memories"] --> SUB["luna substrate"]
    end
```

- **Lane 1 (session capture)** routes per session to its configured vault
  (multi-vault under `--all`; no configured/real vault → skip).
  **There is no nightly pass over `sessions/`.**
- **Lane 2 (clip pipeline)** is the `pipeline-cadence` daily + weekly and
  operates on `Clippings/` **only**; it does **not** touch `sessions/`.
- **Lane 3 (memory-compound)** compounds the agent's `project_*` memories into the
  luna substrate, which is separate again from session notes.

## Crystallization (LLM upgrade)

**Off by design in this repo.** himmel's `.claude/end-session-wiki.json` sets `"crystallize": false`: a measured eval found that crystallized notes and their lessons did no better than the plain mechanical notes, so the operator turned the crystallizer off. At session end the hook writes the free mechanical note and nothing else: no LLM call and no skip line in the log. The mechanical note is what ships. The rest of this section describes the crystallizer for a repo that turns it back on (see [Disable crystallization](#disable-crystallization)).

The hook first writes a **mechanical** note: frontmatter + the six sections rendered straight from the transcript (final assistant turn → Summary, parsed commands → Commands, tool-edited paths and session commits → Files Touched). That note carries `crystallized: false`. Unless the repo config sets `"crystallize": false`, the hook then, on every success-write path, spawns a best-effort background **crystallizer** that asks a bounded `claude` run to rewrite the four prose sections (Summary, Decisions, Files Touched, Follow-ups) into a real synthesis of the session, and optionally append a seventh, `## Lessons` (JSONL-form lesson records; see [`end-session-wiki-schema.md` §3.6a](./end-session-wiki-schema.md#36a--lessons-optional-crystallizer-only) and [`docs/internals/lesson-provenance.md`](../internals/lesson-provenance.md)), when it judged the session surfaced a genuine reusable lesson. When the body actually changes, the **script** (not the model) flips the note to `crystallized: true` (+ `crystallized_at`). All other frontmatter (date, session_id, repo, branch, worktree, source) and the Raw Conversation callout are preserved verbatim.

A note that stays `crystallized: false` is the valid mechanical baseline, **not** a failure: the crystallizer is fail-open and recoverable (see [Reheal](#reheal--recover-existing-husk-notes)).

**Mechanism: one print-mode call, on the subscription unless the API lane is on.** The crystallizer is `scripts/luna/crystallize-note.sh`. The backend rule: an explicit `CRYSTALLIZE_BACKEND` wins, else `HIMMEL_API_LANE=on` means the API path, else the subscription. `CRYSTALLIZE_BACKEND` is resolved by `scripts/lib/llm-backend.sh`: `claude-cli` (alias `cli`) or `claude-api` (alias `api`); any other value (including `ollama`) fails closed with exit 2. So a session that already runs with the API lane on keeps the API path, and nothing moves to the subscription silently. The subscription path runs `scripts/lib/usage-preflight.sh` first, pinned to the native usage; anything but `PROCEED` (including an empty answer or `BANK-STALE`) is a quiet skip (exit 0, note untouched, the reheal sweep recovers it). On `PROCEED` it makes one `claude -p` call on the **subscription**, so it draws the same 5-hour and weekly budget as interactive use. The call is pinned to native auth (`scripts/lib/native-auth-pin.sh`): provider and API-key variables and the calling session's state are removed from its environment, and the launch refuses if any provider or API-key variable survives (the refusal says why on stderr and leaves the note untouched), so a sweep run from inside a session does not hand its state to a child that reads untrusted transcripts. The call gets tools `Read,Edit` only (no Bash), loads no MCP server, and is bounded by `$CRYSTALLIZE_MAX_BUDGET_USD` (default 1.00) and a deadline of `$CRYSTALLIZE_TIMEOUT_SECS` (default 600; it needs a `timeout` binary, and without one only the budget bounds the call); a non-zero exit, a timeout or an `is_error` result leaves one line on stderr, and the note hash comparison, not the exit code, decides whether the note is stamped `crystallized: true` (an edit made before the failure still counts). The API path launches through `scripts/api-lane/claude-api.sh` with the same tool limit and a per-call budget, and bills API credit (its own fallback to the subscription, from the API-lane failure path, covers an empty account). Both paths use **cwd = the note's directory**: the note is in the workspace, and the Read tool still reads the transcript outside it. The model is `CRYSTALLIZE_MODEL`, else the script's `DEFAULT_MODEL` (the same model this repo's `crystallize_model` config value names).

**Fails closed (API path only).** On the API path (`CRYSTALLIZE_BACKEND=claude-api`, or the lane on with no explicit backend) the crystallizer needs `HIMMEL_API_LANE=on` and `HIMMEL_API_ACCOUNT` set to A, B, C or D in the launching shell (`auto` is refused). Without them (or with any other account value) it prints `crystallize-note: refusing claude-api: the API lane is off ... no claude-cli fallback` and exits 2, leaving the mechanical note untouched at `crystallized: false`; `CRYSTALLIZE_CLAUDE_BIN` (the test seam) does not bypass this gate. Run by hand (the crystallizer itself, or the `backfill-sessions.sh` sweeps), the subscription path has no lane gate: it needs a `claude` binary on `PATH` and a passing preflight, and otherwise skips quietly. At session end the hook's own gate comes first (below).

**Which backend runs, and what runs at session end.** The backend rule above picks the backend on every crystallizer run; at session end the hook's gate decides first whether the crystallizer runs at all. To force the API path, `export CRYSTALLIZE_BACKEND=claude-api HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A` (or `B`, `C` or `D`) in the launching shell, before `claude` starts; to force the subscription in a session that passes the hook's gate, `export CRYSTALLIZE_BACKEND=claude-cli`. The hook reads no backend or lane setting from `.claude/end-session-wiki.json` and never turns the lane on itself, and a hook-spawned crystallizer inherits the launching shell's env unchanged. That holds when a session's own SessionEnd fires: a worker closed by `close-wrapped-worker.sh` never runs its own SessionEnd, and the chief's process pipes the payload into the hook instead, so that hook run has the chief's environment, not the worker's. The `crystallize` key comes before every other check: with `"crystallize": false` (this repo's setting) the hook returns before it reads any backend or lane setting, so none of the rest of this paragraph applies at session end. The hook `scripts/hooks/end-session-wiki.sh` asks `llm_backend_api_ready` before it spawns the crystallizer, whichever backend is set: it spawns only with `HIMMEL_API_LANE=on` and `HIMMEL_API_ACCOUNT` set to A, B, C or D. So at session end: a session that passes the gate spawns the crystallizer, on the API path unless `CRYSTALLIZE_BACKEND=claude-cli` picks the subscription; any other session, account `auto` or `CRYSTALLIZE_BACKEND=claude-cli` without the lane included, writes only the mechanical note and appends ONE line to its own log (`~/.claude/logs/end-session-wiki/<project>.log`), `crystallizer skipped: API lane not ready (llm_backend_api_ready) with HIMMEL_API_LANE=<value>, HIMMEL_API_ACCOUNT=<value>; accepted values: scripts/lib/llm-backend.sh; set them in the launching shell before claude starts`, where an unset value prints as `<unset>`. The subscription default therefore takes effect today through `backfill-sessions.sh --recrystallize` and `--reheal`, which follow the same backend rule: on the subscription they need a `claude` binary and a passing preflight (a `--dry-run` only counts and runs no preflight per note); on the API path they need the lane env; with neither available `--reheal` falls back to a mechanical re-render. A refusal after the gate (no credit, over the per-call budget, a skipped preflight) exits 0, also leaving the mechanical note. The spawn is fully detached (`scripts/lib/detach.sh`: `setsid` where available, else a backgrounded job released with `disown` so the hook's exit never waits for it) so it outlives the hook's process-group teardown; the hook never blocks on it and never exits non-zero because of it. Cost surface of the batch modes: `--limit` defaults to unbounded for `--recrystallize` and `--reheal` has no limit, each note is one call on the configured crystallizer model (see `crystallize_model`), so size a run with `--recrystallize --dry-run` first. On the subscription path each crystallized note also costs two usage preflights (the sweep's gate and the crystallizer's own), each a live usage fetch; a real `--recrystallize` run tests `--limit` before the preflight, so a note past the limit costs none, and it stops when the sweep's own availability check refuses (usage, backend or launcher) instead of asking again for every remaining note, saying so on stderr; a refusal at the crystallizer's own second preflight skips that one note and does not stop the sweep.

**Edit-confirmed flag.** The `crystallized` flag is owned by the script, not the LLM: it compares the note's hash before/after the lane call and sets `crystallized: true` only when the note actually changed (the prompt forbids touching the frontmatter, so any change is a body change). A no-op run (cap hit, refusal, budget exhausted, or a model that judged nothing needed changing) leaves the note byte-unchanged at `crystallized: false`; a real synthesis always flips it, so the flag can never be falsely set.

**Recursion guards.** The throwaway crystallizer session must not re-fire the session-end hooks. `crystallize-note.sh` exports two env vars into the spawned `claude`:

| Env var | Effect |
|---------|--------|
| `CLAUDE_END_SESSION_WIKI=0` | Silences this hook in the crystallizer subsession (no nested capture). |
| `HIMMEL_WHERE_ARE_WE=0` | Silences the where-are-we session-end refresh so a crystallizer subsession doesn't kick off a jira/gh/git ledger refresh. |

**Safety rails (best-effort).** The lane gate above and a missing or unreadable launcher fail closed (exit 2); any other unavailability leaves the mechanical note untouched and exits 0:

- **API lane off or no account** → refusal, exit 2, no fallback (see Mechanism).
- **Concurrency cap** (`CRYSTALLIZE_MAX_CONCURRENCY`, default 2) never piles up N simultaneous lane calls for N simultaneous session-ends; over the cap → skip.
- **Retry-read:** the crystallizer retries reading the note a few times before giving up.
- **Already crystallized** → no-op.

**Husk-skip (the empty-note gate).** A session with no salvageable content (no assistant text, no thinking/tool_use, no extracted commands) would render a content-free "Transcript unavailable" husk. The hook (and backfill) detect this (`HAS_CONTENT==0`; for a Codex or Antigravity session the live hook also needs `files_touched==0`, so a dirty checkout alone never forces a Claude Code husk, nor does a missing transcript) and **skip the write entirely**, logging `skipped: husk (no content)`. A thinking/tool-only session (real work, no final prose turn) is **not** a husk: its Summary surfaces the command activity instead.

### Disable crystallization

To keep mechanical capture without the crystallizer, set `"crystallize": false` in `.claude/end-session-wiki.json`. The mechanical note is then the final note. This is himmel's own setting. The hook's default, when the key is absent, is still `true`.

To turn it back on in your repo, set `"crystallize": true` or remove the key. The hook's own gate still applies (see [Which backend runs](#crystallization-llm-upgrade)), and every crystallized note costs one model call, so size the cost first. Pin a model with `"crystallize_model"`. The key covers only the session-end hook: `backfill-sessions.sh --recrystallize` and `--reheal` do not read it and still crystallize when you run them by hand.

### Reheal — recover existing husk notes

If husk notes already exist in a vault (e.g. captured before the husk-skip gate landed, or sessions whose crystallizer didn't run), `backfill-sessions.sh --reheal` recovers them. It scans the resolved vault's `sessions/**/*.md` for **husk notes**: frontmatter `crystallized` is not `true` **AND** the Raw Conversation contains `_Transcript unavailable._` **AND** Files Touched is `_None._`. It locates the matching transcript by `session_id` under `~/.claude/projects/*/`, and:

- if the transcript now has salvageable content → overwrites the note in place via the crystallizer (or, when `claude` is unavailable, a **mechanical re-render**, but only when the transcript has a final assistant prose turn, which is what clears the "Transcript unavailable" marker; a tool/thinking-only session can only be lifted by the LLM crystallizer);
- if the transcript is genuinely contentless, missing, or only mechanically un-liftable this run → leaves the husk as-is (a later run with `claude` available crystallizes it).

Idempotent: a healed (`crystallized: true`) note, and any note a mechanical pass can't lift, is left byte-unchanged on re-run (no rewrite loop). Inert husks persist; there is no auto-delete. See [`/luna-backfill --reheal`](../../.claude/commands/luna-backfill.md).

### Recrystallize — crystallize content-bearing notes `--reheal` skips

`--reheal` is **husk-only** (the three-part predicate above), so it skips a note that has a real Raw Conversation but is still `crystallized: false`, which is exactly the shape of a backfilled prose-session note (plain `backfill-sessions.sh` writes mechanical `crystallized: false` notes) and of an F1-affected live note. `backfill-sessions.sh --recrystallize` closes that gap: it crystallizes **any** note with `crystallized != true` that has a recoverable (content-bearing) transcript, not just husks. It is **LLM-only** (a mechanical re-render stays `crystallized: false`), so a missing `claude` skips rather than degrades.

- **`--limit N`** caps real crystallizations per run (token-cost guard; one `claude` run per note). Remaining notes recover on a later run (idempotent). Run **`--recrystallize --dry-run` first**: it reports the FULL recoverable count (ignores `--limit`) so you can size batches against the real cost.
- A long run is **observably-progressing**: a periodic `scanned X/total` heartbeat plus a per-note line as each crystallization lands print to stderr; the machine-parseable summary line stays on stdout. See [`/luna-backfill`](../../.claude/commands/luna-backfill.md).

So: **`--reheal`** for husks (contentless-looking notes captured before the husk-skip gate), **`--recrystallize`** for content-bearing-but-uncrystallized notes (backfilled prose sessions, the common case).

## Security note — log files contain raw transcript text

The hook writes diagnostic output to `~/.claude/logs/end-session-wiki/<project-slug>.log` and (during dry-run mode) the full rendered note including the `## Raw Conversation` callout that quotes the tail of your session transcript. Anything you typed into Claude (pasted credentials, API keys, secrets) can appear verbatim in those logs.

The log lives outside any repo (per-machine, keyed by project; see [Logs](#logs) below), so it can never end up committed. If you copy it off-disk for debugging, redact secrets first. The hook sets `umask 077` before creating anything, so the log directory/files are created owner-only (0700/0600) rather than inheriting a permissive shell umask.

## How to opt out

`CLAUDE_END_SESSION_WIKI` has three modes:

| Value | Capture |
|-------|---------|
| unset (default) | every session in every repo, unless that repo's config sets `"enabled": false` |
| `0` or `false` | nothing, in any repo |
| `opt-in` | only projects you list in `~/.claude/luna-vaults.json`, subject to the same repo opt-out |

Pick whichever control matches your scope.

**Env var (per-shell or per-session):**

```bash
# Disable for a one-off run:
CLAUDE_END_SESSION_WIKI=0 claude
```

Mode names are case-insensitive. `1` and `true` mean the default. `opt_in`, `optin` and `opt in` mean `opt-in`.
Any other value captures nothing, and the hook says which values it knows. An empty value counts as unset.

### Capture only chosen projects

Set `CLAUDE_END_SESSION_WIKI=opt-in` in your shell profile or in `~/.himmel/himmel.conf`. A value already in the process environment wins over the file. The `env` block of your user settings reaches Claude sessions only. Start a new session. Run `pwd -P` at each project root and add the resulting absolute paths to the top-level `opt_in` array in `~/.claude/luna-vaults.json`. Keep your existing vault mappings.

```json
{
  "vaults": { "notes": "/home/me/Notes" },
  "opt_in": ["/home/me/code/garden", "/home/me/code/atlas"]
}
```

A line covers that folder and every folder below it, so a session started in a subfolder is captured too. Write each line as an absolute physical path or start it with `~/`. A worktree outside the folder is not covered. The session's working folder must still be the folder it started in or lie below it. In this mode Antigravity sessions are captured only when a line covers the Himmel checkout. A closing slash on a line makes no difference; a line that is only `~/` or `/` selects nothing. Remove a line to stop capturing its folder, unless another line still covers it. A missing, empty or malformed list captures nothing. With the switch not set in the environment, a settings file the hook cannot read, including a link without a target, also captures nothing, and the log names it. A repo can still disable capture with `"enabled": false`. Setting it to `true` cannot add the repo to your list, but the Claude settings of a project you trust can still change the switch. Vault selection stays the same. `/end-session-wiki-setup` shows the path and leaves the list for you to edit.

### Repo config (persistent, per-repo)

Edit `.claude/end-session-wiki.json`:

```json
{
  "enabled": false,
  "dry_run": false,
  "min_duration_seconds": 60,
  "crystallize": true
}
```

Fields:

| Field | Type | Default | Effect |
|-------|------|---------|--------|
| `enabled` | bool | `true` | `false` → hook exits 0 after logging `skipped: config disabled` |
| `dry_run` | bool | `false` | `true` → render note to log file instead of writing to vault |
| `min_duration_seconds` | int | `0` | Sessions shorter than this are skipped; 0 skips none |
| `crystallize` | bool | `true` | `false` → never spawn the LLM crystallizer; the mechanical note is the final note. himmel ships `false`. See [Crystallization](#crystallization-llm-upgrade). |
| `crystallize_model` | string | _(absent)_ | Default model for the crystallizer (a model id string). Absent → the current Opus in the model list (`scripts/models/supported-models.json`). A `CRYSTALLIZE_MODEL` env var set in the launching shell **overrides** the config value (per-session operator switch, e.g. `CRYSTALLIZE_MODEL=claude-sonnet-5-6 claude`). |
| `crystallize_rules` | string | _(absent)_ | Path (a leading `~/` is expanded) to an operator rules/context file whose content is appended to the crystallizer prompt ("Additionally apply these operator rules…"). The file is **trusted operator input**: its content is interpolated verbatim into the crystallizer prompt, so only point it at a file you control. The content is wrapped between the literal delimiter lines `--- begin operator rules ---` and `--- end operator rules ---`, so a rules file whose own body contains those exact lines could confuse the prompt framing. Unreadable/missing → the crystallizer proceeds with no rules block (fail-open; the hook logs `crystallize_rules not readable`). Exported to the crystallizer as `CRYSTALLIZE_RULES_FILE`. |
| `vault_path` | string | `""` | Absolute path (a leading `~/` is expanded) to the Obsidian vault this repo's sessions are captured into. Empty → fall back to `vault`, then `LUNA_VAULT_PATH` env, then the default. See [Choosing the target vault](#choosing-the-target-vault) below. |
| `vault` | string | _(absent)_ | Vault **name** (not a path), e.g. `"salus"`. Distributable/safe to commit; resolved to a path per-machine (registry, then the `~/Documents/<name>` convention). An invalid or unresolvable name **skips** the capture rather than misrouting it. See [Choosing the target vault](#choosing-the-target-vault). |

A saved `write_order` key (`"disk-first"` or `"rest-first"`) from an older config is ignored: every note is written to disk.

Missing file → defaults applied (`enabled: true`, `dry_run: false`, `min_duration_seconds: 0`); `vault_path`/`vault` absent.

> **The file must be one valid JSON object.** A syntax error, a comment, an empty file or a non-object value (`null`, an array, a string) makes the hook **fail closed: it skips capture** for this repo. A leading UTF-8 byte-order mark is tolerated. With a `jq` that does not skip a BOM, every field except `vault_path` / `vault` falls back to its default, so `"enabled": false` and `"dry_run": true` would be ignored; save the file without one to be safe.

## Choosing the target vault

Your vault almost certainly does not live where the operator's does, and you may keep more than one (e.g. a general vault plus a project-specific one). The hook resolves the target vault in this order (**first match wins**):

1. **`vault_path` in `.claude/end-session-wiki.json`** (per-repo, absolute path): the most specific, highest priority. An absolute path is machine-specific, so prefer `vault` (below) for anything you commit and share. The path counts only when you have declared that vault yourself: an entry in `~/.claude/luna-vaults.json` (any name), your `LUNA_VAULT_PATH`, or a real vault (a folder with `.obsidian/`) anywhere below `~/Documents`. A vault that lies inside a git checkout, or in the repo whose config names it, needs the registry entry or `LUNA_VAULT_PATH`: such a folder can come with a clone. A vault kept in its own git repository (its root is the vault) still counts. That holds for every config, also one you wrote yourself; a path that is not declared, not absolute or that contains `..` **skips the capture**, and one line on stderr names the path and how to declare it. A repo that you have trusted in Claude Code can set `LUNA_VAULT_PATH` in its own project settings, just as it can bring its own hooks, so trust a repo only if you accept both.
2. **`vault` name in `.claude/end-session-wiki.json`** (per-repo, **distributable**): a vault *name* instead of a path, so the same committed config works on every machine. Resolved per-machine: first the operator registry `~/.claude/luna-vaults.json`, else the convention `~/Documents/<name>`. The convention target must be a real vault (contain an `.obsidian/` folder); a name that resolves to no real vault, or fails validation (1–64 chars, must match `[A-Za-z0-9._-]`, start alphanumeric, no `/` or `..`), **skips the capture rather than misrouting it** (logged as `skipped: vault …`). A config file that exists but is **not valid JSON** also skips (fail-closed) rather than falling through to the default, so a malformed config can't silently leak a sensitive repo's sessions into the general vault.
3. **`LUNA_VAULT_PATH` environment variable** (global): your default vault for everything that doesn't override it per-repo. The hook reads the **live process environment**, so set it in `~/.claude/settings.json`'s `env` block (what `/end-session-wiki-setup` and `scripts/adopt.sh` write, via `scripts/lib/wire-luna-vault.sh`) or export it from your shell profile. Putting it in the repo-root `.env` does **nothing** for this hook; that key is not bridged (see `.env.example`). A `settings.json` `env` value is applied at session start, so it takes effect for **new** sessions.
4. **Built-in default:** the `luna` vault: the `luna` entry in `~/.claude/luna-vaults.json` if you have one, else the `~/Documents/luna` convention. The bare convention is honored **only when it is a real vault** (contains an `.obsidian/` folder), so a stock luna install works with zero config. With no configured vault **and** no real `~/Documents/luna`, the hook **skips** (logged `skipped: vault unresolved …`) rather than materializing a phantom vault for someone who never set luna up. An explicit `luna` registry entry is honored as-is (no existence check), like `vault_path`.

`vault_path` configures a path (renaming/moving the vault means updating that path). `vault` configures a name and each machine resolves the path, so the same committed value works everywhere: an operator either follows the `~/Documents/<name>` convention (zero extra config) or maps the name in their registry.

**Set the target interactively** with the `/end-session-wiki-setup` command: run it from your code repo and it writes the value for you (any of the options above). The luna template setup (`templates/luna-second-brain/scripts/setup.sh`) prints the same options after a fresh install but doesn't write them. Or configure by hand. Each file must be one valid JSON object (JSON has no comments); a `.claude/end-session-wiki.json` that is not valid JSON, or not an object, skips capture.

`.claude/end-session-wiki.json`: capture this repo's sessions into a specific vault (absolute path):

```json
{ "vault_path": "~/Documents/my-vault" }
```

A vault outside `~/Documents` also needs its entry in `~/.claude/luna-vaults.json` (below) or has to be your `LUNA_VAULT_PATH`; `/end-session-wiki-setup` writes the config and the entry.

`.claude/end-session-wiki.json`: route by vault name (distributable, safe to commit):

```json
{ "vault": "salus" }
```

`~/.claude/luna-vaults.json`: per-machine name→path map, needed for a `vault` name that doesn't live at `~/Documents/<name>`, and for a `vault_path` outside `~/Documents` or inside a git checkout:

```json
{ "vaults": { "salus": "~/Documents/salus" } }
```

`~/.claude/settings.json`: global default vault for all repos (process env, applied at session start):

```json
{ "env": { "LUNA_VAULT_PATH": "/home/me/Documents/my-vault" } }
```

Set the variable with the helper or a direct export:

```bash
# write it into ~/.claude/settings.json with the helper (recommended)
bash scripts/lib/wire-luna-vault.sh ~/.claude/settings.json ~/Documents/my-vault

# …or export it from your shell profile before launching claude (NOT the repo .env)
export LUNA_VAULT_PATH=~/Documents/my-vault
```

The helper also wires the session end hook into the same settings file, as one `SessionEnd` entry for `end-session-wiki.sh`, so a vault install (`adopt.sh --profile all`, or `--profile luna --luna-target <vault>`, and the wizard's existing-vault step) needs no hand registration in the scope it installs to. `adopt.sh` writes to the target repo's `.claude/settings.json` by default (`--scope project`), which covers only that repo's sessions; `--scope user` writes `~/.claude/settings.json`, which covers every repo. `--profile core` does not wire the hook. The `export` line sets the vault only. The per-repo tiers of `/end-session-wiki-setup` pick the vault and do not register the hook, so for those, for another repo after a project-scope install, and for a machine installed before the install wired it, add the block in [new-machine.md](../setup/new-machine.md#7-end-session-wiki-hook-auto-capture-to-luna-vault).

## Logs

Path: `~/.claude/logs/end-session-wiki/<project-slug>.log`, **per-machine, outside any repo**. Registered at user scope, the hook fires in every repo a session runs in; registered at project scope, only in that repo. The log stays outside the repo either way: a repo-local log previously caused merge-conflict junk (and, in `dry_run` mode, leaked raw transcript text) into shared/synced repos. `<project-slug>` is the same cwd-encoding Claude Code uses for its own `~/.claude/projects/<slug>` dirs (path separators and `:` replaced by `-`), derived from `$CLAUDE_PROJECT_DIR` (falls back to `pwd`), so each repo still gets its own log file, just outside the repo tree. The directory is created automatically on first write.

Every hook invocation appends one line: `[<UTC-ISO timestamp>] <message>`. Messages include `wrote <path> (<ms>ms)`, `skipped: <reason>`, and `ERROR: <detail>` (for failed vault writes). In dry-run mode, the full rendered markdown is appended between `===` separators so you can inspect the exact note that would have been written.

**Rotation:** when the log exceeds 1 MB, it is renamed to `<project-slug>.log.old` in the same directory (overwriting any prior `.log.old`) and a fresh log begins on the next write. Only the two most recent files (`.log` + `.log.old`) are retained.

A `<project-slug>.degraded` marker left in that directory by an older version of the hook is removed on the next successful write.

## Inspecting captured notes

Notes live under `<luna-vault>/sessions/YYYY/MM/`. Default vault root: `$HOME/Documents/luna`, overridable per-repo with `vault_path` or `vault` in `.claude/end-session-wiki.json`, or globally with `LUNA_VAULT_PATH` (see [Choosing the target vault](#choosing-the-target-vault)).

Search across captured sessions with `qmd` over the vault's collection, or with `grep` in that folder. Filter by branch in the file path: `sessions/2026/05/2026-05-18-*-feat-end-session-wiki-*.md`.

## Connecting notes into the graph

The hook files each note but does not maintain an index, so a fresh capture is an *orphan* (no inbound links) and its `[[<repo>]]` preamble link dangles until a hub note exists. Run `scripts/sessions-reindex.sh` to fix both, idempotently:

```bash
bash scripts/sessions-reindex.sh                       # default ~/Documents/luna
bash scripts/sessions-reindex.sh --vault ~/Documents/salus
```

It regenerates `<vault>/sessions/_index.md` (links every session note → no orphans), lists the notes under `sessions/_archive/` in `sessions/_archive/_index.md` instead, and creates a `sessions/<repo>.md` hub for each repo that doesn't already resolve `[[<repo>]]` somewhere in the vault. Lean-invoke: run on demand after a batch of captures (or wire it into the clip-pipeline cadence).

## Disabling per-session

One-shot disable for a single Claude run, no config edit needed:

```bash
CLAUDE_END_SESSION_WIKI=0 claude
```

The env var takes precedence over the config file: `0` wins over a repo's `"enabled": true`. It is useful for throwaway exploration sessions or when you want to verify the hook's no-op path without editing repo state.
