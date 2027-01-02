# End-session notes in detail

Every session of a project with a notes vault leaves a note. What that gives you, and how to keep a session out, stands in [luna: your second brain](README.md#what-a-note-holds-and-how-to-keep-a-session-out). This page holds the details: who writes the note, every switch, and how the vault is chosen.

## What it does

Two writers make the same note. For Claude Code in a terminal it is a hook, `scripts/hooks/end-session-wiki.sh`, which runs when a session ends. Codex runs the same hook after each turn, once you have approved it there. For everything else it is [the job for T3 Code and terminals](#sessions-in-t3-code-and-in-a-terminal), which needs no approval and covers Codex too. A vault install wires the hook. The note goes to `<vault>/sessions/YYYY/MM/YYYY-MM-DD-HHMM-<repo>-<branch>.md`, straight to disk: no web call and no API key. A model touches it only when your shell is set up for [paid API calls](#crystallization-llm-upgrade). The hook is silent when it worked and never holds up the end of a session.

A note has frontmatter and six sections: Summary, Decisions, Files Touched, Commands, Follow-ups, Raw Conversation ([every field](end-session-wiki-schema.md)). What to expect, so that a thin note does not look like a fault:

- An empty section says `_None._`. Decisions and Follow-ups hold only what could be read from the session; fill them in when a session mattered.
- Summary is the start of the last answer. Without one it is the last text before, then the commands.
- Files Touched lists what the session edited with its tools, also an edit that was refused, then the commits made on the branch since it began (at most 20, also those of another session in the same checkout). Files somebody else left changed are not listed.
- For Codex and Antigravity, Files Touched is the difference to the last commit, without commits.
- A session without any content gets no note. A session in a folder marked to stay out of the notes gets none either, and the hook says so in one line.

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

## Crystallization (LLM upgrade)

A model can rewrite Summary, Decisions, Files Touched and Follow-ups of a note, and add a section with lessons. In himmel's own repo this is **off** (`"crystallize": false`): a measured eval found that such notes did no better than the plain ones. A note that says `crystallized: false` is complete, not a failure.

| You want | Do this |
|---|---|
| it off in your repo | `"crystallize": false` in `.claude/end-session-wiki.json` |
| it on | remove the key or set `true` (the default), and set the two variables below. Each note then costs one model call |
| another model | `"crystallize_model"`, or `CRYSTALLIZE_MODEL` for one session |

**When it runs at the end of a session.** Only with `HIMMEL_API_LANE=on` and `HIMMEL_API_ACCOUNT` set to A, B, C or D in the shell that started `claude`. Otherwise the plain note stays and the log gets one line, `crystallizer skipped: API lane not ready`. It runs in the background and never holds up the session. A worker closed by `close-wrapped-worker.sh` is written by the chief's process, so the chief's environment counts.

**What it runs on.** `CRYSTALLIZE_BACKEND` decides: `claude-cli` (or `cli`) is your subscription, `claude-api` (or `api`) is API credit, and any other value is refused with exit 2. Without it, `HIMMEL_API_LANE=on` means API credit, else the subscription. `scripts/luna/crystallize-note.sh` does the work:

- On the subscription it looks at your usage first and skips quietly unless there is room. It removes every provider and API key variable from the call, and refuses when one is left.
- On API credit it needs the lane, the account above and the launcher `scripts/api-lane/claude-api.sh`, else it exits 2. A failed call goes to the subscription only if you set `HIMMEL_API_FALLBACK=on`.
- When it only skips a note (too many at once, no room in your usage, already rewritten), it exits 0.
- The model gets the tools Read and Edit only. One call ends at `CRYSTALLIZE_MAX_BUDGET_USD` (1.00), and on the subscription also after `CRYSTALLIZE_TIMEOUT_SECS` (600, needs a `timeout` program). At most `CRYSTALLIZE_MAX_CONCURRENCY` (2) run at once.
- The script, not the model, sets `crystallized: true`, and only when the text really changed. The rest of the frontmatter and the raw conversation stay as they are.
- It starts its own session with `CLAUDE_END_SESSION_WIKI=0` and `HIMMEL_WHERE_ARE_WE=0`, so that session writes no note and refreshes nothing.

### Notes that already exist

`scripts/luna/backfill-sessions.sh` has two sweeps. They ignore the `crystallize` key, and running one again changes no finished note. All flags: [`/luna-backfill`](../../.claude/commands/luna-backfill.md).

- `--reheal` repairs **empty** notes ("Transcript unavailable", no files) whose transcript can still be found. With a model each note costs one call, and it has no limit, so count with `--reheal --dry-run` first. Without a model it writes the plain note again, if the session had a last answer.
- `--recrystallize` rewrites every note with content that is still `crystallized: false`. It needs a model. Run `--recrystallize --dry-run` first: it counts the notes, and each costs one call. `--limit N` caps a run; it stops by itself when usage runs out.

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

You can keep more than one vault. The first of these that is set wins:

1. **`vault_path` in `.claude/end-session-wiki.json`** (per-repo, absolute path): the most specific, highest priority. An absolute path is machine-specific, so prefer `vault` (below) for anything you commit and share. The path counts only when you have declared that vault yourself: an entry in `~/.claude/luna-vaults.json` (any name), your `LUNA_VAULT_PATH`, or a real vault (a folder with `.obsidian/`) anywhere below `~/Documents`. A vault that lies inside a git checkout, or in the repo whose config names it, needs the registry entry or `LUNA_VAULT_PATH`: such a folder can come with a clone. A vault kept in its own git repository (its root is the vault) still counts. That holds for every config, also one you wrote yourself; a path that is not declared, not absolute or that contains `..` **skips the capture**, and one line on stderr names the path and how to declare it. A repo that you have trusted in Claude Code can set `LUNA_VAULT_PATH` in its own project settings, just as it can bring its own hooks, so trust a repo only if you accept both.
2. **`vault` name in `.claude/end-session-wiki.json`** (per-repo, **distributable**): a vault *name* instead of a path, so the same committed config works on every machine. Resolved per-machine: first the operator registry `~/.claude/luna-vaults.json`, else the convention `~/Documents/<name>`. The convention target must be a real vault (contain an `.obsidian/` folder); a name that resolves to no real vault, or fails validation (1–64 chars, must match `[A-Za-z0-9._-]`, start alphanumeric, no `/` or `..`), **skips the capture rather than misrouting it** (logged as `skipped: vault …`). A config file that exists but is **not valid JSON** also skips (fail-closed) rather than falling through to the default, so a malformed config can't silently leak a sensitive repo's sessions into the general vault.
3. **`LUNA_VAULT_PATH` environment variable** (global): your default vault for everything that doesn't override it per-repo. The hook reads the **live process environment**, so set it in `~/.claude/settings.json`'s `env` block (what `/end-session-wiki-setup` and `scripts/adopt.sh` write, via `scripts/lib/wire-luna-vault.sh`) or export it from your shell profile. Putting it in the repo-root `.env` does **nothing** for this hook; that key is not bridged (see `.env.example`). A `settings.json` `env` value is applied at session start, so it takes effect for **new** sessions.
4. **Built-in default:** the `luna` vault: the `luna` entry in `~/.claude/luna-vaults.json` if you have one, else the `~/Documents/luna` convention. The bare convention is honored **only when it is a real vault** (contains an `.obsidian/` folder), so a stock luna install works with zero config. With no configured vault **and** no real `~/Documents/luna`, the hook **skips** (logged `skipped: vault unresolved …`) rather than materializing a phantom vault for someone who never set luna up. An explicit `luna` registry entry is honored as-is (no existence check), like `vault_path`.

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

The log is `~/.claude/logs/end-session-wiki/<project-slug>.log`, outside every repo, readable only by you. The slug is the project's path with `-` for each separator, as in `~/.claude/projects`. Each run adds one line: `wrote <path>`, `skipped: <reason>` or `ERROR: <detail>`. Over 1 MB the log becomes `<project-slug>.log.old`, and only that one older file is kept.

**With `dry_run` the log holds the whole note, and with it the end of your conversation, also a key you typed there.** Take secrets out before you share it.

## Connecting notes into the graph

The hook files each note but does not maintain an index, so a fresh capture is an *orphan* (no inbound links) and its `[[<repo>]]` preamble link dangles until a hub note exists. Run `scripts/sessions-reindex.sh` to fix both, idempotently:

```bash
bash scripts/sessions-reindex.sh                       # default ~/Documents/luna
bash scripts/sessions-reindex.sh --vault ~/Documents/salus
```

It regenerates `<vault>/sessions/_index.md` (links every session note → no orphans), lists the notes under `sessions/_archive/` in `sessions/_archive/_index.md` instead, and creates a `sessions/<repo>.md` hub for each repo that doesn't already resolve `[[<repo>]]` somewhere in the vault. Lean-invoke: run on demand after a batch of captures (or wire it into the clip-pipeline cadence).
