# Codex profiles

`scripts/codex/codex-profiles.sh` lets T3 Code start a Codex thread on the same skills as an
Antigravity profile: a `codex_<profile>` provider instance (`codex_design`, `codex_creative`)
whose threads see that profile's skills and MCP servers. Setup: `docs/setup/codex.md`.

## Why a plugin

T3 gives every non-default Codex instance its own `auth.json` (a private shadow home) and shares
everything else with the Codex home, including `config.toml`, `hooks.json`, `skills` and `plugins`.
Codex has no setting that adds a skill folder, so skills cannot differ per instance by file layout.
The one per-instance lever is the instance's `launchArgs`, which T3 passes to `codex app-server` and
which accept `-c key=value`. So each profile's skills ship as one generated plugin,
`himmel-<profile>@himmel-codex-profiles`, that stays **disabled** in `config.toml`; the instance's
launch arguments enable it for that instance's threads only. The default `codex` instance never sees it.

## Registry

`scripts/codex/codex-profiles.json`: a top-level `rewriteSkills` list and, per profile:

- `fromAgy`: the Antigravity profile to start from. The script runs
  `antigravity-profiles.sh --resolve --profile <name>`, which prints `<directory><TAB><name>` for every
  skill that profile resolves and nothing else. It writes and fetches nothing; a missing pinned skill
  cache exits 2, so run `antigravity-profiles.sh --apply` first.
- `dropSkills`: names removed from that set. A name that matches nothing is noted on stderr.
- `localSkills`: `[{path, include}]`, skills in this repo (`scripts/codex/profile-skills/skills`).
- `mcpServers`: written to the plugin's `.mcp.json` in Codex's shape (`type` and `url` for http, `command`
  and `args` for stdio). `optionalMcpServers`: the same, each skipped with a note when its `command` is
  not on PATH.
- `enablePlugins`: other plugins (`name@marketplace`) the instance enables beside the profile plugin.

A malformed registry, or a profile named `relay` or ending `_relay`, exits 2.

## Profiles

| Profile | Instance | Skills |
|---|---|---|
| `design` | `codex_design` | the Antigravity `design` set minus `gemini-prompting`, `higgsfield-generate` and `higgsfield-faceless-video`, plus `gpt-prompting` |
| `creative` | `codex_creative` | the Antigravity `creative` set minus the same three, plus `gpt-prompting` |

Both enable the Higgsfield app plugin (`app-6a3293e129088191abf0875820e839da@openai-curated-remote`).
`higgsfield-generate` and `higgsfield-faceless-video` run the paid `higgsfield generate` command line,
which cannot spend free generations; the app plugin's own skill and tools do. `gpt-prompting`
(`scripts/codex/profile-skills`, a minimal plugin so the unwired-file gate accepts it) is the GPT
counterpart of `gemini-prompting`, with the same Higgsfield codec rule: `grok_video_v15` plays as H.264
in Linux Chromium, `seedance_2_5` is HEVC and needs `ffmpeg -c:v libx264 -pix_fmt yuv420p`.

## The generated plugin

`${HIMMEL_CODEX_PROFILE_ROOT:-$HOME/.himmel/codex-profiles}` holds
`.claude-plugin/marketplace.json` and, per profile, `plugins/himmel-<profile>/` with
`.claude-plugin/plugin.json` (version `0.1.<checksum of the folder>`, so a changed skill is a new build),
`skills/<name>/` and `.mcp.json`.

**Copied, never linked.** Every skill is copied (`cp -RP`), because plugin install is not shown to follow
symlinks (ASSUMED until the live check). A skill folder that holds a symlink is refused (rc 2).

The `design` set holds one skill whose folder is a version hash (`ai-image-prompts` is a root-level skill
in its plugin, so the copy keeps the hash as its folder name). Codex names a skill from its frontmatter, so
the folder name is cosmetic (ASSUMED); the hash changes with the upstream version, and `--check` then asks
for an `--apply`.

**No hooks.** The plugin has no `hooks` folder or key, and a frontmatter `hooks:` block is removed from
every copied `SKILL.md`. Hooks come from the project's `.codex/hooks.json`, which loads in any Codex home.

**Rewritten.** For the skills named in `rewriteSkills` (`taste-skill`, `diagram-design`) the `.md` files are
rewritten: `$CLAUDE_PLUGIN_ROOT/skills/<name>` and `$CLAUDE_SKILL_DIR` become `<skill folder>`,
`$CLAUDE_PROJECT_DIR` becomes `<project folder>`, `~/.claude/` becomes `~/.codex/` and `.claude/` becomes
`.agents/`. Other files, such as example HTML, are copied as they are. `taste-skill` also loses its Claude
Stop hook. Every other skill is copied verbatim; `impeccable` keeps its `AskUserQuestion` text, which Codex
reads as prose.

## Modes

`--dry-run` (default), `--apply`, `--check`, `--smoke`, `--list`, `--launch-args <profile>` and
`--exec <profile> [-- <codex arguments>]`, each with `--profile` to limit to one profile.

`--apply` builds every selected plugin first and writes nothing if one fails. Then, in order: the plugin
folder under the root, `marketplace.json` (listing every plugin folder present), `codex plugin marketplace
add` when the marketplace is not registered, `codex plugin add` (after `codex plugin remove` when an older
build is installed) and `[plugins."himmel-<profile>@himmel-codex-profiles"] enabled = false` in
`${CODEX_HOME:-$HOME/.codex}/config.toml`. The edit keeps the file's mode and goes through a symlinked
`config.toml` in place. It is a line edit that is kept only after `python3` (3.11 or newer, `tomllib`)
parses the old and the new file and finds the new one equal to the old plus `enabled = false` for that one
plugin; otherwise `--apply` stops with rc 2 and the file as it was, and the table is fixed by hand (a header
or string form the line edit cannot handle, such as `["plugins"."<id>"]`, lands here). `--check` and
`--smoke` read the file through the same parser, and report it unreadable without one. Run it from the
primary checkout after a merge.

`--check` prints `OK codex_<profile>` (rc 0) or `NOT OK codex_<profile>; <reason>...` (rc 1): the plugin
folder equals what `--apply` would generate now, the marketplace and plugin are installed at that build, and
`config.toml` has the plugin disabled. A skill that cannot be built is a reason, not an abort.

`--smoke` prints one PASS, FAIL or INFO line per link:

- `plugin`: the `--check` result.
- `skills`: `codex debug prompt-input` with the launch arguments must list every profile skill and every
  himmel-ops skill, and no "skills context budget was exceeded" warning. Codex caps the skill list by a token
  budget, so a profile that grows too large drops skills; trim `dropSkills` or the source profile.
- `hooks`: `.codex/hooks.json` must have a PreToolUse entry whose matcher accepts `Read` and that runs
  `block-read-secrets.sh`, and a control read of the shadow `auth.json` through
  `.codex/codex-hook-adapter.sh` must be denied.
- `instance` and `allowlist`: T3's `settings.json` has an enabled `codex_<profile>` with this profile's
  launch arguments, and `.t3.instance_allowlist` in `~/.himmel/config.json` names it.
- `plugin` (INFO, one per `enablePlugins` entry): whether `codex plugin list` shows it installed.
- `login` (INFO): whether the instance already has its own sign-in. The file is never opened.

## The instance

`scripts/t3/provider-instances.sh` adds `codex_<profile>` only when `--check --profile <profile>` prints `OK`
(`provider-instances.sh --apply --settings-file <T3 settings.json>`), with
`{"driver":"codex","displayName":"Codex (<profile>)","enabled":true,"config":{"launchArgs":"..."}}`. It
never edits an existing codex entry or the built-in `codex`, makes no `_relay` copy, and prints the new id
among the allowlist lines to paste. The launch arguments are
`-c plugins."himmel-<profile>@himmel-codex-profiles".enabled=true`, then the same for each `enablePlugins`
entry. T3 splits `launchArgs` like a shell, so Codex receives `plugins.<id>.enabled=true`.

A `launchArgs` on any instance that carries `--dangerously-bypass-approvals-and-sandbox`,
`--dangerously-bypass-hook-trust` or `sandbox_mode` set to `danger-full-access` is refused with rc 3 and
nothing is written.

## Sign-in and free Higgsfield generations

Each non-default instance needs its own ChatGPT sign-in: start a thread on `codex_<profile>` in T3 and sign
in. Do not copy `auth.json` between homes (refresh-token rotation could sign the copies out, ASSUMED). The
Higgsfield app signs in with the ChatGPT account, and its free MAGI-2, Genjutsu and Genjutsu Lite runs go
through any Codex surface signed in that way (ASSUMED until the live check below). The operator's live check,
from a scratch directory:

`codex exec "Using the Higgsfield app, call its balance tool and report free_gens_remaining; generate nothing."`

## Guards

- A skill or the root that resolves under `<T3 home>/userdata/providers/codex` or the Codex home is refused
  with rc 3 and nothing is written (the himmel read fence guards those paths).
- The shadow `auth.json` is read-fenced by `block-read-secrets.sh`; `--smoke` proves it with a control read.
- `.codex/hooks.json` is project-level, so the read fence and the terminal write fence fire in any home.
- No write fence covers `~/.himmel/codex-profiles` (ASSUMED unfenced): a skill planted there loads in every
  profile thread after the next `--apply`. The lane-parity table records it as a gap.

## Not done yet

- A `himmel-update` step behind a `codex_design_profile` flag (default off): the flag row belongs in
  `scripts/lib/flags.tsv`, a core file that needs a signed spec first. Until then, provision with
  `--apply` by hand.
- Provisioning on the live station: `--apply`, `provider-instances.sh --apply`, the allowlist line, the
  sign-in and `--smoke` are left to the operator or the chief after merge.

The doctor row is `C123-codex-profiles` (`C105` is `memory-truth`): `--list`, then `--check --profile <p>`
per profile; `OK` current, `INFO` when the plugin folder is missing, `WARN` otherwise.
