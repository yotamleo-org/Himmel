# Codex profiles in T3 Code

A Codex thread in T3 Code can start on `codex_design` or `codex_creative`: the same motion, 3D,
diagram, slide and video skills as the Antigravity design and creative profiles
(`docs/internals/t3-antigravity-profiles.md`), plus a GPT prompting guide in place of the Gemini one.

Both profiles are UI and media profiles (`uiProfile: true`). Each carries a `purpose` string in
`scripts/codex/codex-profiles.json`, printed by `codex-profiles.sh --purposes` and shown in the T3
instance name. A Minerva spec or plan goes to plain `codex`, whose default plugin set
(`scripts/codex/himmel-plugin-set.conf`) includes `lean-skills` for it.

The other Claude role profiles have generated entries (below).

## Generated entries

`node scripts/lanes/profile-matrix.mjs --write` writes an entry marked `generated: true` for every role the
matrix gives a Codex cell (`docs/profiles-matrix.md`); `--check` fails on a hand edit. A generated entry names
no `fromAgy`:

| key | meaning |
|---|---|
| `fromProfiles` | the Claude roles to carry, from `scripts/lanes/plugin-profiles.json` |
| `resolve` | `role`: base minus drop, plus enable, plus floor. `addon`: enable only |
| `skillAllow`, `allowPluginSkills` | `role` only: the Antigravity worker's skill list, plus every skill of the role's own plugins |
| `expectedSkills` | Plugin skills the matrix expects after filtering. `--check` lists missing names and T3 skips the affected role. `--apply` warns and installs the available skills. Install the plugin that supplies the missing skills and run `--apply` again. |
| `sandbox` | `read-only` only; the instance `launchArgs` then carry `-c sandbox_mode="read-only"` |

`codex-profiles.sh` resolves these through `scripts/t3/lib/profile-skills.sh`, the resolver the Antigravity
profiles use, and never calls `antigravity-profiles.sh` for them. Its own `--apply` fetches their pinned
checkouts and links their root skills under the shared cache (`HIMMEL_AGY_SKILL_CACHE`, default
`~/.himmel/cache/agy-skills`). `${HIMMEL_REPO}` in an MCP server is this checkout.

## The shared Codex home

Plain Codex and every role use one home and one sign-in. The installer uses `CODEX_HOME` when
set and `~/.codex` otherwise. It copies all registry role skills to `skills/himmel-roles/` once.
It rewrites the Claude root references in those copies. Two roles can share a skill folder
when the copies have the same content. User and project skills with the same name stay available.

The installer adds a marked block at the end of `config.toml`. Each entry disables a role skill by the absolute path to its `SKILL.md`.
The end marker is a comment on the last value, so Codex can append a table after it and can
edit existing tables in place. The start marker holds the checksum. If it differs, the
installer reports the lines to inspect. Move foreign entries out of the block and restore the
managed lines from a backup before retrying. Inline `skills` settings, a symlinked config and
a config that changed during preparation are refused.

The installer replaces the config atomically and keeps its mode and up to five timestamped
backups beside it. Replacing an existing file requires a filesystem supporting atomic
exchange with Linux `renameat2` or macOS `renamex_np`. If a setting changes during publication,
the installer stops and keeps the edit in a pending backup outside the five-file rotation.
It restores the edit when its own replacement is still present or the removed path is still
absent. Check the reported paths before retrying. A new file has mode 600.
The installer switches the skills off before publishing the
copies. A role's `launchArgs` enable its skills by those same paths when it starts.

## Read-only entries

A generated entry for a role that may not write (`auditor`, `lane-review`) launches with
`-c 'sandbox_mode="read-only"'`. That sandbox gives shell commands no network, so the Jira command line and
`gh` fail there, or ask for approval to run outside it. The read-only limit itself is not yet proven under
T3's runtime mode: a full-access thread runs without the sandbox. Sweep row R4 decides it.

## The skills

A hand entry's skill set is the Antigravity profile's, resolved by
`scripts/t3/antigravity-profiles.sh --resolve --profile <fromAgy>` (`<skill dir><TAB><name>` lines),
minus `dropSkills`, plus `localSkills`. `scripts/codex/codex-profiles.json` holds, per profile:

| key | meaning |
|---|---|
| `fromAgy` | the Antigravity profile whose skills to carry |
| `dropSkills` | names to leave out: `gemini-prompting`. The Higgsfield skills (`higgsfield-generate`, `higgsfield-faceless-video`) are kept: the Higgsfield command line account and model listing work from Codex |
| `requireSkills` | names every profile must carry, including `gpt-prompting`, `higgsfield-generate`, `higgsfield-faceless-video`, `higgsfield-prompting`, and `cook` on `creative`. An unresolved required skill makes `--apply`, `--smoke` and an installed role's `--check` exit 2. A role that has yet to be installed reports `NOT OK` and exits 1 under `--check`, with the resolver diagnostic on stderr. A missing installed skill makes `--check` report drift and exit 1. A managed skill missing from the `codex debug prompt-input` list fails `--smoke`. |
| `localSkills` | `{path, include}` skills from this repo; `scripts/codex/profile-skills/skills/gpt-prompting` |
| `mcpServers` | servers passed in `launchArgs`: `{url}` or `{command, args}`; names are bare TOML keys, values carry no `'`, newline or backslash |

`--resolve` fails closed: a name in the Antigravity profile's `skillAllow` that no installed plugin, `pinnedSkills`
entry or `rootPinnedSkills` entry supplies exits 2 and names it, with nothing printed. `rootPinnedSkills`
(`{repo, commit, name, license}` in `scripts/t3/antigravity-profiles.json`) is a skill whose `SKILL.md` sits at the top of
a pinned repository, as `cook` does (`Leonxlnx/cook` at the reviewed sha in `marketplace/.claude-plugin/marketplace.json`).
`--apply` of the Antigravity profile fetches that sha like any pin; the `SKILL.md` name must equal `name`. The Codex copy
leaves out the checkout's `.git`.

`gpt-prompting` covers developer-versus-user instructions, plan before edit, a result-first report with its proof
and, in `references/`, the per-model notes and a seven-point UI check (layout, hierarchy, spacing,
contrast, responsive states, motion, fidelity) with a screenshot before "done".

A pinned skill checkout (for example `gemini-frontend-design`, the Remotion skills) comes from the
Antigravity cache. Run `bash scripts/t3/antigravity-profiles.sh --apply --profile <fromAgy>` first if
it is not fetched; `--apply` here refuses (rc 2) and `--check` says `pinned skill checkout not fetched`.

## Commands

- `--list` prints the role names. `--purposes` prints their purposes.
- `--dry-run` prints the status, skill folders and launch arguments for the selected roles.
- `--apply` installs the complete registry. A check or launch can select one role.
- `--check` prints `OK codex_<role>` or `NOT OK codex_<role>; <reason>`. It also reports
  any old role homes it finds.
- `--instance <role>` prints JSON with just `launchArgs`. T3 splits each single-quoted
  `-c` value as one argument. The skill switch comes first, then MCP settings and any
  read-only setting. The provider writer preserves operator sandbox and approval options
  after the generated arguments. A role that requires read-only keeps that restriction.
- `--smoke` renders prompts from this repo in a disposable home. It links only the settings, hooks, rules,
  plugins, skills and `AGENTS.md` of the installed Codex home, never a sign-in or state file.
  It checks the skill paths for plain Codex and each enabled T3 entry with its launch arguments.
  A skill budget omission or a missing skill from the enabled `himmel-ops@himmel` plugin fails smoke.
  The role's MCP commands must be on PATH.
- `--remove` removes the shared directory and its config block after checking the checksum and parsing
  the remaining TOML. It preserves a newline when the lines before and after the block need one.
  It removes an originally absent config if it would otherwise be empty.

The installer uses Bash 3.2+, jq, git and Python 3 with `tomllib` or `tomli`.

## Station setup

Fetch any missing pins using the command printed by the installer, then run:

```bash
bash scripts/codex/codex-profiles.sh --apply
bash scripts/t3/provider-instances.sh --apply --settings-file ~/.t3/userdata/settings.json
bash scripts/codex/codex-profiles.sh --smoke --profile design --profile creative
```

Sign in once with plain Codex. The T3 provider installer preserves the config of entries with old
custom homes and updates their worker mark, temp directory and label as usual.
To migrate an old role, remove its entry from T3 settings and run the provider
installer again. The old directory stays available. Add the printed role IDs to
`.t3.instance_narrow` in `~/.himmel/config.json` if you use that list.

Run the installer without a moved `CODEX_HOME` on a station that uses T3 Code: it would install the role
skills in that home, and the T3 settings writer refuses to run there
(`docs/internals/t3-provider-instances.md`, "Inputs it takes only from the primary checkout").

## Tests

Run `bash scripts/codex/test-codex-profiles.sh` and `bash scripts/t3/test-provider-instances.sh`
for fixture coverage. `bash scripts/codex/test-codex-skill-switch.sh` also exercises Codex
CLI and app-server behavior and Codex's own config writes in disposable homes. It fetches Codex
from npm and skips without a network. Set `CODEX_BIN` to use an installed Codex binary.
