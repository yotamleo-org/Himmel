# memory-compound — restore conflicts, the explained-drops file, reading the lost-line gate (steps 5–6)

## Contents

- Restore, and what counts as a conflict
- Explained-drops file: its format, and which reasons are refused
- Protected lines
- Base: a commit instead of a snapshot
- Reading the gate
- The final commit (step 7)
- A pass that broke off (step 1)
- Undo a bad pass

## Rules

**Restore.** A file the pass added moves to `<snap>.removed-<UTC ts>/` (never
deleted); a file someone else changed since the checkpoint is a **conflict**,
printed and left untouched, and the exit code is 1 — merge those by hand. Only a
restore done through the Write tool needs a relaunch with `MEMORY_CAPTURE_OK=1`.
The pass itself never runs with it: only prose would govern it then.

**Explained-drops file.** Steps 5 and 6 rewrite, trim and delete lines, and
`--lost-lines` matches whole lines, so every rewritten line prints as lost. As
you edit, record every rewritten, trimmed or deleted line (index lines,
topic-file trims, body lines of deleted topic files) in `<snap>-explained.txt`
(beside the snapshot, outside the store; create it with the Write tool), or
step 6 exits 1 with a long list. One entry per line:

```text
<the exact old line> :: <reason, and where the fact now lives>
```

For example
`- [T3 hub](t3-hub.md) — old hooks :: rewritten as a sharper routing line, facts stay in t3-hub.md`.
Finished work you drop on purpose is an entry too (`:: history`). **Open work needs a
home:** the reason is `open work -> <home>`, where the home is a ticket key or the
absolute path of a file that exists and is not empty. Any other reason that names
`open work` before its first colon (`wrong, open work`), and
any reason that starts with the word `status` or `pure status`, is refused, also when it is
written with a hyphen, an underscore or more blanks: the line is printed as lost, and
the summary line on stderr counts the refused entries.
**A refused entry is never outvoted:** no other entry for the same line explains it,
in any order. Correct or delete the refused one. The entry is
split at its LAST ` :: `, so the reason must not contain ` :: ` (the old line may).
An entry with no reason after the last ` :: ` is refused too, and a line with
no ` :: ` is ignored. A line that leaves `MEMORY.md` for a note gets an entry too:
`--lost-lines` compares the store as a whole and does not print it. A pass that rewrote, trimmed or deleted no line records no entry and runs
the gate without `--explained`; a file named by `--explained` must exist (exit 2).

**Protected lines.** `<snap>-protected.txt` lies beside the snapshot and is written
before the first row of step 3 (Write tool): `<note> | <exact text>` for each hardware
or safety line and each rule about secrets the readers returned, and as its last line
`total: <n>`, the number of lines above it (`total: 0` when they returned none). A line number would be wrong as soon as an earlier line leaves. The
session that runs steps 5 and 6 after the merge has a `<snap>` of its own, so it reads
the file the first session's last message names. A session that finds no file, or
another count, has the readers list the lines again before step 5. At the end of each
session look up every line of the file in the store, without opening a sensitive-named
note; a missing one is a real loss: restore it. A protected index line over 200
characters goes word for word into its topic note, and the index keeps a routing line
to it.

**Base.** `<snap>` may be the `pre-pass <key>` commit `memory-snapshot.sh take --pre-pass` printed: `--lost-lines <commit>` reads that commit of the store's own repository as the old store.

**Reading the gate.** With `--explained <snap>-explained.txt`, `--lost-lines`
prints only the lines no entry explains and exits 0 when none is left (stderr
counts lost, explained and unexplained lines and refused entries). A line it prints left the store
without a reason: either it is history dropped on purpose or content now findable
elsewhere (step 4) — add its entry and re-run — or another session corrected it
meanwhile and the note holds the newer wording: explain it as that
(`:: corrected by another session`) and never put the old wording back — or it is a
real loss: restore it. A clean `--structure` and a `--lost-lines` exit 0 are both required; an
entry never stands in for a line that is findable nowhere. A note with a sensitive
name is not opened: `sensitive-named note <file>: gone, changed or not comparable; not opened`
names it, judged by its size and time alone. The pass never touches such a note, so
ask who changed it, then explain that printed line like any other. Against a commit
every such note prints, because its time cannot be compared; its text is not read there
either.

**The final commit (step 7).** The first take
(`memory-snapshot.sh take <snap> --pre-pass <key>`) commits the store as
`pre-pass <key>` and prints that commit. The last step commits the pass on top
of it, after both gates are clean, or with what it did when the pass stops
early, so the store never holds an uncommitted pass. One command per tool call:

```bash
git -C <memdir> add -A
```

```bash
git -C <memdir> add -A -f -- ':(glob)*.md'
```

```bash
git -C <memdir> reset -q -- .capture-log.jsonl
```

```bash
git -C <memdir> commit --allow-empty -m "memory-compound <key>"
```

The second add keeps a topic file the store's git ignores in the commit. The reset keeps the capture log, which the hook appends to concurrently, out of
the commit.

**A pass that broke off (step 1).** Once `--lost-lines` against its snapshot is clean,
close it with an empty commit under its own key, or every later pass finds it open again:

```bash
git -C <memdir> commit --allow-empty -m "memory-compound <old key>"
```

**Undo a bad pass** with `memory-snapshot.sh restore` (step 5). If the snapshot is
gone, commit what is there first, then restore one file at a time from the
`pre-pass <key>` commit:

```bash
git -C <memdir> restore --overlay --source=<commit> -- <file>
```

Never `git reset --hard`, and never `git restore --source=<commit> -- .`: that
deletes every note added since. Files the pass added stay; `--structure` lists them
as unreachable, and you move them out of the store by hand.
