# Update

Two steps: update your himmel clone, then refresh the copies in each project.

This page is for an install from a `git clone` in `~/himmel` that follows himmel's releases, as
every new `himmelctl install` does. For every other kind of install, and for each part of an
update in detail, see [the update reference](updating.md).

## 1. Update the clone

To look first:

```bash
bash ~/himmel/scripts/himmel-update.sh --check
```

It installs nothing. It fetches the tags from `origin`, shows what is new, and writes a log file
in `~/.himmel/logs`.

Then update:

```bash
himmelctl update
```

If `himmelctl` is not on your `PATH`, use `node ~/himmel/scripts/himmelctl/bin.js` instead.

The clone moves to the newest release tag your install follows, with a detached `HEAD`. A new
install follows pre-releases too; [Release channels](updating.md#release-channels) says how to
change that. The update also covers himmel's plugins, the Claude Code and Codex CLIs, and
user-level settings in your home directory. A table at the end says what happened to each part.

## 2. Refresh each project

The checks in your project are copies, and the first step does not change them. When it is
done, it names each project whose copies are older. Do this in each of them, from a clean
working tree:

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

Commit the changes and open a pull request as usual. If you had changed one of the copies
yourself, your version is replaced; the line that starts with `replaced` names the backup.

With many projects, `bash ~/himmel/scripts/himmel-update.sh --projects` updates himmel and
refreshes every project that has nothing uncommitted. You commit the result in each one.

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
| `nothing was pulled. The new version changes how Codex starts Himmel's checks` | Close Codex, run the command that the message prints, then open `codex` in the himmel folder (`~/himmel`), type `/hooks` and approve. |
| `checkout has uncommitted changes — refusing to` | The himmel clone has local changes. Look at them with `git -C ~/himmel status`, then commit or stash them. |
| `histories diverged; resolve manually, then re-run` | Your clone has commits that the release does not have. Compare the two before you decide which to keep. |
| `could not fetch tags from origin` | `origin` could not be reached. Check your connection and the remote. |
| `update: nothing was pulled.` | Claude Code is too old, or its version cannot be read. The same line names the command that helps. |
