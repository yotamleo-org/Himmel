# Recover the state database through migration 002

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

The command checks the copy against the matching prefix of the export.
It applies `002-rows.sql` at the recorded migration event only for a schema
1 copy. It discards caches including the old lease, replays later events,
checks the result and installs it without overwriting existing files.

If the command reports that it installed the database but could not reopen
it or update the active hint, keep clients stopped. Preserve the installed
files and investigate the reported error before attempting another restore.

Before restarting clients, require the saved ID and hash in the restore
receipt, a valid chain, zero differences and matching database and export
IDs in health. Restart the feed with a fresh lease. On failure keep the
failed files and the export intact for investigation.
