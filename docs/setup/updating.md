# Updating, or undoing the install

Only want to update? [Update](update.md) has the two steps; this page is the full reference.
Want to remove himmel? [Take himmel out](uninstall.md) says how, and what stays.

Audience: newcomer, after the first install.

**The task:** bring one himmel install up to a newer version and confirm it
landed. Six steps: choose your route, confirm the target, preview, update,
verify, and recover if a step failed. To take himmel back out instead, see
[Undo the install](#undo). The reference below both explains each part of the
update in depth.

Marketplace `autoUpdate` does **not** deliver himmel updates on its own: the
hooks and commands run out of your himmel checkout, so only a pull changes them
([why](#why-a-pull-is-required)).

> This updates the himmel **harness**. A configured `LUNA_VAULT_PATH` is
> already refreshed by `/himmel-ops:himmel-update`'s own dependency chain (step 6 of
> [the update chain](#the-update-chain)); reserve
> [`/luna-upgrade`](../../marketplace/plugins/obsidian-triage/skills/luna-upgrade/SKILL.md)
> for an **explicit**, Luna-only run, and `/himmel-ops:himmel-update-all` for running
> both the harness and the vault update together deliberately. To bring
> **multiple** luna-family vaults up to the current template in one pass, use
> [`/luna-upgrade-all`](../../marketplace/plugins/obsidian-triage/skills/luna-upgrade-all/SKILL.md)
> (see [Updating multiple vaults](#updating-multiple-luna-vaults) below).

> **Not on `himmelctl` yet?** This page assumes the current installer is
> already what wired your machine. If himmel got there by an older `adopt.sh`
> run, by hand, or by a `himmelctl` older than this one, converge first:
> [migrating.md](migrating.md) has the four from-states, how to tell which one
> you are in, and the converge path for each.

## Choose your route

Two facts about your install decide the commands: how himmel reached the
machine, and where it is wired.

**How it reached the machine:**

| You installed from | The update | Detail |
|---|---|---|
| A git checkout (`git clone`), no release channel recorded | `git pull --ff-only` on the checked-out branch, then the rest of the chain | [The update chain](#the-update-chain) |
| A git checkout with `channel: stable` or `pre` (what `himmelctl install` records on a new station) | Detaches onto the newest matching release tag; never downgrades | [Release channels](#release-channels) |
| A release tarball with the versioned layout (`~/.local/share/himmel/<version>/`, `current` symlink) | `himmelctl update` downloads, verifies and swaps `current` | [Installs without a git checkout](#installs-without-a-git-checkout) |
| A native package (the Arch recipe installs to `/opt/himmel`) | Your package manager. The Arch package is not on the AUR yet: set the new version and its checksum in [`packaging/aur/PKGBUILD`](../../packaging/aur/PKGBUILD), then run `makepkg -si` there | [Installs without a git checkout](#installs-without-a-git-checkout) |

**Where it is wired** (the installation scope you chose at install):

- **User scope:** the hooks in `~/.claude/settings.json` run from the himmel
  download, so updating the download is the whole update.
- **Project scope:** the install copied the hooks and scripts into the
  project's own `scripts/` and `.claude/`. Updating the download does **not**
  refresh those copies; after the update, re-run the project install (step 5
  under [Update](#update)) and commit the result.

Not sure which scope you have? `node ~/himmel/scripts/himmelctl/bin.js scope get`
prints it, and `${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/install-profile.json`
records it with your other install answers.

## Confirm the target

The update acts on the himmel checkout that holds the script you run, not on
your current directory: `bash ~/himmel/scripts/himmel-update.sh` updates
`~/himmel` wherever you run it from. On this page `~/himmel` stands for your
himmel root: the checkout, or the install root of a tarball
(`~/.local/share/himmel/current`) or native package
(`/opt/himmel` on Arch). The tree, branch and fork checks below apply to a git
checkout only. Before you update:

- **Which version is it on?** `himmelctl --version` prints the `VERSION` file,
  the `git describe` string and the commit ([detail](#is-this-station-up-to-date)).
- **Is the tree clean?** An apply run refuses a checkout with uncommitted
  changes. Commit or stash them first (`git -C ~/himmel status`), or read
  [Recover](#recover) for the autostash opt-in.
- **Which branch?** With a [release channel](#release-channels), which a new
  install records, the update moves the checkout onto the newest release tag once
  that is ahead of it, and then no branch is checked out. Without a channel the pull lands on the checked-out branch's
  upstream, so keep the download on its default branch; a feature branch takes
  the update the way it takes any upstream change (merge or rebase).
- **A fork?** A plain `git pull origin` only pulls your fork; add an `upstream`
  remote ([Notes](#notes)).

## Preview

Neither command pulls, rebuilds, restarts or touches your working tree. Both
fetch remote refs to compare against, which writes Git refs but never moves
`HEAD`:

```bash
# what each update step would do
bash ~/himmel/scripts/himmel-update.sh --check
# installed vs available, one row per component
bash ~/himmel/scripts/himmel-update.sh --versions
```

`--check` reports the chain without pulling (on a release channel the fetch
includes tags). It prints a list, "what a real run goes through", built from the
same lists of steps the real run walks, with the closing checks named after
them. The plugin line gives two numbers:
plugins installed, and how many are behind the version in the checkout as it is
before the pull. Codex plugins outside the default set are named with their
installed and checkout versions; the update does not refresh them. On a tarball or
package install it compares the `VERSION` file with the latest release tag
instead. For a project-scope install, also preview what re-running the install
would change in the project:

```bash
cd <your-project>
# lists each changed copy it would replace
bash ~/himmel/scripts/adopt.sh --profile core --scope project --dry-run
```

## Update

1. Run one of these; they are the same engine. `himmelctl update` takes no
   `--check`, and its `--dry-run` prints the command and the launcher and uninstaller
   files it would write, not what an update would change: preview with `bash ~/himmel/scripts/himmel-update.sh --check`.
   Inside Claude Code:

   ```
   /himmel-ops:himmel-update
   ```

   From a shell:

   ```bash
   bash ~/himmel/scripts/himmel-update.sh
   # or himmelctl update / himmel update
   node ~/himmel/scripts/himmelctl/bin.js update
   ```

   `himmelctl update` on a tarball install with the versioned layout takes the
   download-and-swap route instead of the chain.
2. Read the output. The default run prints only what changed, warnings, errors
   and the closing status table; add `-vvv` for every step
   ([detail](#output-colour-and-the-install-log)). Each table row reports `updated`, `up-to-date`,
   `skipped`, `failed` or `not-attempted`, and a **DRIFT** block names anything
   the installer could not converge, each with a remedy line. The first line is
   the path of the full log.
   One run is enough when you update from v1.1.3-pre.5 or newer: as soon as the new
   version is there, its own updater does the rest of the run. From an older version
   run the update twice; the second run does the steps the newer version added.
3. Read the `.env migration` block: it shows where each `.env` key would go
   and moves nothing without `-y`, a flag of `migrate-env.sh` and not of the update: it prints the command to run; after a
   move it names the backup path, and the restore command unless a backup scrub
   ran (a scrubbed backup is not a safe copy back; [detail](#the-env-migration)).
4. himmel no longer uses graphify. The update leaves the program an earlier
   version installed, your own MCP entry, a hook you changed and every
   `graphify-out` folder alone; `uv tool uninstall graphifyy` removes the
   program. Where it took an entry of its own out of a settings file, it names
   that file and the folder with a copy of it as it was
   (`~/.himmel/state/graphify-entries-backups/`); delete the copies once you
   are happy.
5. **Your projects.** Each project has its own copies of himmel's hooks and scripts. At its
   end the update names each project whose copies are older, with the line to run.
   `bash ~/himmel/scripts/himmel-update.sh --projects` renews all of them that have
   nothing uncommitted. Each copy it replaces is backed up under the install's
   provenance directory (`provenance-backups/`). Commit the result through a
   branch and PR, as you committed the install
   ([install.md](install.md#persist-commit-it-before-you-branch)). By hand, from the project root:

   ```bash
   bash ~/himmel/scripts/adopt.sh --profile core --scope project
   ```

   Add the flag for each opt-in you use: `--with-qmd` (qmd search),
   `--with-jira` (the Jira CLI) and `--with-guard-plugin` (the `himmel-guard`
   plugin, `--scope project` only). A re-run without them leaves what is
   installed in place but does not re-run those steps; it prints a `NOTE` for
   an existing qmd `himmel` collection or Jira CLI build. `himmelctl` picks the
   flags from your answers and existing installs.

6. Read the release notes for the version you landed on: a one-time
   migration or a moved config field is carried there, not here.

## Verify

```bash
bash ~/himmel/scripts/himmel-update.sh --versions
```

Exit code `0` means no component is behind or undetermined, `1` means at
least one is still behind, and `3` means none is behind but one could not be
determined (for example offline). A component that is not installed or has no
release yet reads `n/a` and does not change the exit code. Then:

- **Hooks** take effect on the next tool call; no restart is needed.
- **Plugins, slash commands and skills** load at session start: restart any
  running Claude session to pick them up ([detail](#when-changes-take-effect)).
- `node ~/himmel/scripts/himmelctl/bin.js status` shows any install item that
  still differs from the manifest; `node ~/himmel/scripts/himmelctl/bin.js ensure`
  converges it.

## Recover

- **A step failed.** The first genuine failure aborts the chain: later steps
  report `not-attempted` and the script exits non-zero. Steps that already
  succeeded are **not** undone. Fix the cause the step printed, then re-run
  that step alone, then each later step that reported `not-attempted`, for example
  `bash ~/himmel/scripts/himmel-update.sh --only marketplace`
  ([the step names](#machine-local-catch-up)).
- **The .env migration failed its check.** `.env` is unchanged: each
  `MISMATCH <key> (<reader>)` line names a reader that sees a different value
  after the move, or a value `~/.himmel` already holds that differs from
  `.env`. For the second kind the apply asks which side to keep
  ([mismatch](#the-env-split-what-moves-what-stays-and-a-mismatch)); for the
  first, or with no answer, make them agree, then run
  `bash ~/himmel/scripts/himmel-update.sh --only env_migration`. Do not empty
  `.env` to get past it.
- **You want the old `.env` back.** After a failed run, run the `restore:`
  command the migration printed (`cp <backup> <your .env>`). After a run that
  scrubbed its backups there is no such command: copy back only the lines you
  want from the backup (a plain `cp` would drop the secrets that stayed in
  `.env`). After a move that passed its check,
  the copies in `~/.himmel` can stay: they hold the same values. After a
  `MISMATCH` on a value `~/.himmel` already held, restoring `.env` does not
  change that value: make the two agree yourself.
- **The pull refused a dirty tree.** If you changed nothing yourself and
  `git -C ~/himmel status --short` names only `scripts/jira/package-lock.json`, an
  older installer changed it. A newer update puts that file back by itself; the one in
  v1.1.2 and v1.1.3-pre.3 cannot. Run
  `git -C ~/himmel checkout -- scripts/jira/package-lock.json` and update again.
  Changes of your own: commit or stash, then re-run. To keep
  local tracked diffs on purpose, autostash them for one run:
  `HIMMEL_UPDATE_AUTOSTASH=1 bash ~/himmel/scripts/himmel-update.sh`. If the
  reapply conflicts, your changes stay in `git stash list`. Autostash does not
  apply on a release channel.
- **The branch diverged from upstream.** `git pull --ff-only` fails loud;
  reconcile the branch by hand, then re-run. On a release channel, a `HEAD`
  that diverged from the tag fails the same way rather than guessing.
- **A tarball update went wrong.** A failed download or verify leaves
  `current` untouched. The previous version directory is kept, so
  `ln -sfn <previous-version> ~/.local/share/himmel/current` rolls back.
- **A project-scope re-install replaced a copy you had edited.** Restore it
  from `provenance-backups/`, then commit.

<a id="undo"></a>

## Undo the install

One command from the same project folder. It shows its plan and asks before it
acts.

```bash
# preview: prints the footprint, changes nothing
node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run
# the real thing (asks Proceed? [y/N])
node ~/himmel/scripts/himmelctl/bin.js uninstall
```

**Only one project?** Add `--scope project`, in that project's folder:

```bash
node ~/himmel/scripts/himmelctl/bin.js uninstall --scope project --dry-run
node ~/himmel/scripts/himmelctl/bin.js uninstall --scope project
```

It takes out this project's git hooks (your own come back), himmel's settings
and the files himmel copied in. Your other projects, the `himmelctl` command
and everything else on the computer stay. At the end it names the projects
that still have himmel. Commit the result.

**Undo first, then delete the download:** the uninstaller lives in it. The
install also keeps a copy in `~/.himmel/uninstall/`, so undo still works if
the download is already gone. Run the copy from the same project folder:
`node ~/.himmel/uninstall/standalone.js uninstall` (add `--dry-run` to
preview). The `himmelctl` launcher on your `PATH` switches to that copy by
itself.

**Removed:**

- The three git hooks (your own are restored).
- himmel's wiring in project and user `settings.json`; your own keys stay.
- Plugins and marketplaces the install recorded as its own.
- The status-line config, the `himmelctl` launcher, the cache and the trust
  entry it created.

**Kept on purpose:**

- Telegram pairing, your settings in `~/.himmel` and the install record (add
  `--purge-state`).
- Your search index, always, and the qmd search tool (with `--purge-state` the
  uninstaller may ask whether to remove the tool).
- The himmel download, its `.env`, your worktrees and handover notes (the
  state outside the bridge root).
- Copied scripts the install record cannot prove are its own.
- On a Mac, the Telegram bridge's start-up entry
  (`~/Library/LaunchAgents/com.himmel.telegram-bridge.plist`), only when the
  install record does not list it or you changed the file since. Otherwise it is
  stopped and removed, or your own earlier file is put back. For a kept one, run `himmelctl bridge disable` before you
  uninstall, or it may start the bridge again.

Deleting Telegram state locally does not revoke the bot token; revoke it through @BotFather
when you decommission the bot.

The `himmel` alias and the `himmelctl` launchers in `~/.local/bin` are removed
too, while they still carry himmel's marker. Every
item, with its path and owner:
[What changes on your machine](footprint.md).

The preview prints the footprint step by step: what it would stop, keep, uninstall,
unwire and remove, with the exact paths on your machine.

**Staying? Change a setting or an install profile instead:**
[install profiles](profiles/README.md) and [settings](../configuration.md).

<a id="uninstalling--offboarding"></a>

### Flags, exit codes and the eight steps

`himmelctl uninstall --yes` confirms without prompting; `--dry-run` (`-n`)
runs the teardown script's own `--dry-run`, so the preview is exactly what a
real run would do, and changes nothing. By default only himmel's **code**
wiring is removed and operator **state** (your Telegram pairing + bridge state)
is kept; `--purge-state` removes that too, unless the bridge is still running
(a guarded purge is refused and leaves the state intact). `himmelctl` does not
take `--keep-telegram-state`; `scripts/uninstall.sh` still accepts it as the
older spelling of the default, and it contradicts `--purge-state`. Exit codes: `0` = torn down (or preview complete),
`2` = non-interactive refusal without `--yes`, `3` = operator declined;
otherwise the teardown script's own code is returned. For `uninstall.sh`,
`2` also means bad usage or an incomplete teardown (any failed step halts
later steps), and `3` means the live-HOME safety fence refused a wet run.

Under the hood it derives + confirms, then execs
[`scripts/uninstall.sh`](../../scripts/uninstall.sh), a symmetric eight-step teardown of
what `setup.sh`/`adopt` onboard. `bash ~/himmel/scripts/uninstall.sh --help` states each step, the six
rows a provenance ledger protects from guessing, and every flag. Telegram pairing + bridge
state go only with `--purge-state`, and never while the bridge is still running. Invoke
`uninstall.sh` directly for the manual or CI path, and skip steps with `--skip-plugins` /
`--skip-hooks` / `--skip-tasks` / `--skip-settings`. A real run on a home folder that holds
your Claude login, an SSH key or `~/.gitconfig` refuses (exit 3) unless
`HIMMEL_UNINSTALL_REAL_HOME=1` is set; `himmelctl uninstall` sets it for you after you
confirm:

```bash
# preview, nothing is executed
bash ~/himmel/scripts/uninstall.sh --dry-run
# remove code wiring, keep operator state
HIMMEL_UNINSTALL_REAL_HOME=1 bash ~/himmel/scripts/uninstall.sh --yes
# also remove operator state + the provenance ledger
HIMMEL_UNINSTALL_REAL_HOME=1 bash ~/himmel/scripts/uninstall.sh --yes --purge-state
# the same, keeping the ledger backup copies
HIMMEL_UNINSTALL_REAL_HOME=1 bash ~/himmel/scripts/uninstall.sh --yes --purge-state --keep-backups
```

The paths it acts on are listed in
[`scripts/install/uninstall-manifest.tsv`](../../scripts/install/uninstall-manifest.tsv)
(the script reads it); after the settings step it re-reads the file and prints
`verified: no himmel wiring left in <file>`.

## Reference

### Updating multiple luna vaults

If you keep more than one luna-family vault (e.g. a personal vault plus a
work vault), [`/luna-upgrade-all`](../../marketplace/plugins/obsidian-triage/skills/luna-upgrade-all/SKILL.md)
sweeps them all in **one best-effort, dry-run-first pass** instead of running
`/luna-upgrade` once per vault:

1. **Sweep:** discovers your vaults (from `~/.claude/luna-vaults.json` and a
   scan of `~/Documents`), classifies each (luna-family vs not-yet-stamped), and
   prints a per-vault table: already-current / clean-upgrade / conflict.
2. **Per-vault confirm:** it never auto-applies. You approve each vault before
   it is upgraded.
3. **Backup before every apply:** a timestamped snapshot is written to
   `~/.claude/luna-upgrade-backups/<vault-slug>/<timestamp>/` *before* any change
   (`<vault-slug>` is the vault's directory name with non-alphanumeric characters
   replaced by `_`). If a backup can't be written, the upgrade is aborted and the
   vault is left untouched. To undo a vault, run
   `luna-upgrade-all.sh restore --vault <path>` (add `--list` to see available
   backups).
4. **Conflict help:** if your customized `_CLAUDE.md` conflicts with the new
   template, the command proposes a merged version for you to approve rather than
   failing or silently overwriting your edits. On a heavily-customized vault this
   conflict is a **permanent shape**, not a transient (`git merge-file` exits 2 and
   the upgrade reports "NOT writing the version stamp" every time). If the new
   template's semantic content already reached your `_CLAUDE.md` another way,
   resolve ours-wins (change nothing) and hand-stamp `.vault-template.json` to the
   new version so the next sweep reports current.

It is **best-effort**: a vault with uncommitted git changes under a path the
upgrade would touch (any path in its dry-run plan, the version stamp) still
appears in the sweep table (flagged `dirty=true`, plan shown), but `apply`
refuses it until those paths are committed or stashed. Uncommitted changes
elsewhere (e.g. `handovers/`, your notes) do not block an apply. A vault that errors during its
dry-run is reported with `error` state and the sweep continues to the rest. Your
notes, journal, and data are never touched; only template-owned files are
refreshed. Obsidian vaults without a luna stamp show as `unstamped` and are left
alone (upgrade them deliberately, per vault, with `apply --force-unstamped`);
directories that aren't Obsidian vaults are skipped entirely.

### Why a pull is required

himmel ships as two delivery layers, and only one of them is a "plugin". In this
section a *pull* is the update's first step: `git pull`, or on a
[release channel](#release-channels) the switch to the newest release tag.

| Surface | Where it lives | Updated by |
|---------|----------------|------------|
| Core hooks (`scripts/hooks/*`) | your checkout, run from `$CLAUDE_PROJECT_DIR` | **updating the checkout** |
| Slash commands (`.claude/commands/*`) | your checkout | **updating the checkout** |
| `settings.json` wiring, `scripts/*`, `CLAUDE.md`, docs | your checkout | **updating the checkout** |
| himmel plugins (`marketplace/plugins/*`) | your checkout, sourced `./plugins/*` | see below |
| Plugins from other projects | their own GitHub repository, **pinned** in himmel's marketplace | only when the pin is bumped (= an update of the checkout) |

The hooks and commands are **not plugins**: they execute out of your repo
checkout, so nothing but a pull changes them.

The himmel *plugins* depend on **how the marketplace was registered**:

- **Default setup** ([`settings-template.json`](settings-template.json)) registers
  the marketplace from a local **`directory`** source
  (`path: <himmel-path>/marketplace`) with `autoUpdate: true`. A directory source
  has nothing to fetch over the network; `autoUpdate` only **re-syncs plugins
  from the on-disk dir**, which changes only with a pull. So with the
  default setup, **everything is pull-gated**, plugins included.
- **Direct-install path** (`claude plugin marketplace add /path/to/Himmel/marketplace`,
  run once from inside a session as `/plugin marketplace add ...`) registers the
  `marketplace/` directory of a clone, so it is also a local **`directory`**
  source and **pull-gated** the same way. The manifest lives under `marketplace/`,
  not the repo root, so registering the bare GitHub name
  (`claude plugin marketplace add yotamleo-org/Himmel`) fails with "Marketplace
  file not found". Every PR that changes a plugin bumps that plugin's version,
  and Claude Code replaces its cached copy only when the version differs, so a
  plugin change reaches this install after you update the clone.
- **GitHub source with a `path`**: declare the marketplace in
  `extraKnownMarketplaces` with the entry `"himmel": { "source": { "source": "github",
  "repo": "yotamleo-org/Himmel", "path": "marketplace/.claude-plugin/marketplace.json" } }`
  instead of adding a local path ([field shape](https://code.claude.com/docs/en/plugins/marketplace-reference.md#fields-by-type);
  not run live by himmel). That source is fetched from GitHub, so it is not
  pull-gated the way the local-path forms are.

Either way: **a pull is required for the full update; `autoUpdate` never
covers the core hooks.**

### The update chain

Every update runs an **installer-drift pass** near its end (`--only drift`,
read-only twin `--only drift-check`, also run by `--check`). It runs
`himmelctl status --json`, converges the allow-listed items (today
`pre-commit-hooks`, via `himmelctl ensure --items <id> --yes`) and re-checks, then
prints everything it could not converge in a loud **DRIFT** block with a remedy
line: credentials such as a `luna-sources`
re-auth, a leaked `url.*.insteadOf` in the repo's local git config (WARN with the
unset command, never auto-deleted), or a codex `plugin-unregistered` that the
installer did not fix.

`ensure --items <id>` is scoped to exactly those items: it does not
run the additive recorded-profile reconcile (that belongs to bare `ensure`,
`install` and `update`, which converge the whole profile), never writes other
items into the target's `state.json`, and for `pre-commit-hooks` runs
`adopt.sh --only-hooks` (git gate hooks only: no settings, plugin, marketplace,
statusline or `CLAUDE.md` changes). A requested item whose own post-check is green
is not failed by an unrelated installer step; it prints a warning instead.

`scripts/himmel-update.sh`, in **apply mode** (no `--check`),
refuses to run against a **dirty checkout** (uncommitted changes); commit or
stash first, then re-run. (The read-only `--check` mode does not reject a dirty
tree; it reports the chain without pulling.) If you are **developing with local
tracked diffs you deliberately keep** (e.g. locally-installed skills that append
to `skills-lock.json` / `.gitignore`), set `HIMMEL_UPDATE_AUTOSTASH=1` to
autostash them around the pull instead of refusing:
`HIMMEL_UPDATE_AUTOSTASH=1 bash scripts/himmel-update.sh`. Prefer the
per-invocation form shown; exporting it in your shell profile leaves the
dirty-tree guard defeated for **every** future update (any dirty state), so unset
it when done. If the reapply conflicts (upstream changed the same file) the pull
still applies but the step reports `failed` and your changes are preserved in
`git stash list` for manual recovery. On a clean tree it runs a
**dependency chain, in order**, each item
reporting `updated` / `up-to-date` / `skipped` / `failed` / `not-attempted`
in a closing status table (`t3_providers` can also read `waiting`, see below):

1. On a [release channel](#release-channels), the switch to the newest release
   tag. Without one, `git pull --ff-only` (fails loudly if your branch has diverged from upstream
   or local edits block the update. Reconcile manually; updates land on the
   currently checked-out branch's configured upstream).
2. `claude plugin marketplace update himmel`: refresh plugins from the
   freshly-pulled local dir.
3. **jira CLI dist rebuild:** `scripts/jira/dist` is a gitignored build
   artifact; a pull that changes the jira TypeScript source needs a rebuild
   to take effect.
4. **qmd fork update:** qmd ships from a himmel-pinned fork outside this
   checkout, so the first step never touches it.
5. **luna template upgrade** (`LUNA_VAULT_PATH`): content-preserving refresh
   of template-owned vault files only.

The **first genuine failure aborts the chain**: later items report
`not-attempted`, the status table still prints, and the script exits
non-zero. Items that already succeeded keep their changes.

After a clean chain the **.env migration** runs; see
[below](#the-env-migration).

Two steps after the chain do more than advise. A failed memory-watcher restart
fails the update. A full update from the primary checkout also arms an hourly
`HIMMEL-TmpReap` crontab entry (`--skip tmp_reap` leaves it out).

After the chain (win or lose, these never abort and always run,
including on a chain failure), a block of **best-effort advisory
steps** runs, among them: a codex plugin re-sync, the agent CLI sync, a
statusLine hud re-wire, the config UI
rebuild, the luna-mcp rebuild and `try-restart` of `luna-mcp.service` when the
pull changed its sources and `~/.local/share/himmel/luna-mcp` resolves to this
checkout (a failed build leaves the service on its old build),
the installed-marketplaces catch-up, the
himmel plugin install, update and cache refresh, a **plugin install-state
report** (`marketplace update` only re-syncs *already-installed*
plugins, so it can't surface a himmel plugin that is missing or being served
from a non-`@himmel` marketplace; the report prints the
`claude plugin install …@himmel` / migrate commands for any gap; run it
standalone with `bash scripts/himmel-update.sh --plugins-check`), a lean
plugin-set reconcile, a **retired-plugin
removal** (`scripts/machine-setup/remove-retired-plugin.sh`: `himmel-bus@himmel` goes without a
question, its message log stays; the three design guides `popular-web-designs`, `design-md` and
`hermes-artifact-design` go without a question, unless your user settings switch them on: then it
asks `Remove now? [y/N]` with the default being keep (a guide switched on for one project only goes too); silent when the retired
response-compression plugin is absent; on a TTY it asks `Remove now? [Y/n]`
with the default being remove; a non-interactive run prints the advisory and
the two manual commands and removes nothing; for the two
retired Obsidian helper plugins it asks `Remove now? [y/N]` with the default
being keep), stale cadence-runner
checks, the node/npm/bun toolchain report, the probe-tool
sync, a dependency-readiness report, the working-principles backfill, the
installer-drift pass and the T3 provider sync. The list in
`scripts/himmel-update.sh` is the source of truth.

Writing a scheduled job stops after 60 seconds without an answer, so an update
does not stand still at the macOS permission question; the crontab entry stays as
it was. If that happens to the hourly `HIMMEL-TmpReap` job, the update shows it as
`skipped`, goes on, and tries again next time.

### Which plugins an update calls

When the installed files of a himmel plugin differ from the checkout at the same
version, the update writes the changed files into the installed copy. It does so
for every copy, whether the plugin is switched on for you, in one project only, for a
scheduled job or not at all. Nothing is uninstalled, and what you switched off
stays off. An update started in a linked worktree leaves the copies alone.
Restart open sessions to use the new files.

`claude plugin update` starts the Claude CLI once per call, so the update step
calls it only for a plugin that is behind or due:

- A plugin whose installed version (or sha, or a recorded `ref` pin) equals what
  its marketplace manifest offers is current and is never called. A plugin
  installed ahead of the offered version is current too. A matching `ref` pin
  is checked again after the retry wait below, since a `ref` can move.
- A plugin the manifest cannot answer for (no version, project-scope only, an
  unreadable clone) is an external item. Each external item, and each manual-tier
  marketplace, has one row in `~/.himmel/state/external-refresh.tsv` and is
  retried at most once per `HIMMEL_UPDATE_EXTERNAL_TTL_HOURS` (default 24, `0`
  means every run). `--refresh-external` retries every item now, and
  `--only marketplaces` always does for marketplaces. A failure marks only that
  item, and each run prints `<item>: last attempt failed <h>h ago`. A himmel
  plugin from the checkout that has no version is neither updated nor retried.
- After a call the registry is read again. A plugin counts as updated only when
  the registry shows the offered value; a recorded install directory must also
  exist. One installed at
  user scope that did not move gets one `uninstall --keep-data` plus `install`,
  only when it is turned on, has no saved options in `pluginConfigs` and its
  installed manifest declares no `userConfig` (a secret option lives in the
  system's credential store, and an uninstall deletes it); else it is reported
  `still behind`. A manifest that exists but cannot be read or parsed counts as
  unsafe to reinstall. With the install directory already gone, a turned-on plugin
  gets `install` alone, which restores it and keeps saved options. A plugin you turn off after a failed reinstall stays off. A failed install is tried
  twice. If that moves it, it counts as updated; if
  both installs fail it counts as failed; otherwise it is reported `still behind`.
  A plugin that failed or is still behind is retried only after the TTL; one
  that was uninstalled and not installed again is retried on every run. The step ends with one line:
  `<c> current, <u> updated, <b> still behind, <f> failed, <d> deferred (TTL)`.
  A retry record that cannot be read is left as it was. The record has no lock: two
  updates running at the same time can lose one run's rows.
- The update chain also prunes `@himmel` registry entries for deleted paths and for
  linked worktrees of a plugin that keeps a user-scope install, and keeps the newest
  10 `installed_plugins.json.bak-*` backups.

### Output, colour and the install log

`himmel-update.sh` takes three options, in any position. `himmelctl update`
accepts the same three and passes them on; it passes every `-v` spelling as
`-vvv` (the updater has one verbose level) and does not take `--only`, so run
the script directly for that:

| Option | Effect |
| --- | --- |
| `-v`, `-vv`, `-vvv`, `--verbose` | Print every step, as the script always did. |
| `--no-color` | Never colour the output. |
| `--no-sudo` | Never run `sudo`; print the exact command instead. |
| `--projects` | Full update only: also renew himmel's copies in each recorded project that has nothing uncommitted. |

Without `-vvv`, a full update and `--check` hide steps that had nothing to do
(up to date, skipped, unchanged) and print only genuine changes, warnings and
action-needed notices, errors, and the status table. `--only <item>` prints the
chosen step in full. `HIMMEL_UPDATE_VERBOSE=1` and `HIMMEL_UPDATE_NO_SUDO=1`
are the same switches as environment variables.

Colour is on only when stdout is a terminal. A pipe or file, a non-empty `NO_COLOR`,
`TERM=dumb` or `--no-color` gives output with no escape codes at all, and `FORCE_COLOR=1`
turns colour on for a pipe (`NO_COLOR` and `--no-color` still win).

Every full, `--check` and `--only` run writes its whole transcript, whatever
the verbosity, to `~/.himmel/logs/himmel-update-YYYYMMDD-HHMMSS.log` (mode
`0600`) and copies it to
`~/.himmel/logs/himmel-update-latest.log`. The updater creates the log
directory `0700` when it does not exist; a directory that is already there
keeps its permissions, and only the log files are forced to `0600`. The first
line of the output is the
log path; a failed run ends with a red `✗ himmel-update failed … full log:`
line naming it. The log redacts secret-shaped values (key=value secrets, bearer and basic
tokens, common provider key prefixes, JWTs, bot tokens and URL credentials), but it is a
transcript of what the steps printed: do not paste it anywhere without reading it first.
`HIMMEL_UPDATE_LOG_DIR` moves the directory. Logs are not pruned.

#### Service refresh and restarts

The update refreshes four services itself, so there is no manual follow-up:

- **afk-sudo root helper** (`--only afk_helper`). When the files under
  `/usr/local/libexec/himmel` differ from the checkout, a full update at a
  terminal runs `sudo bash scripts/lib/afk-sudo/install.sh --user <you>` and
  you may be asked for your password. With `--no-sudo`, `--check`, or no
  terminal (CI, a pipe, a cron job) it never runs `sudo` and never waits: it
  warns in yellow and prints that exact command. A failed `sudo` is a
  `failed` row and a warning, not a failed update.
- **old start service**. An update stops and removes `himmel-bypass-launchd.service`
  (on a Mac its LaunchAgent) where an earlier version installed it: himmel no longer has the program it ran.
- **memory watcher** (`--only cgroup_watch`, Linux with systemd only). From the primary checkout, the
  updater restarts a running `himmel-cgroup-warden.service` or
  `himmel-cgroup-sampler.service` if its script or a dependency is newer than
  the service. It reads the effective command from systemd and the precise start
  time through `busctl`. A failed unit stays flagged until it recovers.
  The updater checks a restarted unit again after three seconds
  (`HIMMEL_CGROUP_CONFIRM_SECS`). A stopped or missing unit, or one installed
  from another checkout, is left alone. `--check` previews the restart.
- **fast program for the safety checks** (`--only fast_checks`). The checks before a shell command run
  as scripts, or much faster in one small program. The repository names the checksum of that program for
  each system; until the first of these checksums is published, this step does nothing. It runs in the
  main folder of the repository only, not in a linked worktree. `himmelctl install` does the same at its end. If the program in `~/.himmel/phase` is
  another one or missing, the updater downloads the
  named one from Himmel's releases on GitHub and places it only if its checksum fits. If that fails, or
  there is none for your system, the scripts go on answering: slower, never less strict. `--check` previews it.
  After `bash scripts/himmel/phase-program.sh off` it stays off until you switch it on again. An update
  that is placing the program at that very moment ends the step and takes the program away again.
- **telegram bridge** (`--only telegram`, Linux with systemd only; on a Mac run
  `himmelctl bridge disable` and then `himmelctl bridge enable` after the bridge
  changes). When the pull changed
  `scripts/telegram/**` or `marketplace/plugins/telegram-himmel/**`, a running
  `telegram-bridge.service` (user unit) is restarted and checked to still be
  active; `HIMMEL_TELEGRAM_CONFIRM_SECS` (default 3) sets the wait. A stopped
  unit is left stopped, and a machine without the unit (or whose user bus does
  not answer) gets a `skipped` row naming why while the update goes on.
  `--only telegram` restarts it whether or not the files changed, and says so
  when the unit is absent. `--check` only says `would restart`.

### The .env migration

`.env` holds secrets only; behaviour and policy keys live in `~/.himmel`
([layer table](../internals/config-layers.md)). After a clean chain the update
moves himmel's own `.env` items: the keys `.env.example` names (commented or
not) and the behaviour and gate-policy keys. Any other key belongs to another
tool and stays where it is. An update `--check` previews the step and
`--only env_migration` runs it alone.

With no key to move the step reads `up-to-date` and prints no plan. When backup files still
hold secret lines it prints one `backup cleanup owed` line naming the command; the update
never runs that cleanup. `-v` or `--only env_migration` prints the full plan and warnings.

The step is `scripts/setup/migrate-env.sh`;
`bash ~/himmel/scripts/setup/migrate-env.sh --dry-run` prints the plan
without the rest of the update. It prints key names only, never values.

An apply, from the update or run by hand, prints the plan and the backup path first. The
script reads no typed answer for the move, so without `-y` (and without
`ENV_MIGRATION_CONSENT`) it moves nothing, prints the command to rerun with `-y` and exits
3. With no terminal at all (piped input, a cron job, a hook) it also moves nothing and
exits 3. With the consent but without `-y` or a terminal, the behaviour keys move, and so
does a secret no tracked himmel file names when there is no unlocked keyring (it goes to
the legacy file and leaves `.env`, even in an agent session). To keep a secret in `.env`
for a reader outside the checkout, list it in `~/.himmel/env-keep.txt`. The keyring stage
and the backup scrub need `-y`, a terminal and no agent session. The update never passes
`-y`, so moving secrets to the keyring is always a command you start yourself:
`bash ~/himmel/scripts/setup/migrate-env.sh -y`.

With no `--env`, `-y` acts only on this checkout's `.env`, its primary checkout's, or the
himmelctl cache `.env` (`~/.claude/himmel/.env`), which is read first when it exists.
Inside another repository that has a `.env` it refuses (exit 3). In one with no `.env` it
prints `no .env found; nothing to migrate`, exits 0 and leaves your checkout's `.env` as it
was. `--env <file>` names a file on purpose. Before you run it with `-y`, delete every
`NAME=""` or placeholder line from `.env`: it would be stored in the keyring and served like
any value.

What an apply does, in order:

1. **Plan.** One `name  class  destination` line per `.env` key, never a value. The class
   is `config` (to `~/.himmel/himmel.conf`), `config (policy)` (to `~/.himmel/config.json`
   `.policy`), `secret` (to the OS keyring), or `unrelated` (another tool's key, left in
   place). A key that stays says why on its row: `kept (env-keep)`, a blank secret line, an
   `export NAME=` line, or `it has several entries; keep one` (delete the extra lines and
   run again). An unquoted value with ` #` in it is cut there by the readers, at import
   too, so quote it first.
2. **Backup.** `.env` is copied to `~/.himmel/env-backups/env.<UTC time>.<pid>`, mode 600,
   before anything else is written; the path is printed.
3. **Copy.** Each behaviour and policy key is copied to its new place. A key already set
   there is left alone; if its value differs, the check asks which one to keep
   ([mismatch](#the-env-split-what-moves-what-stays-and-a-mismatch)). Secrets go to the
   keyring through `himmel-secrets import-env`, which prints `stored`, `held` or `failed`
   per key after reading the value back from the keyring alone (`shadowed`: a project-scope
   item with another value is served ahead of it). A `failed` key stops the run with no
   line removed.
4. **Check.** The real readers run twice, once with the keys only in `.env` and once with
   them only in their new place: the shell `load_dotenv` and `load_policy`, the Jira CLI's
   config, handover-root and release-state readers, and the lanes resolver. Any difference,
   or a reader that fails, prints `MISMATCH <key> (<reader>)` (or a `verify:` line) and no
   line is removed from `.env`.
5. **Remove, then scrub.** Only after the check passes are the moved lines removed from
   `.env`; comments, the keys that stay and the file's mode are kept byte for byte. Then,
   at a terminal outside an agent session, the backups are scrubbed: a secret's lines
   leave `~/.himmel/env-backups/` and config-audit backups only when every real value there
   equals the keyring item, and every secret line that stays is named
   (`<file> keeps a line for <KEY>`). A run that finds an owed scrub (a killed run, say)
   finishes it on the next `-y` run; the dry run reports it as `scrub only`. A run killed
   mid-scrub can leave that config-audit backup's checksum stale, so restoring it says
   `result=corrupt` and writes nothing until its next write; a killed run may also leave
   its mode-700 temp directory behind, and its `.env.migrate.<pid>` goes on the next apply.

On a failed run the report ends with the restore command (`cp <backup> <your .env>`) and an
`rm` for the backup. After a scrub the report prints no `cp`: the backup no longer holds the
lines the keyring also holds, and the keyring serves those. `held` and `env-keep` lines are
still in it. To undo a config move, copy back only the lines you want, then `rm` the backup
once you are happy.

With no unlocked keyring the apply is **incomplete**: a secret no tracked himmel file names
goes to `~/.config/secrets/himmel.env`, the others stay in `.env`, a `WARN` names the
situation, and it exits 4. The update shows that as `incomplete`, not `failed`.

- **Keep-list.** To keep a himmel secret in `.env` for a reader outside this checkout (a
  station script, another tool), put its name in `~/.himmel/env-keep.txt`, one per line; `#`
  starts a comment. Names only, never values. Behaviour and gate-policy keys always move.
- **Inside Claude Code** (`/himmel-ops:himmel-update`), an agent may not write
  `~/.himmel/config.json`, so without the consent the step prints the plan and the command
  to run at your own prompt, writes nothing, and its status row reads `pending`. With the
  consent it moves what the consent covers.
- **Secrets and the consent.** `ENV_MIGRATION_CONSENT` covers the behaviour keys, and a
  secret no tracked himmel file names when there is no unlocked keyring. The keyring stage
  needs `-y`, a terminal and no agent session on every path. `-y` at a terminal outside an
  agent session does not read the consent, so that command moves gate-policy keys too.

`bash scripts/setup/migrate-env.sh --help` is the full reference for every rule above,
including the entry and quoting rules and the keyring-comparison rules of the backup scrub.

#### The .env split: what moves, what stays, and a mismatch

- **Moves.** Behaviour keys go to `~/.himmel/himmel.conf` (the
  [list](../internals/config-layers.md#the-env-split-what-moves-what-stays-and-a-mismatch)
  names them). Gate policy (`CR_REQUIRE_CROSS_MODEL`, `CR_FLOOR_FALLBACK`,
  `ARMAUTOMERGE`) goes to `~/.himmel/config.json` `.policy`. Every himmel secret (API tokens,
  Telegram keys) goes to the OS keyring. The resolver reads a value from the process
  environment and the credentials directory first, then the keyring (project scope, then
  user scope), then the legacy `.env`, so an exported value is not overridden by a keyring
  item.
- **Stays.** Every name in `~/.himmel/env-keep.txt`, a secret whose keyring item
  holds another value (`held`: the keyring value is the one served), a blank secret
  line, an `export NAME=` line, and every other tool's key stay in `.env`. The
  report lists the kept secrets on a `secrets stay in .env:` line.
- **Jira URL.** `JIRA_BASE_URL` now resolves from non-empty process env, station
  `.local`, the selected profile, then `himmel.conf`; `.env` is a one-release
  fallback. Station config is a trusted credential destination, guarded against
  agent writes; the config of a project can name an address of its own, and no key
  saved for the computer goes there. Check the new home
  before you delete anything. Open `~/.himmel/himmel.conf` and confirm it has a
  `JIRA_BASE_URL=` line with your Jira address. If it does not, keep the legacy
  URL line. If it does, run this from your himmel clone:
  `JIRA_PROJECT_KEY=<KEY> node scripts/jira/dist/index.js get <KEY>-1`.
  Replace `<KEY>` with your Jira project key, without the angle brackets.
  `<KEY>-1` is any ticket you can open. You should see one line with the ticket
  key, type, status and title, then the ticket text. If it prints an error,
  keep the legacy URL line. If it works, delete the migrated legacy URL line.
  `himmel-doctor` then stops warning about it.
- **Mismatch.** When `~/.himmel` already held a different value for a key, the
  apply prints `these keys hold different values in .env and in ~/.himmel
  (values not shown):`, then one `<KEY>: <.env path>  vs  <~/.himmel file>`
  line per key and asks `[e/h]`. That is the one typed answer the consent never
  answers: it picks one of two values, so under the consent the run stops with
  nothing removed. `e` writes the `.env` value to `~/.himmel`;
  `h` keeps the `~/.himmel` value, and the `.env` line is removed with the
  other moved lines. The check then runs again, and lines leave `.env` only
  when it passes. Any other answer, or none, prints
  `no choice for <KEY>: nothing was removed from .env.` and stops. If any
  failure is of another kind (a reader that disagrees on a key `~/.himmel`
  did not hold, or a `verify:` line), there is no prompt: the apply ends in
  `verify failed` with every line still in `.env`. Fix the reader or make the
  two agree, then run
  `bash ~/himmel/scripts/himmel-update.sh --only env_migration`.

### Release channels

A new `himmelctl install` records `channel: pre`, so a new install follows release
tags. Only an install with no channel recorded, and no `HIMMEL_UPDATE_CHANNEL`
set, runs `git pull --ff-only` on whatever branch is checked out.

On a release channel the pull step follows a tagged release instead of your
branch tip:

- **`channel: stable`:** follows the highest `vX.Y.Z` release tag (no
  `-pre.N` suffix).
- **`channel: pre`:** follows the highest tag overall, `-pre.N` prereleases
  included (a stable tag still outranks a `-pre.N` of the same
  major.minor.patch; `-pre.10` outranks `-pre.9`, compared numerically, not
  as text).

Set it two ways, checked in this order (first one set wins):

1. **`HIMMEL_UPDATE_CHANNEL=stable`** or **`HIMMEL_UPDATE_CHANNEL=pre`**:
   env var, per-invocation or exported.
2. **`channel` in your install profile**:
   `${HIMMELCTL_CACHE_DIR:-~/.claude/himmel}/install-profile.json`, the same
   cache `himmelctl install` writes its answers to. `himmelctl install`
   defaults a **new** adopter's profile to `channel: pre`; it never
   overwrites a profile that already has a `channel` value.

Neither set → the channel is unset and the pull step is plain
`git pull --ff-only`.

On a channel, `--check` (or apply mode's pull step) fetches tags and
resolves the highest matching one, then compares it to `HEAD`:

- Already on that tag → up to date, nothing to do.
- `HEAD` an ancestor of the tag (behind) → `--check` reports
  `behind stable vX.Y.Z (at <describe>)`; apply mode runs
  `git switch --detach vX.Y.Z` (never `git checkout`; this repo hard-refuses
  that shape).
- `HEAD` a descendant of the tag (ahead: you're on newer work than the last
  release) → left alone, reported `not behind — leaving as-is`. A channel
  never downgrades you.
- `HEAD` and the tag diverged (neither is an ancestor of the other) → the
  pull step fails loud rather than guess which one you want.
- No tag exists yet on the channel → `stable` with no release tags prints
  exactly `no stable release yet — nothing to follow` and exits `0`; it does
  **not** fall back to pulling the branch.

Apply mode never moves a dirty checkout onto a tag: `git switch --detach`
refuses on uncommitted changes the same as a plain pull would, and
**`HIMMEL_UPDATE_AUTOSTASH=1` does not apply here**: autostash's
stash/pull/restore semantics are specific to `git pull`, not `git switch`, so
a channel-following station must commit or stash by hand before updating.

`--check` never moves `HEAD` or touches the working tree on a channel, same
guarantee as the unset-channel path. It does fetch tags from `origin` first
(writing Git objects/refs, same as any `git fetch`), but never switches,
pulls, or otherwise changes what you're on.

### Installs without a git checkout

A release-tarball or native-package install (`/opt/himmel` on
Arch) has no `.git`, so there is no upstream to pull. himmel
tells that case apart by the install's own root having no `.git`, and:

- **`bash scripts/himmel-update.sh --check`** (or `--dry-run`) compares the
  install's `VERSION` file with the latest published release tag and prints one
  of: a newer release is available, up to date, no release published yet, or
  **could not check** with the reason (`network`, `http-403` for a rate limit,
  `no-curl`, `bad-response`; a missing `VERSION` is reported too). A failed
  check is never reported as "up to date". `--check` still exits `0` either way.
- **`bash scripts/himmel-update.sh`** and **`--only pull`** refuse (exit `1`),
  change nothing, and name the update route. They never run `git pull`, so an
  install nested inside some other repository cannot pull *that* repository by
  accident.
- **The session-start nudge** does the same release-tag comparison and tells you
  when a newer release exists. It never waits on the network: the lookup runs
  detached and the nudge reads what the previous one left. If no lookup has
  succeeded for 7 days (`UPDATE_CHECK_STALE`, seconds) it says the check could
  not run, with the last error, instead of staying silent.

To actually update such an install, use the route it came from. A release
tarball install with the versioned layout keeps each release apart (each one
in `~/.local/share/himmel/<version>/`, with `current` pointing at the live one;
`himmelctl update` updates it: it downloads the latest
release (a pre-release too, as long as no newer full version exists), verifies its sha256 (and its attestation when `gh` is installed and
logged in), extracts it into a new version directory and only then swaps
`current`. A failed download or verify leaves `current` untouched. The previous
version is kept, so `ln -sfn <previous-version> ~/.local/share/himmel/current`
rolls back. For a native package, use the package manager (Arch: set the new version in the
recipe, as in the table at the top). For any other tarball install, download the next release tarball from
the [releases page](https://github.com/yotamleo-org/Himmel/releases), verify its
sha256 checksum, and extract it into a fresh directory (or remove the old
install first): extracting over an existing tree keeps files the new release
deleted.

The only thing the check fetches is the latest release tag, from a fixed HTTPS
URL that no environment variable can redirect; nothing is downloaded or
executed.

### Is this station up to date?

```bash
# himmel VERSION + git describe string + commit
himmelctl --version
# plus one line per updatable component
himmelctl --version --all
# the same report, without himmelctl
bash ~/himmel/scripts/himmel-update.sh --versions
```

`--version` prints the `VERSION` file, the `git describe --tags` string
(`v0.3.0-pre.6` exactly on a tag, `v0.3.0-pre.6-N-g<sha>` when N commits past it)
and the full commit. A checkout that is not itself a git root prints `unknown`
for both rather than reading an enclosing repository.

`--all` (`himmel-update.sh --versions`) prints one row per component with the installed
value, the available one, and `current`, `behind`, `unknown` or `n/a` (not installed here;
never counted). The report is **read-only** and runs the same probes as `--check`. Exit
code: `1` when any component is behind, `3` when none is behind but one could not be
determined (for example offline), `0` otherwise.

### After upgrading

A pull that moves you to a new release, whether the plain branch pull or a
channel detaching onto a new tag, is not the end of the update. Two things
still need doing:

- **Project-scope adopters must re-run `adopt.sh`.** A pull changes the files
  in this checkout; it does not re-wire a project that adopted himmel at an
  earlier commit. Re-run the same adopt command you used originally, opt-in
  flags included (`--with-qmd`, `--with-jira`, `--with-guard-plugin`), so the
  project's `.claude/settings.json` and hooks pick up whatever this release
  changed.
- **Read the release notes for the version you landed on.** Any upgrade step
  specific to that release (a one-time migration, a config field that moved,
  a dependency bump) is carried in that release's notes, not repeated here.

An update sets Claude Code's session history period to 180 days when your user
settings name none. To choose another number, or to keep a compressed copy of old
session transcripts before Claude Code's own cleanup deletes them, see [Keep a copy of your session history](session-history.md).

### Machine-local catch-up

A merged pin bump reaches this checkout's **repo**. It does not reach the
**machine**. `git pull` updates the pins; it does not reload the qmd daemon.

That staleness is invisible to `scripts/check-plugin-drift.sh`. For a
`tag_release` / `mode: base` entry the guard reads `synced_base` (a literal in
`scripts/upstreams.json` that `apply-drift-bump.sh` moves *together with* the
in-repo pin), never the installed artifact. So the row flips to `CURRENT` the
instant the bump merges, while the host keeps running the old build. No
`BEHIND` row will ever tell you about it, which is why these steps are
unconditional rather than drift-driven:

- **installed-marketplaces catch-up:**
  `scripts/upstreams/update-marketplaces.sh` re-syncs the `mkt-manual` rows
  (`autoUpdate` off) nothing else refreshes. Failure-isolated: every row is
  attempted regardless of the previous row.
- **qmd daemon restart:** a new qmd build on disk does not reload the daemon
  already resident on :8181. The step restarts it onto the new build, unless qmd
  is turned off, and prints the operator commands if that restart fails.
- **claude CLI sync:** `claude` is held to a launch floor
  (2.1.280, the first release with Opus 5.5 and `--autocompact`; one constant in
  `scripts/lib/claude-version.sh`). In apply mode a Claude Code below the floor
  or behind the latest is updated by its owner's updater (native `claude
  update`; npm `npm install -g @anthropic-ai/claude-code@latest`; brew/pacman
  installs print the needs-you command, never run), then re-checked; still
  below the floor fails the step. `--check` only reports. Below the floor,
  `chief.sh` warns naming `claude update`, and `himmel-doctor` warns
  about it.
- **node/npm/bun toolchain:** reports node against the pinned
  `.nvmrc` at the pin's own granularity (major, major.minor or
  major.minor.patch) as match / behind pin / ahead of pin, and a non-numeric
  pin such as `lts/*` as a plain report (never moves it: a live lane is very likely running on the
  current node the instant this runs). A full update, or `--only toolchain`
  (rtk: `--only tools`), brings bun, uv, rtk and node up to the version Himmel
  pins, never past it (on Linux with `gh` signed in the station-tools step
  still takes rtk to its newest release), and never with `sudo`, where it
  recognizes the install:
  bun's own file in `~/.bun/bin`, uv's and rtk's in `~/.local/bin` (all from
  their release, checked against its checksum and tried before the old file is
  replaced; uv together with uvx), node from `nvm` or `fnm`
  under your home folder (the new version becomes the default only if the one in
  use was the default; nvm moves your global packages, and an fnm version with
  global packages is left alone), and Homebrew when your user owns it and offers
  exactly the pinned version. Everything else is left alone and named in the
  output with the reason. A step that fails leaves the old program and says so.
  `--dry-run` shows what would change and changes nothing. Programs already
  running keep the version they started with. If `bun` is
  missing entirely, the qmd fork step's "skipped" status gets a loud
  follow-up warning (`qmd fork update DISABLED`) instead of reading as a
  routine no-op.

`--only <item>` re-runs any single step (`pull`, `marketplace`, `jira_cli`,
`config_ui`, `statechart`, `qmd_fork`, `luna_template`,
`marketplaces`, `toolchain`, `clis`, `plugins`, `plugin-refresh`,
`tools`, `drift`, `drift-check`, `env_migration`, `t3_providers`, `cgroup_watch`,
`fast_checks`, `telegram`, `afk_helper`, `agy_profiles`, `harness_links`, `tmp_reap`) without
walking the chain, for the one thing that did not land. `t3_providers` makes every launch profile a T3 Code provider
instance (`docs/internals/t3-provider-instances.md`); it also runs near the end
of a full update, and skips with one line when T3 is not installed, or when Himmel is
installed in projects only and T3 Code has none of its entries yet; `--only t3_providers` adds them then. A profile with a
working T3 session keeps its old entry and the others are written. The row then reads `waiting` and names both groups,
with the command that applies the rest now.

The Codex setup waits the same way: changed hooks need an approval, and Codex
refuses every shell command until it is given. While a Codex session works, or
when that cannot be told, the installer does not run and the `codex_setup` row
reads `waiting`. A Codex session started outside T3 is not seen, and the step
says so whenever it runs the installer. Nor is a session seen that starts after
the step has asked and before the installer is done. After the
approval, start every open Codex again and resume its thread.

The pull is held when the new version changes `.codex/hooks.json` and you have
approved Himmel's hooks in Codex: Codex uses a changed entry only after your
approval. Nothing is pulled, and the message names the way on: close Codex, run
`HIMMEL_UPDATE_CODEX_APPROVE=1 bash ~/himmel/scripts/himmel-update.sh`, then open
Codex in the checkout, run `/hooks` and approve. This is rare: a new or removed
check changes only the list beside that file and holds nothing.

`--skip <name>[,<name>]` leaves steps out of a full update or its `--check`
preview, using the `--only` names. For example, `--skip luna_template,env_migration`
leaves out the Luna template upgrade and environment migration. The
status table shows each one as `left out`. An unknown name ends with exit 2
before anything runs. `plugins` and `plugin-refresh` leave out only
their report and refresh; plugins are still installed and updated, and each row
says so. `drift-check` names the read-only pass of `--check`; in a full update
the drift repair follows `drift` only. `codex` (the Codex setup, including the
installer the drift repair runs), `luna_mcp` (the Luna search server) and
`graphify` (the removal of old graphify entries) work with `--skip` only;
`--only` does not take them. Steps without a name (among them
the plugin install and update pass) cannot be left out; the cron
runner migration runs unless an earlier chain step failed. With `pull` on the
list a full update still checks the Claude Code version, and if that check
refuses it the `pull` row says `failed`.

The nightly `/drift-fix` cadence runs this whole engine as its step 1A, so a
machine that is on all day catches up without anyone asking.

Without a release channel, plain `git pull` works too if you don't need the rest of
the chain. On a channel use the update: after it has moved the checkout onto a
release tag no branch is checked out, and a plain `git pull` stops.

### When changes take effect

- **Hooks**: immediately on the next tool call; PreToolUse/etc. re-read the
  script from disk each invocation. (This is why the hook fix needs
  only a pull, no restart.)
- **Plugins / slash commands / skills**: loaded at session start; **restart**
  any running Claude session to pick them up.

### Lean plugin set — keeping session-start context low

Every **enabled** plugin injects its agents + skills + commands into the
context at session start, whether or not you use it. Ad-hoc `/plugin` installs
(and older maximal templates) drift the enabled set upward over time, and the
plugin install step is *additive* (it enables the lean template's plugins but
never disables the extras), so a plugin himmel installed stays on after the
template stops wanting it.

The **lean floor** is the set of plugins flagged `true` in
[`docs/setup/settings-template.json`](settings-template.json). To reconcile your
`~/.claude/settings.json` back to it, for the plugins himmel installed:

```bash
# preview what would be switched (writes nothing)
bash scripts/machine-setup/reconcile-enabled-plugins.sh --dry-run
# apply
bash scripts/machine-setup/reconcile-enabled-plugins.sh
```

Apart from what you list in `settings.local.json` (below), it touches **only
plugins himmel installed**. That is what the install record
(`~/.himmel/provenance.jsonl`) says: a plugin that himmel's installer or
`himmel-update` added and that was not there before. Where such a plugin has an entry in
`enabledPlugins`, the entry is set to `true` when the template flags the plugin
`true`, and to `false` when the template says `false` or no longer names it.
A plugin counts as himmel's only when a record line written for that very
`settings.json` says so (paths are compared after links are resolved), and
Claude Code's `installed_plugins.json` gives it an install time no later than
that line (2 seconds of margin) and no more than one hour before it. Each Claude
config folder (`CLAUDE_CONFIG_DIR`) is judged by the lines written for its own
`settings.json`.

Every other plugin stays installed and as you left it, on or off, unless
`settings.local.json` lists it. When it differs from the floor, one line names
it with the reason:

- there is no record line for it (you installed it, or the install is older
  than the record);
- the record has it only for another `settings.json`, or its line names no
  settings file or one that cannot be found;
- it was there before himmel, also when himmel's installer asked for it again;
- himmel has not installed it since himmel was last uninstalled;
- it was installed again after himmel installed it (for example you removed it
  with `claude plugin uninstall` and installed it again);
- its install time is more than an hour before the record line;
- `installed_plugins.json` is missing or unreadable, or gives no readable
  install time for it at user scope;
- the record no longer matches it (for example it now comes from a different
  marketplace source).

Nothing at all is written, and the output says why, when the record is missing,
unreadable or has a broken line, or when the target is not your user
`settings.json` (the record cannot tell projects apart, so
`--scope project` changes nothing).

The record cannot show what you did after the install. A plugin himmel
installed that **you switched on by hand** is switched off again, and one you
switched off is switched on again while the floor wants it. Use
`settings.local.json`, below, to keep your choice.

Some plugins that himmel did install are left alone too:

- If your install is older than the record and you ran the installer again, the
  record says those plugins were already there. They are not switched, and the
  reason given is "it was there before himmel".
- A plugin that an older `himmel-update` installed, before the update kept the
  record, has no record line, so it is not switched.
- The record keeps the folder of a marketplace that was added from a folder,
  with links resolved. When that folder changes (a new version of an install
  from a release archive, or a checkout you moved and added again), the plugins
  of that marketplace can count as changed by you and are then left alone.
- Claude Code can give a plugin a new install time when it is installed again
  while it is already there. That is what a second installer run does with
  every plugin it lists, and what `/himmel-ops:himmel-update` does when it
  reinstalls a plugin that its update did not move to the new version.
  Such a plugin counts as installed again and is left alone. The installer
  lists the plugins the floor has on and the on-demand ones; a plugin the
  floor had already dropped at the time of that run is not installed again and
  is still switched off. A plugin that a second installer run installed again
  counts as yours from then on, also when the floor drops it later: it stays as
  you have it.

**`/himmel-doctor`** (its plugin-drift check) counts only himmel's plugins as
drift and lists the others as left alone.

**Keep a plugin you actually want:** add it to `~/.claude/settings.local.json`.
The reconciler reads this sibling file and **bakes its entries into
`settings.json`** on every run that can use the record, in both directions (a `true` keeps an off-floor
plugin like `codex@openai-codex` enabled; a `false` disables a floor plugin like
`playwright`), so your choice survives each reconcile. The override is enforced
by the reconciler itself, not by Claude Code's runtime settings precedence:

```json
{
  "enabledPlugins": {
    "codex@openai-codex": true,
    "playwright@claude-plugins-official": false,
    "luna-correlate@himmel": false
  }
}
```

(All vendored `@himmel` plugins stay `true` in the shared template so adopters
get them; disable the ones you personally don't run (like `luna-correlate`)
here, without editing the shared floor.)

**`/himmel-ops:himmel-update` is adopter-safe**: by default it only *warns* about drift.
To have it *enforce* the floor on every update (the operator's "prune stays
pruned" switch), export the opt-in and persist it in your shell profile (once
per machine) so it reaches `/himmel-ops:himmel-update` and every new shell:

```bash
# or ~/.zshrc / your profile
echo 'export HIMMEL_RECONCILE_PLUGINS=1' >> ~/.bashrc
# this shell, now
export HIMMEL_RECONCILE_PLUGINS=1
```

(The codex lane uses a different plugin model: its
leanness is governed by what `install-himmel-codex.sh` provisions, not an
`enabledPlugins` map, and himmelctl's full-set enable stays a deliberate opt-in
that `settings.local.json` protects.)

### Notes

- **On a feature branch, without a release channel?** A pull lands the updates of
  that branch's own upstream; merge or rebase the default branch into it as you
  would any upstream change. The hook files
  resolve from `$CLAUDE_PROJECT_DIR`, so the updated file is on disk as long as
  the default branch is checked out at pull time.
- **Forked `yotamleo-org/Himmel`** instead of cloning it directly? Add an `upstream`
  remote and `git pull upstream main`; a plain `git pull origin` only pulls your
  fork.
- Whether the *default* registration should switch to a github (floating) source
  so plugins auto-deliver without a pull is a deliberate trade-off (it would leave the core hooks pull-only regardless).
- **Vendored plugin served from its external marketplace?** If `--plugins-check`
  flags a plugin as "served from another marketplace", you have a
  copy of it installed from a marketplace other than himmel's. To use only the himmel copy, migrate it to the
  pinned `@himmel` source **operator-present, in a fresh session**:
  `bash scripts/machine-setup/migrate-plugin-to-himmel.sh --apply <name@market> …`
  (it mutates `settings.json` via `claude plugin`, so it is an operator step).
  Run it from a shell where the `claude` CLI is on `PATH`. The external marketplace can silently re-appear later (its
  `autoUpdate` re-adds it), so re-run the migrate whenever `--plugins-check`
  flags the shadow again.
