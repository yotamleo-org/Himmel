# Take himmel out

This page removes himmel from your whole computer; for a single project, go to
[Only one project](#only-one-project). It is for an install from a `git clone` in
`~/himmel`. Run the commands in your own terminal, not through an agent: the uninstall asks for
confirmation.

## 1. Uninstall

List the projects that use himmel and keep the list; the `himmelctl` command is removed too:

```bash
himmelctl projects
```

Then, in one of them:

```bash
cd ~/your-project
# look first: shows what would be removed and what would stay, changes nothing
himmelctl uninstall --dry-run
# uninstall: asks "Proceed? [y/N]"
himmelctl uninstall
```

This removes himmel's plugins, commands and settings at user level, and its files and Git hooks
in this project. Hooks of your own that the install had moved aside are restored.

## 2. Every other project

Other projects still have himmel's files and Git hooks. In each one:

```bash
cd ~/your-other-project
node ~/himmel/scripts/himmelctl/bin.js uninstall
```

In every project, the removed files now show up as uncommitted changes. Review them with
`git status` and `git diff`, and commit them.

## 3. What stays, and how to remove it

| What stays | How to remove it |
|---|---|
| himmel's configuration, the install records with their backups, and, if you set them up, the qmd search tool with its start-up service and the Telegram pairing | `node ~/himmel/scripts/himmelctl/bin.js uninstall --purge-state`. It asks again before it removes the search tool. Do this last: it also deletes the records that the uninstall works from. |
| A small log of changes to himmel's configuration; it holds names, no values | Delete `~/.himmel/state` after the `--purge-state` run. |
| With the search set up: its index and models, about 2 GB, and its configuration with an access token | Delete `~/.cache/qmd` and `~/.config/qmd`, unless you use qmd without himmel. |
| The himmel clone | Delete `~/himmel`, after you have checked it for uncommitted work and worktrees of your own. |
| Your notes | himmel never deletes them. |
| `cleanupPeriodDays` in `~/.claude/settings.json`, the number of days Claude Code keeps sessions. himmel sets 180 if it is missing. | Change the value or delete the key. Without it, Claude Code deletes sessions after 30 days. |
| Tools that himmel uses, such as gitleaks, and Bun for the search | Uninstall them yourself if nothing else uses them. |

The full list of what the uninstall touches is in
[the reference](updating.md#undo-the-install).

## Only one project

Run this in the project's main folder, not in a worktree of it:

```bash
cd ~/your-project
# look first: changes nothing
node ~/himmel/scripts/himmelctl/bin.js uninstall --scope project --dry-run
node ~/himmel/scripts/himmelctl/bin.js uninstall --scope project
```

It takes himmel's Git hooks, settings and copied files out of this project, and your own Git
hooks come back. Your other projects, the `himmelctl` command and everything else on the computer
stay. At the end it names the projects that still have himmel. Commit the result.

## If the uninstall stops

| What you see | What to do |
|---|---|
| `ERROR: non-interactive run without --yes` | There was no terminal to answer in. Run it in your own terminal. |
| `Uninstall INCOMPLETE` | The lines under it name the steps that did not run, or what is still there. Fix the cause, then uninstall again. |
| `NEEDS YOU` with a number above 0 | The number of items the uninstall left alone, for example because you changed them after the install. The lines under it name each one and say what you can do with it. With 0 there is nothing to do. |
