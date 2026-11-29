# memory-compound — restore conflicts, the explained-drops file, reading the lost-line gate (steps 5–6)

**Restore.** A file the pass added moves to `<snap>.removed-<UTC ts>/` (never
deleted); a file someone else changed since the checkpoint is a **conflict**,
printed and left untouched, and the exit code is 1 — merge those by hand. Only a
restore done through the Write tool needs a relaunch with `MEMORY_CAPTURE_OK=1`.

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
Status you drop on purpose is an entry too (`:: pure status, dropped`). The entry is
split at its LAST ` :: `, so the reason must not contain ` :: ` (the old line may).
An entry with no reason after the last ` :: ` explains nothing, and a line with
no ` :: ` is ignored. A pass that rewrote, trimmed or deleted no line records no entry and runs
the gate without `--explained`; a file named by `--explained` must exist (exit 2).

**Reading the gate.** With `--explained <snap>-explained.txt`, `--lost-lines`
prints only the lines no entry explains and exits 0 when none is left (stderr
counts lost, explained and unexplained lines). A line it prints left the store
without a reason: either it is status dropped on purpose or content now findable
elsewhere (step 4) — add its entry and re-run — or it is a real loss: restore
it. A clean `--structure` and a `--lost-lines` exit 0 are both required; an
entry never stands in for a line that is findable nowhere.
