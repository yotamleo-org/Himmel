# Install profiles

Pick a starting point. You can move later.

When the installer asks, its first question is the install profile. The command
in the install guide, `install --scope project`, asks no profile question and takes
`starter`. An install profile only fills in default answers. A first install on a computer asks only the
main questions and takes the default for the rest, listing them at the end;
`install --ask-all`, without `--scope`, asks every question that applies to your answers; where the
installer has run before, a plain `install` does so too. Nothing is final: you can run the
installer again, switch scope, or undo the whole install.

The install profile is one of three separate choices. The second is the
scope: [this project, or every project](#this-project-or-every-project).
The third is the plugin set:
[more or fewer plugins](#more-or-fewer-plugins).

## The four install profiles

Every install profile sets up the guardrails, which refuse risky moves before
they run, the git gates, and worktrees, so every change gets its own folder.
The bullets under each one are the answers it fills in for you. The word in
code is the answer as the installer shows it.

### `starter`, the default

Guardrails, git gates and worktrees for this project. Use it for any repo,
and for the practice climb on the
[adoption trail](../../adoption-trail-levels.html#trial).

- **Notes vault:** `none`. With no vault, the installer skips the vault
  questions and the Telegram bridge question.
- **Session notes:** `inline`, kept in this repo's own `handovers/` folder.
- **Always-on machine:** `no`.
- **Scheduled jobs:** none picked. The installer lists the jobs your other
  answers allow, unticked; a first install does so only with `--ask-all`.
- **Telegram bridge:** `off`. It is not asked without a vault.

### `luna`

Starter plus a second brain, a notes vault. Use it for Level 2 and up on the
[adoption trail](../../adoption-trail-levels.html#lvl-2).

- **Notes vault:** `default-template`, a new vault made from the template.
  You can point at a vault you already have instead.
- **Session notes:** `inline`, kept in this repo's own `handovers/` folder.
- **Always-on machine:** `no`.
- **Scheduled jobs:** `t3-notes` picked: a note for each session in
  T3 Code or in a terminal. The installer also offers (on a first
  install only with `--ask-all`) the three other jobs that need a vault: the notes pipeline, the search index and the
  watch on the vault's automatic commits. You tick the ones you want.
- **Telegram bridge:** `off`. With a vault, `--ask-all` asks about it.

### `custom`

No preset. Use it when neither starter nor luna fits, together with `--ask-all`:
without that, a first install asks only the main questions here too. It fills in
only the installer's plain defaults:

- **Notes vault:** `none`.
- **Session notes:** `inline`, kept in this repo's own `handovers/` folder.
- **Always-on machine:** `no`.
- **Scheduled jobs:** none picked.
- **Telegram bridge:** `off`. It is not asked without a vault.

### `operator`, the full stack (contributors)

Based on a setup that runs every day: the whole stack on, with an existing
vault and session notes kept in a repo of their own. The installer offers it
only when you run it with `--contribute` from a git clone of himmel.

- **Notes vault:** `existing`, the vault you already have.
- **Session notes:** `external`, kept in a separate repo you name.
- **Always-on machine:** `yes`. The installer prints the checklist for a
  machine that runs jobs while you are away; it does not change the machine
  itself.
- **Scheduled jobs:** `pipeline`, `qmd` and `t3-notes` picked: the notes
  pipeline, the search index and a note for each session in T3 Code or in a
  terminal.
- **Telegram bridge:** `on`.

Every answer is a setting you can change later. The
[Settings page](../../configuration.md#change-one-setting) lists each one
with its command.

## This project, or every project?

A new install is for one project: it lives in that repo's own `.claude/`
folder, and the installer asks no scope question. Install again in each other
project you want it in.

A computer that already has himmel for every project (`user` scope, in
`~/.claude/`) keeps it, and is still asked for the scope.

## Where every answer lives

| What | Where | Change it with |
|---|---|---|
| Your install answers | `~/.claude/himmel/install-profile.json` (in `$HIMMELCTL_CACHE_DIR` instead, if you set it) | the installer, or `--from-profile` to replay them |
| Hooks and the status line | `.claude/settings.json` (the status line in `.claude/settings.local.json`); `~/.claude/settings.json` for a machine-wide install | [`himmelctl scope set`](../migrating.md#change-scope) |
| Which plugins are on | the project's `.claude/settings.json` (`himmel-guard`: `.claude/settings.local.json`); `~/.claude/settings.json` for a machine-wide install | `claude plugin install … --scope project`, `himmelctl profile …` |
| Commit rules | `.himmel/project.conf` in your project (`~/.himmel/himmel.conf` for the whole computer) | the ticket question, `himmelctl config set commit.tracker`, or edit the file |
| Vault, scheduled jobs, Telegram | `~/.himmel/config.json` | the installer, again |
| Secrets | a file only you can read (mode 0600), never the answers file | the installer's secrets step, run from a plain terminal |
| Four working principles: think first, keep it simple, change only what the task needs, check the result | `~/.claude/CLAUDE.md`, only if you copy the [template](../user-scope-claude-md-template.md) there; on a computer with [an existing machine-wide install](../migrating.md#an-existing-machine-wide-install), `adopt.sh --scope user --with-user-rules` adds them too; a scope move leaves them alone | edit the file; uninstall removes a block the installer added |

## Move between them

### See where you are

```bash
himmelctl status
himmelctl gaps
```

`status` compares what is installed with what your answers ask for. Run it
from your project's folder for project scope. `gaps` lists what this setup
does not have compared with the reference machine: your own "no" answers,
questions you never saw, and things no question can set up yet. It is a
report and never blocks anything.

### Change install profile

```bash
himmelctl install
```

Run the installer again and pick another install profile. It prints the plan
and asks `Proceed? [Y/n]` before it changes anything.

Checked on a test VM (a bare Ubuntu machine, project scope): a `starter`
install, then `himmelctl install` again, picking `luna` and accepting the
plan. The second run finished with exit code 0 and changed these:

- The answers file went from `profile: "starter"` to `profile: "luna"`. Its
  vault changed from `none` to the default template at `~/Documents/luna`, and
  it gained the luna, Telegram bridge and scheduled-job answers.
- The notes vault was created at `~/Documents/luna` from the luna template. A
  `luna` search collection was added.
- In the project, no file was added or removed. The committed `.claude/settings.json`
  gains no vault path. The path is recorded in `~/.himmel/config.json`; for sessions
  to see it as `LUNA_VAULT_PATH`, run `himmelctl config set luna.vaultPath ~/Documents/luna`
  and then the installer again.
- The second install asked more than the first: the vault path, where VM
  checks run, a longer list of scheduled jobs, two health-data questions and
  the Telegram bridge. With the defaults accepted, every scheduled job and
  the bridge stayed off, and the install stayed uncommitted.

`himmelctl status` right after the move showed 2 red and 2 degraded items. Both
red items came from the bare test machine, not from the move: `pre-commit` was
not installed (the machine had neither `uv` nor `pipx`) and no search daemon
(`qmd`, optional) was running.

Scheduled jobs you added before the move are not turned off for you; the
installer prints the command to disarm each one.

### More or fewer plugins

```bash
himmelctl profile full
himmelctl profile lean
himmelctl profile enable humanizer@himmel
```

A starter install enables one plugin, `himmel-ops`; add another with
`claude plugin install <name>@<marketplace> --scope project`. On a computer with more
installed, `lean` keeps only the everyday plugins on, so
sessions start small. `full`: all installed ones are on, so more is ready and every
session starts bigger. `enable` turns on just one; `himmelctl profile list`
shows each plugin and whether it is on. In a project with himmel, `himmelctl profile`
changes that project; elsewhere it works on your whole user, if himmel is installed for it.

### Same setup, another machine

```bash
himmelctl install --from-profile install-profile.json
```

Copy `~/.claude/himmel/install-profile.json` (or `install-profile.json` in
`$HIMMELCTL_CACHE_DIR`, if you set it) across first. The answers file
records only whether each secret is set, never its value, so set the secrets
again on the new machine.

### Back out

```bash
himmelctl uninstall --dry-run
himmelctl uninstall
```

The first command lists every file, plugin, hook and setting it would remove,
and touches nothing. The second removes himmel. Your Telegram pairing and
bridge state stay unless you add `--purge-state`.

`himmelctl` is the launcher the install puts in `~/.local/bin`. It is the
same as `node ~/himmel/scripts/himmelctl/bin.js`, where `~/himmel` is your
himmel download.

## For contributors: the install profile files

The `.install-profile.json` files in this folder are covered on
[The install profile files](../../internals/install-profile-files.md).
