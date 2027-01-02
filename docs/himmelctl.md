# himmelctl verb reference

`himmelctl` is the install, converge and offboard CLI. Run it as
`node <himmel-checkout>/scripts/himmelctl/bin.js <verb>` (or the `himmelctl`
shim if your install put one on `PATH`). `bin.js --help` prints the
authoritative text; this page is the map of what each verb is for and what its
exit codes mean.

Step-by-step install is [setup/install.md](setup/install.md); the four
lifecycle paths (install, update, ensure, uninstall) are
[setup/updating.md](setup/updating.md). This page covers every verb, including
the ones those pages only mention in passing.

## Verbs at a glance

`bin.js --help` gives the one-line purpose of every verb. This table says which
ones change something.

| Verb | Mutates? | More |
|---|---|---|
| `install` | yes | |
| `status` | no | |
| `ensure` | yes | |
| `update` | yes | |
| `uninstall` | yes | |
| `scope` | yes (`set`) | |
| `profile` | yes (`lean`/`full`/`enable`/`disable`) | |
| `skill-scan` | no (writes reports) | [skill-scan.md](skill-scan.md) |
| `config` | yes (`set`) | |
| `deps` | `ensure`/`upgrade` only | |
| `gaps` | no | |
| `trust` | yes | |
| `projects` | no | |
| `switches` | yes (`on`/`off`) | listing is read-only |
| `bypass` | yes (`on`/`off`/`restart`) | `status` is read-only |
| `bridge enable` / `bridge disable` | yes | `disable` removes the unit or LaunchAgent and sets `bridge.enabled=false`; safe to repeat |
| `approve` / `deny` | yes | [internals/afk-sudo.md](internals/afk-sudo.md#approving-over-ssh) |
| `report` | no | Secrets show presence, never values. See [ui.md](ui.md) |
| `ui` | yes (unless `--read-only`) | The page can write your config by default; `--read-only` refuses every non-GET/HEAD request. The operator runs it from a terminal. See [ui.md](ui.md) |
| `migrate-scopes` | `--adopt`, `--remove`, `--undo` (`--dry-run` only prints) | move several projects off a machine-wide install |
| `cgroup` | see `himmelctl --help` | Linux memory limits for a station |
| `ticket` | `new`, `status`, `comment`; `list` and `get` only read | [configuration.md](configuration.md#github-issues-as-tickets): the tickets of the project you stand in |
| `minerva` | `start`; `check` and `show` only read | [configuration.md](configuration.md#minerva-before-the-first-line-of-code): what a ticket needs before the first line of code |
| `t3-compact` | `apply`, `vacuum`; `plan` writes a plan file | Linux: compact the T3 Code database. `apply` refuses every plan, because the usage store it needs is removed |
| `--version [--all]` | no | |

Shared flags: `--dry-run` / `-n` prints the plan and changes nothing (for
`update` it prints only the command it would run),
`--json` gives machine-readable output on `status`, `report` (which requires
it), `deps status` and `gaps`, `--yes` skips the confirmation on `ensure`,
`deps ensure`, `deps upgrade`, `scope set` and `uninstall`, and `--items <a,b>` scopes `status` / `ensure` to the listed item
ids. `-h` / `--help` prints the usage text.

## `status`

Read-only. Prints each desired item with a severity (green, degraded, red) for
the install in the current scope. Run it from the adopted project's root for
project scope, or from the himmel checkout for user scope. Use `--items` to
narrow it and `--json` to script it.

## `ensure`

Installs or wires whatever `status` reports red or degraded. By default it is
**converge-only**: it never unwires or disables an item that is no longer
desired. That is a separate, higher-risk consent behind `--prune`, never
bundled into the same prompt. `--profile <core|luna|all>` reconciles the
target to that install profile first. Run it from the same location the
matching `install` ran from.

## `update`

Thin wrapper around `scripts/himmel-update.sh`, the engine `/himmel-ops:himmel-update`
uses: a full dependency-chain check and update with per-item status, aborting
on the first failure. A release-tarball install in the versioned layout
(`<base>/<version>/` plus `<base>/current`) instead downloads, verifies and
extracts the latest release into a new version directory and swaps `current`.

## `uninstall`

Symmetric offboarding across both scopes. `--dry-run` lists every path, plugin,
hook and settings key it would remove and touches nothing. The default removes
himmel's **code** only; operator state (Telegram pairing, bridge state) is kept
unless you pass `--purge-state`. `--yes` is required when non-interactive.
Your search index always stays; the qmd search tool stays unless `--purge-state`
asks about it and you say yes.

| Exit | Meaning |
|---|---|
| 0 | Torn down |
| 2 | Refused (non-interactive without `--yes`) or incomplete teardown (a required step could not run) |
| 3 | Declined by the operator, or teardown refused a wet run against a non-fixture `HOME` |
| other | The teardown script's own exit code |

## `scope`

`scope get` (alias `scope status`) prints the current scope. `scope set
<project|user>` re-projects the install: it wires the target scope **and**
unwires the old one, with an interactive confirm (`--yes` skips it,
`--dry-run` prints the plan). It refuses to leave any item wired in both scopes
(fail-closed). `scope set user` is refused on a computer that does not already
have himmel for every project.

| Exit | Meaning |
|---|---|
| 0 | Done (or a dry run that predicts success) |
| 1 / 2 | A real error, or a usage or consent problem |
| 3 | Refused before any change was made. A `--dry-run` that predicts that refusal also exits 3 |

## `profile`

Wraps `scripts/machine-setup/plugin-profile.sh`, the engine `/profile` uses.

```bash
himmelctl profile list [--json]     # always-on tier and on-demand tier, enabled or disabled
himmelctl profile lean              # the always-on set only
himmelctl profile full              # also enable the on-demand set
himmelctl profile enable <spec>     # one plugin
himmelctl profile disable <spec>
```

`<spec>` is `plugin@marketplace`, or a bare name when unambiguous. `--dry-run`
prints the plugin-toggle commands instead of running them. This is the
**plugin** profile; it is unrelated to the *install* profile that `install`
and `gaps` read.

## `config`

Bare `himmelctl config` asks nothing: it prints the link to the UI Configure
page, where himmel capabilities are toggled without hand-editing files. When
the UI service is not installed it says how to open the UI (`himmelctl ui`, or
`himmelctl ui --service install` to keep it running, on Linux). For scripts, the same
settings the UI shows are read and written with:

```bash
himmelctl config get <path>
himmelctl config set <path> <value>
himmelctl config help
himmelctl config list [<prefix>] [--json]
himmelctl config reset <path> [--yes]
himmelctl config history [--json]
himmelctl config put-back <id> [--yes] [--dry-run]
```

The accepted value depends on the path:

| Path | Value | Controls |
|---|---|---|
| `initiative.<step>` | `on` / `off` | Initiative auto-ship steps (`HIMMEL_INITIATIVE` steps) |
| `lanes.<id>` | `on` / `off` | Delegation lanes |
| `tracker.teamMode` | `on` / `off` | `HIMMEL_TRACKER_TEAM_MODE`, the board's team-mode switch; `config get` prints `on` or `off` |
| `status.operatorView` | `on` / `off` | `HIMMEL_STATUS_OPERATOR_VIEW`, shows the operator's part of the Status page too (Needs you, promises, owed proofs, Fleet health), the weekly trends on Health and the Reviewers tab of Tool health; not set means `off`; `config get` prints `on` or `off` |
| `minerva.gate` | `on` / `off` | `HIMMEL_MINERVA_GATE`, whether a ticket has to go through `minerva start` before it may be `In Progress`; not set means `on`; saved in the same place as the commit rules |
| `hooks.plugin.<name>` | `on` / `off` | Opt-in hook plugins; set-only, runs `claude plugin enable` or `disable` |
| `commit.tracker` | `jira` / `github` / `local` / `none` | The ticket system. In the folder of a project it counts for that project only (`.himmel/project.conf` there), elsewhere for the whole computer; `github` only in a project whose address is on GitHub |
| `commit.ticketIdRequired` | `on` / `off` | Whether a commit needs a ticket reference; saved in the same place |
| `commit.conventional` | `on` / `pull-requests` / `off` | Whether commits and pull request titles follow Conventional Commits; `pull-requests` leaves commits free and checks the title before an agent merges. On by default means: when nobody chose; a choice for the whole computer counts for new projects too; saved in the same place |
| `handover.root` | an absolute directory | `HANDOVER_DIR`, created if missing |
| `luna.vaultPath` | an existing absolute directory | `LUNA_VAULT_PATH` |
| `himmel.repo` | an existing absolute directory | `HIMMEL_REPO` |
| `clips.all`, `clips.browser`, `clips.telegram`, `clips.x`, `clips.reddit`, `clips.repos` | `on` / `off` | Which clips are saved and read, written to `.clip-settings.json` in the vault (`luna.vaultPath`). All are on until you switch one off |
| `clips.form.page`, `clips.form.x`, `clips.form.reddit`, `clips.form.repos` | a text | Your own form for the note of this kind of link, written to `.clip-templates/<kind>.md` in the vault; `config reset` takes it away, and the vault's form for all kinds or Himmel's own counts again. The words you can use: [the clip forms](../marketplace/plugins/obsidian-triage/README.md) |
| `jira.testProject` | a Jira project key (`^[A-Z][A-Z0-9]+$`) the live-test verb accepts | `JIRA_TEST_PROJECT`, the project live tests and audits write to; read back to confirm |

Every path except `lanes.<id>`, `hooks.plugin.<name>` and `clips.*` writes
`~/.himmel/himmel.conf`, or `himmel.conf.local` when that file already sets the
key.

`config history` lists the settings that were changed, the newest first: the time, the setting, its old and new
value, whether it counts for this computer or for one project, and whether it came from the page or from
`himmelctl config`. A key or password stands there only as `saved`, `replaced` or `removed`. The list is the file
`~/.himmel/state/settings-history.jsonl`; only you can read it, it never leaves this computer, and the oldest lines go
once it is larger than half a megabyte. `config put-back <id>` shows the old value of one line, asks (`--yes`
skips the question), and writes it again, which is a new line in the history; a protected setting asks for the same permission as `config set`. The plugin switches
(`hooks.plugin.<name>`) belong to Claude Code and are not in the list, and neither is a change you make in the files yourself.

`hooks.improveOnSubmit` is a launching-shell env var, not settable here, and
`config get` does not report hook state (exit 2).

## `deps`

Operates on the toolchain declared in `scripts/install/deps.json`.

| Verb | Effect |
|---|---|
| `deps status` | Read-only version and presence check; `--json` for scripts |
| `deps ensure` | Install MISSING deps through their per-OS recipe. On a Mac with Homebrew's Python, `uv` and `pre-commit` fail through `pip`: use `brew install uv` and `uv tool install pre-commit` |
| `deps upgrade` | Bump present deps toward latest; qmd's model pull (about 2 GB) is gated behind a prompt or `--with-models` |

## `gaps`

Read-only. Diffs your saved install profile against a reference profile
(default `docs/setup/profiles/operator.install-profile.json`; pick another
with `--preset <name>`, which resolves to
`docs/setup/profiles/<name>.install-profile.json`). It prints four groups:

1. **Answered off/none:** your own choice, not a gap.
2. **Not recorded:** the profile predates the question; not a choice.
3. **Reference-only:** what the operator's machine runs, each with its state:
   covered by the wizard, planned, or not planned.
4. **Present but unverified:** recorded, but `gaps` is a static diff, not a
   live probe; run `himmelctl status` to confirm it is still wired.

It is a report, not a gate: it exits 0 whenever the report was produced, even
when gaps exist.

## `trust`

`trust on|off|status` wires, unwires, or reports the trust shadow ledger's
hook entries in this project's `.claude/settings.json`. It is idempotent and
`off` removes only what `on` added, so adding and removing it are both zero
behaviour change. The hooks take effect on the next matching event, with no
restart. `trust status` reports how many entries are wired (for example
`7/7`) and writes nothing. "Wired" is a different claim from "recording": to
confirm rows are actually landing, run `node scripts/trust/shadow-ledger.mjs
report` and check for non-zero rows and a PROVEN collection line.

## `switches`

`switches [--json]` lists the on/off switches in one place: cron jobs, workflow
guards, policy values, the write holds, merge stops, the CI runner and the
stop files. Each row has an
id, a state, since when, the reason, the owner (chief or operator), where it
lives and the way back. A guard row shows the mode that applies: guards that share
one stored key show the strictest of their values. A guard that can only enforce is
always listed as `on`, even if no hook list starts it. A guard with other modes is
listed only if a started program reads its mode.

`switches off <id> --reason <text>` and `switches on <id>` change only cron jobs
already in the crontab. Every other row is listed with the operator's own
command. No command here changes a guard, a policy value or a merge stop.

A paused job is one commented line: `#paused <date> <reason># <old line>`. The
older spellings `#2520#`, `#codemap-per-merge#` and a plain `#` before a himmel
job also read as paused. `on` refuses a `#2520#` line, which is the operator's
pause. Switching on a job that spends money needs `--yes`; any job not
listed as free in `lib/switches.json` counts as one. The old crontab is copied to
`~/.himmel/state/switches/` before each write, and a crontab that cannot be read
is never rewritten.

Arming a cadence again can replace a paused line with a live one. `crontab` has
no lock against its own editor, so do not switch a job while a `crontab -e`
session is open.

Exit: 0 done, 1 failed, 2 unknown id or bad usage, 3 refused.

## `approve` and `deny`

```text
himmelctl approve <id>          # asks for "Nonce:", then "Code:" (masked on a terminal, or one line each on stdin)
himmelctl approve status <id>   # prints the request's state
himmelctl deny <id>             # asks for "Nonce [Code]:" (the code only once the helper asks for it)
```

`approve <id>` answers an AFK request (a `run`, `op`, `grant` or `sudo` request a blocked session filed)
from an SSH shell, the way a Telegram reply does. At `Nonce:` type the 4-character nonce from the
notice-bot message; a malformed one ends the verb there. At `Code:` type the 6-digit authenticator code
(spaces are free). Both go to the root
helper on its stdin through `sudo -n`, never on a command line, and neither is written to a log or the
ledger. `deny <id>` denies a pending request. It takes the same 4-character nonce, since every session
runs as your user and could otherwise deny your requests. After three wrong nonces on a request it also
needs the current code (`K7QF 482913`). A wrong nonce leaves the request pending. `approve status <id>`
prints its state and works for any user. Several requests can be pending at once: each call names one id.

`approve` and `deny` refuse, before anything is sent, unless you run them as the `operator_user` in
`/etc/himmel/afk-sudo.json`, so SSH adds no new approver. They send that config's own operator id and tag
the call `via=ssh` with your user name; the ledger rows for the approval, the deny and the run all carry
both. The helper and broker make every other check (nonce, code, replay, expiry, the exact frozen
request, the never-remote floor). The verb enables nothing: with the helper off, `approve` prints
`result=disabled`. Exit codes: 0 done, 2 usage (bad id or reply, nothing sent), 5 refused. Details:
[internals/afk-sudo.md](internals/afk-sudo.md#approving-over-ssh).

## `--version`

`himmelctl --version` prints the himmel version, the `git describe` string and
the commit. `--version --all` adds one line per updatable component (himmel
checkout, plugins, Jira CLI, qmd, luna template,
node/npm/bun) with installed against available. It is read-only.

| Exit | Meaning |
|---|---|
| 0 | Everything current |
| 1 | At least one component is behind |
| 3 | Nothing is behind, but at least one is unknown |

## Other flags

The `install` flags (`--scope`, `--default-scope`, `--from-profile`,
`--contribute`, `--with-codex`, `--lanes`) are in the
`options:` block of `bin.js --help`; [setup/install.md](setup/install.md) walks
through `--scope` and `--from-profile`.
`--purge-state`, `--prune` and `--with-models` are described under the verbs
above. The rest:

| Flag | Applies to | Effect |
|---|---|---|
| `--no-network` | `ensure` | Run only items whose manifest entry declares a no-network path (local file wiring); refuse the rest |
| `--write-tracked` | `ensure` | Allow writing a settings file that git tracks; without it `ensure` refuses before any item runs, naming the items and the file |
| `--allow-agent-session` | `ui` | Override the refusal to start the config UI inside a Claude session |
| `--read-only` | `ui` | Serve GET and HEAD only (every other request gets 403) and build nothing. The one `ui` start allowed inside a Claude session with no override, when given without `--port`, `--agui` or `--service`: it serves the checkout whose `bin.js` runs it (from a worktree, `node scripts/himmelctl/bin.js ui --read-only` at its root; the PATH `himmelctl` serves the checkout it is installed from) on a free `127.0.0.1` port. Not valid with `--service` |
| `--port N` | `ui` | Serve on that port (0-65535) |
| `--agui [<session-id>\|latest]` | `ui` | Print the AG-UI run page URL for that session (`latest`: the newest transcript); with no id, the fleet page |
| `--service install\|uninstall\|status\|url` | `ui` | Run the UI as an always-on systemd user unit (`himmel-ui.service`) on a fixed port with a stable token; `url` prints the bookmarkable URL. Linux with systemd only: on a Mac run `himmelctl ui` |
| `--deep` | `report` | Add the wiring rows to the config feed |
