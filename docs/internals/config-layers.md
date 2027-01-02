# Configuration layers

Every himmel setting has one home and one rule for who wins. This page lists
the homes, who owns each one, whether it is tracked in git, and the order in
which they are read.

Settings come in two scopes. **User scope** is every file under `~/.himmel`
(and the keyring): it applies to every repo you run himmel in. **Project
scope** is one file, `.himmel/project.conf`, committed in a repo you adopted:
it applies only to sessions that run in that repo. A project file can change
the project-scope behaviour keys for its repo, and can make a gate stricter than your user
setting, but never looser.

## The layers

| Layer | File | Owner | Tracked? | Holds |
|---|---|---|---|---|
| Project override | `<repo>/.himmel/project.conf` | the repo's maintainers (a hook refuses agent writes) | yes, in the adopted repo | project-scope behaviour keys (never station paths or identity), and gate-policy keys that may only tighten |
| One person in one project | `<repo>/.himmel/project.conf.local` | you, on this machine (the same hook refuses agent writes) | never; a tracked copy is ignored with a line on stderr | the project-scope behaviour keys and `LUNA_VAULT_PATH`; no gate-policy keys |
| Secrets | the OS keyring through `scripts/lib/himmel-secrets`, then legacy `<primary checkout>/.env` | operator | never (gitignored, unreadable to agents) | API tokens, passwords, credentials, and the keys not yet classified (below) |
| Behaviour config | `~/.himmel/himmel.conf` | operator, reviewable | yes on a luna install (a link to `<vault>/.himmel/himmel.conf`); a plain file otherwise | non-secret knobs: `HANDOVER_DIR`, `CR_PROFILE`, `HIMMEL_INITIATIVE`, … |
| Station profile | `<vault>/.himmel/profiles/<name>.conf`, found beside the link target of `~/.himmel/himmel.conf` | operator, reviewable | yes, in the vault | the same behaviour keys, for one named station; `himmel.conf` is the DEFAULT profile |
| Local override | `~/.himmel/himmel.conf.local` | operator, this machine | never | the same keys, for one machine only |
| Gate policy | `~/.himmel/config.json`, under `"policy"` | operator only (a hook refuses agent writes) | no | `CR_REQUIRE_CROSS_MODEL`, `CR_FLOOR_FALLBACK`, `ARMAUTOMERGE`, `ENV_MIGRATION_CONSENT`, `HIMMEL_FLEET_CAP` |
| Adopter config | `~/.himmel/config.json`, other fields | `himmelctl install`; `jira.sectorField` by the operator | no | luna cadence, bridge, PHI declarations, the Jira Sector field id (`jira.sectorField`) |
| Install profile | `~/.claude/himmel/install-profile.json` | `himmelctl install` | no | the wizard's answers, replayed by `--from-profile` |
| Handover registry | `~/.claude/handover/registry.json` | `/handover` | no | handover repos, buckets, branch prefixes |
| Plugin and lane profiles | `scripts/machine-setup/` profiles, chief-kit `--profile` | himmel repo | yes | which plugins and tools a session loads |
| Chief rules | chief template, worker and judge system prompts, hooks | himmel repo | yes | how chiefs and workers behave |
| Per-chief state | the fleet manifest in the handover bucket | the chief | in the state repo | which workers are live, their docs and tokens |

Status and state are never tracked as configuration: a file that changes
every session (fleet manifest, queue locks, ledgers) is state, not config.

## Who wins

Behaviour keys, read by `load_dotenv` in `scripts/lib/load-dotenv.sh`:

1. the process environment (a non-empty value)
2. `<repo>/.himmel/project.conf.local`, project-scope keys and `LUNA_VAULT_PATH`
3. `<repo>/.himmel/project.conf`, project-scope keys only
4. `~/.himmel/himmel.conf.local`
5. the active station profile (next section), when one is named
6. `~/.himmel/himmel.conf`, the DEFAULT profile
7. legacy `.env`, with a `DEPRECATED` notice on stderr
8. the consumer's own default

Gate-policy keys, read by `load_policy` in `scripts/lib/load-dotenv.sh`:

1. `~/.himmel/config.json` `.policy`
2. legacy `.env`, with a `DEPRECATED` notice
3. unset, which every gate treats as its safe default

Then the project file is checked: a policy key it sets replaces the value
above only when it is stricter (next section).

`CR_IMPL_FAMILY_SINCE` is an operator-only policy key. It sets the UTC cutoff
date for family-aware review in `YYYY-MM-DD` format. A project file cannot
set the cutoff. Leaving the key unset keeps legacy review.

The process environment is **not** in the policy list. A gate-policy key can
only change by editing a file the operator owns, so
`CR_FLOOR_FALLBACK=claude-only bash scripts/cr/clear-review-marker.sh` does not
loosen the review gate; `load_policy` drops the value and prints
`ignoring process-env CR_FLOOR_FALLBACK`. A policy key written into
`himmel.conf` or `himmel.conf.local` is ignored too, because no hook guards
agent writes to those files yet.

Secrets come from the resolver (next section), never from `himmel.conf`. A
secret key planted in `himmel.conf` is never loaded.

A policy key exported from a shell profile (for example a sourced
`~/.config/himmel/env`) is process env too, so it is ignored with the same
notice. Move it into `config.json` `.policy`; a behaviour key exported there
still wins, as the list above says.

The policy directory is `<account home>/.himmel`, where the home comes from
the account's passwd entry (`getent passwd`, or `dscl` on macOS), never from
`$HOME`. So `HOME=/tmp/x bash scripts/cr/clear-review-marker.sh` still reads the
operator's own policy file, not one planted under `/tmp/x`. Behaviour keys in
`himmel.conf` still follow `$HOME` (or `HIMMEL_CONFIG_DIR`).
`HIMMEL_LUNA_CONFIG_PATH`, which `himmelctl` honours for its own fields, is
not consulted for policy. The test suites set `HIMMEL_POLICY_FOLLOWS_HOME=1`
to point the policy directory back at their temp `$HOME`. That variable is a
registered seam on the gates that read policy (`scripts/chokepoints.json`),
so a per-call prefix or export of it in a session is refused.

### The project override

The file is `.himmel/project.conf` at the root of the repo's primary
checkout, in the same `KEY=value` form as `himmel.conf`, parsed and never
executed. The repo is the one the command runs in, found through
`git rev-parse --git-common-dir`, so a session in a worktree reads its
primary checkout's file, not the worktree's copy. The gate scripts pass
`--root` pointing at the himmel checkout; that root still picks `.env`, but
never the project file. Outside a git repo there is no project file.

- **Behaviour keys**: the project file serves project-scope keys only:
  `CR_PROFILE`, `CR_CLAUDE_AGENTS`, `TICKET_ID_REQUIRED`, `TICKET_ID_PATTERN`,
  `TICKET_ID_EXEMPT_AUTHORS`, `TRACKER`, `CONVENTIONAL_COMMITS`, `JIRA_PROJECT_KEY`,
  `JIRA_PROJECTS`, `JIRA_BASE_URL`, `JIRA_EMAIL`, `HIMMEL_MINERVA_GATE`, `HIMMEL_MINERVA_QUESTIONS`,
  `HIMMEL_MINERVA_LINES` and `HIMMEL_DOC_FRESHNESS`. They beat `himmel.conf.local` and
  `himmel.conf`; the process environment still beats the project file.
  Station-scope keys (`HANDOVER_DIR`, `LUNA_VAULT_PATH`, `USER_SLUG`,
  the org and account ids, `HIMMEL_UPDATE_AUTOSTASH`, the
  initiative and AFK keys) are never read from it, even when `himmel.conf`
  does not set them, so a committed file cannot move where a station keeps
  its state.
- **Gate-policy keys** from the project file can only tighten. Each key has a
  strict side, read as the gates read it (trimmed, any case):

  | Key | Strict | Loose |
  |---|---|---|
  | `CR_REQUIRE_CROSS_MODEL` | `1`, `true`, `on`, `yes` | anything else, or unset |
  | `CR_FLOOR_FALLBACK` | anything but `claude-only`, or unset | `claude-only` |
  | `ARMAUTOMERGE` | anything but `1`, `true`, `on`, `yes`, or unset | `1`, `true`, `on`, `yes` |

  A project value on the strict side replaces a user value on the loose side,
  so `CR_REQUIRE_CROSS_MODEL=1` in the project file turns the cross-model
  requirement on for that repo when your user value is `0`. A project value
  on the loose side, while your user value is strict, is ignored with one
  line on stderr:
  `himmel: ignoring CR_FLOOR_FALLBACK from <file>: a project file may only tighten gate policy, never loosen it`.
  `load_dotenv` applies the same rule to the policy keys it serves, even
  one the process environment set, so `pr-check-env.sh` shows the project
  file's tightening the gate enforces.
  A project `ARMAUTOMERGE=0` governs only what
  `merge-on-green.sh` reads through `load_policy`. It does not stop an `ARMAUTOMERGE=1` passed to `merge-on-green.sh`
  in its environment.
- **Secret keys** are never read from the project file. A token written there
  is skipped and the resolver order below applies.
- **Writes**: `block-himmel-config-writes.sh` refuses an agent's Edit, Write
  and `apply_patch` on any `.himmel/project.conf`, in any repo or worktree, and
  a Bash command that names one, except a plain read. A session therefore
  cannot change its own repo's settings; the maintainers change the file by
  hand or with `himmelctl config set <path> <value> --layer project`, which
  refuses an agent session, and through review like any other tracked file.

### Station profiles

`~/.himmel/himmel.conf` is the DEFAULT profile. A named profile is
`<vault>/.himmel/profiles/<name>.conf`, in the same `KEY=value` form, parsed
and never executed. It sits in the vault beside the file `himmel.conf` links
to, so it is tracked with DEFAULT; a plain `himmel.conf` (no vault link) has no
profiles.

- **Selecting one**: `HIMMEL_PROFILE=<name>` in the process environment, else
  a `HIMMEL_PROFILE=<name>` line in `~/.himmel/himmel.conf.local`, which is
  per machine and never tracked. The tracked files cannot select a profile. A
  name that is not a plain file stem (letters, digits, `.`, `_`, `-`; no
  leading dot) selects nothing, so a name cannot walk out of `profiles/`.
- **Layering**: a profile key beats DEFAULT, and loses to the process env,
  the project file and `himmel.conf.local`. A key the profile lacks falls
  through to DEFAULT.
- **Behaviour keys only**: the profile is read by the same class filter as
  `himmel.conf`, so a gate-policy or secret key in it is never honoured.
  Policy still comes only from `config.json`, read by `load_policy`, which
  never opens a profile.
- **Creating one**: `bash scripts/setup/migrate-env-config.sh --vault <dir>
  --profile <name>` makes `<dir>/.himmel/`, links `himmel.conf` into it, and
  creates an empty `profiles/<name>.conf`. Re-run it with only `--profile
  <name>` on a linked vault. It needs no `.env`, and never overwrites an
  existing profile.
- **Uninstall**: profiles live in the vault, behind the `himmel-conf` link,
  so `--purge-state` unlinks `himmel.conf` and never touches them; no manifest
  row is added.

### Failure behaviour

| Situation | Behaviour keys | Gate-policy keys |
|---|---|---|
| `himmel.conf` missing | fall through to `.env`, then the default | n/a |
| `config.json` missing | n/a | notice; legacy `.env` or the safe default |
| `config.json` not valid JSON | notice; legacy `.env` | `load_policy` returns non-zero; `clear-review-marker.sh` refuses (exit 14) |
| `.env` present but unreadable | key stays unset | `load_policy` returns non-zero; the gate refuses |
| the account's passwd entry cannot be read | n/a | `load_policy` returns non-zero; the gate refuses |

`himmel-doctor` check C74 reports a half-migrated station: `himmel.conf`
missing or unparseable, behaviour keys still in `.env`, and gate keys the
policy file does not yet hold. It prints key names only, never values.

A missing file never turns a gate on its permissive side: unset policy keys
leave the cross-model requirement off, the floor fallback off, and automerge
off, which are today's defaults.

On an installed station (`~/.claude/himmel/install-profile.json` exists), a
missing `config.json` that existed before is a C74 FAIL, not a notice: every gate
has fallen back to its default. It existed before when a backup holds a copy or
the last healthy snapshot recorded it. A no-op install never creates the file, so
without either sign the row stays INFO. The row C74-config-keys warns for each file that lost keys since the
last healthy snapshot.

### The config audit log, backups and restore

`scripts/lib/config-audit.sh` makes a lost or shrunken station
config loud and recoverable:

- **Every write is backed up and logged.** The writers (`himmelctl` luna and
  behaviour config, `migrate-env.sh`, the hook and telemetry wirers, the trust
  wirer and `uninstall.sh`) call `pre` before a write and `post` after it. A
  backup holds the whole set together: the `.env`, `himmel.conf`,
  `himmel.conf.local` and `config.json`. A restore therefore brings back keys
  that lived in `.env` before the split. The 10 newest backups per file are kept
  (`HIMMEL_CONFIG_BACKUPS_KEEP`). Each backup holds a copy of the `.env`, so
  `block-read-secrets.sh` refuses a session's read of the backups (by the
  spelled and the resolved path), and every uninstall removes them.
- **The audit log** `~/.himmel/state/config-audit/audit.jsonl` has one row per
  write: time, pid, session, script, file, action, before/after sha256 and the
  added, removed and changed key NAMES. It never holds a value. A session's
  refused `rm` or `mv` of a config file (`block-himmel-config-writes.sh`) adds
  a `denied` row.
- **The watcher.** The Telegram bridge runs `config-audit.sh watch` every 60 s.
  An unaudited deletion, truncation or key loss alerts the operator's DM and
  every live chief inbox, naming the file, the lost keys and the newest backup
  that holds them. `config-audit.sh accept` takes the live set as healthy after a
  deliberate hand edit. Each pass is counted in
  `~/.himmel/state/config-audit/watch-days.jsonl`, one row per UTC day (passes,
  failures, alerts, rereads and same-day gaps over ten minutes). The record
  keeps 60 days without key names or values. `config-audit.sh week` shows
  seven days, calculates gaps across midnight and marks days before the first
  recorded pass as `no history`.
- **The events.** While the state database is enabled, every write also leaves a
  `config.write` event with the checksums before and after, the key names and the
  backup. `himmelctl` and the restore record it before the rename, the other
  writers right after it. The watcher compares each file's checksum with the last
  event. A change without an event becomes one `config.drift` event and one alert
  (a hand edit, or a write made while the database could not record it);
  a write that was recorded and never arrived is marked `write-not-applied`. A file
  the watcher meets for the first time is recorded as `first-seen`, without an
  alert. `accept` writes `config.ack` for the files of its own set; a changed file
  of another checkout stays open until `accept --file <path>`, or until its folder is
  gone. An event holds key
  names and checksums, never a value: a name out of `.env` or `himmel.conf` is
  written only when himmel's own files name it, and as `?` otherwise. A write goes
  on when the database is absent, disabled, locked or broken, and says so in one
  line. A watcher pass that could not record a change does not count as a pass, and
  two passes never run at the same time. Three doctor rows read this:
  C74-config-missing fails while a watched file is gone, C74-config-drift warns
  until the operator accepts, and C74-config-watch warns when the watcher's last
  complete pass is over 5 minutes old and the database is in use. A pass that
  cannot take its lock is skipped and says so.
- **The restore.** `config-audit.sh list` shows the backups with a key-name diff.
  The operator restores from Telegram with `/config restore <id> <code>`
  (`scripts/telegram/README.md`). The code is a TOTP from a separate seed,
  `~/.himmel/secrets/config-restore.seed`, enrolled in a plain terminal with
  `python3 scripts/telegram/config-restore.py enroll`. The restore runs in the
  bridge's process, never in a session: the guard refuses the restore, accept
  and enroll verbs from a Claude session.
- **One key, one file, and dropped keys.** At the operator's own prompt,
  `restore <id> --file NAME` puts back one file of the set and
  `restore <id> --key NAME` puts back one key (a dotted name in `config.json`;
  add `--file` when two files hold the key). Both are backed up and logged like
  a whole restore, and neither runs `migrate-env.sh`. A restore's output lists
  the key names it removes and changes, ahead of the result. When it would
  remove any, or replace a non-empty `config.json` it cannot parse, it writes
  nothing without `--yes`. From Telegram that is
  `/config restore <id> <code> yes`, with a fresh code. The phone route has no
  `--key` or `--file`: it restores the whole set.

Limit: the seed, backups and audit log are owned by the same uid as every
session, so a session can read the seed or plant a backup. The TOTP defends
against a forged or hijacked Telegram sender, not against a hostile same-uid
session. Upgrade path: a root-owned store with the restore as an afk-sudo kind
(after the afk-sudo root helper).

Limit: a planted newest backup becomes the watcher's "newest good backup"
suggestion, and `list` names a changed key only as "values differ", so the
operator cannot tell a planted value from a real one before restoring. Upgrade
path: the same root-owned store, whose backups a session cannot write.

## Secrets: the keyring resolver

`scripts/lib/himmel-secrets` serves every secret-class key. `load_dotenv`
asks it for secret keys it has not found yet, so shell consumers need no
change. Order, first hit wins:

1. the process environment (a non-empty value)
2. `$CREDENTIALS_DIRECTORY/<KEY>` (a systemd unit's `LoadCredential=`)
3. the OS keyring: first the item for this project
   (`service himmel key <KEY> project <primary checkout path>`), then the
   user-wide item (`service himmel key <KEY> scope user`)
4. legacy `.env`, with one `DEPRECATED` line on stderr naming the keys,
   printed only where `secret-tool` is installed (never on macOS)
5. unset

The keyring is libsecret's `secret-tool` against a Secret Service such as
gnome-keyring or KWallet on Linux, and the login Keychain through `security` on
macOS (service `himmel`, account `<KEY>`; a project item uses service
`himmel:project:<primary checkout path>`). A value is written through
`security -i` on stdin as hex, never on an argv, and `load-dotenv.sh` asks the
resolver on macOS whenever `security` exists. A locked login Keychain (an SSH or
cron session) prints `keyring locked (Keychain locked: ...)` and falls through,
with no GUI prompt. The resolver never prompts: a locked keyring prints
`himmel-secrets: keyring locked (unlock the wallet or run himmel-secrets status)`
and falls through within 3 s, and a cron or systemd job without
`DBUS_SESSION_BUS_ADDRESS` finds the session bus under
`$XDG_RUNTIME_DIR/bus`, or `/run/user/<uid>/bus` when `XDG_RUNTIME_DIR` is
unset too. `HIMMEL_SECRETS_KEYRING=off` skips the keyring.

The secret keys of a `.env` that git tracks are refused with one line naming
the file; only an untracked `.env` serves secrets.

Verbs: `get KEY…`, `exec [--require] --keys KEY[,KEY…] -- <command>` (runs the
command with only those keys added to its env; see "Wrapping a unit" below),
`status [KEY…]` (the layer serving
each key, names only), `put KEY` (value from stdin or a silent prompt;
`--project` stores a per-project item), `import-env <file>` (stores each
secret key of a dotenv file that `scripts/himmelctl/lib/secrets-manifest.json`
lists, in `secrets` or `stationSecrets`, and prints names only; any other line is named by its number, and a
file whose quoted value does not close on its line is refused) and `export-env <file>`
(writes the keyring's himmel items to a new 0600 dotenv file), and `restore KEY`
(brings back the value the last store replaced; a kept value is removed after 7
days by the next `put`, `put-if-absent`, `import-env`, `restore` or `status`).
`connect` and `sync` belong to a password vault as the store: [secrets.md](secrets.md#a-password-vault-as-the-home-of-your-keys).
`block-read-secrets.sh` refuses an agent's direct `get`, `put`, `import-env`,
`restore` and `export-env` commands and direct keyring reads. That is not a full
barrier: an agent can still reach `get` by sourcing the script
(`. scripts/lib/himmel-secrets get KEY`), a gap still open.

The keyring wins over `.env`, so a key rotated in `.env` keeps resolving to
its old keyring copy (`himmel-secrets status KEY` shows `layer=keyring`), and
`block-read-secrets.sh` keeps a Claude session from running `put`,
`import-env` or `same-value` to fix it. The operator fixes it in a
terminal of their own: `himmel-secrets import-env` for the file, or `himmel-secrets put --stdin <NAME>` for one key.

This covers a user-scope item only. A project-scope item takes precedence over
the user-scope one. For `layer=keyring-project`, update or remove the project
item yourself.

Details: check C75 (`C75-keyring`, `C75-secrets`) in `scripts/himmel-doctor.sh`.

### Wrapping a unit: `exec --require`

Without `--require`, `exec` skips a key that resolves to unset and still runs
the command, so a unit that starts before the wallet opens runs without its
secret and exits 0. A program that does not check its own secret then looks
healthy. Wrap a unit that has no restart settings of its own this way, in a
drop-in (`ExecStart=` empty first, to reset it):

```ini
[Service]
Restart=on-failure
RestartSec=30
ExecStart=
ExecStart=/home/<user>/.local/bin/himmel-secrets exec --require --keys NAME -- <the original command>
```

A unit that already sets `Restart=`, `RestartSec=` or a start limit keeps them:
change only its `ExecStart=`. `telegram-bridge` has a deliberate circuit breaker (`StartLimitIntervalSec=600`,
`StartLimitBurst=5`); a drop-in that sets
`StartLimitIntervalSec=0` would change what it does.

`--require` only refuses: when a named key resolves to unset it exits 1 before
the command starts, names the keys on stderr and never prints a value. It does
not retry. Whether the unit retries comes from the unit:

- With no `Restart=`, the unit stays `failed` until someone restarts it.
- With `Restart=on-failure`, the unit retries until systemd's start limit stops
  it. The user manager's default is 5 starts in 10 s, which a `RestartSec=`
  under 2 s reaches (measured on the VM: `RestartSec=1` ended `failed` after 5
  restarts, `RestartSec=3` kept retrying). `RestartSec=30` stays well clear.
- A unit with its own limit stops retrying when it is reached: `telegram-bridge`
  (5 starts in 600 s, `RestartSec=10`) gives up after about 50 s and stays
  `failed`, even if the wallet opens a minute later. While the limit's window is
  open a manual restart is refused: run `systemctl --user reset-failed <unit>`
  first, then `systemctl --user restart <unit>` (measured on the VM with a
  600 s window: the restart did not start the unit, and after `reset-failed` it
  did). Keep that limit on `telegram-bridge`; it is intended.
- Every retry writes journal lines: the refusal line, the `keyring locked` line
  and systemd's own `Failed` lines. A loop with a `RestartSec=` under 2 s makes
  a lot of them, and a unit with `Restart=always` and `RestartSec=5` writes
  them every 5 s while the wallet is locked, so a new wrapper should use a
  `RestartSec=` of 30 or more.

The VM proof of this verb used `RestartSec=3` with systemd's default start
limit, which it never reached: the locked unit showed `activating
(auto-restart)` and `status=1/FAILURE`, and after the wallet unlocked the retry
and an explicit restart both got the value.

What `--require` counts as present: a value from any layer. A whitespace-only
keyring value counts as present, and a stale `.env` value satisfies it while
the wallet is locked, so `status NAME` names the layer that serves a key. An
empty value counts as missing on every layer. The refusal exit 1 can only be
told from the command's own exit 1 by the stderr line
`himmel-secrets: exec --require: no value for NAME`.

Moving a station: import-env skips a secret the manifest does not list, so
add a new one to `stationSecrets` first. Then:

1. `bash scripts/lib/himmel-secrets import-env <primary checkout>/.env`. It
   prints `stored KEY` for each key it moved.
2. `himmel-secrets status KEY…` with those keys names `keyring` for each one.
   `env`, `credentials` or `keyring-project` means another layer still serves
   that key ahead of the stored item: settle that layer first.
3. Delete from `.env` exactly the lines import-env printed as `stored`, and
   nothing else. Until you do, each secret is still in plain text on disk.
   A line it skipped stays: `FIRECRAWL_BASE_URL` stays in `.env` for good
   (no `himmel.conf` layer serves it). The
   others stay until they move to `~/.himmel`: a config key, or
   `HIMMEL_FLEET_CAP`, which is gate policy and belongs in `config.json`
   `.policy` (see the gate policy list below). A legacy `.env` cap still
   applies, with the `DEPRECATED: HIMMEL_FLEET_CAP read from .env` notice.
4. `bash scripts/himmel-doctor.sh --only C75` shows `OK C75-secrets: no secret
   comes from .env`. C75 counts only the manifest's secrets, so a
   `HIMMEL_FLEET_CAP` line left in `.env` does not fail it.

## The .env split: what moves, what stays, and a mismatch

Behaviour config (`himmel.conf`): `HANDOVER_DIR`, `USER_SLUG`,
`LUNA_VAULT_PATH`, `LUNA_VAULT_AUTOCOMMIT`, `HIMMEL_DOC_FRESHNESS`, `HIMMEL_INITIATIVE`,
`HIMMEL_AFK`, `HIMMEL_INITIATIVE_AFK`, `HIMMEL_WHERE_ARE_WE`,
`HIMMEL_WHERE_ARE_WE_STALE_HOURS`, `HIMMEL_WORKTREE_NUDGE`,
`HIMMEL_UPDATE_AUTOSTASH`, `CR_PROFILE`, `CR_CLAUDE_AGENTS`,
`TICKET_ID_REQUIRED`, `TICKET_ID_PATTERN`, `TICKET_ID_EXEMPT_AUTHORS`,
`TRACKER`, `CONVENTIONAL_COMMITS`, `HIMMEL_MINERVA_GATE`, and the plain settings `HIMMEL_REPO`,
`CLAUDE_HUD_ALLOW_EXTRA_CMD`, `HIMMEL_WHERE_ARE_WE_ROLLUP_TTL`,
`HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT`, `HIMMEL_JIRA_NUDGE`, `CR_APP`,
`CR_PUBLIC_REPO`, `CLAUDE_END_SESSION_WIKI` and `SKILL_INDEX_DIR`.

Non-secret Jira and service identifiers also belong in `himmel.conf`:
`JIRA_EMAIL`, `JIRA_PROJECTS`, `JIRA_PROJECT_KEY`, `JIRA_CLOUD_ID`,
`FLEET_ASSIGNEES`,
`GCP_CI_PROJECT_ID`, `SNYK_ORG_ID`,
`SNYK_ORG_SLUG`, `VERCEL_TEAM_ID`, `VERCEL_USER_ID`, `ANTHROPIC_API_ORG_ID_A`,
`ANTHROPIC_API_ORG_ID_B`, `ANTHROPIC_API_ORG_ID_C`, `ANTHROPIC_API_ORG_ID_D`. Their meanings and defaults are unchanged;
`.env.example` documents them. The Jira CLI reads its identifiers through
these same config layers; API tokens still come only from the process env
or legacy `.env`, never from `himmel.conf` or its local override.

Every reader of these keys follows the same order as `load_dotenv`: the
process env, `himmel.conf.local`, `himmel.conf`, the legacy `.env`, the
default. Only the shell loader reads the project file so far; the Jira CLI,
the lane resolver, the profile capture and the config UI do
not yet. A reader that opens only `.env`, or only the process env, misses a
key the operator has moved; the shell, the Jira CLI
(`scripts/jira/src/handover-root.ts`), the lane resolver, the profile capture
and the config UI all resolve it that way.

Gate policy (`config.json` `.policy`): `CR_REQUIRE_CROSS_MODEL`,
`CR_FLOOR_FALLBACK`, `ARMAUTOMERGE`, `ENV_MIGRATION_CONSENT` and
`HIMMEL_FLEET_CAP` (read only from `config.json`, then the legacy `.env`).

`HIMMEL_FLEET_CAP` became gate policy when behavioural config split out of `.env`. `usage-preflight.sh`
reads it through `load_policy`, so **an exported `HIMMEL_FLEET_CAP` no longer
counts**: a launching shell, a wrapper or a per-call prefix cannot raise the
cap, and `load_policy` prints `ignoring process-env HIMMEL_FLEET_CAP` when one
differs. Set it in `~/.himmel/config.json` `.policy.HIMMEL_FLEET_CAP` (a whole
number); a legacy `.env` line still applies, with the `DEPRECATED` notice, until
`scripts/setup/migrate-env.sh` moves it. Unset, or a value that cannot be read,
means 4. The project file cannot set it (it has no strict side). The config UI
shows the cap read-only and names the file to edit; no tool writes it.

The worktree limits are not gate policy and read the process environment:
`.policy.HIMMEL_WORKTREE_CEILING` (default 100) and
`.policy.HIMMEL_WORKTREE_ALARM` (default 70) in `config.json`, then the
variable of the same name, then the default. `scripts/lib/worktree-ceiling.sh`
is the one reader and counts the repo's live worktrees under both
`.claude/worktrees` and `~/.t3/worktrees`. Every local worktree creator
(`_new-worktree.sh`, `dispatch-lane.sh`, `series-next.sh`) refuses through it, and the sweep's `CEILING` line uses the same
count. So do the launch tools: `guard-t3-route.sh` refuses a T3 launch with
`workspaceStrategy` `worktree`, and a `delegate_task` or native `Agent` call with
`isolation` `worktree`, at the same ceiling and count, and `ROUTE_GUARD_OK` does
not lift it. The config UI shows both values and the live count read-only beside
the fleet cap, and doctor row `C126-worktree-ceiling` reports the same three
numbers.

The hourly job uses the same alarm setting but counts every registered
worktree except the main checkout. After the first successful prune, it
alerts if the count has grown since the previous successful run, exceeds
the alarm, and no worktree was removed. A removed checkout counts even
when Git kept the branch.

On a btrfs disk with the `btrfs` program, `scripts/lib/own-tree.sh` gives each
of these a file tree (subvolume) of its own, so making and removing its files
does not wait on the lock of the tree every other folder shares: a
`himmel_tmp_mkdir` run folder, the suite list's work folder, the fast step's
run folder, a new T3 session `TMPDIR` and a new `_new-worktree.sh` worktree.
On any other filesystem, on macOS, without the program or when the create is
refused, each is the plain folder it was. An existing folder is never converted.
`rm -rf` and `git worktree remove` remove such a tree without root. Hard links
and renames do not cross trees, and `find -xdev` does not enter a tree nested
below its start. A warning goes to stderr above 200 trees in one folder.
A run removes its own tree at its end only when it was green, the tree is a
direct child of its temp root and no process works in it or holds a file there
open; `*.log` files and
`evidence/` are copied to `tree-logs/` first, and so are the `evidence/` and
`tree-logs/` of a run folder kept inside it: a failed run inside a green one
loses its folder, and its logs and evidence are in `tree-logs/`. Otherwise the
tree stays, with one line on stderr that says why. The suite list's work folder holds only lists and
copies, so it is removed whatever the exit code is; like any other tree it stays
when a process works in it or when that cannot be read, as without `pgrep`. A
process that is older than the run and cannot be read does not count.

Two keys an operator may have in `.env` are never read from it:

- `CLAUDE_CODE_AUTO_COMPACT_WINDOW` is Claude Code's own variable; no himmel
  launcher sets it.
- `CODERABBIT_CLI_DISABLE` is dead: its reader went with the CodeRabbit CLI
  review step. Deleting the line is the operator's call.

Everything else stays in `.env`. That includes keys whose secret-or-config
class has not been decided yet: other account emails, cookie-file
paths, service URLs and VM user names. Only the explicitly named identifiers
above are config; tokens and all other unclassified keys remain secrets.
Five more keys are config, so `import-env` leaves them alone.
`TELEGRAM_CHAT_ID`, `TELEGRAM_GROUP_CHAT_ID` and `JIRA_BASE_URL` are served from
station config. A git-tracked `.env` serves neither chat id. `JIRA_BASE_URL`
is a trusted credential destination: non-empty process env wins, then station
`himmel.conf.local`, the selected station profile, `himmel.conf`, and the
legacy `.env` as a one-release fallback. `HIMMEL_CONFIG_DIR`
overrides the station config directory. A project can name an address of its own, but
it cannot choose where a saved key goes: none of the computer and none of the environment
is used with it, only a key saved for this project and this address
([how](jira-plugin.md)).
Migration and the setup wizard move it into config; after verifying that Jira
works, remove its legacy `.env` line to clear C74's warning.

No hook list starts a guard for agent writes to `himmel.conf`, `.local` and
station profiles today; `block-himmel-config-writes.sh` stays in the repository
for that. Only trust operator-controlled station config.
`WHISPER_MODEL` is served the same way, without project config.
`FIRECRAWL_BASE_URL` remains env-only, so migration and the wizard keep it in
`.env`. The protected `egress.firecrawl_base_url` in `config.json` goes before
it. When that setting cannot be read or is no `https` address, Firecrawl is not
asked at all, so the key never goes to another server than the one set.

The registry is `_himmel_key_class` in `scripts/lib/load-dotenv.sh`. A key
moves from secret to config only by editing that list in a reviewed PR.

`TICKET_ID_REQUIRED` and `TICKET_ID_EXEMPT_AUTHORS` loosen the commit-message
gate when set, so they are candidates for the policy list. They stay
behaviour config until the commit-message hook reads them through
`load_policy`.

**What stays in `.env`.** Every consumer reads a secret through the resolver
(`scripts/lib/himmel-secrets`: environment, credentials directory, keyring, then
`.env`), so `scripts/setup/migrate-env.sh` moves every himmel secret the
resolver's `names --class secret` lists into the OS keyring (the set and the
keyring state come from the resolver, not a list in the script). It leaves in
`.env` every secret named in `~/.himmel/env-keep.txt`, every secret whose
keyring item already holds another value (`held`), and every key `.env.example`
and the registry do not name (another tool's key). A secret leaves `.env` only when
`import-env` printed `stored` for it, which needs the value read back from the
keyring alone, or, with no unlocked keyring, when it went to the legacy file. The
migration report lists the secrets that stay. It removes only
the moved lines, so a `.env` that held nothing else ends up with no keys. A
backup then loses a manifest-secret key's lines (a key `names --class secret`
lists) only when every real value there equals the user-scope keyring item; every
other secret line with a value stays and the report names its key, on every exit.
When a `.env` exists, a legacy
`~/.config/secrets/himmel.env` is imported and loses each key it stored whose lines
all equal the item. With no unlocked keyring the run is incomplete (exit 4): a
secret no tracked himmel file names goes to the legacy file, the others stay in
`.env`. A reader outside the checkout does not count: list its secret in
`~/.himmel/env-keep.txt`.

**On a mismatch.** When a key's `~/.himmel` side (`himmel.conf`, or
`config.json` `.policy` for a gate-policy key) already holds a different value
from `.env`, the migration names the key and both files, never the values, and
asks `[e/h]`, the one typed answer the consent never answers, because it picks
one of two values: `e` writes the `.env` value to `~/.himmel`, `h` keeps the
`~/.himmel` value. The readers then run again, and the moved lines leave
`.env` only when they agree. Any other answer, or none, stops with every
`.env` line in place. If any failure is of another kind (a reader that
disagrees on a key `~/.himmel` did not hold, or a `verify:` line), there is no
prompt and nothing is removed: fix the reader or make the two files agree,
then run the migration again. Never empty `.env` by hand to settle one; to go back after a
failed run, run the `restore:` command it printed (a run that scrubbed its backups prints none)
([updating.md](../setup/updating.md#the-env-split-what-moves-what-stays-and-a-mismatch)).

## Example files

Tracked templates to copy: `docs/setup/himmel.conf.example` (every behaviour
key, commented out) and `docs/setup/himmel-config.example.json` (the policy
section, every key `null`, which reads as unset). `scripts/lib/test-load-config.sh`
checks that each template names only keys of its own class.

`~/.himmel/himmel.conf` uses the same `KEY=value` form as `.env`. It is
parsed, never executed:

```
HANDOVER_DIR=/home/me/Documents/luna/handovers
CR_PROFILE=free,paid
HIMMEL_INITIATIVE=prcheck,pr,ticket,handover
```

`~/.himmel/config.json`, policy section (other fields belong to `himmelctl`):

```json
{
  "version": 1,
  "policy": {
    "CR_REQUIRE_CROSS_MODEL": "1",
    "CR_FLOOR_FALLBACK": "claude-only"
  }
}
```

`himmelctl install` keeps the `policy` field untouched and names it in one
`WARN` line, as it does for any field outside its own schema.

## Chief rules

Prose and hooks stay where they are: the chief template, the worker and judge
system prompts, and the hooks are code, reviewed in the himmel repo. A rule that is
a tunable number or switch moves to `himmel.conf`; per-chief state stays in
the fleet manifest.

Example: the fleet size cap. The rule "a chief never runs more workers than
the cap" stays in the chief template and its enforcing script. The number
itself is a tunable knob, so it belongs in configuration, not prose. Raising
it loosens a safety limit, so its home is the policy section of
`config.json`, not `himmel.conf`: `.policy.HIMMEL_FLEET_CAP`, which the
preflight reads while ignoring the process env. Which workers are live right
now is state, so it stays in the fleet manifest.

## Feature flags

A feature flag ships new behaviour dark and lets one run turn it on. The registry
is `scripts/lib/flags.tsv`: one row per flag (`name default kind expires
description`). A flag is read only through `scripts/lib/flags.sh`
(`himmel_flag <name>`, rc 0 on, 1 off, 2 unknown), `flags.py` or `flags.mjs`.

Resolution order, first hit wins: the process env `HIMMEL_FLAG_<NAME>` (`1` or `0`),
then `himmel.conf.local`, then `himmel.conf` under `HIMMEL_CONFIG_DIR`, then the
registry default. A flag is never read from `.env`.

Rules, enforced by `scripts/ci/check-flags.sh` on every CI event:

- **No guard behind a flag.** A flag never wraps a safety rail: not under
  `scripts/hooks/`, not in a gate script, not on a `ci-trust-paths.txt` path.
- **14-day expiry.** `expires` is 14 days from birth; once it passes, CI goes red on
  main too. Deleting the row and its branches removes the flag.
- **Registered and read.** A flag the code reads must be in the registry, and a
  registered flag must have a reader.

The registry holds `stacked_series` and `agy_design_profile`; each row's `expires`
date applies. Soft edges, the chain render, the merge plan and the push check carry no flag
and run always.

## Why this route

Two routes were compared.

**Option 1: a tracked file in the luna vault, with a gitignored `.local`
override.** Settings become reviewable and travel with the vault. On its own
it breaks adopters who have no luna vault: there is no tracked place for the
file, and every reader would need to find the vault first.

**Option 2: extend `~/.himmel/config.json`, with env > config > default.**
Works for every install, but the file is untracked, so changes are not
reviewable; and env > config contradicts the requirement that gate policy
cannot be overridden from the environment.

**Chosen: both, split by key class.**

- Behaviour keys use a fixed path, `~/.himmel/himmel.conf`. On a luna install
  it is a link into the vault, so it is tracked and reviewable (option 1's
  benefit). Without luna it is a plain file, so adopters lose nothing (option
  2's reach). Env still wins for these keys, as it always has.
- Gate-policy keys use `~/.himmel/config.json`, and their reader ignores the
  environment. This removes the env > config conflict for exactly the keys where
  it matters. No hook list starts the guard against agent writes to that file
  today.
- Nothing that works today stops working: every key still found only in
  `.env` keeps its value until you migrate it.

Policy keys can move into the tracked `himmel.conf` once a hook guards agent
writes to it.

## Migrating an existing install

The update runs the whole migration as one step for himmel's own keys (other
tools' keys stay in `.env`): a dry run you confirm, a backup, the copy, a check
with the real readers, and only then the removal of the moved lines from
`.env` ([updating.md](../setup/updating.md#the-env-migration)). Preview it with
`bash scripts/setup/migrate-env.sh --dry-run`. The steps below are the manual
route for behaviour and policy keys.

The confirmation is the `-y` flag at a terminal (the script reads no typed
answer), and the update never passes it, so an update run by an agent stops at
`env_migration pending`. To let the update finish the behaviour keys unattended,
set `"ENV_MIGRATION_CONSENT": "1"` under `"policy"` in `~/.himmel/config.json`
yourself. The key is read only from that file: the process env and `.env`
cannot grant it. With it set, the migration skips `-y` for those keys but keeps
the backup and the check. A mismatch still stops before anything is removed, and
names the key and both readers, never the values; only you, at a terminal,
choose which side wins.

The consent covers less than `-y`, so an agent cannot use it to change gate
policy, move a secret to the keyring, scrub a backup or move your files elsewhere:

- Secrets stay in `.env` under the consent alone, with one exception: with no
  unlocked keyring, a secret no tracked himmel file names goes to the legacy file
  and leaves `.env`. The keyring stage and the backup scrub need `-y`, a terminal
  and no agent
  session; the refusal line names which is missing.
- Gate-policy keys stay in `.env`. `-y` at your own prompt moves them: there the
  consent is not read.
- It applies only to the checkout's own `.env`, never a `--env` file somewhere else.
- It writes only into your account's own `~/.himmel`. With `HOME` or
  `HIMMEL_CONFIG_DIR` pointing elsewhere, it writes nothing.

Setup, adopt and `himmelctl` read and write the behaviour keys in
`~/.himmel/himmel.conf` (a key already set in `.env` is still read as a
fallback), so the migration can run at any time. `--dry-run` lists what would
move without writing.

1. Run `bash scripts/setup/migrate-env-config.sh --dry-run` to list the keys
   it would move. It prints key names only, never values.
2. Run it again without `--dry-run` (add `--vault <luna vault>` on a luna
   install to keep the file in the vault). Behaviour keys are copied into
   `~/.himmel/himmel.conf`; secrets are not touched.
3. For gate-policy keys it prints one command per key. Run each at your own
   prompt: it reads the value from `.env` and writes it into
   `~/.himmel/config.json`, so the value is never shown.
4. Start a session. When no `DEPRECATED: … read from .env, which is for
   secrets only` notice appears, delete the moved lines from `.env`, and only
   those: the secrets in it are still read, and their
   `DEPRECATED: secret … read from` notice is expected.
   Rebuild the Jira CLI first (`scripts/jira/dist` is not
   tracked): an older build reads `HANDOVER_DIR` from the process env or
   `.env` only, not from `himmel.conf`.

The `.env` fallback for non-secret keys is removed one release after setup,
adopt and `himmelctl` read the new files.

## Not covered yet

A shared multi-user layer (a team's company brain feeding settings to every
member) is out of scope. It is on the backlog; the layer table above leaves
room for it above `himmel.conf`.
