# Keep a copy of your session history

Claude Code deletes old session transcripts on its own, after 30 days unless
its setting `cleanupPeriodDays` says otherwise. Himmel's install and update set
it to **180 days** when it is missing, and never change a number that is already
there. This page shows how to choose another number, and how to keep a small
compressed copy of your transcripts for longer.

The copy script only reads your transcripts and writes to a folder you name. It
never deletes, moves or changes a transcript, and it makes no network call.

## The 180 days, and how to choose another number

- **Who sets it.** `himmelctl install`, `scripts/adopt.sh`, `scripts/setup.sh` and
  the Himmel update add `"cleanupPeriodDays": 180` to your user settings
  (`~/.claude/settings.json`), whether you install per project or per user. They
  touch nothing else there for this. A dry run, and an update with `--check`, say
  what would be written. A file that is not valid JSON, or is a link, is left
  alone and named; an empty one counts as missing. If `CLAUDE_CONFIG_DIR` is set,
  they use the settings in that folder; the DeepSeek and OpenRouter launchers go
  on taking theirs from `~/.claude`.
- **Another number.** Write it into that file yourself, for example
  `"cleanupPeriodDays": 3650`. Himmel leaves every number you set alone, lower or
  higher. If you delete the line, the next update writes 180 again.
- **The check.** `/himmel-doctor` (C154) warns when the number in force is missing
  or below 180, for your main Claude folder and for the extra ones the launchers
  make (`~/.claude-deepseek`, `~/.claude-openrouter`). The
  extra ones take the number of your main folder over each time they are seeded.
  It reads user settings only: a different number in a project's own settings or in
  managed settings is not seen.
- **Uninstall** leaves the number in place and says so: without it, Claude Code
  would delete everything older than 30 days at the next session start.

## What Claude Code keeps by default

From the Claude Code settings reference
([`cleanupPeriodDays`](https://code.claude.com/docs/en/settings-reference.md)),
checked 2026-12-17:

- Claude Code keeps session transcripts for **30 days** by default. The setting
  `cleanupPeriodDays` changes that: a whole number of days, 1 or more. `0` is
  refused.
- It deletes older ones in a background sweep after a session starts. The sweep
  shows no message. A deleted session no longer appears in the `/resume`
  picker.
- Sessions you started or last continued in Claude Desktop or Cowork are kept
  at any age by default (`desktopSessionCleanupPeriodDays` sets a limit).
- **How age is judged is not stated** on that page or on the
  [Claude directory page](https://code.claude.com/docs/en/claude-directory.md).
  The copy script uses each file's last-modified time, which is its own choice,
  not a statement about what Claude Code does.

Where they live, from the same Claude directory page: transcripts are
`projects/<project>/<session>.jsonl` under `~/.claude` (or under
`CLAUDE_CONFIG_DIR` if you set it). Subagent transcripts sit under
`projects/<project>/<session>/subagents/`. The `memory/` folder inside each
project folder is not part of the sweep.

Other tools: Codex and Antigravity retention defaults and storage locations are
**not known** here, and this page cites no vendor page for them. The script
takes each store as a source you name: see "Codex and Antigravity" below.

## What the copy holds, and what it does not

The script copies the conversation transcripts (`.jsonl` files, including
subagent transcripts) older than an age you choose. It does not copy the
other things the sweep also deletes: large tool outputs
(`tool-results/`), file snapshots, plans, or debug logs. If you lower
the number without a copy, every transcript older than the period is lost at the
next sweep (Claude Desktop and Cowork sessions are the exception described
above).

Transcripts are plain text and can hold anything that passed through a tool,
such as file contents or a pasted key. The copy holds the same text, so treat
the archive folder like the originals: the script asks for owner-only
permissions (`umask 077`), though a parent folder with default access rules can
still widen them. Keep it somewhere you would keep the transcripts.

## Two ways to keep history for longer

- **Raise the number yourself.** Set `cleanupPeriodDays` in your Claude Code
  settings file above 180. The settings reference suggests a large value such as
  `3650` for long retention. The store then keeps growing.
- **Keep a compressed copy.** Use the steps below. A
  sample of old transcripts compressed to about 11% of their size with
  `zstd -3`; your own store will differ, and the dry run shows your numbers.

Pick either, or both. The steps below cover the copy.

## Steps

You need `zstd`. The commands below run from the Himmel checkout.

**1. See what you have, and change nothing.**

```bash
bash scripts/history/transcript-archive.sh --dest ~/session-archive --older-than 20 --dry-run
```

The age is lower than Claude Code's own default of 30, on purpose, so the copy
is safe with any number from 30 up. Claude Code does not say how it judges age, so a margin keeps a session it
counts as old but whose file was touched later inside the copy. Use a margin
that fits the number of days you keep.

It prints, per age band, the number of transcripts, their size, and an
estimate of the compressed size, then the totals for the age you chose. The
estimate comes from compressing up to 20 of your transcripts in memory.
Nothing is written to your archive folder or to the transcript store.

**2. Copy.**

```bash
bash scripts/history/transcript-archive.sh --dest ~/session-archive --older-than 20
```

It copies one transcript at a time, checks each copy, and prints a line per
file. It stops after `--budget-seconds` (default 240) with `PARTIAL, run again`
and exit code 3. Run the same command again to continue; files already copied
are skipped, and a file that changed since is copied again. A file that changes
while it is being copied is left for the next run, and the run ends with
`PARTIAL, run again`. Exit code 1 means a copy failed its check, the copy could
not be recorded, or part of the store could not be read: nothing failed is
recorded as done, and the next run retries it.

The record of what was copied is `ledger.tsv` in the archive folder. The
archive holds one `.zst` file per transcript under the same project folder name.

**3. Check the copy.**

```bash
find ~/session-archive -name '*.zst' -exec zstd -t -q {} +
```

No output means every file passed. Then run step 1 again: it should select 0
transcripts.

**4. Schedule the copy.** The copy in step 2
is a snapshot. Every day that passes ages more transcripts past the point where
Claude Code deletes them, so the copy has to run again, and keep
running. Opt in to a daily run:

```bash
bash scripts/history/transcript-archive-cadence.sh arm --dest ~/session-archive --older-than 20
```

Use the same `--dest` and `--older-than` as step 2. It installs one daily
crontab entry (03:30 local by default; `--time HH:MM` changes it) that runs
`transcript-archive.sh` and nothing else: it copies, and never deletes, moves or
changes a transcript or a Claude Code setting. It is off until you run `arm`.
`status` shows whether it is armed and its last run; `disarm` removes the entry
and leaves the copy you already have. The other lines of your crontab stay as
they are.

The schedule copies the sessions of the Claude Code folder that is in force when
you run `arm` (`CLAUDE_CONFIG_DIR`, or `~/.claude`). With several accounts, run
`arm` for the one whose sessions you want to keep: there is one schedule.

How often it must run, and why: Claude Code deletes a transcript once it is
older than the retention (180 days once Himmel has set it, 30 without), and the copy takes only
transcripts older than `--older-than`. A transcript is copied once its age
passes `--older-than` and lost if it passes the retention first, so

```text
longest safe gap = retention days - --older-than days
```

With 180 and `--older-than 20`, the copy must run at least every
**160 days** (180 - 20), or a transcript can be deleted with no copy. With a
retention of 30 it is every **10 days** (30 - 20). The daily
schedule leaves enough slack for both, and a run that is cut short by its time
budget (`PARTIAL`, exit 3) does not count as a successful copy, so the next
day's run goes on from where it stopped. A larger `--older-than` shortens the
safe gap.

Each run records one status line in `~/.himmel/state/jobs/history-archive.json`
(the place other scheduled jobs report), and `/himmel-doctor` warns when the
last successful copy is older than
the longest safe gap, using the retention in your Claude Code settings
(`cleanupPeriodDays`, read only; 30 when it is not set) in the folder that the
schedule copies. While the schedule is armed, a copy that you start by hand
counts only if it takes the same sessions to the same folder. It also warns when the
schedule was armed more than two days ago (or longer ago than the longest safe
gap, if that is shorter) and has never run, and when `cleanupPeriodDays` is a
value Claude Code refuses. It warns too when an `arm` or `disarm` could not
confirm its change, until one of them succeeds. After a change of `--older-than` it uses the larger
of the old and the new value until a run with the new one has succeeded. If it
warns, follow the line it prints: a command to run, or the setting to correct
yourself. Then run `status`. After `disarm` it no longer warns: it shows one
information line with the day you switched the copy off and the day of the last
copy. Claude Code goes on deleting old sessions then, and nothing copies them.

**5. Lower the number, only if you want to.** With the copy you can keep less in
Claude Code's own store: set `cleanupPeriodDays` to a smaller number yourself. Do
not remove the line, or the next update writes 180 again. Do this only after
steps 3 and 4: the copy checked, the schedule armed. The sweep runs the next time
a session starts. Himmel never lowers the number, and `/himmel-doctor` goes on
warning below 180.

**6. Read one archived session.**

```bash
zstd -dc ~/session-archive/<project>/<session>.jsonl.zst | less
```

This decompresses to the screen and changes nothing. Putting an archived
transcript back into Claude Code's store so `/resume` lists it is **not
supported** by this page: the vendor pages do not describe it.

## Codex and Antigravity

`--kind codex` and `--kind antigravity` copy the other two stores with the same
age rule (a file's last-modified time, 30 days unless `--older-than` says
otherwise), the same `ledger.tsv`, `--dry-run` and exit codes. `--source` is
required with both kinds. Use a separate `--dest` for each store. The default
`--kind claude` is unchanged.

**Codex.** Source: the `sessions` folder or the `archived_sessions` folder
under your Codex home, one at a time.

- Copies `*.jsonl` and `*.jsonl.zst` at any depth, including files at the top
  of the source. A `.jsonl` is compressed like a Claude transcript. A
  `.jsonl.zst` is copied byte for byte after `zstd -t` passes on it; a corrupt
  one is refused, named in the output, and makes the run exit 1.
- The ledger key is the session's path below the source, without `.zst`. Codex renames a file
  when it compresses it, so a session copied as `.jsonl` and later renamed to
  `.jsonl.zst` with an unchanged modification time is the same session and is
  not copied again. A `.jsonl.zst` with a newer modification time (resumed
  turns, or recompression) is copied once more, so later turns are never lost.
- Not copied: anything outside the folder you name. Do not point `--source` at
  the whole Codex home: it also holds unrelated `.jsonl` files from plugins and
  temp folders, and `history.jsonl` is not a session file.
- `thread_history_1.sqlite`, the second copy of Codex thread history, is **out
  of scope**: it is a database in use, not a session file, and nothing here
  shows what it holds beyond the session files.

**Antigravity.** Source: the `conversations` folder of the Antigravity data.

- Copies `*.db`, `*.sqlite` and `*.sqlite3` at any depth. Each database is
  taken with `sqlite3 -readonly ... .backup`, never `cp`, so a database in use
  is copied as a consistent snapshot including its write-ahead rows. The
  snapshot must pass `PRAGMA integrity_check` before it is compressed to
  the database's own name plus `.zst`; otherwise the file is named as `FAILED` and
  not recorded. A database written to while it is copied is left for the next run.
  Needs `sqlite3`, and free space in the scratch root for one snapshot at a
  time.
- A database's age is the later of the database and its `-wal` file. Its
  `-wal` and `-shm` files are not copied on their own. Opening a database that
  has write-ahead rows makes SQLite rewrite its `-shm` index file; the database
  and its `-wal` file are never changed. A closed database gets no new file
  beside it, unless write-ahead rows were left behind, for example by a crash:
  then SQLite may create the `-shm` file again.
- A database whose last write was cut off in the middle (a `-journal` file that
  still has to be rolled back) is named as `FAILED` and not copied. Open it once
  with the program that owns it, then run the copy again.
- Not copied: the `brain` step files and `.jsonl` logs. They are not in the
  `conversations` folder, and this page does not copy them.
- The script copies only; it never deletes a source file. Deleting old
  Antigravity conversations is a separate step, after the copy is checked.

**Running it.** Run these commands yourself in your own terminal or from your own
scheduled job. If you use Antigravity inside T3 Code, its
folder is protected: an agent's command that hands it to a script is refused, and
this page does not change that. Do not paste an agent a rephrased command to get around it.

## Prune the copy

- The compressed copy is pruned at **180 days** by default; `--days` or the setting `HIMMEL_HISTORY_PRUNE_DAYS` changes it.
- `bash scripts/history/prune-history-copy.sh --dest ~/session-archive` is a dry run that removes nothing; add `--apply` to remove (`--max-files <n>` caps a run, exit 3 means run again), each file after a row in `prune-manifest.tsv`.

## Antigravity history

Antigravity data kept by T3 grows without bound. Keep the copy first, then clean:
`bash scripts/t3/agy-history-clean.sh run` is an opt-in dry run by default and lists what is older than
180 days; a real run needs `--apply --copy-confirmed`, and the second flag says the verified copy exists.
A real run with `--older-than` below 180 is refused; a dry run may use less. Details:
[T3 Antigravity profiles](../internals/t3-antigravity-profiles.md#history-cleanup-opt-in).

## Ask your agent

Paste this into a fresh Claude Code session in the Himmel checkout:

```text
I want to keep a compressed copy of my old Claude Code session transcripts
besides the 180 days that Himmel sets. Follow docs/setup/session-history.md.
Rules: run scripts/history/transcript-archive.sh with --dry-run first and show me
the table. Ask me before each step that writes anything, and tell me the
destination folder before you create it. Scheduling the daily copy writes a
crontab entry: show me the arm command and ask first. Never edit any Claude Code settings file
or change cleanupPeriodDays yourself: tell me what to change and I will do it.
Never delete or move a transcript. Stop and ask if anything looks different from
the page.
```

The agent should show you the dry-run table and ask before any copy.
