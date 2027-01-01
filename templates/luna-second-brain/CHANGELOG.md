# Changelog — luna-second-brain template

Version history for the luna-second-brain vault template (published as
**luna-brain**). The version is `marketplace/.claude-plugin/marketplace.json`
`metadata.version`, read by `scripts/upgrade.sh` (the engine behind
`/luna-upgrade`). When the version here is newer than a vault's
`.vault-template.json` stamp, `/luna-upgrade` offers the changes below.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

## [0.4.181] — 2027-01-01

### Fixed
- The setup, the upgrade and the three commit checks (main branch, and the two for structural paths) find their own folder whatever folder search path (CDPATH) the shell exports. Before, the checks could refuse a commit on a branch, and the setup of a new vault could stop.

## [0.4.180] — 2026-12-31

### Removed
- `docs/retrieval-routing.md` and the graph lines of `_CLAUDE.md`: Himmel no longer uses the graphify program. Your notes, a `graphify-out/` folder and the program itself stay as they are.

## [0.4.179] — 2026-12-31

### Changed
- `docs/retrieval-routing.md` no longer tells you to schedule the vault graph: Himmel has no scheduled graph job any more.
- The comment on `graphify-out/` in `.gitignore` no longer names a scheduled graph job; the ignore rule is unchanged.

## [0.4.178] — 2026-12-30

### Removed
- `upgrade.sh` removes the eight retired Windows `.ps1` scripts (`scripts/setup.ps1`, `scripts/upgrade.ps1`, `scripts/test-upgrade.ps1`, `scripts/test-vault-git.ps1`, `scripts/test-vault-sweeper.ps1`, `scripts/vault-autosync.ps1`, `scripts/Test-SalusOverlay.ps1`, `scripts/lib/Salus-Overlay.ps1`) when git tracks the file and it is unchanged from a version the template shipped. An edited, untracked, linked or unreadable copy (also an edit git is told not to watch) is kept and named in the upgrade plan. The removals are staged, not committed.

## [0.4.177] — 2026-12-30

### Fixed
- The medical profile's check now refuses the call when it crashes, hangs or is missing (Claude Code 2.1.295 or newer), and works when the vault path has a space. An existing vault keeps its settings file: put in the entry that setup and upgrade print. Without it, a broken check lets calls through.

## [0.4.175] — 2026-12-30

### Changed
- The force-push and push-target checks find their own folder the same way whatever folder search path (CDPATH) the shell exports.
- The push-guard suite's end-to-end part keeps only the template's local hooks, so it needs no download and runs without a network, and it pushes with CDPATH exported.

## [0.4.173] — 2026-12-30

### Fixed
- Automatic sync now pushes `main` when it is ahead of its remote copy and there is nothing new to commit, so commits made by another program reach the remote.

## [0.4.171] — 2026-12-30

### Fixed
- One file the secret scan refuses no longer stops the whole autosync. `scripts/vault-autosync.sh` leaves the files the scan names unstaged (both sides of a rename git still sees as one), scans the rest again, commits and pushes it, and alerts through `LUNA_VAULT_ALERT_CMD` on every run until those files get in. A scan that cannot run, or whose report cannot be read, commits nothing. A run that leaves a file out still ends with 1.
- `.gitleaks.toml` allows a bare Himmel ticket number (`HIMMEL`, a hyphen, digits). The same number with anything added is still scanned.
- The setup and troubleshooting pages say what the autosync does with a file the secret scan refuses.

## [0.4.166] — 2026-12-29

### Removed
- New vaults ship only the empty `.obsidian/app.json` marker. App settings and the optional GitHub Sync plugin are no longer bundled.

### Changed
- Upgrades preserve existing app folders, even when the marker is missing. The old sync option has no effect.
- Automatic commits stay off when another sync tool is enabled. The message now describes the setting that triggered the check.

## [0.4.165] — 2026-12-28

### Changed
- The Antigravity notes say the user-scope hooks are opt-in: a medical vault needs `install-antigravity-backstop.sh --enable-global` or a Himmel Antigravity profile before Antigravity opens it.

## [0.4.164] — 2026-12-28

### Fixed
- If your vault has no saved template, the upgrade keeps your manual and adds only the missing Retrieval Routing section. It saves the template it compared so the next upgrade can merge changes automatically.
- If you edit the manual during a merge, the upgrade stops before replacing your edit. A failed save leaves the version stamp unchanged so you can retry.
- Fresh vault setup saves the original `_CLAUDE.md` for later upgrades only if the copy matches the template. Concurrent setup runs use separate temporary files.

## [0.4.160] — 2026-12-28

### Changed
- `.gitleaks.toml`: one comment is reworded. The rules and the allowed values are the same.

## [0.4.158] — 2026-12-24

### Changed
- The salus egress hook allows only the local `qmd` MCP server. Calls to an `obsidian-vault` MCP server are refused like any other MCP call.

### Removed
- The salus posture text, the `medic` skill and `docs/vault-troubleshooting.md` no longer mention the `obsidian-vault` MCP.

## [0.4.157] — 2026-12-16

### Added
- `upgrade.sh --take <rel>` writes the template's copy over one file, and `--take-template` (alias `--take-all`) over every withheld one. A still-valid `--keep` and your own root `CLAUDE.md` stay unless named with `--take`. A plan row where `--take-all` overwrites a local edit says so.
- Local overrides: `CLAUDE.local.md` and `*.local` / `*.local.*` files under `scripts/` are never written by an upgrade and are gitignored.

### Fixed
- Deleting a kept file and re-running the upgrade now installs the template's copy and clears the keep.

## [0.4.147] — 2026-12-10

### Removed
- The bundled Obsidian desktop plugins (Calendar, Dataview, Banners, Local REST API, qmd-as-md) and `.obsidian/community-plugins.json` are gone, as are the setup and README steps that installed the obsidian-skills and obsidian-second-brain packs. The vault stays plain Markdown. The opt-in GitHub Sync plugin and the Markdown clipping templates are unchanged.

## [0.4.143] — 2026-12-09

### Fixed
- The README no longer says conventional commits are enforced or that the ticket prefix is validated: no hook checks either, as `docs/contributing.md` already said. It now lists what the hooks do refuse: a commit on `main`, a direct push to `main` and a force-push to a protected ref.
- `docs/note-templates.md` no longer refers to a "contradiction pass", which does not exist in the template.

## [0.4.142] — 2026-12-09

### Fixed
- A forced push to `main` and a direct push to `main` are now refused in a vault set up with `setup.sh`. The two pre-push guards read git's push lines from stdin, but pre-commit gives pre-push hooks none and passes the pushed ref in `PRE_COMMIT_*` environment variables, so both guards reported Passed on every push. They now read those variables too, and refuse when pre-commit reports a push without naming the ref, or when the remote's tip of `main` cannot be read.

## [0.4.140] — 2026-12-08

### Changed
- Script header comments in the template are trimmed to a short purpose line; behaviour is unchanged.

## [0.4.139] — 2026-12-06

### Fixed
- The vault now ignores any directory named `station-copy/`, so a bulk raw copy of station state left under a handover bucket no longer stalls the auto-commit on secret-scan false positives. Curated notes beside it (`RESULT.md`, `README.md`, `DISPOSITIONS.md`) stay tracked.

## [0.4.137] — 2026-12-01

### Fixed
- An invalid `HANDOVER_DIR` now reports that the setting is not a directory without printing its value.

## [0.4.136] — 2026-12-01

### Fixed
- A push that fails on two autosync runs in a row now alerts through `LUNA_VAULT_ALERT_CMD`, once per episode, saying to pull the remote branch and then push. Until that branch pushes, a run with nothing new to commit still retries it.

## [0.4.132] — 2026-12-01

### Fixed
- On `main`, the autosync leaves the paths `pr-lane-isolation` refuses unstaged, names them in its log and commits the rest, so one of them no longer holds back every note. A note moved into or out of those paths is held on both sides, so its deletion is never committed alone.
- The autosync stages nothing while a merge or cherry-pick is in progress.
- `setup.sh` commits `.obsidian/` (plugin `data.json` aside) in the scaffold, so a fresh vault can autosync, and the recovery it prints after a failed scaffold commit now passes the hooks.
- An upgrade no longer overwrites a root `CLAUDE.md` you wrote yourself: one with no template record and without the old scaffold's installer command is withheld, to be moved into `_CLAUDE.md` or kept with `--keep CLAUDE.md`.

## [0.4.130] — 2026-12-01

### Fixed
- A vault's root `CLAUDE.md` is now a short pointer the template owns, so `/luna-upgrade` replaces a stale one that told agents to run the stock pre-commit installer. That installer's stash rolls back other sessions' unsaved work; the pointer names `scripts/hooks/install-nostash-hooks.sh` instead.
- The clip pipeline (`/triage-clips`, `/archive-clips`, `/synthesize-clips`) no longer rewrites the whole of `hot.md` each run. It replaces only `## Pipeline Digest`, through the new `scripts/hot-digest.sh`; `## Active Context` and every other section stay byte-identical. `_CLAUDE.md` states the split. A `hot.md` that has no digest section gets one appended.
- `.pre-commit-config.yaml` runs a `pr-lane-isolation` hook (`scripts/hooks/check-pr-lane-isolation.sh`). A commit on `main` that touches `_Templates/`, `_CLAUDE.md`, `CLAUDE.md`, `docs/`, `.gitignore` or `.obsidian/` config is refused even when `.single-writer` is present; vault content commits are unaffected. After an upgrade, commit the changed PR-lane files on a branch, not on `main`, or the next autosync commit is refused.

## [0.4.124] — 2026-11-28

### Changed
- `docs/vault-troubleshooting.md` says how to upgrade a vault when the `obsidian-triage` plugin is off: find out why `/luna-upgrade` is missing, then run `scripts/upgrade.sh` with `--dry-run` and `--yes` by hand. The text used to sit in a himmel project command that is gone.

## [0.4.122] — 2026-11-28

### Changed
- The salus egress hook and posture text stop calling Claude the only processor. A new floors addendum (`_CLAUDE.salus-floors.md`, appended once) says which egress floor loads for which harness: the vault hook for Claude sessions, himmel's `block-agy-salus-egress.sh` for Antigravity sessions through the user-scope backstop, none for any other harness. The hook's refusals, patterns and exit codes are unchanged.

## [0.4.121] — 2026-11-28

### Changed
- `_CLAUDE.md` names only commands that a himmel plugin provides: `/obsidian-init`, `/obsidian-reconcile` and `/obsidian-challenge` are gone. It is under 200 lines; the graphify details, the note-template catalogue with the decision contract, and the pre-commit rollback recovery moved to `docs/retrieval-routing.md`, `docs/note-templates.md` and `docs/vault-troubleshooting.md`. It states that a branch is enough and a separate worktree is not required, and the `worktree-isolation` hook message says the same.
- `AGENTS.md` agrees with `_CLAUDE.md` that no vault MCP is loaded, and gives the search wrapper as `$HIMMEL_DIR/scripts/lib/qmd-bounded.sh`.

## [0.4.119] — 2026-11-26

### Changed
- `scripts/vault-autosync.sh`'s stall alert names the reason a commit was refused beside the hook and file: the shellcheck code, else the gitleaks rule id, else pre-commit's exit code. It never carries a source line or a match.

## [0.4.118] — 2026-11-26

### Changed
- `AGENTS.md` now ships to new vaults (`setup.sh`) and upgraded vaults (`/luna-upgrade`), so Antigravity (Gemini) sessions load the vault rules. It keeps the `_CLAUDE.md` pointer and adds an Antigravity addendum: native file tools plus `scripts/lib/qmd-bounded.sh`, no `obsidian-vault` MCP.
- The salus posture block names Antigravity (`agy`) as a trusted interactive processor beside Claude and Codex (operator decision 1259); API-key Gemini and untrusted clouds stay denied. The overlay installs no repo-local `.agents/hooks.json`. A salus vault that already carries the older posture block gets the update appended once; its other content is untouched.

## [0.4.115] — 2026-11-23

### Changed
- `.gitleaks.toml` allows the quoted fixture file name `-fixture-epoch1.md`, which a session note produced and the vault sync read as `key =` plus a value. One exact literal beside the existing stem row; no pattern opened.

## [0.4.114] — 2026-11-20

### Changed
- `.gitleaks.toml` allows the digits-only decision id `decision-<n>` that the `key` field of an `owed.jsonl` close row carries. The entry was already in some vaults as a local edit, which `/luna-upgrade` withheld on every template change; the template now carries it, so those vaults match.

## [0.4.113] — 2026-11-20

### Changed
- The upgrade test script drops a section-banner comment above its T73 rows; no executable line changed.

## [0.4.112] — 2026-11-20

### Added
- `/luna-upgrade` now installs the feed list `.feed-clip-feeds` into a vault that
  lacks it, once, and never overwrites a copy that exists, whatever the template
  says. This replaces the 0.4.111 note that an existing vault had to copy it by hand.
- A feed line can end in `skip=<word>,<word>`: an entry whose title holds one of
  the words (`alpha`, `nightly`, `rc`, `mobile`) is not clipped. The starter list
  uses it for the Codex and T3 Code feeds.

## [0.4.111] — 2026-11-20

### Added
- A starter feed list, `.feed-clip-feeds`, for the clip pipeline's feed tool
  (`obsidian-triage` `tools/feed-clip.mjs`): the release feeds of Claude Code,
  the Claude Agent SDK, Codex, T3 Code and the MCP specification, and the
  OpenAI engineering blog. A vault made from the template has it; an existing
  vault copies it to its root once, because `/luna-upgrade` does not add new
  top-level files.

## [0.4.110] — 2026-11-18

### Changed
- The upgrade script and its test drop their last code-comment ceiling notes
  and ticket numbers; no behaviour changes.

## [0.4.109] — 2026-11-18

### Fixed
- The vault's gitleaks config no longer stalls the auto-commit on two quoted
  test-fixture strings, allowlisted as exact literals; no open shape is
  allowlisted, so a secret in a similar shape is still caught.

## [0.4.107] — 2026-11-14

### Changed
- The scripts, test rows and docs state each reason in plain words instead of
  pointing at a ticket number; no behaviour changes.

## [0.4.106] — 2026-11-10

### Changed
- The marketplace description says in plain words why the Obsidian skill pack
  installs from its own upstream marketplace: its author publishes no release
  tags, and a plugin pinned to a bare commit cannot be installed.

## [0.4.105] — 2026-11-10

### Fixed
- `_CLAUDE.md` Retrieval Routing says the vault's graph is off by default
  (decision 449), so sessions use qmd only unless the graph's cadence is armed
  and the graph reads fresh. When it is on, the manual points the CLI and the
  MCP tools at the graph outside the vault. It sent sessions to
  `<vault-root>/graphify-out/`, which no longer updates, so a vault that kept
  that folder read a stale graph with no warning.
- To move an old folder out of the vault, use himmel's
  `scripts/luna/luna-index-hygiene.sh --vault <vault-root> --qmd-config
  ~/.config/qmd/index.yml --offload-root <dir>`. Run it without `--apply`
  first: that is a dry run that prints what it would change. With `--apply` it
  edits `~/.config/qmd/index.yml` (adds the generated-output and archive
  ignore entries and a `luna-archive` collection), writes
  `<vault-root>/.graphifyignore`, and moves `graphify-out/` under
  `<dir>/graphify-snapshots/`.

## [0.4.103] — 2026-11-03

### Changed
- `scripts/vault-autosync.sh` reads exit 77 from the stall alert sink as a send
  refused from a test: it logs that nothing was sent, leaves the stall episode
  un-alerted and retries on the next run.

## [0.4.102] — 2026-11-01

### Changed
- `.gitignore` hides browser-profile tool state (Chrome `Default/Preferences`,
  `Local State`, cache dirs, `Default/**/*-journal`); ordinary notes and folders
  such as `dev-journal/` are not matched.
- `scripts/vault-autosync.sh` records the failing hook and file of a refused
  commit. When every refused file is new tool state it moves that state to
  `~/.himmel/state/vault-quarantine/<utc-stamp>/` and retries the commit once;
  any other refusal stays a stall.

## [0.4.97] — 2026-11-01

### Changed
- `_CLAUDE.md` "Access paths in use" no longer says obsidian-second-brain can
  be enabled on demand: the plugin is no longer part of himmel.

## [0.4.96] — 2026-10-31

### Changed
- `_CLAUDE.md` "pre-commit trap" names every place pre-commit keeps a stashed
  patch: `$PRE_COMMIT_HOME`, then `$XDG_CACHE_HOME/pre-commit/`, then
  `~/.cache/pre-commit/`, and says a variable counts only when non-empty. It
  named only the last.

## [0.4.94] — 2026-10-30

### Changed
- `README.md` and `docs/setup/new-machine.md` drop the Windows (Git Bash)
  setup instructions. Windows is not supported.
- `scripts/upgrade.sh` drops the `py` launcher fallback; interpreter resolution
  tries `python3`, then `python`.

## [0.4.93] — 2026-10-29

### Added
- `docs/vault-troubleshooting.md`: diagnosing a vault commit STALL, gitleaks
  findings on token shapes, a parallel session's staged secret,
  upgrade-withheld edits to template-owned files, clip audits that miss
  `Clippings/_evidence/`, and how `simple_search` matches query words.
- `_CLAUDE.md` "pre-commit trap": why the vault uses stash-free hooks and
  never `pre-commit install`, with a pointer to the troubleshooting page.

## [0.4.91] — 2026-10-28

### Changed
- The template's setup docs, hooks config and helper scripts drop their stale
  PowerShell-twin and `.ps1` references. Windows (Git Bash) setup remains documented.

## [0.4.90] — 2026-10-28

### Changed
- `scripts/test-vault-git.sh` skips loudly, with its reason, when `gitleaks` is not
  on PATH (the generated pre-commit hook fails closed without it).

## [0.4.89] — 2026-10-23

### Changed
- `_CLAUDE.md` "Tooling and provenance": the session-capture bullet now
  states that the hook can write to another vault when the target key is
  rejected, and that the minimum session length is configurable.

## [0.4.88] — 2026-10-23

### Changed
- `_CLAUDE.md` gains a "Tooling and provenance" section: the access paths a
  default session actually has (grep, qmd, graphify CLI), the SessionEnd wiki
  hook with its opt-out, and where the vault structure came from.

## [0.4.87] — 2026-10-22

### Fixed
- `scripts/upgrade.sh` re-runs `scripts/hooks/install-nostash-hooks.sh` after
  writing the template files (`.git/hooks` is not versioned, so the installed
  wrapper is otherwise left as it was, without the scan). A failing installer
  fails the upgrade and leaves the version stamp behind, so a re-run retries.
- Upgrading an existing vault: the old hook ran a `pre-commit`-managed gitleaks,
  so the vault may have none on PATH. Install gitleaks and confirm
  `command -v gitleaks` succeeds before upgrading; the upgrade drops the
  `gitleaks/gitleaks` repo block with the rest of `.pre-commit-config.yaml` and
  installs the new hook (never run `pre-commit install`). Without gitleaks the
  new hook refuses every commit.

## [0.4.86] — 2026-10-22

### Fixed
- Vault commits no longer stall behind the secret scan. gitleaks is not a
  `pre-commit` framework hook any more: pre-commit fails a hook during which a
  tracked file changes ("files were modified by this hook"), and a scan of a
  large staged set takes seconds, so a concurrent writer (a session appending
  to a tracked handover doc) tripped it on every attempt. The generated
  `pre-commit` hook now runs `gitleaks git --pre-commit --staged` itself, after
  the pre-commit run, and refuses the commit (fail closed) when gitleaks cannot
  be found. `scripts/hooks/install-nostash-hooks.sh` bakes the gitleaks path
  like it does for `pre-commit` and warns when it is missing.

## [0.4.81] — 2026-10-17

### Fixed
- `scripts/hooks/install-nostash-hooks.sh`: a foreign pre-existing `pre-commit`
  or `commit-msg` hook is still backed up to `.bak-preinstall` and now also
  chained, so it keeps running (and can fail the commit) like stock
  `pre-commit install` does with a legacy hook. The generated hooks fall back
  to `pre-commit` on PATH, then `python -m pre_commit`, when the path baked in
  at install time has gone stale (Python or pipx moved). A re-install is
  byte-identical.

## [0.4.77] — 2026-10-16

### Changed
- The salus profile README and PHI-marker overlay comment name only the
  launchers that still exist (`claude-glm`, `claude-codex`).

## [0.4.76] — 2026-10-16

### Fixed
- `.gitleaks.toml`: allowlist an anchored 64-hex sha256 digest (plus one optional
  trailing punctuation char), the same class and anchoring as the 40-hex commit
  SHA. Pinned release digests in handoffs and briefs no longer trip
  generic-api-key and stall the autosync commit. A longer or mixed-case token is
  still caught.

## [0.4.73] — 2026-10-15

### Fixed
- `/luna-upgrade` treats each `.obsidian/plugins/<id>/` directory as one release
  unit. When a plugin is partly installed (some of `main.js`, `manifest.json`,
  `styles.css` present, others missing), the missing file is no longer seeded
  from the bundle, which could pair an older file with newer siblings. The
  upgrade prints a REPORT row for each skipped file instead.

## [0.4.72] — 2026-10-15

### Changed
- Script, config and docstring comments now state present-tense rationale only;
  ticket and review-round history removed. No behaviour change.

## [0.4.71] — 2026-10-11

### Changed
- `.pre-commit-config.yaml`: `pre-commit-hooks` v5.0.0 to v6.0.0 and
  `shellcheck-py` v0.10.0.1 to v0.11.0.1, matching the himmel repo's own pins.

## [0.4.70] — 2026-10-07

### Added
- `scripts/upgrade.sh --plan-paths`: after the plan, prints one
  `PLAN-PATH<TAB><action><TAB><path>` row per entry, annotation-free, so a
  caller reads paths without parsing the human text. Default
  output is unchanged.

## [0.4.69] — 2026-10-05

### Changed
- `.pre-commit-config.yaml`: the shellcheck exclude now covers all of
  `handovers/` instead of a growing list of subdirectories. Every `.sh` there is
  a session artefact, and one lint finding on it stalled every vault commit.

## [0.4.68] — 2026-10-05

### Fixed
- `scripts/upgrade.sh`: the vault-deletion resolver now asks `git merge-file`
  for 31-character markers and requires a complete open/base/separator/close
  sequence per hunk. Manual text such as a setext `=======` underline or a
  documented conflict example is no longer mistaken for a marker, so vault text
  is not dropped as a deletion; a malformed hunk falls back to the
  `.template-merge` sidecar.

## [0.4.67] — 2026-10-04

### Changed
- `scripts/upgrade.sh`: a `_CLAUDE.md` section the vault deliberately deleted
  stays deleted. The upgrade resolves the deletion once (reporting any template
  change it drops) and advances the base, so the next upgrade is clean instead
  of re-conflicting. A hunk where the vault kept text still goes to the
  `.template-merge` sidecar.
- `_CLAUDE.md`: "Repo conventions" now says single-writer vaults skip the
  PR/worktree bullets.

## [0.4.66] — 2026-10-04

### Removed
- `.pre-commit-config.yaml`: the `conventional-commit-msg` hook and its script
  `scripts/hooks/check-commit-msg.sh`. The hook ran with `pass_filenames: false`,
  so it never saw a commit message and validated nothing; turning it on would
  reject the vault's own automated commits (obsidian-git, pipeline subjects).
  The conventional format stays a convention. `/luna-upgrade` overwrites the
  config; an already-installed vault keeps an unreferenced
  `scripts/hooks/check-commit-msg.sh` that can be deleted by hand. The
  `commit-msg` git shim stays and is harmless with no commit-msg-stage hook.

## [0.4.64] — 2026-10-02

### Fixed
- `.gitleaks.toml`: allowlist an anchored 40-hex commit SHA and the exact
  literal `runClaudexSharedDispatch`, both false positives that stalled the
  autosync commit.
- `.pre-commit-config.yaml`: `check-json` skips `handovers/**/verdicts/`, and
  the `shellcheck` exclude covers `specs/plan/<KEY>/tools/`, so a fresh vault no
  longer stalls on judge evidence or plan tooling.

## [0.4.63] — 2026-09-29

### Fixed
- `scripts/test-upgrade.sh`: the upgrade suite now runs on macOS (BSD `wc`
  padding, and a `mktemp -t` probe that skips where it cannot fail). No
  change to any vault-facing file.

## [0.4.62] — 2026-09-29

### Added
- `scripts/vault-autosync.sh`: alerts once per stall episode when a
  pre-commit hook keeps refusing the pending changes. Once the refusals
  outlast `LUNA_VAULT_STALL_THRESHOLD_MIN` (default 30) it calls the
  executable named by `LUNA_VAULT_ALERT_CMD` with one argument, a message
  naming the failing hook and file. A successful commit or a clean tree ends
  the episode; a sink that exits non-zero is retried on the next run; with no
  sink set the stall is only logged to stderr. See
  `docs/setup/new-machine.md` section 5. (`vault-autosync.ps1` is not
  covered yet.)

### Fixed
- `.pre-commit-config.yaml`'s shellcheck hook now also excludes
  `handovers/**/logs/`: one failing scratch script there refused every vault
  commit until someone noticed.

## [0.4.61] — 2026-09-29

### Changed
- `.pre-commit-config.yaml`: the gitleaks hook moves from v8.21.2 to v8.30.1
  (latest stable).

## [0.4.60] — 2026-09-26

### Fixed
- `.pre-commit-config.yaml`'s shellcheck hook now excludes
  `handovers/**/verdicts/` the same way it already excludes
  `handovers/**/specs/(console-kit-*|reports/*-artifacts)/`: a judge's probe
  and case scripts under a verdict directory are evidence, not shipped code,
  and a script with no shebang there could otherwise stall every vault
  commit.

## [0.4.59] — 2026-09-26

### Fixed
- `setup.sh` / `setup.ps1` step [2/6]: an unresolved `USER_SLUG` (no env var,
  no git identity) no longer aborts the install. It now continues with an
  advisory WARN naming the remedy, and the final install summary names the
  step as still manual — no later step reads `USER_SLUG`, so there was
  nothing for the hard failure to protect.

## [0.4.58] — 2026-09-25

### Fixed
- `install-nostash-hooks.sh`: refuses to install when `core.hooksPath` is set
  (matching stock `pre-commit install`'s "Cowardly refusing…"), instead of
  silently writing hooks into that path — which, when it's a global path,
  could disable another repo's hook and break every future commit there.
  `backup_foreign_hook` and the hooks directory are now both derived from
  `git rev-parse --git-common-dir`, never from `--git-path hooks` (which
  follows `core.hooksPath`).
- `install-nostash-hooks.sh`: the generated `pre-commit` hook's `mapfile -d
  ''` needs bash ≥4.4 and fails outright on stock macOS bash 3.2 (`mapfile:
  command not found`); replaced with a portable `while IFS= read -r -d ''`
  loop.
- `install-nostash-hooks.sh`: `pre-commit` (or `python`/`python3 -m
  pre_commit`) is now resolved and verified once, at install time, and baked
  into the generated hooks — the way pre-commit's own hook bakes
  `INSTALL_PYTHON` — instead of re-resolving from PATH on every commit, which
  broke commits made with a minimal PATH (GUI/Obsidian-Git commits) and could
  pick the Microsoft Store's `python3` stub on Windows.
- `install-nostash-hooks.sh`: derives its target repo from its own script
  location, not the caller's working directory, so running it with a cwd
  inside a different repo can no longer install hooks there.
- `.vault-template.json` and `marketplace.json` are back in lockstep at
  `0.4.58` (0.4.57 only bumped one of the two).

### Changed
- An already-scaffolded vault does not get the no-stash hooks automatically
  from `/luna-upgrade` — it delivers the updated `install-nostash-hooks.sh`
  but does not run it. After upgrading, run
  `bash scripts/hooks/install-nostash-hooks.sh` once to install them.

## [0.4.57] — 2026-09-25

### Fixed
- `install-nostash-hooks.sh`: the 0.4.56 commit-msg fix dropped `--files`
  entirely, which reintroduced pre-commit's own full-repo stash on every
  commit (`stash = not args.all_files and not args.files`) -- exactly the
  bug this wrapper exists to prevent. Now passes `--all-files` instead,
  which still avoids the stash without gating on the staged-file list. The
  generated `pre-commit`/`commit-msg` runtime hooks also now resolve
  `pre-commit` vs `python3`/`python -m pre_commit` at hook-run time, not
  just the install-hooks warm-up step.

## [0.4.56] — 2026-09-25

### Fixed
- `install-nostash-hooks.sh`: the commit-msg wrapper no longer skips message
  validation on a deletion-only commit (its `--diff-filter=ACMR` staged-file
  list is empty then); `hooks_dir` is resolved to an absolute path before use
  (`git rev-parse --git-path hooks` can return one relative to the script's
  cwd); and the `pre-commit install-hooks` warm-up now falls back to
  `python3 -m pre_commit` / `python -m pre_commit` when bare `pre-commit`
  isn't on PATH, matching `setup.ps1`'s own pre-push install.

## [0.4.55] — 2026-09-25

### Fixed
- `setup.sh` and `setup.ps1` ran `pre-commit install`, whose generated
  `pre-commit`/`commit-msg` hooks stash unstaged changes before running and
  reapply them after. With Obsidian live, its autosave rewriting tracked
  `.obsidian/plugins/*/data.json` mid-hook can make that stash reapply fail
  and silently revert OTHER unstaged files on disk. A freshly scaffolded
  vault now installs `scripts/hooks/install-nostash-hooks.sh`'s stash-free
  wrappers for `pre-commit`/`commit-msg` instead (`pre-push` is unaffected —
  its two hooks are no-ops on a `.single-writer` vault).

## [0.4.52] — 2026-09-22

### Fixed
- `test-upgrade.sh`'s T69 regression row only checked for a `timeout`
  binary before bounding its run; on macOS with Homebrew coreutils the GNU
  binary is `gtimeout`, so the row SKIPped there even when a bound was
  available. It now resolves `timeout` or `gtimeout` inline, SKIPping only
  when neither is on PATH.

## [0.4.51] — 2026-09-22

### Added
- `test-upgrade.sh` regression rows for the two bugs the earlier ticket's codex
  rounds 1-2 caught and fixed: a trailing `--keep` with no value hanging the
  arg parser instead of erroring (T69), and `content_equiv()` misreading a
  genuine standalone trailing `\r` as an EOL-only difference (T70).

## [0.4.50] — 2026-09-22

### Fixed
- `content_equiv()`'s EOL-equivalence check normalized CRLF pairs on the
  already-trailing-newline-stripped copy, which left a genuine trailing CRLF's
  lone `\r` unmatched and required an extra unconditional strip that then also
  swallowed a file's real, standalone trailing `\r` as a false match.
  Normalizing now runs on the raw content before that strip, so a genuine
  trailing bare `\r` is never touched.

## [0.4.49] — 2026-09-22

### Fixed
- `upgrade.sh`: a trailing `--keep` with no value no longer hangs the arg
  parser (`shift 2` failed without consuming the flag, so the loop re-matched
  `--keep` forever); now a usage error like an unknown argument.
- `content_equiv()`'s EOL-equivalence check now normalizes CRLF pairs only,
  instead of stripping every `\r` — a genuine difference carried by a bare
  `\r` no longer misreads as identical.

## [0.4.48] — 2026-09-22

### Added
- `upgrade.sh` now accepts `--keep <rel>` (repeatable): explicitly accept the
  vault's content for a local-edit-withheld file. The stamp records the
  sha256 of the template content the decision was made against (a separate
  map from the ordinary content snapshot), so a later run that finds the
  template unchanged for that file does not re-prompt, but a later run where
  the template changes it again does — renew with `--keep`, or take the
  update.

### Fixed
- `content_equiv()` (the identical-content check `process()` uses before
  deciding a file needs an upgrade at all) now treats a CRLF-vs-LF-only
  difference as identical, for any template-owned file — an editor resave or
  a Windows checkout no longer reads as a local edit.
- Upstreamed the pre-commit shellcheck exclude for
  `reports/*-artifacts/` into the template's own `.pre-commit-config.yaml`
  (previously only present in the live vault's copy).

## [0.4.47] — 2026-09-19

### Fixed
- `upgrade.sh` no longer withholds `.gitleaks.toml` / `.gitignore` as a local
  edit when the vault's copy differs from the template's only in comments,
  ordering or spacing (a vault owner who hand-landed the same fix the template
  later ships). Such a file is reported as converged and the template copy is
  written, so the run no longer ends at NEEDS-RECONCILE (rc 3). The comparison
  is fail-closed: `.gitleaks.toml` is parsed with python `tomllib` (3.11+) and
  every key compared, order-insensitively — an extra or dropped allowlist
  regex/path/stopword, a changed rule, a parse error or a missing `tomllib`
  keeps it withheld; `.gitignore` is compared as a pattern multiset and stays
  withheld when either side has a `!` negation (order is then semantic), a
  leading-space pattern or an escaped trailing space. The converged write
  replaces the vault's comments/ordering with the template copy.

## [0.4.46] — 2026-09-19

### Fixed
- `upgrade.sh` no longer reads a formatting-only rewrite as a local edit on a
  vault that a previous upgrade already snapshotted. The stamp's snapshot is a
  hash and could not tell a newline/re-indent rewrite (Obsidian) from a real
  edit once the template had also changed the file; on a snapshot mismatch the
  vault's git baseline now answers, but only a verified one — the content at
  the stamp commit must hash to the snapshot, so a local edit committed in the
  stamp commit itself is still withheld. A vault with no git baseline stays
  fail-closed.

## [0.4.45] — 2026-09-19

### Fixed
- `upgrade.sh` plan output: the `REPORT` row lost one space of its label
  padding in 0.4.43 and no longer lined up with the other action rows.

## [0.4.44] — 2026-09-19

### Changed
- `upgrade.sh` now exits `3` (stdout line `upgrade: NEEDS-RECONCILE — …`) when
  the only reason it did not stamp the version is withheld local edits — every
  other file was applied and there was no write failure. Previously that run
  exited `1`, indistinguishable from a real partial upgrade. A run that also
  has a write/snapshot failure or a `_CLAUDE.md` conflict still exits `1`. The
  stamp is still not written, so `--check` keeps reporting the update as
  available until the edits are reconciled.

## [0.4.43] — 2026-09-19

### Fixed
- `upgrade.sh` read a template-owned file as a local edit — refusing the
  version stamp for good — whenever it differed from the template only by
  formatting. Obsidian rewrites its own `.obsidian/*.json` on every settings
  touch, dropping the final newline and re-indenting, so `app.json`,
  `appearance.json` and `core-plugins.json` tripped this on every upgrade
  after the first Obsidian launch. The template-vs-vault comparison (and the
  vault-git baseline comparison) now ignores one trailing newline and, when
  `jq` is available, compares `.json` files as normalised JSON; without `jq`
  it falls back to the newline rule and says so. A real difference is still
  withheld.

## [0.4.35] — 2026-09-16

### Fixed
- `--with-github-sync` copied the plugin's `main.js`/`manifest.json`/
  `data.json`/`styles.css` but never its vendored `LICENSE`. Every other
  bundled plugin's LICENSE reaches a vault via the initial template
  checkout; github-sync has no such path any more since it moved out of
  the git-tracked `.obsidian/` tree, so `upgrade.sh`'s copy loop is now its
  only distribution mechanism and needed to carry the notice itself.
- The top-of-file `--with-github-sync` doc comment repeated the same stale
  "gets asset updates" claim already corrected in the `--help` text.

## [0.4.34] — 2026-09-16

### Fixed
- `--with-github-sync` eligibility checked only whether `github-sync` was
  installed (`manifest.json` present), not whether it was still enabled; a
  vault where the operator had disabled the plugin (removed it from
  `community-plugins.json`, files left in place) got it silently re-enabled
  on the next no-flag upgrade. Eligibility now requires present AND enabled.
- The `--with-github-sync` help text claimed an already-installed plugin
  "gets asset updates" on upgrade; corrected to describe the actual
  skip-if-present write rule.

## [0.4.33] — 2026-09-16

### Fixed
- The `github-sync` `community-plugins.json` merge used a bare `mktemp` for
  its temp file (BSD/macOS portability gap); it now uses a template.

## [0.4.32] — 2026-09-16

### Fixed
- `PLUGINS-SETUP.md` and this changelog's 0.4.31 entry claimed an
  already-installed `github-sync` plugin "gets asset updates" on every
  upgrade; `upgrade.sh`'s skip-if-present rule never overwrites an installed
  plugin's `data.json`/`main.js` — only files missing from the install get
  written.

## [0.4.31] — 2026-09-16

### Changed
- **The bundled `github-sync` Obsidian plugin is now opt-in, not a template
  default.** It committed the vault from inside Obsidian on its
  own ~10-minute tick, which raced `scripts/vault-autosync.ps1`/`.sh` (the
  sweeper) committing the same working tree — the sweeper's own sanity gate
  refused to run at all (`AlarmClass: plugin-resurrected`) whenever it found
  `github-sync` enabled, so a fresh vault built from this template could
  never actually use the sweeper it ships. The plugin is now vendored under
  `optional/plugins/github-sync/` instead of `.obsidian/plugins/github-sync/`
  and dropped from `.obsidian/community-plugins.json`; the sweeper is the
  template's default sync path. `scripts/upgrade.sh` gained
  `--with-github-sync` (env twin `LUNA_WITH_GITHUB_SYNC=1`) to opt a vault
  in. A vault that already has the plugin installed keeps it on every
  upgrade with no flag needed; the upgrader never uninstalls it. See
  `.obsidian/PLUGINS-SETUP.md` for the two-mechanism tradeoff.

## [0.4.29] — 2026-09-12

### Fixed
- The upgrade suite's structural bash-3.2 heredoc checker now honours a
  `<<-` opener's tab-indented terminator instead of silently skipping it (follow-up).

## [0.4.28] — 2026-09-12

### Fixed
- `upgrade.sh` now parses under macOS bash 3.2 (GitHub #627).

## [0.4.27] — 2026-09-10

### Fixed
- **The snapshot now fails closed on load, and on a failed digest
  capture, too.** Two gaps left from that ticket's round-3 CR
  findings: (1) the stamp's `files` map reader treated a JSON/read error, a
  non-dict top level, and a `files` value that wasn't a dict all the same as
  the one legitimate empty case — a legacy stamp with no `files` key at all —
  silently reverting every file to the poisonable git fallback. It now
  withholds instead, the same way a failing `git log` already does. (2)
  `record_snapshot` checked the digest only against the literal `MISSING`; a
  failing `sha256sum` still leaves an empty string, which was appended
  successfully and then dropped without warning by the stamp writer,
  producing an incomplete map under a clean exit code. It now validates the
  digest and counts the failure, so the partial-upgrade guard refuses the
  stamp. The loader also tests `files` key *presence* before reading its
  value, so an explicit `"files": null` is rejected as unusable rather than
  conflated with the legitimate "no `files` key at all" legacy case.

## [0.4.25] — 2026-09-10

### Fixed
- **The local-edit baseline is a per-file content snapshot in the stamp; the
  vault's git history is now only the fallback.**
  `.vault-template.json` gained a `files: {"<rel>": "sha256:<hex>"}` map,
  written at the end of every successful upgrade, recording what the template
  put in each "overwrite"-class file. `scripts/upgrade.sh` compares against
  that map first. The git baseline it replaces was poisonable: a vault-local
  edit committed in the SAME commit that advances the stamp — what a batching
  autosync does — became the baseline itself, so the next upgrade saw no
  divergence and silently overwrote the edit. Vaults stamped before this
  version have no map and keep the git behaviour until their next upgrade
  writes one.
- **A failing `git log` no longer fails open.** An operational
  failure resolving the stamp commit (shallow clone, corrupt index, permission
  error) used to be indistinguishable from "no stamp commit", which meant no
  baseline, which meant the earlier silent overwrite. It now withholds
  the write and says so, matching the `cat-file`/`show` steps. The HEAD gate
  in front of it reads the exact return code: `rev-parse --verify -q HEAD`
  exits 1 for "HEAD names no commit" (a legitimately absent baseline — the
  first upgrade of a freshly `git init`-ed vault proceeds as before) and
  otherwise for an operational refs failure, which withholds like any other.
- **Snapshot persistence fails closed at every step.** The stamp
  is rewritten wholesale, so any run that proceeds without a complete snapshot
  strips the `files` map a vault already has and silently demotes it to the
  poisonable git baseline. A scratch file that cannot be CREATED aborts before
  the first write (nothing is modified, a re-run is clean); a row that cannot
  be APPENDED, or a scratch file that cannot be READ BACK at stamp time, leaves
  the existing stamp untouched and exits non-zero rather than writing a weaker
  one.
- **The withheld-file line names which baseline spoke.** Every "local edits
  withheld" line ends in `[baseline: snapshot]` or `[baseline: git]`, and the
  snapshot form prints the recorded and on-disk shas.

## [0.4.22] — 2026-09-10

### Fixed
- **`test-vault-git.sh`'s D11e near-miss assertion avoids a pipefail SIGPIPE
  risk (follow-up).** `grep -q` under `set -o pipefail` can
  SIGPIPE its producer on an early match, flipping a real gitleaks-blocked
  finding to read as a test failure; captures the pipeline into a variable
  first instead of piping into `grep -q` directly.

## [0.4.21] — 2026-09-10

### Fixed
- **`.gitleaks.toml`'s release-token allowlist tolerates trailing sentence
  punctuation.** The anchored regex added earlier
  (`^[a-z0-9]+-[a-z0-9]+-pid[0-9]+$`) missed a token followed by punctuation
  — a leg writing `release-token=<token>.` (no backticks) into its LIVE
  bullet let gitleaks' generic-api-key rule capture the trailing `.` into
  the secret, stalling a real autosync commit for 30 min. Widened to allow
  one optional trailing `[.,;:)]` character; a suffixed real credential is
  still caught.

## [0.4.16] — 2026-09-10

### Fixed
- **`scripts/upgrade.sh` no longer silently overwrites a vault-local edit to a
  template-owned config file.** See the luna-upgrade-all commit
  for the full mechanism (STAMP_COMMIT-based local-edit detection); this bump
  ships the fix in `scripts/upgrade.sh` itself, which is template-owned and
  self-refreshes on every vault's next upgrade.

## [0.4.15] — 2026-09-10

### Added
- **`.gitleaks.toml` carries the queue-lock release-token allowlist.**
  Every leg writes a release token shaped `<host>-<arch>-pid<N>` into its handover
  doc's LIVE bullet by design; without this anchored regex, gitleaks'
  generic-api-key rule flags the line on entropy and blocks the vault's github-sync
  autosync commit. Previously a vault-local fix only — `/luna-upgrade` silently
  reverted it (pure overwrite, nothing printed) because the template didn't carry it.
- **`.pre-commit-config.yaml` carries the console-kit shellcheck exclude.**
  Archived console-kit scripts under `handovers/**/specs/console-kit-*/` are scratchpad
  copies, not shipped code; linting them stalled the same autosync sweep. Same silent-
  revert history as above.

### Fixed
- **`luna-upgrade-all apply` no longer silently overwrites a vault-local edit to a
  template-owned config file.** For an "overwrite"-class file the vault
  has committed a local edit to since its last stamped upgrade, the run now withholds
  that one write, prints `local edits withheld (not overwritten): <file> (backup: <path>)` with the
  lost hunk's diff, and does not classify the run `clean-upgrade` (or write the version
  stamp) until the edit is reconciled by hand.

## [0.3.1] — 2026-07-28

### Changed
- **`_CLAUDE.md` trimmed to directives.** The operating manual is read
  every session in every vault instantiated from this template, so reference-shaped
  content earns its place or goes. Removed: an internal himmel process note about
  escalating a producing command, upstream-path asides pointing outside the vault,
  internal ticket identifiers in headings and prose, and rationale wording in the
  Contradiction-Resolution Policy. 9,155 → 8,731 bytes.
- **No contract changed.** Every directive stayed: the AI-First rules, auto-save
  rules, per-type frontmatter requirements, the decision-note `claim:`/`assumption:`
  quoting trap (an unquoted value containing a colon breaks the parse; a
  space-preceded `#` silently truncates), propose-only conflict handling, and the
  Do Not Touch list. This is a readability and cost change, not a behaviour change —
  a vault upgrading from 0.3.0 needs no migration.

## [0.3.0] — 2026-07-13

### Added
- **CONTRA layer:** `_Templates/Decision.md` scaffold template with `claim:`/
  `assumption:` premise frontmatter; `_CLAUDE.md` decision-note contract + the
  Contradiction-Resolution Policy — reconcile runbooks are propose-only, conflict proposals land
  in `00-Inbox/` with a conflict-note frontmatter contract; `decision` and `conflict`
  added to the note-type list. Pairs with the himmel obsidian-triage `/contra` skill (ghost-self +
  bridge passes).

## [0.2.2] — 2026-07-09

### Fixed
- **pre-commit auto-fixers no longer rewrite machine-generated `.manifest.json`**.
  The ingest pipeline (single writer) emits the manifest without
  a trailing newline; `end-of-file-fixer` rewriting it at commit time fought
  the generator and — with unstaged changes present (e.g. another session's
  `.obsidian` state) — entered pre-commit's stash-rollback path, which can
  crash mid-apply and **silently drop the unstaged changes** (observed: lost
  Obsidian plugin updates, recovered from the retained
  `~/.cache/pre-commit/patch<id>` file). Both fixers now carry
  `exclude: '^\.manifest\.json$'`; `check-json` still validates the file.
  Vaults without a manifest (non-medical profiles) are unaffected.

## [0.2.1] — 2026-06-29

### Fixed
- **Windows pre-commit crash on non-ASCII (Hebrew/CJK/accented) filenames**.
  `trailing-whitespace` / `end-of-file-fixer` print each fixed
  path to a cp1252 stdout, so a non-ASCII source-note name raised
  `UnicodeEncodeError` — and the fixer rewrote the file *before* crashing,
  leaving a silent whitespace-only diff. Both fixers are now constrained to an
  ASCII-named code/config **allowlist** (`.sh/.ps1/.yaml/.yml/.json/.toml`)
  instead of the `.md`-only denylist, so they never touch notes or ingested
  sources — no crash, no mangling, regardless of vault directory layout. Vault
  content is still scanned by gitleaks / check-yaml / check-json.

## [0.2.0] — 2026-06-21

### Fixed
- **Version anchor was not bumped, so `/luna-upgrade` reported "already
  current" and stranded template changes**. `upgrade.sh` reads
  `marketplace.json metadata.version`, but the prior change bumped only the
  scaffold seed (`.vault-template.json`). Bumped the authoritative anchor to
  `0.2.0` and added a regression guard (`test-upgrade` T26) asserting the two
  version sources stay in sync.
- **`vault-autosync` skipped the push whenever a pre-commit auto-fixer touched
  a staged file** — i.e. on nearly every save. Added a single
  re-stage-and-retry pass. A real gitleaks secret block still aborts the push;
  the egress guard is fully preserved.

### Changed
- **pre-commit no longer rewrites `.md` files**. `trailing-whitespace`
  and `end-of-file-fixer` now exclude `.md`, so Markdown hard-line-breaks (two
  trailing spaces) in your notes are never silently stripped. `.md` is still
  scanned by gitleaks / check-yaml / check-json.
- **`.gitignore` now ignores `/.worktrees/`** so a vault `git add -A`
  autosync can't recapture root worktree dirs as phantom submodules.

### Added
- `scripts/test-vault-git.sh` + `.ps1` — coverage for the autosync re-stage/retry
  path and the preserved secret-block invariant.

## [0.1.1] — 2026-06-20

### Fixed
- Route Steph Ango's bundled Obsidian skill pack to its own upstream marketplace
  (`obsidian@obsidian-skills`) instead of a bare-SHA pin, which is not
  installable .

## [0.1.0] — 2026-06-19

### Added
- Initial versioned template with the content-preserving `/luna-upgrade` engine
  (`scripts/upgrade.sh` / `.ps1`) — refreshes template-owned files (config,
  bundled-plugin assets, scripts, scaffold docs) without touching user content
  (journal, notes, clips), with a 3-way `_CLAUDE.md` merge and fail-closed
  version stamping.
