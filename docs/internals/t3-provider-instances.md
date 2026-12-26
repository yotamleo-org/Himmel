# T3 provider instances for every launch profile

`scripts/t3/provider-instances.sh` makes each himmel launch profile (the names
`node scripts/lanes/plugin-profiles.mjs --list` prints) a T3 Code provider
instance, so the profile can be picked in T3 without the settings GUI.

## What it writes

One `providerInstances.claudeAgent_<profile>` entry per profile:

```json
{ "driver": "claudeAgent", "displayName": "Claude (<profile>)", "enabled": true,
  "config": { "launchArgs": "--settings <stable profile file> [--mcp-config <file> --strict-mcp-config]" } }
```

- The paths come from `scripts/lanes/profile-settings.sh`: content-addressed, so a
  path stays valid after the registry changes. Re-run the script after a registry
  change; it updates `launchArgs` of the `claudeAgent_<profile>` ids it owns.
- A change to a Claude instance's launch settings that changes its tool set (a deny entry, plugins, an MCP config) costs each live thread on that instance one full prompt-cache rewrite at its first turn after its next idle release, about 300k to 450k tokens per thread (figures: the T3 restart prompt-cache audit in the state repo's `specs/audits/`).
- `operator` resolves to no settings file, so its `claudeAgent_operator` instance gets a
  settings file holding only the resolver's default for a profile that sets nothing: the
  Artifact tool denied. The built-in default instance, `providerInstances.claudeAgent`
  (created when absent, its other `config` kept), gets the same file, so a T3 thread on
  either writes local HTML like a terminal session. A `launchArgs` the user set on
  `claudeAgent` is left alone with a warning (only a `--settings .../<12 hex>/artifact-deny.json`
  of the shape the script writes is refreshed), and that entry never counts as covering a profile. A profile
  with `artifact: true` (`user`, the design family) keeps the tool through its own file.
- A profile already reachable through another instance (same `<profile>.json` in
  its `--settings`, e.g. the hand-made `claudeAgent_claude_chief`) gets no new id.
  Existing instances are never removed, and none is edited except a
  `claudeAgent_<profile>` whose stable path moved (its `launchArgs` is refreshed) and the
  default `claudeAgent` (its `launchArgs` only when empty or a deny file the script wrote).
- A resolved path containing whitespace is refused (rc 2): `launchArgs` would split it.
  If the settings file changes while the profiles resolve, `--apply` writes nothing (rc 2).
- A final settings document in which any `env` / `environment` entry is named
  `*_OK` or `*BYPASS*` is refused (rc 3), nothing written. T3 keeps an instance's
  `environment` list on the instance itself, beside `config` (checked in T3 0.1.10's
  schema); the scan reads that and the `config` copies. An instance whose `launchArgs`
  carry `--dangerously-skip-permissions` or `bypassPermissions` is refused the same way.
  Separately, `scripts/hooks/guard-t3-thread-tools.sh` refuses agents any Claude instance
  whose `launchArgs` are neither empty nor exactly this script's resolved-profile line (see
  `docs/internals/enforcement.md`, "Own settings").
- A malformed settings file is refused (rc 2) and left untouched.

## Display names

An instance this script writes is named `<harness> (<profile> — <purpose>)`, for example
`Claude (design — <the design purpose>)`; the three examples below show the bare form.
The purposes come from each registry through `plugin-profiles.mjs --purposes`,
`antigravity-profiles.sh --purposes` and `codex-profiles.sh --purposes`. A profile with no
purpose (`operator`) keeps the bare `<harness> (<profile>)`. If a `--purposes` call fails,
nothing is written (rc 2).

A later run refreshes a display name, on an existing entry too, when it still has the
script's shape (`<harness> (<profile>)`, or `<harness> (<profile> — …)`). A name you changed
to anything else is kept. This refresh is an exception to every "only edit" and "never
edited" statement below.

## Temp directories

T3 threads otherwise write their temp files to `/tmp`, which is often held in RAM. Every instance
entry whose id is made of letters, digits, `.`, `_` and `-` (relay copies and the built-in
`claudeAgent` included) gets these `environment` entries:

| Name | Value | Instances |
|---|---|---|
| `TMPDIR` | `<temp root>/session.t3-<id>` | all |
| `CLAUDE_CODE_TMPDIR` | `/tmp` | `claudeAgent` driver |

- `<temp root>` is `HIMMEL_TMP_ROOT`, default `~/himmel_tmp`. It must be on disk: when it cannot be
  used, the script warns `no usable disk temp root`, adds no `TMPDIR` and leaves existing ones as they are.
- A `TMPDIR` or `CLAUDE_CODE_TMPDIR` you set yourself is kept, except that an Antigravity entry
  refuses a foreign `TMPDIR` (see "Antigravity profile instances"). An `environment` that is not a list
  is left alone.
- `<settings file>.tmproot` lists every temp root an `--apply` has used, one per line. A `TMPDIR` of
  the form `<listed or current root>/session.t3-<some id>` counts as generated and is rewritten to the
  instance's own directory, so moving the root or restoring a backup needs no hand edit.
- `--apply` creates the directories with mode 700, including missing ones when nothing else changes.
  A dry run creates none.
- The maintainer instance gets these entries only from a `--maintainer-hooks` run.
- The script's own scratch folder, `<temp root>/t3pi.<random>`, sits under the same root and is removed
  when the run ends, so a run leaves nothing behind. It falls back to the system default (`$TMPDIR`, else `/tmp`) only when
  no usable disk temp root exists. A dry run prints `dry run scratch folder <path>` and one
  `dry run would make <path>` line per instance directory on stderr, and makes none of them.
- The `CLAUDE_CODE_TMPDIR=/tmp` row above is deliberate and stays.
- On every computer `scripts/tmp-reap.sh --apply` deletes nothing until a person has run
  `bash scripts/tmp-reap.sh --allow` there once; until then it only lists what it would remove (decision 2520).
  The permission names that computer's own number, so a copied home folder does not carry it.
  After `--allow`, each `--apply` run deletes at once and moves nothing aside first. The hourly job removes up to 5000
  entries in a run (`--max-reap 5000`); without that option a run has no limit.
- `scripts/tmp-reap.sh` cleans old entries inside these directories and keeps the directories. An entry goes after a day
  without a change. It stays while a process has the directory or a folder in the entry as `TMPDIR`, works in the entry, has
  a file in it open or names it in its command line, and while the entry holds a registered worktree.
- There and directly in `<temp root>`, an entry named `HIMMEL-<number>...` stays as long as a branch, a registered worktree or an
  open PR has that number, or when that cannot be read.
- Directly in `<temp root>` it also removes a test folder (a name of the fixture families, ending in six letters and digits
  as `mktemp` ends it, with a capital and a small letter among them and not reading as a word such as `Phase2` or `Docker`, and mode 700 as `mktemp -d` makes it) after a day without a change, and a numbered `codex-shim-<number>`
  folder after two hours when all it holds is a `codex` link that leads nowhere. Files with such names stay, and so does a
  test folder with a linked worktree of a repository outside it (a `.git` file, however deep; a `.git` that is a link or cannot be read keeps it too).

## Worker mark

Every himmel profile instance is a worker unless its profile is exempt. A worker instance gets one `environment` entry,
`HIMMEL_CONSOLE_LEG`: `t3` on `claudeAgent` and `codex`, `1` on `antigravity`.

- **What it does.** The GO writer, `merge-on-green.sh`, the merge hook and the grant scripts treat a thread with any
  `HIMMEL_CONSOLE_LEG` value as a worker. The worker write fence, the station load guard,
  `jira release operator` and `stop-worker-processes.sh` also read `t3`.
  The value is `t3` and not `1` because about twelve hooks for unattended headed workers read exactly `1`; they stay off.
- **Not `HIMMEL_WORKER=1`.** The fence is registered to fail closed on it when its script is missing, so a worker thread
  in the vault would lose every shell call.
- **Which instances.** The profile is the settings file named in `launchArgs`, the folder under `codex-profiles` in
  `homePath`, and the part of the id after `claudeAgent_` or `codex_`; case does not matter. A new profile is a worker by default. Built-in `claudeAgent` and `codex`, ids of other drivers and hand-made
  ids that run no himmel profile get no mark.
- **Exempt profiles:** `auditor`, `chief`, `chief-relay`, `console-judge`, `operator`, `readiness`, `release-manager`,
  `signer`, `t3-relay`, `telegram`, `user`, `maintainer-hooks`, `maintainer-billed`, and `antigravity_chief`. The list is `MARK_EXEMPT` in the
  script and a test pins it. Only the operator adds a name: an exempt thread can sign a GO and merge without one.
  `auditor` is on it because judges run there and the verdict writer refuses a worker.
- **Codex.** On a marked Codex thread `go.sh`, `merge-on-green.sh`, `merge-fork-pr.sh` and `worker-token.sh` refuse with exit 96, also
  with a valid GO. This is intended. A chief on Codex uses the built-in `codex` instance, which has no mark.
- A running thread keeps its old environment until its provider session restarts.
- An `environment` that is not a list gets no mark, and a warning names the instance.

## Antigravity profile instances

One `providerInstances.antigravity_<profile>` entry per profile that
`scripts/t3/antigravity-profiles.sh --list` names (see `docs/internals/t3-antigravity-profiles.md`),
only when that profile's home is ready:

```json
{ "driver": "antigravity", "displayName": "Antigravity (<profile>)", "enabled": true }
```

The script never reads the Antigravity registry; it calls `--list`, then runs
`T3CODE_HOME=<X> antigravity-profiles.sh --check --profile <p>` for each name. `<X>` is the T3 home the
settings file belongs to: a `--settings-file` of the form `<X>/userdata/<file>` (made absolute first),
not the ambient `T3CODE_HOME`. Any other shape warns, and no Antigravity entry is added or checked;
the Claude entries go ahead.

| check outcome | entry absent | entry present |
|---|---|---|
| rc 0 and stdout `OK antigravity_<p>` | add the entry above | kept as is |
| rc 1 and stdout `NOT OK antigravity_<p>...` | no entry; says `skipped, home not ready (run: bash scripts/t3/antigravity-profiles.sh --apply --profile <p>)` (only when `agy` is on PATH or `<X>/userdata/providers/antigravity` exists, else `not provisioned`) | kept as is; says `home is stale, run --apply` |
| anything else (rc 2, 3, 96, 126, 127, a signal, rc 1 without the `NOT OK` line, an `OK` line naming another id), or `--list` fails | nothing written, the check's output shown, rc 2 | same |

- **Blast radius, intended:** an Antigravity fault also holds back that run's `claudeAgent_*` sync (rc 2,
  nothing written), and `himmel-update` shows `failed`. A run makes one consistent write or none; a Claude
  profile change waits until the operator fixes the Antigravity cause the report names.
- **Environments.** `antigravity_chief` is written with
  `[{"name":"HIMMEL_CONSOLE","value":"1"},{"name":"ARMAUTOMERGE","value":"1"}]`. Every other
  Antigravity instance, an existing one included, gets the entry of "Worker mark" when it is missing; that and
  its `TMPDIR` are the only edits an existing entry receives. An existing `antigravity_chief`
  whose pair differs is left alone, with one line naming it. Every Antigravity instance also gets the
  `TMPDIR` of "Temp directories".
- **What counts as the same environment.** T3 normalises each entry to `{name, sensitive, value}`, so the check
  compares the set of `{name, value}` pairs in any order and ignores a boolean `sensitive`. Any other key, a
  duplicate name, a `HIMMEL_CONSOLE_LEG` on an instance that is no worker, a value other than `1` on an Antigravity
  worker or other than `t3` on a Claude or Codex one, `ARMAUTOMERGE` anywhere but `claudeAgent_chief` and `antigravity_chief`, or an `env`,
  `config.environment` or `launchArgs` on an Antigravity entry, exits 3 with nothing written. A `TMPDIR`
  is accepted only when it is that instance's own directory (for a relay id, its base's is accepted too).
- **Himmel-only instances.** `antigravity_chief` (`HIMMEL_CONSOLE=1`) and `antigravity_worker` run the himmel
  workflow guards in any folder, scratch and non-himmel projects included. Bare `antigravity`,
  `antigravity_design` and `antigravity_creative` run them only inside himmel or luna, a worktree of himmel,
  or a repo that wires the himmel hooks. A T3 project's `defaultModelSelection` is null until set, so it
  inherits the last instance used. Pin a non-himmel project (`No project`, `station-ops`) to `antigravity`,
  or to `claudeAgent_bare` (the Claude counterpart; this script does not create it).
- **`--only <id>`** (repeatable) adds or edits only the named ids and leaves every other entry and key
  byte-identical. The operator uses it to provision `antigravity_chief` before the merge without marking the
  bare `antigravity` instance.
- **Effect of the worker marker.** An instance with `HIMMEL_CONSOLE_LEG=1` is a chief-spawned worker to every
  himmel check: it needs its chief's GO to merge and writes no verdict or disposition. The adapter-chain hooks
  that key on the marker newly apply to it, including on the bare instance the operator uses interactively:
  `read-clamp.sh` on `read_file` and the raw VM ssh deny of `block-destructive-commands.sh`.
- The printed `.t3.instance_narrow` list never contains a `_chief` id.
- An existing `antigravity_<p>` and the bare `antigravity` instance are never edited or removed, apart from the
  environment above.
- No `_relay` copy is made of any `antigravity_*` id, even one whose profile left the registry (the relay
  rule below): its `<id>_relay` home would be one no check ever passed. Each is skipped with a warning.
- The script path is not a choice: it is the primary checkout's own `antigravity-profiles.sh`
  (see "Inputs it takes only from the primary checkout").
- Its seams are registered in scripts/chokepoints.json, and the script sources
  `scripts/lib/chokepoint-seam-guard.sh` first: on the anchor checkout, in a session with a Claude
  ancestor, one that differs from the session's launch environment exits 96, before the check below.
  `T3CODE_HOME` (set here per call for `antigravity-profiles.sh`) and the operator opt-in
  `T3_PI_BUILTIN_RELAY` are not registered; the threat model and the accepted ceiling are in
  `docs/internals/t3-antigravity-profiles.md` ("The seams are fenced").
- Run `antigravity-profiles.sh --apply` first: T3 starts an instance the moment it is in its settings, and
  a home that `--check` has not passed has no himmel hooks. The operator runs it, on the live home.

## Codex profile instances

One `providerInstances.codex_<profile>` entry per profile that `scripts/codex/codex-profiles.sh --list`
names, only when `--check --profile <p>` prints exactly `OK codex_<p>` with rc 0. The entry is
`{"driver":"codex","displayName":"Codex (<p>)","enabled":true,"config":{"homePath":...,"shadowHomePath":...,"launchArgs":...}}`,
the two fields taken from `codex-profiles.sh --instance <p>` (the profile home, the profile's MCP
servers). Under `--apply`, an installed profile home that reads `NOT OK` is refreshed with
`bash scripts/codex/codex-profiles.sh --apply --profile <p>` and checked again (never a home that was not
installed, never from a Codex thread's own `CODEX_HOME`). The outcome table is otherwise the Antigravity one:
`NOT OK` adds nothing and says to run that command; any other outcome, or a failed `--list` or
`--instance`, writes nothing and exits 2. An existing `codex_<p>` is never edited, the built-in `codex`
never gets an entry, and a `codex_<p>` that `--list` names gets no `_relay` copy (a standalone `codex_*` instance keeps its relay copy). Any instance's `launchArgs`
carrying `--dangerously-bypass-approvals-and-sandbox`, `--dangerously-bypass-hook-trust`, `--yolo`,
`sandbox_mode="danger-full-access"` or `approval_policy=never` exits 3 with nothing written. See
`docs/internals/codex-profiles.md`.

## Relay copies (`.t3.relay_instances`)

A relay-marked instance is the one-click switch for a thread to reach the chief.
The operator lists base instance ids in `~/.himmel/config.json`,
beside `.t3.instance_narrow`:

```json
{ "t3": { "relay_instances": ["claudeAgent_worker-impl", "antigravity"] } }
```

- For each listed id the script adds `<id>_relay`: the base entry as regenerated in the
  same run (same driver and `config`), `enabled: true`, named `<base displayName> + chief relay`.
  A hand-edited copy is regenerated from its base; picking the copy in T3 is the click.
- A `*_relay` key never marks a profile covered, so the base still refreshes.
- An `antigravity_*` id gets no `_relay` copy (see "Antigravity profile instances"); the bare
  `antigravity` id still does.
- Off by default: an absent field, `[]` or no config file generates nothing. The file is
  read only from `$HOME/.himmel/config.json`; no env variable moves it.
- An id that names no instance warns and is skipped (rc 0). The bypass-flag refusal
  (rc 3) covers the copies. The printed narrow-list block lists the `_relay` ids; adding
  them to `.t3.instance_narrow` is the operator's.
- `codex` is a built-in with no entry. A driver-only `codex_relay` is written only with
  `T3_PI_BUILTIN_RELAY=1`; the default is off, with a warning, until a read-only
  check shows T3 lists such an entry.

## Maintainer instance (operator only)

`claudeAgent_maintainer-hooks` is the T3 instance a hook-editing worker runs on. Its settings file carries
the hook-edit marker and the hook-integrity bypass, so only the operator creates it.

```bash
bash scripts/t3/provider-instances.sh --maintainer-hooks --apply --settings-file ~/.t3/userdata/settings.json
```

- **How agents are refused.** `--maintainer-hooks` exits 2 when `CLAUDECODE` is set. It resolves the profile
  through `profile-settings.sh maintainer-hooks --allow-maintainer` (and `--mcp-config --allow-maintainer`),
  which exits 4 with `--allow-maintainer refused inside a Claude session` under `CLAUDECODE`, and exits 4 for
  this profile without the flag. The flag is the last argument.
- **What it writes.** `{"driver":"claudeAgent","displayName":"Claude (maintainer-hooks, operator only)","enabled":true,"config":{"launchArgs":"--settings <file> --mcp-config <file> --strict-mcp-config","usageLimits":false}}`.
  The grant rides the settings file's `env`, so the entry has no `environment` grant, only the two helper
  backstops every Claude instance gets and the two entries of "Temp directories".
- **Plain runs never touch it.** A run without `--maintainer-hooks` creates no maintainer entry and leaves an
  existing one (any id starting `claudeAgent_maintainer-`, or any instance whose `--settings` file is
  `maintainer-*.json`) byte-identical. Its absence is not reported as a missing profile.
- **No relay copies.** The relay plan skips such an instance with `skip relay copy of denied role`, by id or by
  settings file name, so listing it in `.t3.relay_instances` makes no `_relay` copy. It is never printed in the
  `.t3.instance_narrow` list.
- **The `enabled:false` toggle.** Between hook workers the operator sets the entry to `enabled:false`. A
  later `--maintainer-hooks --apply` refreshes `launchArgs` and keeps `enabled:false`; set it back to `true`
  only to start a hook worker.
- **Always last.** The run deletes and re-adds the entry, so it is the last key of `providerInstances`. A
  driver-only `claudeAgent` target can then never resolve to it as the first fit.
- **New worktree only.** Start every thread on this instance on New worktree, never the primary checkout:
  the hook-integrity bypass is honoured only in a linked worktree.

## Limits readout: exemption

T3 shows "Could not read limits." for every `claudeAgent_<profile>` instance. The
exemption: the writer sets `config.usageLimits: false` on each of these instances and
keeps the feature. It takes effect only once T3 Code reads that key (below); until then
the readout stays as it is.

- **Cause (read from the T3 source; the probe was not re-run):** T3 reads a Claude
  instance's limits with one `claude` process per instance (`ClaudeProvider.ts`,
  `probeClaudeCapabilities`), and gives the usage call 4 s (`DEFAULT_TIMEOUT_MS`).
  A failure or timeout is reported as "Could not read limits." The probe never reads an
  instance's `launchArgs`, so the profile settings are not the cause. The probe does read
  an instance's `homePath` (as `CLAUDE_CONFIG_DIR`) and `binaryPath`, and these instances
  set neither, so all of them probe the same default Claude account at once. The likely
  cause is that load against the 4 s limit; it is unconfirmed.
- **Switch:** T3 has no `config` key that turns the probe off today (`enabled: false`
  turns the whole provider off). The change is drafted, to be offered upstream by the
  chief: an instance `config.usageLimits: false` that leaves the readout out. The writer
  already sets that key on every `claudeAgent_<profile>` instance (new, or one that
  already covers a profile) that carries none; an explicit value is kept, a relay
  copy inherits its base's, and the built-in `claudeAgent` instance gets none. A T3
  Code that does not read the key ignores it, so the readout is not off until the
  upstream switch ships and the station's T3 includes it.
- **Turning it back on:** the feature code is not touched. Once T3 reads the key, set
  `config.usageLimits` to `true` on an instance to restore its readout; the writer keeps
  an explicit value on later runs.
- A change to the station's live T3 settings reaches the station only through
  `himmel-update` after a merge, never hot.

## Dry run, then apply

```bash
bash scripts/t3/provider-instances.sh --settings-file ~/.t3/userdata/settings.json
bash scripts/t3/provider-instances.sh --apply --settings-file ~/.t3/userdata/settings.json
```

The default `--dry-run` prints a diff and the ids to add to
`.t3.instance_narrow` in `~/.himmel/config.json`: each `claudeAgent_<profile>` the settings carry,
each `_relay` copy, and every other enabled non-`claudeAgent` instance in the proposed
settings. It also names the built-ins `codex` and `claudeAgent`, once each, with or
without an entry: T3 enables exactly those two when unconfigured
(`DEFAULT_ENABLED_DEFAULT_INSTANCES` in pingdotgg/t3code `c621d5fe`,
`packages/contracts/src/settings.ts`). One is left off only when its entry has
`enabled: false` or `config.enabled: false` (`resolveProviderInstanceEnabled`, same file);
no `codex` entry is written for the list (the script never writes the
config file; `guard-t3-thread-tools.sh` refuses bypass instances, ids off the optional
`.t3.instance_narrow`, and every id when its config,
T3's settings or the harness registry cannot be read; see `docs/internals/enforcement.md`).
`--apply` first copies the file to `<file>.bak.<UTC stamp>`, then replaces it
atomically. Only the newest `T3_PI_MAX_BACKUPS` (default 5, a positive integer, else rc 2)
stamped backups are kept; older ones are pruned, and files that do not match the stamp
pattern or are symlinks are never touched. A symlinked settings file is refused (rc 2, the
link path named on stderr, nothing written): the script fails closed rather than follow or
replace the link, so point `--settings-file` at the real file. `himmel-update`'s
`t3_providers` step runs the script with `T3_PI_RESOLVER`, `T3_PI_PROFILES` and
`T3_PI_EMPTY_OK` unset, so those three, exported in the caller's shell, never reach the live sync.
Every other variable in the table below is refused there when it holds any other value. The live T3 settings file is fenced by `block-edit-live-settings`, so
an agent applies it only through the update step:

```bash
bash scripts/himmel-update.sh --only t3_providers
```

That step runs `--apply` on `${T3CODE_HOME:-$HOME/.t3}/userdata/settings.json`, is
idempotent, and also runs at the end of every full `himmel-update.sh`.

## Inputs it takes only from the primary checkout

The script writes what the primary checkout's files define, whatever the caller exports in the
variables of the table below; those under "Read as given" still count. It finds
that checkout from its own tree: a tree with no `.git` (a release install) is its own; otherwise it
is the parent of the git common directory, read with no caller environment. From a linked worktree
it then runs the primary checkout's resolver, registry, Antigravity, Codex and thread list scripts,
never the worktree's. A tree that is not a worktree the primary lists is refused (rc 2).

Each variable here must be unset, empty, or hold exactly the value shown (`<P>` is the primary
checkout). Anything else is refused with `provider-instances: REFUSED - <NAME> is set, ...`, one
line per variable, never its value, rc 2, nothing written, in `--dry-run` too.

| Variable | Expected value |
|---|---|
| `HIMMEL_REPO` | `<P>`, any spelling of that directory |
| `T3_PI_RESOLVER` | `<P>/scripts/lanes/profile-settings.sh` |
| `T3_PI_AGY_PROFILES` | `<P>/scripts/t3/antigravity-profiles.sh` |
| `T3_PI_CODEX_PROFILES` | `<P>/scripts/codex/codex-profiles.sh` |
| `T3_PI_EMPTY_OK` | `operator` |
| `PLUGIN_PROFILES_REGISTRY` | `<P>/scripts/lanes/plugin-profiles.json` |
| `PLUGIN_PROFILES_ADAPTERS` | `<P>/scripts/guardrails/himmel-adapters.json` |
| `HIMMEL_PROFILE_REPO` | `<P>` |
| `HIMMEL_PROFILE_SETTINGS_DIR` | `$HOME/.himmel/launch-profiles` |
| `T3_AP_REGISTRY` | `<P>/scripts/t3/antigravity-profiles.json` |
| `T3_AP_PLUGIN_PROFILES` | `<P>/scripts/lanes/plugin-profiles.json` |
| `T3_AP_ADAPTER` | `<P>/scripts/hooks/antigravity-hook-adapter.sh` |
| `T3_AP_BACKSTOP` | `<P>/scripts/antigravity/install-antigravity-backstop.sh` |
| `HIMMEL_AGY_SKILL_CACHE` | `$HOME/.himmel/cache/agy-skills` |
| `T3_CP_REGISTRY` | `<P>/scripts/codex/codex-profiles.json` |
| `T3_CP_AGY_PROFILES` | `<P>/scripts/t3/antigravity-profiles.sh` |
| `HIMMEL_CODEX_PROFILE_ROOT` | `$HOME/.himmel/codex-profiles` |
| `HIMMEL_CONFIG_DIR` | `$HOME/.himmel` |
| `HIMMEL_FLAGS_TSV` | `<P>/scripts/lib/flags.tsv` |
| `HIMMEL_PROFILE_GC_DAYS`, `HIMMEL_PROFILE_GC_REF_FILES` | unset |
| `HIMMELCTL_CACHE_DIR` | `$HOME/.claude/himmel` |
| `HIMMEL_PROFILE` | unset; `himmel.conf.local` still names the profile |
| `CODEX_HOME` | `$HOME/.codex`, or a Codex thread's own home: `$HOME/.himmel/codex-profiles` or a folder under it, or one named `userdata/providers/codex/codex_*` or below it (no home is then refreshed under it, and no child sees it) |

`$HOME/.jq` is refused as well: jq loads it as code into every filter. Every `GIT_*` variable is
dropped before any child runs, and no child reads a global or system git config file.

Read as given: `T3_PI_PROFILES` (names fewer profiles), `T3_PI_BUILTIN_RELAY`,
`T3_PI_MAX_BACKUPS`, `HOME`, `T3CODE_HOME`, `CLAUDE_CONFIG_DIR`, `TMPDIR`, `HIMMEL_TMP_ROOT`
(where instance temp folders go) and `HANDOVER_DIR` (the context-defaults switch; see "Where the
compaction limit's switch is read"). The thread list also reads `T3_SEND_BIN`, `T3_SEND_PROJECT`,
`T3_USERDATA`, `T3_PROC`, `T3_ACP_MCP_NODE`, `T3_ACP_MCP_ENTRYPOINT`, `T3_LIST_SHOW_TIMEOUT` and
`THREAD_LIST_SHOW_JOBS`; its `--working` answer, the only one this script asks for, uses none of them
and takes the userdata folder from `--settings-file`.

An account that moved its Codex home, its himmel config folder or its himmelctl cache folder, or that
selects its profile with `HIMMEL_PROFILE`, gets rc 2 from this script, so the `t3_providers` step
cannot run there.

Not covered: a caller that edits the code it runs, or sets a variable that makes bash, node or the
loader run other code (`PATH`, `NODE_OPTIONS`, `BASH_ENV`).

## A profile waits while a T3 session on it works

When the environment or the start arguments of a profile change, T3 closes that profile with every session on
it. The other profiles and their sessions stay as they are. So `--apply` looks for working sessions right before
it writes, and decides for each profile by itself:

- A profile that would change or be removed and has a working session **waits**: its old entry stays as it is.
- Every other change is written, with one backup. Temp directories are not made for the profiles that wait.
- A profile that is new in the file has no session yet, so it is written. The exception is a built-in profile such as
  `claudeAgent`: T3 runs it without an entry, so its first entry waits like any other change.
- A `_relay` copy is a profile of its own.

One line names the profiles that were written and those that wait, each with the number of its working sessions.
It ends with the command that applies the rest now. That command names only the waiting profiles (`--only`).

**Exit code.** 5 when at least one profile waits, also when others were written. 0 when none waits. A dry run says the
same with "would" and exits 0.

- **Working** means, in any project: a run that is queued, starting, running or waiting, or a thread with a
  background run or a child that has not ended. A thread that only watches a pull request does not count, because
  T3's server keeps that watch. A settled or archived thread counts while a run of it is open.
- **Which profile a session belongs to.** The one chosen in the thread, and the one its open run, its current
  provider thread or its background run uses. They differ after somebody changed the model during a turn; then the
  session counts for both. A child counts for its own profile, and its parent for the parent's. A child on another
  computer counts for no profile here.
- **A working session that does not say which profile it uses** could belong to any, so every changed profile waits.
  New profiles are still written.
- **Where this comes from.** `scripts/t3/thread-list.sh --working <userdata folder>` reads `statev2.sqlite`
  beside the settings file, opened read-only, with the same code as `--census`. It prints the number of working
  sessions, how many of them name no profile, and the number for each profile.
- **Is T3 running?** A T3 server holds an exclusive lock on `server-owner.sqlite` in that folder, and the
  operating system drops the lock when the process ends, even after a crash. A T3 from before that lock is found
  by `server-runtime.json`: its process is alive and did not start after the record was written. If T3 does not run, old
  rows that still say "running" are ignored and every change is applied.
- T3 runs and the state cannot be read, or neither the lock nor the record tells whether T3 runs: nothing is written,
  also no new profile, and the line gives the reason. No
  `statev2.sqlite` beside the settings file: every change is applied.
- When nothing would change, the script does not look and says "no change".
- Every kind of change waits, also a new name that T3 would take over without closing anything. A pure change of
  order does not wait.
- A session that starts between the check and the write is not seen. Only the profiles' temp directories and the
  backup are made in between.
- A run from inside a T3 session always sees at least that session, so that session's own profile waits.

**On purpose.** `--apply --close-working-sessions` applies everything it is asked for although sessions work, and T3
closes the sessions of the changed profiles. No environment variable does this, and `himmel-update.sh` never uses the
option.

**In the update.** The `t3_providers` row of the status table reads `waiting` when at least one profile waits, and
names what was written, what waits and the command. It is not a failure: the update's exit code is the one of a skipped
step, and the next update tries again.

## Where the compaction limit's switch is read

The 400K compaction limit (`CLAUDE_CODE_AUTO_COMPACT_WINDOW`) is off while `.context-defaults-off` lies in the
handover folder. A run from cron does not have `HANDOVER_DIR` in its environment, so the script loads it from the
himmel configuration or `.env` first, from the primary checkout, whatever the current folder is. A
relative `HANDOVER_DIR` is read from the primary checkout too.

- The folder is known when `HANDOVER_DIR` names an existing folder.
- With no `HANDOVER_DIR`, the primary checkout's own `handovers/` counts only when somebody recorded that choice: an empty
  `HANDOVER_DIR=` line in `.env` (`/handover-setup`, inline) or `handover.mode` `inline` in the installer's saved
  answers. The folder must exist, and no `settings.json` of Claude may name another `HANDOVER_DIR` or be
  unreadable: neither the one in `~/.claude` nor the one in `CLAUDE_CONFIG_DIR`.
- In every other case the folder is not known. The script says so, and the limit stays in every profile as it is:
  neither added nor removed.
- A release install with no `.git` is different with no `HANDOVER_DIR`: its own `handovers/` must exist for
  the recorded choice to count, but the switch is then looked for in the `handovers/` of a git checkout that
  holds the tree, not in its own. With no such folder the limit is off.

## Test

`bash scripts/t3/test-provider-instances.sh` (fixture checkouts only; the Codex rows are `CX1`-`CX8` and `CXR1`-`CXR9`, the primary-checkout rows are `PIN1`-`PIN18`, `C1` and `C2`).

The chief-thread scripts (`t3-send.sh`, `chief-threads-check.sh`) are
described in `docs/handover/running-a-chief.md`, "Chief threads in T3 Code"; their tests
are `scripts/t3/test-t3-send.sh` and `test-chief-threads-check.sh`.
