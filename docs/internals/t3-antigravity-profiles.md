# T3 Antigravity profiles

`scripts/t3/antigravity-profiles.sh` prepares one Antigravity home per himmel profile, so T3
Code can run an `antigravity_<profile>` provider instance (for example `antigravity_design`)
that already has the himmel hooks and the profile's skills. The registry is
`scripts/t3/antigravity-profiles.json`: per profile, `fromProfiles` (names in
`scripts/lanes/plugin-profiles.json`) and `pinnedSkills` (extra skills from a pinned git commit).

Required top-level key, beside `profiles`: `laneMcpServers`, a list of the MCP server names every
Antigravity thread may call (`t3-code`, `graphify`). Only the hook adapter reads it and checks its
shape; without it every MCP call on every Antigravity thread is denied.

Optional registry fields per profile:

- `excludePlugins`: plugin ids dropped from the profile's resolved plugin list (a list of strings,
  else rc 2), so a profile can inherit `fromProfiles` and leave one plugin out.
- `skillAllow`: a list of skill names (letters, digits, `. _ -`, else rc 2). Only plugin skills with these
  names stay; a name that matches nothing is noted on stderr. Pinned and local skills are not filtered.
- `excludeSkills`: a list of skill names dropped from the plugin skills (applied after `skillAllow`, so a
  name in both is dropped). Both exist because agy lists a limited number of skills per thread: the
  manifest test `scripts/t3/test-antigravity-design-manifest.sh` holds the four hand profiles at 22 or fewer.
- `localSkills`: `[{"path": "<repo-relative dir>", "include": ["<skill>", ...]}]`: skills that live in this
  repo, resolved against the checkout that runs the script (no `..`, no absolute path; each skill needs a
  `SKILL.md`, else rc 2). Re-run `--apply` from the primary checkout after a merge, because a skill path
  written from a worktree goes stale when that worktree is removed.
- `mcpServers`: a map of MCP server definitions written to the home's `config/mcp_config.json`
  (`{"mcpServers":{...}}`, mode 600), checked and rewritten like `skills.json`. Write each entry in
  the shape `agy mcp add` itself writes: `command` and `args` for a stdio server, `serverUrl` for an
  http server (smoke also reads `url`, but agy does not). A profile with neither
  `mcpServers` nor `optionalMcpServers` leaves `mcp_config.json` alone; a profile that names either key
  (even an empty one) owns the file, so a removed server leaves it. `--check` also needs mode 600, and
  `--apply` sets it. A non-object `mcpServers`, a non-object server entry, a non-list
  `optionalMcpServers`, a non-list `excludePlugins` or a server name outside letters, digits, `.`, `-` exits 2
  (the hook adapter refuses every call to a server with another name).
- `optionalMcpServers`: names resolved from `mcpCatalog` in `scripts/lanes/plugin-profiles.json` and
  added to the same file. A name missing from the catalog, or whose definition needs a checkout path
  (`${...}`), is skipped with a note on stderr, not an error. An own `mcpServers` entry wins over a
  catalog entry of the same name.
- `mcpEnv`: `{"<server>": {"<VARIABLE>": "<string>"}}`, merged into the `env` of that server's generated
  entry (a catalog server too, since `mcpCatalog` refuses literal `env` values). A name with no
  generated entry adds nothing; any other shape exits 2. The token `@HIMMEL_TMP@` in a value becomes `himmel_tmp_root` (a disk-backed
  path, never `/tmp`; the generator exits 2 when none is usable, or when the resulting Chrome socket path
  would pass 107 bytes) and `--apply` creates `<root>/pw` (mode 700) in one step, refusing a symlink. The
  token counts only under a server the profile enables. The `design` and `creative` profiles set `TMPDIR=@HIMMEL_TMP@/pw` for `playwright`:
  T3's long `TMPDIR` pushes Chrome's `SingletonSocket` path past Linux's 108-byte socket limit, and
  Chrome aborts with `Socket path too long`; the short path keeps it near 75 bytes.

## Profiles

| Profile | Instance | Scope | For | Skills |
|---|---|---|---|---|
| `design` | `antigravity_design` | workspace | UI, web, slides, copy | design core, `design-imagegen`, `design-diagram` (`diagram-design`), `design-slides` (`frontend-slides`), `gemini-frontend-design`, `gemini-prompting`, `higgsfield-prompting`, `cook` (Leonxlnx/cook, MIT, pinned `b23cac6fd943`, root-skill shape unproven); `banner-design`, `brand`, `slides`, `ui-styling` of `ui-ux-pro-max` and `higgsfield-marketplace-cards` are dropped to stay at 22 ; `archify` is in `excludePlugins` of `design` and `creative`: both sit at the 22-skill cap, so it stays Claude-only (`design-diagram`, `creative`) until an operator swaps a skill out |
| `creative` | `antigravity_creative` | workspace | art director: video, 3D, motion, slides, diagrams | a curated 22 (`skillAllow`): taste, impeccable, frontend-design, unslop; Higgsfield generate, faceless-video; motion-lexicon, motion-design, emil-design-eng, gsap-core, gsap-timeline; threejs fundamentals, react-three-fiber, animation; diagram-design, frontend-slides, cook; pinned `gemini-frontend-design`, `remotion-create`, `remotion-render`; local `gemini-prompting`, `higgsfield-prompting` |
| `chief` | `antigravity_chief` | Himmel-always | the workflow chief (Neon) on Gemini | `handover`, `pr-check`, `stuck-playbook`, `qmd`, `ticket-standard`, `effort-assess`, `minerva`, `release-manager` (the skill; the role stays denied), plus local `gemini-prompting` |
| `worker` | `antigravity_worker` | Himmel-always | builds, Minerva specs and plans, critics | 16 `skillAllow` names, among them `minerva`, `effort-assess`, `ticket-standard`, `grilling`, `brainstorming`, `writing-plans`, plus local `gemini-prompting` |

Each profile also carries a `purpose` string (and `uiProfile: true` on `design` and `creative`), printed by
`antigravity-profiles.sh --purposes` and shown in the T3 instance name.

`agy` lists at most 56 skills per thread. In the himmel checkout `.agents/skills.json` excludes 20 of the 39
workspace skills, so 19 are listed, and `worker` lists 35 skills in all (16 `skillAllow` plus local
`gemini-prompting` plus 18 workspace skills, 28 before the Minerva names and `gemini-prompting` were
added). The manifest test bounds the worst case at 50. After a merge, run `antigravity-profiles.sh --apply`
from the primary checkout to put the new skills in the live home.

Scope is whether the himmel workflow guards run (the hook adapter's `detect_workspace()`). The
global security and privacy floor (the read fence, `block-read-secrets`) runs on every thread either way.

- **Himmel-always** (`chief` and `worker`): the workflow guards run in any
  folder, scratch included.
- **Workspace** (bare `antigravity`, `design`, `creative`): the workflow guards run only when the folder is
  inside himmel or luna, a worktree of himmel, or a repo that wires the himmel hooks.

In a himmel workspace, `.policy.workflowGuards.antigravity_orchestration` (default OFF, see
[configuration](../configuration.md#workflow-guard-switches)) decides whether the adapter restricts
native orchestration (`schedule`, `swarm`, `run_workflow`, `define_subagent`, `manage_subagents`,
`manage_task` `send_input`, write-capable `invoke_subagent`). Outside one it never does. The
patient-data egress fence and the peer-taint gate run on those calls everywhere, in both states.

### Non-himmel projects

A scratch thread or a non-himmel project (`station-ops`, another repo) uses bare `antigravity`, or `design` or
`creative` for that kind of work, never `chief` or `worker`. Those two make the thread a himmel session
wherever it opens: the adapter places both by their instance home, and `antigravity_chief` also carries
`HIMMEL_CONSOLE=1`. `HIMMEL_CONSOLE_LEG=1` alone (on every non-chief instance) does not do this.
A T3 project with no pinned default model inherits the last instance used, so a thread opened right after
a chief one can start as the chief. Pin each non-himmel project's default instance (see "Antigravity
profile instances" in `docs/internals/t3-provider-instances.md`).

`gemini-prompting` is `scripts/t3/agy-skills/skills/gemini-prompting/SKILL.md` (`scripts/t3/agy-skills` is a minimal plugin so the unwired-file gate accepts it; it is not in the marketplace), loaded via `localSkills` on all four profiles (`design`, `creative`, `worker`, `chief`): general Gemini 4 habits, per-model Carbon/Neon/Helium prompting styles and multimodal/cache guidance (`references/gemini-4.md`), Antigravity's native `image-generator` (Nano Banana) guide and routing vs. Higgsfield (`references/antigravity-image-generator.md`), and the Higgsfield codec rule
(`grok_video_v15` plays as H.264 in Linux Chromium; `seedance_2_5` is HEVC and needs
`ffmpeg -c:v libx264 -pix_fmt yuv420p`). `higgsfield-prompting` is loaded via `localSkills` from
`marketplace/plugins/higgsfield-prompting/skills` (and excluded from `excludePlugins` so an installed
Claude plugin never duplicates it): general and per-model Higgsfield prompting guides (Seedance, Kling,
MAGI-2, HappyWan/Wan, Cinema Studio/Soul, Nano Banana, Veo, Grok, FLUX, Seedream).

External pins on `design` and `creative`, each scanned with NVIDIA SkillSpector before pinning (`remotion-dev/skills` static, `--no-llm`; `cook` static plus Stage 2 LLM):

| Pin | Commit | Scan |
|---|---|---|
| `remotion-dev/skills` (`remotion-create`, `remotion-render`) | `10b5cd07` | LOW (10 and 12). `remotion-best-practices` and `remotion-markup` scored CRITICAL on lines that tell the agent to "load" a reference file and on "Mapbox access token" wording; they are not pinned. The repo has no license file; Remotion itself needs a company license above its free tier. |
| `Leonxlnx/cook` (`cook`) | `b23cac6fd943` | HIGH / DO_NOT_INSTALL, score 69 (2 HIGH, 4 MEDIUM, 4 LOW). Pinned under an operator exception, Decision 2018 (`cook ok`). Both HIGH rows are one finding (`AE1`, fingerprint `fc6f5eb506aa`) on `scripts/side-by-side.mjs:60`: the scanner's parse-limit check trips on a JS template literal; the 75-line script only stitches local images with `ffmpeg` through a `spawnSync` argv array and has no network, shell or secret access. Of the MEDIUM rows only `SQP-2` (`SKILL.md:10`) is LLM-confirmed: the intended long-running loop has no built-in hard cost cap. |

The bar for a pin is nothing above LOW. The `cook` exception applies only to that skill at that commit; every other pin still has to meet the bar. Not pinned, both scanned CRITICAL / DO_NOT_INSTALL:

- `watch@claude-video`: it runs scripts that read API keys and upload a video's frames and audio to a
  transcription API. A Gemini model reads video natively.
- `kajisho5/ffmpeg-skill` at `6337b6e0`: its `scripts/` scored 100 from 13 HIGH rows (`os.environ` copied into an
  ffmpeg subprocess; no network imports found). The reading may be right, but it is above the bar, so a vetted
  local-ffmpeg skill is a separate follow-up ticket and the `gemini-prompting` guide carries the one transcode
  recipe a thread needs.

Start a creative thread the same way as a design one: `antigravity_creative` with `gemini-4-neon`. Provision
with `bash scripts/t3/antigravity-profiles.sh --apply --profile creative`, then `--smoke --profile creative`.

## Generated profiles

Every other Claude launch profile that can run on Antigravity has an entry with `"generated": true`.
`node scripts/lanes/profile-matrix.mjs --write` owns those entries: change the role in
`scripts/lanes/plugin-profiles.json` or the decision in `scripts/lanes/profile-matrix.json` and
regenerate, never edit one by hand (`--check` fails in CI). [profiles-matrix.md](../profiles-matrix.md)
lists what each cell does not load.

- `resolve`: `role` (base minus drop, plus enable, plus floor) or `addon` (enable only). The entry
  decides, never its name. A registry with a `fromProfiles` entry that lacks the key is refused, so add it
  to a `T3_AP_REGISTRY` copy made before the key existed.
- `allowPluginSkills`: plugin ids whose skills pass the `skillAllow` filter. Only those plugins' copies
  pass, not a same-named skill of another plugin. A generated role entry copies
  the `worker` entry's `skillAllow` and names its role's own plugins here.
- `generated`: marks the entry as the generator's. It must carry `fromProfiles` and `resolve`.

The plugin, skill, pinned-checkout and root-skill link resolution lives in
`scripts/t3/lib/profile-skills.sh`; the script sources it.

### Launch sweep

`scripts/t3/profile-launch-sweep.sh` (`--help` lists the flags) proves each cell with one live T3 thread
per instance, on a test VM only, from the primary checkout or its worktree at the same commit. The primary,
the project and the checkout the sweep runs from need that commit and no local change under `scripts/`,
`.codex/` or `.agents/` (the proof file aside), with no file marked assume-unchanged or skip-worktree. It writes
`sweep.jsonl` and `launch-matrix.md`, and with `--write-proof` records each cell in
`scripts/lanes/profile-launch-proof.json`. The checklists and reply schema are in `scripts/t3/sweep/`.
`--operator-chief` is for the operator only; without it the sweep never starts `antigravity_chief`.

## The chief profile

`antigravity_chief` is the one Antigravity instance that runs as a chief. `chief` is no longer a denied
role; `chief-relay` and the other denied roles still are.

- **The operator opens the chief thread.** Provision with
  `bash scripts/t3/antigravity-profiles.sh --apply --profile chief` and
  `bash scripts/t3/provider-instances.sh --apply --only antigravity_chief --settings-file <T3 settings>`,
  then start a thread on `antigravity_chief` in the T3 UI. An agent never names that instance:
  `guard-t3-thread-tools.sh` refuses `antigravity_chief` and `antigravity_chief_*` on every thread tool.
- **Skills.** The profile resolves the plugin set of the `chief` entry in `scripts/lanes/plugin-profiles.json`,
  keeps the eight names in its `skillAllow`, and adds `gemini-prompting` via `localSkills` (9 skills total;
  `antigravity_worker` resolves its 16 `skillAllow` skills plus `gemini-prompting`, 17 total). `chief` and `check-ci`
  are slash commands, not skills, so they are not in the list.
- **`catalogMcpServers`.** A profile may name servers from the `mcpCatalog` of
  `scripts/lanes/plugin-profiles.json`. Each name must be a catalog entry; the only placeholder allowed in its
  spec is `${HIMMEL_REPO}`, which becomes the checkout the script runs from. Any other placeholder or an unknown
  name exits 2. The chief profile declares none, so its `mcp_config.json` lists no server. The
  hook adapter admits the declared servers on that profile's thread only, as it does for `mcpServers`.
- **Who counts as the chief.** `agy_lane_role` in `scripts/lib/go-gate.sh` climbs the process tree: the
  outermost `agy` started by T3 from the chief home with `HIMMEL_CONSOLE=1` and no `HIMMEL_CONSOLE_LEG`
  below it answers `chief`. An agy under any other home or instance answers `worker`. A Claude session is
  `none`.
- **Delegation.** A thread the chief creates must name a non-chief instance, such as `antigravity_worker`.
  It never inherits the chief's instance, so `create_threads`, `delegate_task` and `t3_thread_launch` from the
  chief refuse a call with no instance id, and `schedule_task` is refused (the chief keeps no bound
  schedule). `t3_thread_transfer` with `action: "fork"` is refused for every agent, because a fork copies
  the source thread's instance; fork in the T3 UI. A selection that names only the Antigravity driver or a
  Gemini model, with no instance id, is refused from any Antigravity thread, and on `t3_thread_configure`
  from every caller.
- **Messaging.** The chief writes to its workers as T3 thread messages; its thread has no message bus server.

## What it writes

T3 runs each Antigravity instance as `agy acp --gemini-dir <home>` with
`<home> = ${T3CODE_HOME:-$HOME/.t3}/userdata/providers/antigravity/<sha256 hex of the instance id>`.
For `antigravity_design` that is `.../0a26fb5900d14a0aec6070688e23bf158dc4097e2721393e4d7b746a1b54914e`.

`--apply` touches these paths in that home and nothing else:

- `config/hooks.json`, through `scripts/antigravity/install-antigravity-backstop.sh --home <home>`
  (the installer wires that one home; it writes no bare, `~/.gemini` or other provider home, see
  "The global backstop is opt-in");
- `antigravity-acp/` (created mode 700 when missing) and `antigravity-acp/antigravity-oauth-token`, a
  symlink to the bare `antigravity` home's token (see "The login");
- `config/skills.json`, a regular file (mode 600) written by atomic rename;
- `config/mcp_config.json`, only for a profile that names `mcpServers` or `optionalMcpServers`: a
  regular file (mode 600) written by atomic rename.

The home is created mode 700 if missing. A pinned skill that is not cached is fetched with `git fetch`,
so an offline `--apply` exits 2.

## The global backstop is opt-in

On a new install, Antigravity outside Himmel stays vanilla. A plain `install-antigravity-backstop.sh` run (the one
`himmel-update` makes) wires nothing global there: it prints `SKIPPED` and exits 0. The profile homes
(`antigravity_chief`, `antigravity_worker` and every other registry profile) are always wired: `--apply`
passes `--home <home>` for exactly that home, and every plain run refreshes the profile homes that exist.

A luna or medical vault has no Antigravity hooks unless you ran `--enable-global` or
work in a Himmel Antigravity profile. A medical vault needs one of the two before Antigravity opens it.
An adopted repo carries its own checks in `.agents/hooks.json`, started by `scripts/harnesses/antigravity-checks.sh`;
with the global backstop or a Himmel profile both run, and either one can refuse a call. The same holds for a vault
into which you also installed Himmel as a project; the vault setup itself never writes that file.

| Command | Effect |
|---|---|
| `install-antigravity-backstop.sh --home <dir>` | wires `<dir>/config/hooks.json` only |
| `install-antigravity-backstop.sh --enable-global` | writes the marker `~/.himmel/agy-global-backstop` (under `HIMMEL_CONFIG_DIR`), then wires `~/.gemini/config/hooks.json` and every provider home; later plain runs and `himmel-update` keep it wired |
| `install-antigravity-backstop.sh --global` | the same wiring with no marker; the `~/.gemini` entry it writes is then kept like any existing one |
| `install-antigravity-backstop.sh --disable-global` | removes the marker and only the `himmel-antigravity-backstop` key from `~/.gemini/config/hooks.json` and every non-registry provider home (including the bare `antigravity` home); a file left empty is deleted, any other hook stays; registry profile homes stay wired; it refuses, touching nothing, if the profile registry (`scripts/t3/antigravity-profiles.json` of the primary checkout) is missing or empty |

`--check` and `--dry-run` write nothing in any mode. An existing machine whose `~/.gemini/config/hooks.json`
already carries the entry is treated as before: every plain run, `himmel-update` included, refreshes it and the
provider homes, until `--disable-global` runs. A provider home that carries the entry without one in
`~/.gemini` keeps it and is refreshed the same way; nothing else is wired. A hooks file there that cannot
be read is left as it is and named.

## The login

A thread on a profile home asks for an Antigravity login unless the home holds
`antigravity-acp/antigravity-oauth-token` (every home keeps its login there; `agy acp` has no flag or
env that moves it). `--apply` links that path to the bare `antigravity` home's token
(`<T3 home>/userdata/providers/antigravity/<sha256 hex of "antigravity">/antigravity-acp/antigravity-oauth-token`):

- the script only tests and links paths; it never opens, copies or prints the token;
- a profile's own token file (a regular file) is kept, never replaced (`LOGIN-KEPT`);
- a stale or dangling link is repaired (`ln -sfn`); a token path that is a directory is refused (rc 2);
- a symlinked bare home, bare `antigravity-acp` or bare token is not shared (`NOLOGIN`), and with no
  bare login at all it prints `NOLOGIN` and rc stays 0: log in once on the bare instance, then re-run;
- once per `--apply` run it also links the default agy CLI login,
  `~/.gemini/antigravity-acp/antigravity-oauth-token`, to the same bare token when the CLI
  has nothing at that path (plain `ln -s`; a link to nothing is kept and named; `LOGIN-LINKED`, `LOGIN-OK` on a rerun, `LOGIN-KEPT` for
  a login the CLI already has, `NOLOGIN agy-cli` with no bare login), so `agy usage --json`,
  which the quota probe runs, reads the same account; the bytes are never read or printed;
- `--check` fails (`login not shared`) only when the bare login exists and the profile has neither the
  link nor its own token, so a station that never logged in is not blocked. This applies to every
  `--check` caller, with the flag on or off.

Risks, accepted: if agy writes the token in place, a refresh or logout in a profile thread changes the
bare login too; if it renames on refresh, the link becomes the profile's own token file (a valid login of
its own, kept). The mechanism is provisional until the operator's live check passes: delete the design
home's own token, run `--apply`, start a thread on `antigravity_design`, expect no login prompt, then
confirm the bare `antigravity` instance still works.

## A test machine runs Antigravity on an OpenRouter key

A test machine needs no Google sign-in for Antigravity: an OpenRouter key works through OpenRouter's Google-protocol
address. Shown on 30 December 2026 with agy 1.6.5 and T3 Code 0.1.19-nightly.20261230.7005.

The key never goes into the test machine. Start the machine with a key store that hands it a placeholder and puts the
real value in on the way to `openrouter.ai`; below, "the placeholder" is that stand-in value. A machine with no such
key store cannot use this way.

In T3 Code, add an Antigravity provider instance with:

- Sign-in method: Gemini API key, and the placeholder as the API key.
- Environment variable `GOOGLE_GEMINI_BASE_URL=https://openrouter.ai/api`.
- A model from agy's own list, for example `gemini-3.8-flash-low`. agy refuses OpenRouter's `google/...` names before
  it sends any request.

For `agy` alone, set `GEMINI_API_KEY` to the placeholder and `GOOGLE_GEMINI_BASE_URL` as above, and put
`{"modelProvider":"gemini"}` in `~/.gemini/antigravity-cli/settings.json`.

Shown: a plain reply through T3 Code's own server, and one tool call with `agy -p`. Not shown: a tool call through T3
Code, images, other models. The calls are charged to the key.

## Why skills.json and not copied skills

`skills.json` is a list of directories agy scans one level deep:
`{"entries":[{"path":"/abs/dir","include_only":["name",...]}]}`. Each entry points at where the
skills already live (a Claude plugin install dir, or the pinned-skill cache), so there are no
copies to go stale, and the file is regenerated from the registry on every run. It has to be a
regular file: on each launch T3 deletes `config/skills.json` when it is a symlink and
`~/.gemini/config/skills.json` is absent.

Plugin skill locations are found the way Claude finds them: the plugin's
`.claude-plugin/plugin.json` `skills` (a string or a list), else the `skills` of its entry in the
marketplace manifest, else `./skills`. A path that is itself a skill (has `SKILL.md`) is one
skill; a directory is scanned one level for children with `SKILL.md`. A plugin that is not
installed is skipped with a warning; one with no skills adds nothing.

agy names a skill by its directory, so a `SKILL.md` at the plugin's install root (a version
directory such as `.../ai-image-prompts/1796674a0e73`) would be listed under that version hash. For
such a root skill the generator names it by the `name:` in the `SKILL.md` frontmatter (the plugin
name when that is absent or not made of letters, digits, `.`, `_`, `-`) and `--apply` links
`${HIMMEL_AGY_SKILL_CACHE:-$HOME/.himmel/cache/agy-skills}/plugin-roots/<plugin id>/<name>` to the
install directory; the entry is that `plugin-roots/<plugin id>` directory with `include_only:
["<name>"]`. A plugin update repoints the link on the next `--apply`; `--dry-run` prints `would
link` and `--check` exits 1 while a link is missing or stale. A root directory already named like
its skill keeps the plain entry. A real directory at the link path is refused (rc 2). Whether agy
follows a symlinked skill directory is not verified here; `--smoke`'s `skills` line (a `SKILL.md`
under every entry) is the check on a station.

Pinned skills are fetched at the exact commit into
`${HIMMEL_AGY_SKILL_CACHE:-$HOME/.himmel/cache/agy-skills}/<repo>@<commit>` and the checkout's
`HEAD` must equal the commit, or the run stops (rc 2).

## Hooks first

The backstop installer only covers homes that already exist, so a new instance's first launch
would run with no himmel hooks. `--apply` therefore creates the home, runs the installer,
checks that `hooks.json` has the `himmel-antigravity-backstop` key, and only then writes
`skills.json`. If the installer fails or the key is missing, `skills.json` is not written (rc 2).

## The fence rule

himmel's Antigravity read fence denies reads under `userdata/providers/antigravity/**`, and the
hook adapter denies shell commands naming `.agents` or `.gemini`. Every entry path is resolved
(symlinks followed) and refused with `REFUSED` (rc 3, nothing written) if it lands under
`<T3 home>/userdata/providers/antigravity` or has a path segment starting `/.agents` or
`/.gemini`. This also catches a plugin whose install path is a symlink into an Antigravity home.

Besides the thread's own artifact folder, one read inside the provider home is allowed: agy's lazy MCP
tool schemas, `<own home>/antigravity-acp/mcp/<server>/<tool>.json`, `*.json` only (the
`instructions.md` beside them stays denied).
`block-antigravity-read-fence.sh` derives `<own home>` from the artifact folder, which must be
`<T3 home>/userdata/providers/antigravity/<home>/antigravity-acp/brain/<conversation>`. Only `Read` and
`read_file` get it: shell commands, `read_resource`, `list_resources` and writes stay denied. It needs a
regular file whose path, as given, ends in that `mcp/<server>/<tool>.json` under the own
`antigravity-acp/`. A `..` in the path, any other file or depth, a path naming
`antigravity-oauth-token`, and a path that reaches the file through an alias or a symlink below
`antigravity-acp/` are denied. A path that goes through `mcp/` into a symlink is denied wherever the
link points.

## What a thread is told at its start

`provider-instances.sh` puts `HIMMEL_REPO`, the path of the main folder it runs from, into the
environment of every `antigravity_*` entry, and sets another value back to that path. In a Himmel
folder the hook adapter runs the three start notes a Claude session gets (`check-update-available.sh`,
`inject-initiative.sh`, `qmd-staleness-notice.sh`) and hands what they print to the thread as one
`systemMessage` step; when they print nothing, the thread gets nothing. A refusal that names Claude's
Write, Edit or Read tool gets a line with Antigravity's names for them.

A thread may read the Markdown pages of the skills built into its own home and the `instructions.md`
of its own MCP servers, besides their tool schemas.

## What a thread may call

The hook adapter (`scripts/hooks/antigravity-hook-adapter.sh`) reads the registry on every MCP call,
by `mcp_*` name or `call_mcp_tool`:

- A server in `laneMcpServers` is admitted on every thread.
- A profile's declared servers (its `mcpServers` keys, `optionalMcpServers` and `catalogMcpServers`) are admitted on that
  profile's thread only, and each tool only when `scripts/guardrails/mcp-policy.json` gives the server,
  under the name Antigravity reports, `verdict: "allow"` and classes the tool `read` or `write`. A new
  profile's servers need such entries; a destructive or unlisted tool is denied.
- Every other server is denied, and so is every MCP call when the registry cannot be read or has the
  wrong shape.

The thread's profile is the one whose instance home (above) holds the session's artifact folder. A
folder with a symlink anywhere below the T3 provider home, or with an empty, `.` or `..` path
segment, places no profile: the thread keeps the lane servers and loses the profile's servers and the
right to read and write that folder. A T3 home that is itself a symlink still works. The guard chain
on each admitted call still applies.

## Use

```bash
bash scripts/t3/antigravity-profiles.sh                      # dry-run: show the plan, write nothing
bash scripts/t3/antigravity-profiles.sh --apply              # every profile in the registry
bash scripts/t3/antigravity-profiles.sh --apply --profile design
bash scripts/t3/antigravity-profiles.sh --check --profile design   # rc 0 only when the home is ready
bash scripts/t3/antigravity-profiles.sh --list               # the registry's profile names, one per line
```

Copywriting: start a T3 thread on `antigravity_design` with model `gemini-4-neon`. The profile pins
no model; the thread's `modelSelection` names it, as every T3 thread does. `/lanes` lists it as the
designer lane, row `antigravity-t3-design` in `scripts/lanes/lanes.json`; models, tiers and quota stay on
the `antigravity-t3` row. Not in the patient-data vault: no Gemini thread, bare or profile, runs the
Higgsfield egress fence yet, and the `higgsfield` CLI is on PATH for both.

- `--dry-run` prints the instance id, home, whether the backstop key is present, any pinned
  fetch it would do, and the `skills.json` it would write. It creates and fetches nothing.
- `--check --each <folder>` and `--resolve --each <folder>` answer for every profile (or each `--profile`) in one run,
  each as its own run would: `<profile>.rc`, `.out` and `.err` in that folder. The lists and plugins are read once.
- `--check` writes and fetches nothing: rc 0 only when the backstop key is present, `skills.json` (and
  `mcp_config.json`, when the profile manages MCP servers) equals what `--apply` would write now with mode
  600, and the login is shared when the bare login exists; otherwise it says why (rc 1).
- A second `--apply` prints `UNCHANGED` for each file already right and leaves it byte-identical.
- `--list` is the one place the profile list is computed; `provider-instances.sh` calls it and
  never reads the registry. It prints nothing else, and exits 2 on a malformed registry or a
  profile named `relay` or ending `_relay` (its relay copy id would collide).
- Only the operator runs `--apply` on the live home; no guard enforces this.
  `himmel-update` runs it for the operator when the `agy_design_profile` flag is on (see "himmel-update").
- Provision before the instance exists: T3 starts an instance the moment it is in T3's settings,
  and a home that `--check` has not passed has no himmel hooks.
- The bare `antigravity` instance is not touched; only `antigravity_<profile>` homes are.

rc: 0 ok (`--list` too); 1 `--check` not satisfied; 2 usage, missing `jq`, malformed registry or JSON input,
unknown `fromProfiles` name, a reserved `--list` profile name, pinned fetch or verify failure, backstop failure,
a symlinked profile `antigravity-acp` or a token path that is not a file or link; 3 fence refusal; 96, in
every mode, the seam guard's refusal (see "The seams are fenced").
`--smoke`: 0 every line PASS, 1 any FAIL, 2 malformed registry data (a bad profile field or registry file). `--flag-on`: 0 flag on, 1 off, 2 bad value or unreadable reader.

Env seams (tests): `T3_AP_REGISTRY`, `T3_AP_PLUGIN_PROFILES`, `T3_AP_BACKSTOP`, `T3_AP_ADAPTER`,
`HIMMEL_AGY_SKILL_CACHE`; `HOME` and `T3CODE_HOME` as usual. Modes also include `--smoke` and `--flag-on`
(below).

### The seams are fenced

The five seams above are registered in scripts/chokepoints.json, and so is the backstop installer's
`HIMMEL_PRIMARY_ROOT` (it picks the adapter written into every `hooks.json`, and `himmel-update.sh` runs
the installer on its own). Both scripts, `provider-instances.sh`, and `harness-links.sh` source
`scripts/lib/chokepoint-seam-guard.sh` before any seam read: on the anchor checkout, in a session with a
Claude ancestor or a Claude Code marker, a seam that differs from the session's launch environment exits
96, however it is spelled, and a copy without the lib exits 96 too.
`scripts/t3/harness-links.sh` registers `T3_HL_REGISTRY`, `T3_HL_MANIFEST`, `T3_HL_APPROVED_SCOPE` and
`HIMMEL_PRIMARY_ROOT`.

Threat model: the fence stops a test seam set in a Claude session from reaching a live run of the anchor
copy. It does not stop an agent running its own worktree copy (the guard's posture for every chokepoint:
a copy is branch bytes it can run anyway), nor a Codex or Gemini session with no Claude ancestor that
exports a seam (there only the typed form is caught). Both are an accepted ceiling.

Not registered, and why: `T3CODE_HOME` (`provider-instances.sh` sets it per call for this script, so the
guard would refuse every real run); the operator opt-in `T3_PI_BUILTIN_RELAY` (adds a driver-only copy
that carries no bypass); `HOME`, `HIMMEL_REPO`, `CLAUDE_CONFIG_DIR`, `HIMMEL_FLAGS_TSV` and
`HIMMEL_CONFIG_DIR` (real configuration, which a headless or cadence launch may legitimately carry with
another value).

The suites pin each key's list against the code (rows S-LIST and S-GATE): every `${NAME` read in the
shell files and every `process.env.NAME` read in `scripts/lanes/plugin-profiles.mjs` that matches a seam
prefix must be in the key. The scan does not see three read forms: JavaScript destructuring of
`process.env`, `printenv`, and the bare `$NAME` form. None of the five files uses one today (nor any
indirect read such as `${!v}` or `process.env[...]`); a new read in those forms is caught only once its
name is added to the list.

## himmel-update

The `agy_profiles` step (`bash scripts/himmel-update.sh --only agy_profiles`, and in a full update right
before `t3_providers`) sits behind the feature flag `agy_design_profile` (`scripts/lib/flags.tsv`, default
off; a follow-up ticket removes it at publish, and it expires 2026-12-10). Turn it on with
`HIMMEL_FLAG_AGY_DESIGN_PROFILE=1` in `~/.himmel/himmel.conf.local`.

- Off: one line, `Antigravity profiles: skipped (flag agy_design_profile is off)`; nothing is written.
  A bad flag value is a `failed` row, not a silent off.
- On: `antigravity-profiles.sh --apply` for every registry profile (so each home passes `--check` before
  `t3_providers` adds its instance), then, only if `~/.himmel/config.json` has a
  `.t3.instance_narrow` list, the lines missing from it, for the profiles whose `--check` passes. The step never writes T3's settings
  or `~/.himmel/config.json`; skipped without T3's settings file or `jq`. A failed apply is a `failed` row.
- The flag is read through `antigravity-profiles.sh --flag-on`, because a gate script reaches
  `himmel-update.sh` by path and a flag never wraps a gate (`scripts/ci/check-flags.sh`).
- Re-apply on a plugin update: a plugin update moves its install path to a new version directory, so
  `skills.json` goes stale and `--check` prints `skills.json differs from what apply would write`. A full
  update runs every plugin-changing step (`sync_marketplaces`, `install_missing_himmel_plugins`,
  `update_installed_plugins`, `refresh_drifted_plugin_caches`, `reconcile_plugins`) before this step, so
  the home is current again when it ends (row U2 of `scripts/test-himmel-update-t3-providers.sh` pins the
  order). A `claude plugin update`, an `--only` plugin step, or a run with the flag off re-applies
  nothing; the doctor row below reports the stale home.

After `t3_providers`, the `harness_links` step (`bash scripts/himmel-update.sh --only harness_links`) runs
`scripts/t3/harness-links.sh --apply` over `scripts/t3/harness-homes.json`. Set-up detection lives in one
place, `harness_setup` in `scripts/t3/harness-setup.sh` (for `antigravity`: T3's Antigravity provider
folder, `~/.gemini`, or `agy` on `PATH`; for other harnesses: their home directory). No link is created
when its target is missing. When Antigravity is set up and `~/.agents/skills` exists and holds at most
`SPARE` (8) skills (`scripts/t3/test-antigravity-design-manifest.sh`), the step links
`~/.gemini/config/skills` to `~/.agents/skills` (which T3 relinks into every Antigravity home at launch);
above `SPARE` it creates no link, removes its own link, keeps any operator file or foreign link (`KEPT`),
and prints `WARN`. For Claude it links each skill in `~/.agents/skills` listed in
`scripts/lib/approved-user-scope.json` (`skills`) into `~/.claude/skills/<name>`, reporting
`NEEDS-APPROVAL` (and leaving any existing link in place for `C122-user-scope` to warn on) for unlisted
names; only own links whose `readlink` equals an explicit registry target are ever removed when dangling,
while other dangling links are reported and kept. No rules file (`AGENTS.md`, `GEMINI.md`, `CLAUDE.md`) is
linked, symlinked homes are refused (rc 2), and link targets outside the primary checkout and
`~/.agents/skills` (including worktrees) are refused (rc 2).

## Doctor

`himmel-doctor` row `C104-agy-profiles` runs `antigravity-profiles.sh --list`, then `--check --profile <p>`
for each name, and reads `--check`'s own first reason. It never runs `--apply` or `--smoke` and writes
nothing; it says nothing about T3 registration (that is `--smoke`'s `instance` line).

| `--check` result | Row |
|---|---|
| rc 0 | OK: `antigravity_<p>: profile home current` |
| rc 1, first reason `home missing` | INFO: not set up on this station; fix: `/himmel-ops:himmel-update` with the flag on, if you use Gemini design threads |
| rc 1, any other first reason | WARN with the line; fix: `--apply --profile <p>` (operator) or `/himmel-ops:himmel-update` |
| any other rc, or `--list` fails | WARN naming the rc and the first stderr line |

Row C1 of the suite pins the `home missing` wording the INFO case reads.

`himmel-doctor` row `C123-harness-sources` runs `scripts/t3/harness-links.sh --check` and emits `INFO`
when a harness is not set up, `OK` when its shared skills links are present and live (or `KEPT` with an
existing target, or `~/.agents/skills` is absent with no link), and `WARN` when a set-up home lacks a
skills link, holds a dangling own or `KEPT` foreign link, misses an explicit registry target, holds a
`NEEDS-APPROVAL` skill, or exceeds `SPARE` (or when `--check` exits with any status other than 0 or 1).

The same row also checks the optional working-principles block (`adopt.sh --with-user-rules`) in
`~/.claude/CLAUDE.md`, `~/.codex/AGENTS.md` and `~/.gemini/GEMINI.md`. Its lines start with `rules:`.
It asks the installer's own functions in dry-run mode, writes nothing and prints no line of a rules file.

| State | Row |
|---|---|
| every set-up home has the block | `OK` |
| no harness home is set up | `INFO` |
| the block was chosen and a set-up home lacks it | `WARN` naming the file, with a command that adds only the block |
| a set-up home lacks it and no install record says it was chosen | `INFO` |
| the installer leaves the file alone: principles written by hand, a changed block, a link, a read-only or unreadable file | `INFO` saying what is there |

The block counts as chosen when the install record (`~/.himmel/provenance.jsonl`) holds an `insert` row for it
after the last uninstall. A block without such a row does not count, and neither does a row for one of the two
former texts: the installer once added the block without asking. The named command adds only the block.
`adopt.sh --scope user --with-user-rules` adds it too, but also wires the user-scope hooks and plugins.

## Smoke

`bash scripts/t3/antigravity-profiles.sh --smoke [--profile design]`, run after setup, prints one line per
link a thread needs and exits 0 only when every line is `PASS`:

| line | PASS means |
|---|---|
| `login` | the profile has the bare login's link, or its own token file |
| `hooks` | `config/hooks.json` has the backstop key, and its PreToolUse command (run only when it is exactly `exec bash '<this checkout's scripts/hooks/antigravity-hook-adapter.sh>' --event PreToolUse`) exits 0 with a deny for a control read of the login file |
| `skills` | every `skills.json` entry's skill has a `SKILL.md` |
| `mcp` | every server in `config/mcp_config.json` has its command on PATH, or its URL answers (none configured is a pass: T3 serves its own `t3-code` server to each thread) |
| `instance` | T3's settings has an enabled `antigravity_<profile>` |

A server from `optionalMcpServers` whose command is not on PATH (or whose URL does not answer) is an `INFO mcp` line, not a `FAIL`; a server from `mcpServers` still fails.
With registry MCP servers, `mcp` also fails when `config/mcp_config.json` is missing or differs from the
registry. After the profile lines, smoke prints four `INFO cli` lines (`pnpm`, `playwright`, `npx`,
`chromium`): optional local tools a design thread may use. `pnpm` serves shadcn and frontend scaffolds;
the `playwright` CLI on PATH beats `npx playwright`, which downloads it on each use; `npx` is the
fallback for it and for npx-served MCP servers; `chromium` (or `chromium-browser`, `google-chrome`) is
the browser playwright drives. An absent one is `INFO`, never `FAIL`, and does not change the exit code.

A `FAIL` line names the missing link and the command that fixes it. Smoke writes and fetches nothing, never
opens the login file, and reaches the network only to curl an http(s) MCP server URL (5 s); the hook
command it runs may write its own hook log.

## Test

`bash scripts/quiet-run.sh suite -- bash scripts/t3/test-antigravity-profiles.sh` (a mktemp
sandbox for `HOME` and `T3CODE_HOME`, a local git repo as the pinned source, a stub backstop; no
network, nothing under the real `~/.t3`, `~/.gemini`, `~/.himmel` or `~/.claude`). Run it from a
worktree: on the primary checkout a suite that sets a registered seam exits 96 by design.

## History cleanup (opt in)

Nothing deletes the Antigravity data T3 keeps in each provider home, which grew about 11 GB a month on one
station. `bash scripts/t3/agy-history-clean.sh run` is the opt-in job that does.

- **Order: copy first, then clean.** Take and verify the compressed history copy
  ([session history](../setup/session-history.md); its Antigravity source support is still to come),
  then clean. The job cannot check that a copy exists, so a real run needs `--apply --copy-confirmed`: the
  second flag is your statement that the copy is done. `--apply` alone exits 2 and deletes nothing.
- **Dry run by default.** `run` prints, per home, each conversation and work folder it would remove (id, KiB,
  age) and a total, and changes nothing. The default age is 180 days, the period Himmel sets for
  Claude Code (`--older-than <days>`); `--apply` with less exits 2 and deletes nothing. The newest 5 conversations per home stay whatever their age (`--keep-recent <n>`).
- **What goes.** For each conversation older than the age: `<home>/antigravity-acp/conversations/<id>.db` with its
  `-wal` and `-shm` files, and everything in `brain/<id>/` except its top-level `*.md` files (the artifact files
  the Antigravity docs say a clean keeps). Age and newest-N ranking use the latest modification time across
  the database, its sidecars and all files and directories under `brain/<id>/`, including the folder itself.
  A work folder without a database uses its own tree for the age check. Stop writers before the copy and
  keep them stopped through cleanup. A write after the last check can still race with removal.
- **What stays.** A conversation whose id appears in a running process's command line, or whose database a process
  holds open (`lsof`, when installed); anything a symlink points through; every young conversation.
- **Layout is taken from a station measurement, not from vendor docs.** `conversations/*.db` and `brain/<id>/`
  under `antigravity-acp/` are what the 2026-12-17 audit found. The job never calls `agy conversations clean`
  (it has no flag that names a provider home, and the himmel guard refuses probing it against one), so the first
  dry run on a real station is the check: if it lists nothing, the layout differs and the job needs a fix.
- **Schedule: off until you arm it.** `agy-history-clean.sh arm` installs the daily user timer
  `himmel-agy-history-clean` (systemd only, no cron fallback); `arm` schedules only a dry run whose list
  lands in the journal. Verify a fresh copy before each manual `run --apply --copy-confirmed`.
  The timer refuses those flags. `status` and `disarm` do what they say; `--dry-run` on `arm` or `disarm` changes nothing.
- It never calls agy, writes no harness setting, and never touches a Codex, Claude or Gemini store.

Test: `bash scripts/quiet-run.sh suite -- bash scripts/t3/test-agy-history-clean.sh` (synthetic homes only).

## Live check notes

The live check of a design thread grades the thread's transcript,
`<home>/antigravity-acp/brain/<conversation>/.system_generated/logs/transcript.jsonl`. A `run_command`
result there has `Command exited with code <n>.` before `Command output:`, and transcripts also hold
`SYSTEM_MESSAGE` steps. The pinned frontend skill's path lies under `~/.himmel/cache/agy-skills` and
matches none of the three patterns the check's void rule looks for (`higgsfield`, `plugins/cache`,
`.agents`), so reading it never voids an attempt that read the Higgsfield skill first.
