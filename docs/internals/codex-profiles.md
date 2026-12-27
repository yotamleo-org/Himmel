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
| `sandbox` | `read-only` only; the instance `launchArgs` then carry `-c sandbox_mode="read-only"` |

`codex-profiles.sh` resolves these through `scripts/t3/lib/profile-skills.sh`, the resolver the Antigravity
profiles use, and never calls `antigravity-profiles.sh` for them. Its own `--apply` fetches their pinned
checkouts and links their root skills under the shared cache (`HIMMEL_AGY_SKILL_CACHE`, default
`~/.himmel/cache/agy-skills`). `${HIMMEL_REPO}` in an MCP server is this checkout.

A generated profile appears in T3 only after `codex-profiles.sh --apply --profile <p>`,
`provider-instances.sh --apply` and one sign-in for that instance (each has its own shadow home).
`himmel-update` refreshes homes that exist and creates none. Every signed-in instance reads the account's
rate limits at T3 start and on each Usage page limits view, so apply only the profiles you use.

## Why a home per profile

Codex enables a plugin only from `config.toml`. On codex-cli 0.177.1 a launch argument such as
`-c plugins."<id>".enabled=true` changes nothing, in `codex debug prompt-input` and in
`codex app-server` (probed 2026-12-11). T3 shares `config.toml` between every Codex
instance, so a profile plugin would show its skills in the default `codex` thread too.

An instance with a `homePath` and no `shadowHomePath` runs Codex with `CODEX_HOME` set to that path and
looks for the login in it (T3 then reports "Codex CLI is not signed in"). An instance with a
`shadowHomePath` runs Codex in the shadow: the shadow symlinks each entry of the `homePath` (except
`auth.json`, `auth.lock`, `models_cache*.json`, `log`, `memories`, `tmp`) and keeps its own login.
A profile therefore gets its own `homePath`, with its own `skills/` directory, and a `shadowHomePath` for
its login. The default `codex` instance has neither and never sees the profile.

## The profile home

`scripts/codex/codex-profiles.sh --apply` builds `~/.himmel/codex-profiles/<profile>/` (mode 700):

| entry | what |
|---|---|
| `skills/<name>/` | a real copy of each skill the profile carries. `CLAUDE_PLUGIN_ROOT` and `CLAUDE_SKILL_DIR` in the copy are rewritten to the home, since Codex sets neither |
| `skills/<entry>` | a link to each entry of `~/.codex/skills` (not the dot entries such as `.system`; Codex regenerates its own) |
| `config.toml`, `hooks.json`, `plugins`, `rules`, `AGENTS.md` | links to the same entries of `~/.codex`, for the ones that exist |

There is no `auth.json` in the home. The instance also carries a `shadowHomePath`
(`~/.t3/userdata/providers/codex/codex_<profile>/shadow`): T3 runs Codex there, keeps `auth.json`
private to it and links every other entry of the profile home into it. The Codex hook adapter denies a
read of that `auth.json`. Each profile signs in once, from T3's provider settings for that instance
or with `codex login` and `CODEX_HOME` set to the shadow path; `--smoke` prints a `NOTE login` line
for it (it checks only that the file exists, never what is in it). There are no hooks of its own, and no copy of `config.toml`, so hook trust, the himmel-ops plugin and the
Higgsfield app stay the base home's. Sessions and other state T3 or Codex creates sit in the profile home.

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
| `requireSkills` | names every profile must carry: `gpt-prompting`, `higgsfield-generate`, `higgsfield-faceless-video`, `higgsfield-prompting`, and `cook` on `creative`. A name the Antigravity profile does not resolve stops `--apply`, `--check` and `--smoke` with rc 2; a name missing from the home makes `--check` print `NOT OK`; a name `codex debug prompt-input` does not list fails `--smoke` |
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

## Modes

`codex-profiles.sh [--dry-run | --apply | --check | --smoke | --list | --instance <p>] [--profile <p>]...`

- `--list`: profile names, one per line.
- `--dry-run` (default): home, skill names and `launchArgs` per profile; writes nothing.
- `--apply`: builds the home as above. Idempotent (`UNCHANGED` lines). Removes a stale generated skill
  and a dangling or stale link; never touches anything outside the profile home or edits `config.toml`.
  Refuses (rc 2) a real `config.toml` or `hooks.json` in the home that the base home lacks.
  The profile's `skills/` directory is generated: a skill added to it by hand is removed on the next
  `--apply`. Put your own skills in `~/.codex/skills`, which every profile links.
- `--check`: `OK codex_<p>` and rc 0, or `NOT OK codex_<p>; <reason>...` and rc 1 (a skill missing or
  differing, a stale or missing link, `auth.json` in the home, an unfetched pin, or a `config.toml` or `hooks.json` in the home that the base home lacks). Writes
  nothing under the profile root, the Codex home or T3's state; the Antigravity resolve it runs may stage
  the plugin-roots links in the himmel skills cache, the same links `antigravity-profiles.sh --apply` makes.
- `--instance <p>`: `{"homePath": ..., "launchArgs": ...}` for the T3 instance, and nothing else.
  `launchArgs` is one `-c 'mcp_servers.<n>.url="..."'` token per MCP setting; T3 splits it like a shell.
- `--smoke`: one `PASS`/`FAIL` line per link a thread needs: the home, the skill list (`codex debug
  prompt-input` through a T3-shaped shadow of the home, from the repo root: every profile skill listed
  by its `SKILL.md` name, the himmel-ops skills when that plugin is enabled, and no budget-omission
  warning), isolation (the default home lists none of the profile-only skills), no hooks of its own, a
  control read of the shadow `auth.json` denied through the Codex adapter (the file itself is never
  opened), the T3 instance with this `homePath`, and the MCP commands on PATH.

rc 0 ok; 1 `--check` or `--smoke` not satisfied; 2 usage, malformed registry, failed resolve, unfetched
pin on `--apply`; 3 a skill directory under `~/.codex`, the T3 `providers/codex` state or the profile
root, or a skill that holds a symlink (checked on the staged copy; nothing reaches the profile root; `--check` of a profile with no home prints `NOT OK` and rc 1 instead); 96 seam guard refusal.

Seams (tests; registered in `scripts/chokepoints.json`): `T3_CP_REGISTRY`, `T3_CP_AGY_PROFILES`,
`HIMMEL_CODEX_PROFILE_ROOT`, `HIMMEL_AGY_SKILL_CACHE`. `CODEX_HOME` and `T3CODE_HOME` move the base home and the T3 home.

## T3 instances

`scripts/t3/provider-instances.sh` calls `codex-profiles.sh --list`, then `--check --profile <p>` for each
name. On `OK codex_<p>` and rc 0 it adds `codex_<p>` with `{"driver":"codex","enabled":true,
"config":{"homePath":...,"launchArgs":...}}` from `--instance <p>`; an existing entry is never edited,
and no `_relay` copy is made of a profile `--list` names. Under `--apply`, an installed home that reads `NOT OK` is first refreshed with
`codex-profiles.sh --apply --profile <p>` and checked again; a home never installed is not provisioned, and no
refresh runs when `CODEX_HOME` is a Codex thread's own home. A home still `NOT OK` adds nothing, and
`himmel-update` reports the step failed. `--dry-run` only says what to run. Any other outcome writes
nothing and exits 2. Its bypass scan refuses (rc 3, nothing written) any instance whose `launchArgs`
carry `--dangerously-bypass-approvals-and-sandbox`, `--dangerously-bypass-hook-trust`, `--yolo`,
`sandbox_mode="danger-full-access"` (quoted or not) or `approval_policy=never`.
The writer runs the primary checkout's own script (`docs/internals/t3-provider-instances.md`,
"Inputs it takes only from the primary checkout").

## Station setup (until a himmel-update step provisions it)

```bash
bash scripts/t3/antigravity-profiles.sh --apply --profile design     # fetches pinned skills, once
bash scripts/t3/antigravity-profiles.sh --apply --profile creative
bash scripts/codex/codex-profiles.sh --apply --profile design --profile creative   # plus any other profile you use
bash scripts/t3/provider-instances.sh --apply --settings-file ~/.t3/userdata/settings.json
bash scripts/codex/codex-profiles.sh --smoke --profile design --profile creative
```

Sign each new instance in to ChatGPT once, either in T3 (Settings, Providers, the instance) or with
`CODEX_HOME=~/.t3/userdata/providers/codex/codex_<profile>/shadow codex login`. The login lands in the
instance's shadow home as its own `auth.json`; copying one could log the other out, and nothing links the
default Codex login in. An instance entry written before it carried a `shadowHomePath` is never edited:
remove it from T3's settings and run `provider-instances.sh --apply` again. Add the printed `codex_design` and `codex_creative` to `.t3.instance_narrow` in
`~/.himmel/config.json`.

## Doctor

`himmel-doctor` check `C107-codex-profiles` runs `--list` and, for each profile whose home exists under
the profile root, `--check --profile <p>`. It prints nothing when the root or the profile home is absent.
A home that exists gets `OK` when current and `WARN` otherwise. It reads no flag: the flag
and the himmel-update step that reads it come in a follow-up, which gates this row on the flag then.

## Not covered

The live Higgsfield free-generation check from a Codex surface is the operator's.

## Test

`bash scripts/codex/test-codex-profiles.sh`, `bash scripts/t3/test-provider-instances.sh`,
`bash scripts/t3/test-antigravity-profiles.sh` and `bash scripts/test-himmel-doctor-c.sh`.
