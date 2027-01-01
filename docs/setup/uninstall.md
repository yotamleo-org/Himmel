# Take himmel out

There are two ways. Decide which one you want:

- [From the whole computer](#from-the-whole-computer): himmel is gone.
- [From one project only](#from-one-project-only): the other projects keep it.

This page is for a download made with `git clone`, in `~/himmel`. Use a terminal of your own,
not an agent: both ways are your decision, and the first asks before it starts.

## From the whole computer

List your projects first and write the list down; the `himmelctl` command goes too.

```bash
himmelctl projects
```

Go into one of the projects, look first, then uninstall:

```bash
cd ~/your-project
# look first: shows what would go and what would stay, changes nothing
himmelctl uninstall --dry-run
# uninstall: asks "Proceed? [y/N]"
himmelctl uninstall
```

This takes out himmel's plugins, commands and settings on this computer, and its files and
checks in the project you are in. Git checks of your own that himmel had put aside come back.

**In every other project** the files and the git checks are still there. Do this in each one:

```bash
cd ~/your-other-project
node ~/himmel/scripts/himmelctl/bin.js uninstall
```

Git now shows the removed files as changes in each project. Look at them with `git status` and
`git diff`, then commit them.

### What stays, and how to remove it

| What stays | How to remove it |
|---|---|
| Your himmel settings, the install records with their backups, the search program and its start-up entry, and a Telegram pairing | `node ~/himmel/scripts/himmelctl/bin.js uninstall --purge-state`. It asks once more before it removes the search program. Do this last: it also removes the records that the uninstall works from. |
| The search index and the search models, about 2 GB | Delete the folder `~/.cache/qmd`. Without himmel's search program you need it only if you use qmd yourself. |
| The himmel download | Delete the folder `~/himmel`, after you have looked for work of your own in it. |
| Your notes | They are yours; himmel never removes them. |
| `cleanupPeriodDays` in `~/.claude/settings.json`: how many days Claude Code keeps your sessions. himmel sets 180 when nothing is set. | Change the number or delete the line. Without it, Claude Code deletes sessions after 30 days. |
| Programs that himmel needed, such as Bun | Remove them the way you remove other programs, if nothing else uses them. |

## From one project only

```bash
himmelctl projects remove ~/your-project
```

Claude Code's checks are then off in that project, and `himmelctl projects` no longer lists it.
The rest stays in the project:

| What stays | How to remove it |
|---|---|
| The git checks: `pre-commit`, `commit-msg`, `pre-push` and the folder `himmel-payload` in `.git/hooks` | Delete them. A file there that ends in `.himmel-backup` is a check of your own from before: give it its old name back. |
| The files of himmel in `scripts/`, `.claude/` and `.codex/`; the last one holds the checks of Codex | They came with the commit that installed himmel. Look at that commit, delete what it added, and commit that. |

Do not use this as a first step when you want himmel gone from the whole computer: the uninstall
then stops before its last step.

More on both ways is in
[the reference](updating.md#undo-the-install).

## If the uninstall stops

| What you see | What to do |
|---|---|
| `ERROR: non-interactive run without --yes` | Nobody could answer the question. Run it in your own terminal. |
| `Uninstall INCOMPLETE` | The lines under it name the steps that did not run. Put the cause right, then uninstall again. |
| `NEEDS YOU` | The number counts what the uninstall left alone, for example because you changed it after the install. The lines under it name each one; decide yourself. |
| `himmelctl: projects remove is operator-only` | An agent ran it. Run it in your own terminal. |
