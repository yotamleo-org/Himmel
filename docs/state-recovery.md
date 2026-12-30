# Recover the state database through migration 004

Use the primary checkout on Linux. Keep file ownership of the work list
unchanged. Stop the feed, hourly ledger job, row and GO writers, and other
database clients before taking a recovery point or restoring. Wait for old
processes to exit. Row and GO writers do not take the feed lease.

## Save a recovery point

Set `ledger` to the absolute path of the handover bucket's `state-ledger`
directory. Run each step only after the previous one succeeds.

```sh
node scripts/state/himmel-state.mjs export "$ledger"
node scripts/state/himmel-state.mjs backup verified "$ledger"
```

Keep the returned `file`, event `id` and `hash` separately. The private copy
in `~/.himmel/backups/state/` stays outside hourly rotation. The command
checks SQLite integrity, the schema, event history and durable tables against
a replay of the full export. If the heads disagree, check for active writers
and repeat the export before trying again.

Once the work list has been cut over to the database, also keep a private copy
of `chief-order.json` from the state directory with the recovery point. The
database copy does not hold it. After a restore, put it back with mode `0600`
before a rollback; without it every rollback is refused.

For a later recovery point, save the new final event ID and hash independently
after a successful export and zero-difference `rebuild`. A copy alone cannot
recover later events. If the last known head is missing, keep writers stopped.
Do not take the expected hash from the damaged or incomplete history.

## Restore offline

A client that opened the database before it was moved and is still running has
its writes refused with `database-moved`. Start it again after the checks at the
end of this section.

Preserve the failed database and any `-wal`, `-shm` and `-journal` files
together outside the database directory. Leave the destination empty.
Set `copy` to the absolute path of the verified backup or retained
pre-migration copy and `hash` to the saved final event hash. The copy must
be a regular file directly in `~/.himmel/backups/state/`, owned by the
current user, with mode `0600`, one link and no journal, WAL or SHM files.

```sh
node scripts/state/himmel-state.mjs restore "$copy" "$ledger" "$hash"
node scripts/state/himmel-state.mjs verify
node scripts/state/himmel-state.mjs rebuild "$ledger"
node scripts/state/himmel-state.mjs health "$ledger"
```

The command checks the copy against the matching prefix of the export. It
takes a history of `001`, `002` and at most `004`, and refuses a migration
file that differs from the released one. It applies each later migration at
its recorded event. It discards caches including the old lease, replays later events,
checks the result and installs it without overwriting existing files.

If the command reports that it installed the database but could not reopen
it or update the active hint, keep clients stopped. Preserve the installed
files and investigate the reported error before attempting another restore.

Before restarting clients, require the saved ID and hash in the restore
receipt, a valid chain, zero differences and matching database and export
IDs in health. Restart the feed with a fresh lease. On failure keep the
failed files and the export intact for investigation.

## A work list cutover that was stopped by a save

If a cutover stops with `file changed during import` because an editor saved in
that moment, and each retry is refused, put the copy of the order file saved
before the cutover back over the order file (make it writable first), keeping the
edited one aside, and run the cutover again.

## A work list rollback that was cut off

A kill or power loss while the rollback replaces the order file can leave the
file missing or with two names. No line is lost, but rollback and moves stay
refused. Keep the feed, editors and moves stopped. Set `file` to the absolute
path of the order file and `original` to the copy of it saved before the
cutover, then list the names with `ls -li -- "$file"*`. `id` below is the UUID
in the adjacent export name. Stop on a concurrent edit, a symlink or more than
one matching name.

If the order file is missing and one `<order file>.<id>.original` is there, put
it back without replacing anything:

```sh
old="$file.$id.original"
[ ! -e "$file" ] && [ ! -L "$file" ] && [ -f "$old" ] && [ ! -L "$old" ] &&
  [ "$(stat -c %h -- "$old")" = 1 ] && [ ! -w "$old" ] &&
  cmp "$old" "$original" && mv -n -- "$old" "$file" && [ ! -e "$old" ]
```

If the order file has two names and `<order file>.<id>` is the second one,
remove only that extra name:

```sh
staged="$file.$id"
[ -f "$file" ] && [ ! -L "$file" ] && [ ! -L "$staged" ] && [ "$file" -ef "$staged" ] &&
  [ ! -w "$file" ] && [ "$(stat -c %h -- "$file")" = 2 ] &&
  cmp "$file" "$staged" && unlink -- "$staged"
```

Then run the rollback again. Keep any other sibling file and `chief-order.json`.
