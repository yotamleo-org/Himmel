---
description: Pick the vault the end-session-wiki hook writes to.
disable-model-invocation: true
argument-hint: (none — interactive)
---

Point the `end-session-wiki` SessionEnd hook (`scripts/hooks/end-session-wiki.{sh,ps1}`) at the right Obsidian vault. The hook resolves its target vault by precedence (**first match wins**):

1. per-repo `.claude/end-session-wiki.json` **`vault_path`** (absolute), only for a vault the user has declared: an entry in `~/.claude/luna-vaults.json`, `LUNA_VAULT_PATH`, or a folder with `.obsidian/` below `~/Documents`
2. per-repo `.claude/end-session-wiki.json` **`vault`** NAME → operator registry `~/.claude/luna-vaults.json` → else convention `~/Documents/<name>` (must contain an `.obsidian/` marker)
3. global **`LUNA_VAULT_PATH`** env — read from the **live process environment**, so it must come from `~/.claude/settings.json`'s `env` block or your shell profile. The repo-root `.env` is **not** bridged for this hook; a value written there is never seen.
4. default — the `luna` entry in `~/.claude/luna-vaults.json` if present, else **`~/Documents/luna`**

A leading `~/` is expanded. An invalid/unresolvable `vault` name, or a config that isn't a valid JSON object, **fails closed** (skips the capture, never misroutes). Full options + examples: [`docs/luna/end-session-wiki.md`](../../docs/luna/end-session-wiki.md) ("Choosing the target vault").

A vault install (`adopt.sh --profile all`, or `--profile luna --luna-target <vault>`, and the wizard's existing-vault step) already wires the session end hook, as one `SessionEnd` entry. `adopt.sh` writes it to the target repo's `.claude/settings.json` by default (`--scope project`), which covers only that repo's sessions; `--scope user` writes `~/.claude/settings.json`, which covers every repo. The GLOBAL choice below wires it there too. BY-NAME and BY-PATH pick the vault and do not register the hook, so in a repo the hook does not cover, add the block in [`docs/setup/new-machine.md`](../../docs/setup/new-machine.md) (section 7).

Run this from the **code repo** whose sessions you want captured. Be idempotent — re-running should update, not duplicate.

## Steps

1. **Ask how to target the vault** — three choices:
   - **BY-NAME (recommended, distributable)** — best when the config is committed/shared (the same repo on another machine still works). You configure a *name*; each machine resolves it to a path. Go to step 2a.
   - **BY-PATH (this repo, absolute)** — a concrete absolute path for *this* repo only. Machine-specific, so don't commit it if the repo is shared. Go to step 2b.
   - **GLOBAL (every repo)** — your default vault for all repos via `LUNA_VAULT_PATH`, persisted in `~/.claude/settings.json`'s `env` block. Go to step 2c.

2a. **By name.**
   - Ask for the **vault name** (e.g. `salus`). Validate: 1–64 chars, `[A-Za-z0-9._-]`, must start alphanumeric, no `/` or `..`. Reject otherwise.
   - Resolve the name to a path: if `~/Documents/<name>/.obsidian/` exists, that's the convention target — **no registry entry needed**. Otherwise ask for the absolute vault path (or `~/`-prefixed) and write the mapping into `~/.claude/luna-vaults.json`, preserving existing entries:
     `jq '.vaults = ((.vaults // {}) + {($n): $p})' --arg n "<name>" --arg p "<path>"` (create the file as `{ "vaults": { "<name>": "<path>" } }` if absent). The path should contain an `.obsidian/` marker.
   - Merge `"vault": "<name>"` into this repo's `.claude/end-session-wiki.json`, preserving existing keys: `jq '. + {vault: $n}' --arg n "<name>"`. Create as `{ "vault": "<name>" }` if absent.

2b. **By path (this repo only).** Ask for the absolute path (default `~/Documents/luna`); expand a leading `~/`; validate the dir exists and contains `.obsidian/` — if not, report and stop. Merge `"vault_path": "<path>"` into `.claude/end-session-wiki.json`, preserving existing keys: `jq '. + {vault_path: $p}' --arg p "<path>"`. Create as `{ "vault_path": "<path>" }` if absent.

   Then declare the vault, because an undeclared `vault_path` skips the capture. Unless a value in `~/.claude/luna-vaults.json` already is this path, write the mapping there, preserving existing entries, the same way as in 2a:
   `jq '.vaults = ((.vaults // {}) + {($n): $p})' --arg n "<name>" --arg p "<path>"` (create the file as `{ "vaults": { "<name>": "<path>" } }` if absent). Take the vault folder's name as `<name>`, made valid by the rule in 2a. If that name already maps to another path, ask for a different one; never overwrite an entry. Do not use the name `luna` unless the user wants this vault as the default for every repo.

2c. **Global.** Ask for the absolute path (default `~/Documents/luna`); expand + validate as in 2b. Persist the **expanded** path as `env.LUNA_VAULT_PATH` in the user settings file `~/.claude/settings.json` — that is the process-env mechanism the resolver reads (step 3 above). Do **not** write it to the repo-root `.env`: that file is not bridged for this hook, so the hook would never see it (`.env.example` says so, and it's the wrong scope anyway — `.env` is per-repo, this tier is every repo).

   Use the existing helper rather than hand-editing the JSON — it is idempotent, atomic (temp + `mv`), and preserves every other key (`HIMMEL_REPO`, `statusLine`, …); it refuses to overwrite a settings file that isn't valid JSON. Resolve the himmel checkout first, since this command runs from *your* code repo:

   ```bash
   # Resolve the himmel checkout: $HIMMEL_REPO -> canonical install paths -> error.
   # NOTE: deliberately NO `git rev-parse --show-toplevel` fallback, unlike
   # /himmel-ops:himmel-update's otherwise-identical resolver. This command is documented as
   # run from ARBITRARY code repos, so accepting the current repo as the himmel
   # checkout merely because it contains scripts/lib/wire-luna-vault.sh would let
   # a hostile clone supply the script we then execute — with ~/.claude/settings.json
   # as its argument. Trusted locations only; fail closed.
   REPO="${HIMMEL_REPO:-}"
   if [ -z "$REPO" ] || [ ! -f "$REPO/scripts/lib/wire-luna-vault.sh" ]; then
     REPO=""
     for c in "$HOME/Documents/github/himmel" "$HOME/Documents/github/Himmel" "$HOME/github/himmel" "$HOME/github/Himmel"; do
       [ -f "$c/scripts/lib/wire-luna-vault.sh" ] && { REPO="$c"; break; }
     done
   fi
   [ -n "$REPO" ] && [ -f "$REPO/scripts/lib/wire-luna-vault.sh" ] || { echo "ERR: cannot locate himmel checkout — set HIMMEL_REPO to your himmel clone" >&2; exit 1; }

   bash "$REPO/scripts/lib/wire-luna-vault.sh" "$HOME/.claude/settings.json" "<expanded-path>"
   ```

   A `settings.json` `env` block is applied at **session start**, so say plainly that the value takes effect for **new** sessions — the current session keeps whatever vault it started with. (For a one-off in the current shell, `export LUNA_VAULT_PATH="<expanded-path>"` before launching `claude`.)

   **Legacy `.env` cleanup — tell the operator, don't go read the file.** An earlier version of this step wrote `LUNA_VAULT_PATH=` into the repo-root `.env`. That line is inert for the capture hook, but it is not inert everywhere: `/himmel-ops:himmel-update`'s luna-template step still bridges the key from `.env`, and a bridged value only loses to a value already live in the environment. So a **standalone** `himmelctl update` from a plain shell (no Claude session, nothing exporting the new value) would upgrade the old vault. Advise removing or updating that stale line. Do not grep for it yourself — the `block-read-secrets` guard hard-blocks any Bash command whose text contains a `.env` path.

3. **Report.** State exactly what you wrote (which file, which key), which precedence tier now wins for this repo, and the absolute vault path sessions will land in. For BY-NAME, show both the repo `vault` key and how the name resolved (registry entry or `~/Documents/<name>` convention). For GLOBAL, name `~/.claude/settings.json` → `env.LUNA_VAULT_PATH`, then read that file's `SessionEnd` entries: name the one for `end-session-wiki.sh` if it is there, otherwise say the hook is not wired (the helper only warns when wiring fails) and point to section 7 of `docs/setup/new-machine.md`. Repeat the **new sessions only** caveat.

4. **Offer a capture mode.** Explain that leaving `CLAUDE_END_SESSION_WIKI` unset captures by default and `0` disables capture everywhere. For chosen projects only, show the user how to set `CLAUDE_END_SESSION_WIKI=opt-in` in their shell profile or `~/.himmel/himmel.conf` for new sessions.
   - Show the output of `pwd -P` in the project root and how the user can add that path to the top-level `opt_in` array in `~/.claude/luna-vaults.json`, keeping any existing vault mappings. A line covers the folder and every folder below it, not a worktree outside it. Removing the line stops capture unless another line still covers the folder.
   - Never edit the list. A project's `"enabled": false` still blocks capture. A project's capture settings cannot add it to the list; the Claude settings of a trusted project can still change the switch.
