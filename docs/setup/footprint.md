# What changes on your machine

This page lists every file, hook and setting a starter install writes on Linux
or macOS: where each one goes, who owns it, and what `uninstall` does with it.
The rows come from
[`scripts/install/uninstall-manifest.tsv`](../../scripts/install/uninstall-manifest.tsv),
the list the uninstaller itself reads, and a test fails when that list gains a
row this page does not show.

Knowing the way back is part of deciding to try:
[Undo the install](updating.md#undo).

How to read the columns:

- **Where:** *project* is your project folder; *user* is your home folder, so
  it applies to every project on this machine.
- **Owner:** *himmel* is himmel's own code and wiring; *you* is your data or
  your own settings; *another tool* is what another program wrote.
- **Uninstall:** what `himmelctl uninstall` does with it. `--purge-state` is
  the flag that also removes your data ([detail](updating.md#undo)). Each
  cell is what a run that finishes does. When a step cannot finish, the item
  stays and the run says so: for example a bridge unit with no `systemctl` to
  disable it, a file you changed since the install, or a crontab the run
  cannot read.
- **Row:** the manifest row, so you can find it in the uninstaller's own
  preview.

Paths are the defaults. Each row of the manifest also names the setting that
moves it, for tests and non-default installs.

## Setting up a Himmel checkout

Running `scripts/setup.sh` or `scripts/setup-hooks.sh` in Himmel also installs
`.git/hooks/post-checkout` when that name is free and Git uses its default
hooks directory. On initial checkout it tries to record the creator in
`.git/worktrees/<id>/himmel-owner` locally. A worktree created without a
checkout can lack a record. An existing hook stays in place. These files belong to the development checkout
and are outside the starter uninstall manifest.

## Every starter install

| What | Path | Where | Owner | Uninstall | Row |
|---|---|---|---|---|---|
| Three git hooks: pre-commit, commit-msg and pre-push | `.git/hooks/` | project | himmel | Removed; a hook or the folder beside them that you changed since the install is moved to `<name>.himmel-edited` and named under NEEDS YOU | `git-hooks` |
| Any hook of yours the install displaced, saved as `<hook>.himmel-backup` | `.git/hooks/` | project | you | Restored to `<hook>` when that name is free, otherwise kept beside the current hook; never deleted | `git-hook-backups` |
| Lines that keep himmel's private files out of Git (project scope) | `.git/info/exclude` | project | himmel | Removed, the marked block only; your own lines stay | `git-exclude` |
| The code review settings (`himmel.codeReview`, `himmel.codeReviewJudge`, `himmel.reviewerFile`, `himmel.reviewerModel`, `himmel.reviewerFor`, `himmel.coderabbit`, `himmel.coderabbitRequired`) | `.git/config` | project | himmel, or you | Removed, whoever set them; the rest of the file stays | `review-settings` |
| himmel's hooks and the enabled plugin; this machine's status line, `env` keys, copies of the guard hooks and session-start hook; the same checks for Antigravity, and for Codex when it is there | `.claude/settings.json`; `.claude/settings.local.json` (git-ignored); `.agents/hooks.json`; `.codex/hooks.json` | project | himmel | Removed; keys himmel did not add stay | `project-settings` |
| Helper scripts copied into the project (project scope), and four skills for your agents: `lead`, `worker`, `reader` and `judge`; for Codex also the files that start the checks, and their run log | `scripts/`; `.claude/skills/`; `.agents/skills/`; `.codex/`; `.claude/logs/hook-runs.jsonl` (git-ignored) | project | himmel | Kept, except the copies the install record lists, which are removed; drop the rest with git | `adopter-scripts` |
| The Claude Code plugins of your plugin set | recorded in `.claude/settings.json`, or in `~/.claude/settings.json` at user scope | project or user | himmel | Removed, the ones the install record lists | `plugins` |
| The marketplaces those plugins come from | `~/.claude/plugins/` | user | himmel | Removed once no installed plugin needs them | `marketplaces` |
| himmel's hooks, status line and `env` keys (user scope) | `~/.claude/settings.json` | user | himmel | Removed; a status line or `HANDOVER_DIR` the install record does not list is kept, with the command to remove it by hand | `user-settings` |
| Optional working principles installed with `--with-user-rules` | `~/.claude/CLAUDE.md` | user | himmel | Stripped; the rest of the file is untouched and a copy as found is kept beside it | `user-claude-md` |
| The same optional block for Codex | `~/.codex/AGENTS.md` | user | himmel | Stripped the same way | `user-agents-md` |
| The same optional block for Gemini CLI or Antigravity | `~/.gemini/GEMINI.md` | user | himmel | Strip the recorded managed block; keep files with no install record | `user-gemini-md` |
| The guard an older Himmel copied into your own Hermes, and its hook entries there | `~/.hermes/agent-hooks/parity_guard.py` | user | himmel | Remove the guard, its hook entries and the `SOUL.md` of the `himmel_agent` profile, each only while it is exactly what Himmel wrote; the guard stays while Hermes runs or one of its configs still names it; Hermes itself, its chats, keys and profiles stay | `hermes-guard` |
| The status-line config; values you set stay, an install or update adds only missing ones | `~/.claude/claude-hud.json` | user | himmel | Removed while it is still himmel's; a file you had before is restored, one you changed later is kept | `hud-config` |
| A trust entry for the project, so Claude Code does not ask again | `~/.claude.json` | user | himmel | Removed while it is still himmel's own, with the entry itself when install created it and nothing but these Claude Code defaults remains in it (an empty `allowedTools`, `mcpContextUris`, `mcpServers`, `enabledMcpjsonServers` or `disabledMcpjsonServers`, `projectOnboardingSeenCount` at 0, either `hasClaudeMdExternalIncludes…` flag at false), so any other key or value keeps the entry; an entry you had before is kept | `workspace-trust` |
| The `himmelctl`, `himmel` and `himmel-secrets` commands on your PATH, small launchers install writes | `~/.local/bin/himmelctl`, `~/.local/bin/himmelctl.js`, `~/.local/bin/himmel`, `~/.local/bin/himmel-secrets` | user | himmel | Removed while each still carries himmel's marker; one you changed since the install is moved to `<name>.himmel-edited` and named under NEEDS YOU; a file or link of the same name that is not himmel's is left alone | `himmelctl-shims` |
| The installer's cache: your install answers, update-check stamps and launch records | `~/.claude/himmel/` | user | himmel | Removed | `himmelctl-cache` |
| The install record: every write, and a backup of each file it replaced | `~/.himmel/provenance.jsonl`, `~/.himmel/provenance-backups/` | user | you | Kept; `--purge-state` removes them | `provenance-ledger` |
| A copy of the uninstaller, so undo still works after you delete the download | `~/.himmel/uninstall/` | user | himmel | Kept; `--purge-state` removes it, last | `standalone-uninstaller` |

## Local search and Bun

None of this is there after a plain starter install: `--with-search`, `--with-qmd`
and the `luna` profile set it up. When you had no Bun, `--with-search` adds the pinned release in `~/.bun` and
a link to it at `~/.local/bin/bun`. Uninstall never touches them: remove them
yourself.

| What | Path | Where | Owner | Uninstall | Row |
|---|---|---|---|---|---|
| The qmd search tool and an index of your himmel download | `~/.himmel/qmd-fork` | user | himmel | Kept; `--purge-state` removes it only if install created it and you answer yes when asked. The index stays | `qmd-fork` |
| The `qmd` command on your PATH, a small wrapper that hands qmd its search key | `~/.local/bin/qmd` | user | himmel | Removed once the search tool it leads to is gone, while it still carries himmel's marker; kept and named while the tool stays; an install writes it again when it is missing; a `qmd` that is not himmel's is left alone | `qmd-wrapper` |
| The qmd search server's login unit, so qmd starts when you log in (Linux) | `~/.config/systemd/user/qmd-daemon.service` and its enable link | user | himmel | Kept; `--purge-state` removes it and its link while it is still himmel's; a `qmd-daemon.service` that is not himmel's is left alone | `qmd-boot-unit` |

With `--with-search` the install downloads about 3 GB in all: the qmd clone
above (~1 GB) and the search models (about 2 GB). The models live in qmd's own
cache and are listed under [Never touched](#never-touched). The install also
registers a `himmel` collection in `~/.config/qmd` and leaves the qmd search
server running on port 8181; the qmd plugin starts it again at each Claude Code
session where that plugin is enabled. A starter project enables only the
`himmel-ops` plugin. `himmelctl status` shows `qmd-binary`, `qmd-himmel-collection` and
`qmd-daemon` for the project.

When the qmd plugin's launcher in `~/.claude/plugins/cache/qmd/qmd/<version>/bin/qmd`
is broken, setup patches it in place and keeps the original beside it as
`bin/qmd.orig`. Uninstall keeps the patch: undoing it would bring the broken
launcher back.

## Only when you turn it on

A starter install leaves these off. Each appears once you set up the Telegram
bridge, schedule a job, declare a personal or medical vault in setup, or
let setup save your commit rules and other answers.

| What | Path | Where | Owner | Uninstall | Row |
|---|---|---|---|---|---|
| The Telegram bridge process | — | user | himmel | Removed: stopped, not deleted | `bridge-process` |
| The Telegram bridge's systemd user unit (Linux) | `~/.config/systemd/user/telegram-bridge.service` | user | himmel | Removed: disabled, then deleted | `bridge-unit` |
| The Telegram bridge's LaunchAgent (macOS) | `~/Library/LaunchAgents/com.himmel.telegram-bridge.plist` | user | himmel | Unloaded and removed if it matches the install record. Any previous file is restored. Unrecorded or edited files stay in place. | `bridge-launchagent` |
| Your Telegram pairing: the bot token and the access list | `~/.claude/channels/telegram/` | user | you | Kept; `--purge-state` removes it, never while the bridge is running | `telegram-channel` |
| The bridge's sessions, inbox and outbox | `~/.claude/handover/bridge/` | user | you | Kept; `--purge-state` removes it, never while the bridge is running | `telegram-bridge` |
| `HIMMEL-Resume-*` jobs that resume a session later | your cron and `at` queue | user | himmel | Removed | `scheduled-jobs` |
| The scheduled jobs you added | your crontab | user | himmel | Removed, by the exact names the install record holds | `cadence-jobs` |
| The pipeline job's runner scripts | `~/.claude/pipeline-cadence/` | user | himmel | Removed | `cadence-pipeline-dir` |
| The qmd refresh job's runner scripts | `~/.claude/qmd-cadence/` | user | himmel | Removed | `cadence-qmd-dir` |
| The graph-map job's runner scripts | `~/.claude/graphmap-cadence/` | user | himmel | Removed | `cadence-graphmap-dir` |
| The daily graph job's runner script and its log | `~/.claude/graph-choices-cadence/` | user | himmel | Removed | `cadence-graph-choices-dir` |
| The graphs the daily graph job builds for the repos you chose | `~/.local/share/himmel/graphify/choices/` | user | himmel | Removed; himmel no longer builds them, so copy them first if you want to keep them | `graph-choices-graphs` |
| The list of jobs a health check expects to see run | `~/.himmel/observability.json` | user | himmel | Removed | `observability-registry` |
| Antigravity skill copies | `~/.himmel/cache/agy-skills/` | user | himmel | Removed | `agy-skills-cache` |
| himmel's own cache files | `~/.himmel/cache/` | user | himmel | Removed; the folder stays while anything else is in it | `himmel-cache` |
| The log of hook parser timeouts | `~/.local/state/himmel/` | user | himmel | Removed; the empty message folder in it goes too, and the folder stays while anything else is in it | `hook-timeout-log` |
| The config audit's lock folder | `~/.himmel/state/config-audit/locks/` | user | himmel | Removed when empty | `config-audit-locks` |
| himmel's scratch folder | `~/himmel_tmp/` | user | himmel | Removed when empty | `himmel-tmp` |
| The hourly temp reaper's files | `~/.himmel/tmp-reap.log`, `~/.himmel/tmp-reap.log.d/run.????????.gz`, `~/.himmel/state/tmp-reap-last.json`, `~/.himmel/state/tmp-reap.go`, `~/.himmel/state/tmp-reap.passes`, `~/himmel_tmp/locks/tmp-reap-cadence.lock` | user | himmel | Removed. The archive and lock folders go only when empty. | `tmp-reap-files` |
| The source stamps the first build and update write, and the retry rows of update | `~/.himmel/state/` (`marketplace-`, `jira_cli-` and `config-ui-built-tree`; `external-refresh.tsv`, with a number for another Claude profile) | user | himmel | Removed | `update-built-stamps` |
| The fast program of the safety checks | `~/.himmel/phase/`, with the rest of a cut-off check; the rest of a cut-off download in `~/.himmel/.program.??????/` | user | himmel | Removed; a folder stays while anything else is in it | `phase-program` |
| The fast program's log files and the log of composed profiles | `~/.himmel/log/` (`answered.log`, `fallback.log`, `today.log`, `composed-profiles.jsonl`) | user | himmel | Removed; the folder stays while anything else is in it | `phase-program-logs` |
| The settings files himmel writes for agent profiles | `~/.himmel/launch-profiles/`, or the folder in `HIMMEL_PROFILE_SETTINGS_DIR` | user | himmel | Removed; a file you changed stays and is named at the end, and so is one that T3 Code or a planned job still starts an agent with | `launch-profiles` |
| Folders install made in the project, and the marker of an uncommitted install | the project, `.git/` | project | himmel | Removed, a folder only when empty; an install from before the folders were recorded keeps its empty ones | `project-leftovers` |
| The personal or medical vault you declare, so local guards keep it away from cloud backends | `~/.config/claude-glm/phi-roots` | user | himmel | Removed: only the line setup added, and the file when himmel made it and nothing else is in it; a line you wrote stays | `phi-roots` |
| Your behaviour settings, such as the commit rules setup writes when you say yes; on a luna install it is a link into the vault | `~/.himmel/himmel.conf` | user | you | Kept; `--purge-state` removes it, and a link loses only the link, never its vault target | `himmel-conf` |
| The ticket choice and commit form of one project | `.himmel/project.conf` in the project | project | you | Kept; `--purge-state` removes them when you run it in the project, and the file when nothing else is in it | `project-conf` |
| Your per-machine overrides of those settings | `~/.himmel/himmel.conf.local` | user | you | Kept; `--purge-state` removes it | `himmel-conf-local` |
| The answers setup saves, such as the vault path and VM mode, and the shared gate policy | `~/.himmel/config.json` | user | you | Kept; `--purge-state` removes it, and a gate whose policy is gone then refuses | `himmel-config-json` |
| The history of the settings you changed, with old and new values; a key or password is never in it | `~/.himmel/state/settings-history.jsonl` and its older half with `.1` | user | you | Kept; `--purge-state` removes it | `settings-history` |
| The log files of `himmel update` | `~/.himmel/logs/himmel-update-*.log` | user | himmel | Kept; `--purge-state` removes them, and the folder when nothing else is in it | `update-logs` |
| The backups taken before each config write (each holds a copy of your `.env`, except where `HOME` is not your account's home, or the backup folder is in the temp folder, and the `.env` lies outside `HOME`: a line says so, and `HIMMEL_CONFIG_AUDIT_ENV_FILE=<path>` includes it) and each time the watcher reads your config healthy (those hold the config files, never `.env`) | `~/.himmel/state/config-audit/backups/` | user | himmel | Removed; the log beside it, which holds key names only, stays | `config-audit-backups` |

If you also say yes to the `.salus` marker and the vault folder already
exists, setup creates an empty `.salus` file in it. If the folder does not
exist yet, setup still records the vault and tells you to create the marker
yourself once the folder exists. Uninstall leaves the marker there.

## Never touched

| What | Path | Where | Owner | Uninstall | Row |
|---|---|---|---|---|---|
| The himmel download, its `.env` and its worktrees | wherever you cloned it, for example `~/himmel` | user | you | Never touched: delete it yourself, after the uninstall | `himmel-clone` |
| Every `settings.json` key himmel did not add: your MCP servers, your own hooks | `~/.claude/settings.json` | user | you | Never touched | `foreign-settings` |
| `cleanupPeriodDays`, how long Claude Code keeps sessions. Install and update write 180 when it is missing, at project scope too | `~/.claude/settings.json` | user | you | Never touched, and uninstall says so: without it Claude Code deletes sessions after 30 days | `history-period` |
| Your handover notes and their registry | `~/.claude/handover/registry.json` and your handover folders | user | you | Never touched | `handover-registry` |
| Caches other tools wrote while himmel ran: npm, node-gyp, bun, Claude Code's plugin cache, qmd's models | `~/.npm/_cacache`, `~/.cache/node-gyp`, `~/.bun/install/cache`, `~/.claude/plugins/cache` | user | another tool | Never touched: clear them with each tool | `third-party-caches` |
| uv's download cache | `~/.cache/uv` | user | another tool | Never touched: clear it with `uv cache clean` | `uv-cache` |
| Tools and Pythons installed with uv, himmel's among them | `~/.local/share/uv` | user | another tool | Never touched: `uv tool list`, then `uv tool uninstall <name>` (`graphifyy` also removes `graphify` and `graphify-mcp` from `~/.local/bin`) | `uv-tools` |
| pre-commit's hook environments | `~/.cache/pre-commit` | user | another tool | Never touched: clear them with `pre-commit clean` | `pre-commit-cache` |

## Where to go next

- See the same list for your own machine, with real paths, before you change
  anything: `node ~/himmel/scripts/himmelctl/bin.js uninstall --dry-run`
  ([Undo the install](updating.md#undo)).
- Keep himmel but change what it does:
  [install profiles](profiles/README.md) and
  [settings](../configuration.md).
