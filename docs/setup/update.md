# Update

Two steps: update the himmel download, then refresh the copies in each project.

This page is for a download made with `git clone`, in `~/himmel`, that follows himmel's
releases, as every new `himmelctl install` does. For every other kind of install, and for each
part of an update in detail, see [the update reference](updating.md).

## 1. Update the download

To look first:

```bash
bash ~/himmel/scripts/himmel-update.sh --check
```

It installs nothing. It asks the place your download came from what is new, and writes a
log file in `~/.himmel/logs`.

Then update:

```bash
himmelctl update
```

If your terminal does not know `himmelctl`, write
`node ~/himmel/scripts/himmelctl/bin.js` in its place.

The download moves to the newest release your install follows. A new install follows
pre-releases too; [Release channels](updating.md#release-channels) says how to change that.
The update also brings the other parts of himmel up to date: its plugins, the Claude Code and
Codex programs, and shared settings in your home folder. A table at the end says what
happened to each part.

## 2. Refresh each project

The checks in your project are copies, and the first step does not change them. Do this in
each project; `himmelctl projects` lists them. Start with no changes of your own open:

```bash
cd ~/your-project
git switch -c chore/update-himmel
# look first: shows what it would do, changes nothing
bash ~/himmel/scripts/adopt.sh --profile core --scope project --dry-run
# refresh the copies
bash ~/himmel/scripts/adopt.sh --profile core --scope project
# see what changed
git status
git diff
```

Commit the changes, and bring the branch to main the way you always do. If you had changed
one of the copies yourself, your version is replaced; the line that starts with `replaced`
names the backup.

## After the update

- Read the last lines of the update. Changed plugins, commands and skills need a new session
  of your agent.
- With Codex: open `codex` in the project, type `/hooks` and approve the checks that changed.
  Until you do, Codex does not run them, and it may refuse every shell command.
- In your project, run `himmelctl status`. Look at the rows that are `red` or `degraded`.
  `himmelctl ensure` repairs what it can and names what you must do by hand.

## If the update stops

Parts that were already updated stay updated. When the update ends with its table, the parts it
did not reach are marked `not-attempted`. Fix the cause, then run the update again.

| What you see | What to do |
|---|---|
| `checkout has uncommitted changes — refusing to` | Somebody changed files in the himmel download. Look at them with `git -C ~/himmel status`, then commit them or put them aside. |
| `histories diverged; resolve manually, then re-run` | Your download holds commits that himmel does not have. Look at both before you choose. |
| `could not fetch tags from origin` | Your computer did not reach the place the download came from. Check your connection. |
| `update: nothing was pulled.` | Claude Code is too old, or its version cannot be read. The same line names the command that helps. |
