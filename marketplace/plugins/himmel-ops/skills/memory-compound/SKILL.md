---
name: memory-compound
description: Use when memory nears the first 200 lines or 25 KB, whichever comes first — compound it into qmd notes
---

# memory-compound — distil auto-memory into searchable substrate

Lean-invoke skill. Run it when `MEMORY.md` approaches its load limit (step 0)
or when `audit-memory-capture.sh --structure` reports an over-cap
topic file. The session-load size-limit warning and the SessionStart
index-state notice are the natural cues. Do **not**
wire this as an
always-on hook: classification, dedupe and placement need judgement.

## Safety rails — read first

Keep this order: the pass is zero-loss only when every rail below holds.

1. **Read-many, write-once (single-writer rule).** Fan out reader subagents
   **READ-ONLY** to mine the topic files in parallel. Exactly one writer (you,
   the parent) appends synthesized content to the vault. Never fan parallel
   writes at a shared note. (Single-writer rule: root `CLAUDE.md`.)
   **All landings go on a branch in a worktree — vault and repo** (operator
   directive 2026-07-14): himmel docs through the normal worktree → PR flow,
   and vault notes via a vault worktree on a `chore/memory-compound-<date>`
   branch (`git -C <vault> worktree add <path-outside-vault> -b <branch>`),
   committed + pushed, and merged by the operator after review. The vault has
   no PR gate: the branch + operator merge is its review step; himmel-side landings keep the full PR + approval
   flow. Never write the live vault checkout or main directly.
2. **Land before you trim.** Append the durable learning to its vault note
   before you touch `MEMORY.md`, and trim `MEMORY.md` before deleting any topic
   file. This is about durable content: the rows of step 3 leave earlier, after
   the snapshot, each with its entry.
3. **qmd gate before any deletion.** Re-index (`qmd update` + `qmd embed`) and
   spot-check that the moved content is findable. Delete a topic file **only**
   after its content is confirmed searchable in the vault. No gate pass → no
   deletion. A note with no line left after step 3 is not covered by this rail.
4. **Snapshot first.** Before the first write, `memory-snapshot.sh take
   --pre-pass <key>` commits the store, then copies it whole; a checkpoint
   follows each step (step 5), so a wrong pass rolls back without clobbering
   another writer's edits. If the script is missing or the take exits 2 (the
   store is no git repository), stop: never run a pass without a verified
   snapshot.
5. **Finished is history, open is not.** Merged PRs, closed tickets and dates →
   drop them (Jira, git history and the `sessions/` captures keep them). Work
   still to be done gets its home first (step 3). Only the reusable gotcha /
   decision compounds.
6. **Run in a dedicated session, on Sonnet or a larger model.** A hurried inline trim loses recall hooks,
   and the judgement (what compounds, what is disposable) deserves its own
   context. When the size warning fires mid-task: note it, finish the task,
   run the `himmel-ops:memory-compound` skill in its own session. (Adding a genuinely new entry
   mid-task stays fine.) Batch the edits
   into one pass ([cache cost](references/cache-cost.md)).
7. **Memory does not propagate — adopter-generic learnings must land in
   himmel docs.** Auto-memory and the luna vault are operator-side only; a
   generic gotcha compounded only into luna is invisible to every other
   himmel user. The propagation review in step 3 is a gate, not a suggestion.

## Resolve the memory dir (step 0)

Resolve the himmel checkout first (the scripts below are called by absolute
path, so this works from any cwd):

```bash
git rev-parse --path-format=absolute --git-common-dir
```

Run `printenv HIMMEL_REPO` first; if it prints a path, that is `<himmel>`, the
checkout's absolute path. Otherwise, inside a himmel checkout, run the line
above and drop the trailing `/.git` from what it prints. Then confirm the
snapshot script is there:

```bash
ls <himmel>/scripts/memory/memory-snapshot.sh
```

If it is missing, stop, and set `HIMMEL_REPO` to a himmel checkout: a pass never
runs without a verified snapshot.

**Command shape.** The guards accept a bare literal absolute path, not a shell
variable or a chain. Type the absolute path wherever a command below shows
`<himmel>`, `<memdir>` (the memory dir) or `<snap>` (the step-5 snapshot
directory): no `$VAR`, no `||` or `&&`, one command per tool call; read each
exit code.

The auto-memory lives at `~/.claude/projects/<project-slug>/memory/`, where
`<project-slug>` is the primary checkout's path with every character outside
`[A-Za-z0-9]` turned into `-`. The `MEMORY.md` already injected into this
session is the authoritative target — do not guess a different store. Three
knobs relocate it: `autoMemoryDirectory` (settings),
`CLAUDE_CODE_PROJECT_DIR_NAME` and `CLAUDE_CONFIG_DIR`. The scripts below
follow only the last one. Locate the directory:

```bash
ls -1 <home>/.claude/projects/*/memory/MEMORY.md
```

(`<home>` = `printenv HOME`, or the `CLAUDE_CONFIG_DIR` path when set.)

If more than one matches, pick the store whose `MEMORY.md` matches the index
loaded in this session (same entries); its directory is `<memdir>`. For a
relocated store, prefix each script call with the literal `MEMDIR=<memdir>`
(an export does not carry across tool calls).

Claude Code loads only the first 200 lines or 25 KB of `MEMORY.md`, whichever
comes first; himmel's routing rules add at most 60 pointer lines of at most 200
characters, and topic files of at most 8192 bytes. Run the step-1 audit before
doing work — a clean one means there may be nothing to compound.

Also inventory stale `*.bak` backups, orphaned sibling stores and remote
stations in the same pass. **Read [references/inventory.md](references/inventory.md)**
for the procedure.

## Runbook

### 1. Inventory
If the store's git log has a `pre-pass <key>` commit without its `memory-compound
<key>` commit, a pass broke off: run step 6's `--lost-lines` against that
snapshot with its explained file, then [close it](references/lost-line-gate.md). Fetch main of the repository this store belongs to, `<repo>` in the brief
(`git -C <repo> fetch origin main`): the readers judge by it. Then run the audit and read its findings (one command per tool call):

```bash
bash <himmel>/scripts/memory/audit-memory-capture.sh --structure
```

```bash
bash <himmel>/scripts/memory/check-memory-truth.sh
```

The audit lists over-cap and unreachable topic files, dead links and wikilinks, and
the load-limit and staleness warnings. The truth
check lists note lines naming a repo path missing on main (`dead-path`),
"wait on" / "sync with" tickets the Jira mirror shows Done (`closed-wait`),
returned corrected lines (`known-wrong`, [format](references/known-wrong-ledger.md))
and retired model ids (`stale-model`); it only reports. Doctor
`C105-memory-truth` counts the same. Hand each listed note to its reader batch.
Then read
`<memdir>/MEMORY.md` and list the topic files (`<memdir>/*.md` bar `MEMORY.md`),
without the sensitive-named ones: a name with secret, token, credential, password,
passwd, keyring or private in it, or key, keys or env as a word. Nobody opens
those, so no glob and no "all files" in a read.
`MEMORY.md` goes to a reader too; the brief says which lines. Each topic file is one fact with frontmatter (`type:` =
`user|feedback|project|reference`). Group the files by theme — environment
traps, harness gotchas, operator conventions, project status, … — so each
batch is coherent. Now run step 5's `take` and `verify`: step 3 already writes.

### 2. Mine (READ-ONLY fan-out)
Dispatch one **read-only** reader subagent per theme group, for a small store too (`general-purpose`,
`sonnet`, medium, first line `ROUTE: research`). Its brief lists the
**explicit file paths** it reads (never "the memory dir" or a glob): a
reader told to find files drifts to the wrong store. A section is a unit; a
unit over about 2 KB splits at paragraph or bullet boundaries. Each reader
follows [references/reader-brief.md](references/reader-brief.md), which you paste
into its prompt. It checks each line against main and returns one row per line that
must change: `wrong`, `open work`, `in the repo`, `repo gap` or `history`, with
evidence. A line with no row stays as it is. For each file it also returns the
durable core in 1–3 lines, with its theme and `[[wikilinks]]`, for step 3.

### 3. Propagation review + Land (single-writer synthesis)
Write the exact text of every protected line the readers returned to
`<snap>-protected.txt`. **Then the rows of step 2, in this order**, each old line
going into the explained file of step 5:

1. `wrong`: write the new line, set `verified:` in the front matter (not in the index)
   (docs/operator-conventions.md), add one `applied` row to the correction ledger
   (`:: wrong: <evidence>, now <new line, or removed>`).
2. `open work`: write it into its home first, an open ticket or the file the next
   session reads; then remove it (`:: open work -> <KEY or absolute path>`). A line
   that is wrong and still open takes this reason alone.
3. `in the repo` (`:: in the repo: <path>`) and `history` (`:: history`): remove, or put the new line.
4. `repo gap`: keep it until its text is on main. If a ticket carries it, write
   `wait for <KEY>: <rule>` (`:: repo gap, waits for <KEY>`); the truth check
   reports that line when the ticket closes.

A note with no line left goes at once, with its index line: nothing in it is left
to find, so no qmd gate applies. An index line that holds a rule or claim of its own
without a row stays, as a bare line without the link.

Then you append each durable learning to the matching reference
note, **deduping against existing curated content** — extend or sharpen an
existing line rather than appending a near-duplicate.

**The propagation review is mandatory, per item, before writing.** Auto-memory
and the luna vault never reach another himmel user; defaulting everything to
luna is the documented failure mode. Classify each durable item:
operator-specific → luna vault; adopter-generic → himmel docs via the normal
worktree → PR flow (**when in doubt, himmel docs**); rule/restriction
candidate → file a ticket for the promotion. Then triage by shape (fact /
directive / invocation) to decide where recall happens. **Read
[references/propagation-review.md](references/propagation-review.md) before
landing anything** — it carries the routing table, the luna-path rules and
the shape triage.

**Hub split (a topic file over 8192 bytes)**: pure move first, see
[references/propagation-review.md](references/propagation-review.md).

### 4. qmd gate — the gate
Re-index the vault and confirm findability **before** any deletion. The
script path is absolute, from the checkout resolved in step 0 (one command per
tool call; the wrapper runs qmd under a deadline):

```bash
bash <himmel>/scripts/lib/qmd-bounded.sh update -c <name>
```

```bash
bash <himmel>/scripts/lib/qmd-bounded.sh embed
```

On exit 124 (the wrapper's 300 s deadline) run it again; only exit 0 passes.

Then spot-check that each landed learning is retrievable — query the collection
you wrote to (`luna` for vault notes, `himmel` for `docs/internals/`) for a
phrase unique to the moved content and confirm it returns the new note. Use the
qmd MCP `query` tool, or `bash <himmel>/scripts/lib/qmd-bounded.sh query -c <name> --min-score 0.5 --intent "<what you seek>" "<phrase>"`. A learning that does not surface is
**not** compounded — fix the note (or its frontmatter) and re-index before
proceeding. No findability → no deletion.

**The flag is `-c` / `--collection` (singular) — `--collections` is not a qmd flag and is
silently ignored**, so a gate run with it searches everything and "confirms" a
false pass. qmd indexes the primary checkouts, not worktrees: content landed
on a branch is findable only after the merges, so steps 5–6 of a fully-branched
pass run as a post-merge follow-up. **Read [references/qmd-gate.md](references/qmd-gate.md)**
for the collection scoping and the split gate.

### 5. Slim `MEMORY.md`
The whole-store snapshot is taken at the end of step 1, before the first write. A session that stops before this step ends
with both checks of step 6 over its own removals and step 7; the post-merge
follow-up takes a new snapshot under its own key before it writes. **Abort the slim if the snapshot did not
write or does not verify**: never edit the index without a recoverable copy.
`<snap>` is `<home>/.himmel/state/memory-snapshots/<YYYY-MM-DD>-<key>`
(`<home>` from `printenv HOME`, `<key>` a short label for the pass, e.g. `slim`);
a non-zero exit from either command aborts the slim. The first take also commits
the store as `pre-pass <key>` and prints that commit (checkpoints omit the flag):

```bash
bash <himmel>/scripts/memory/memory-snapshot.sh take <snap> --pre-pass <key>
```

```bash
bash <himmel>/scripts/memory/memory-snapshot.sh verify <snap>
```

After each step that wrote to the store, take a checkpoint
(`bash <himmel>/scripts/memory/memory-snapshot.sh take <snap>-cp<N>`). To roll
back, pass the **latest** checkpoint, which is what lets restore tell the pass's
own edits from another writer's:

```bash
bash <himmel>/scripts/memory/memory-snapshot.sh restore <snap> --expect <snap>-cp<N>
```

**Record every line you rewrite, trim or delete as you edit** (index lines,
topic-file trims, body lines of deleted topic files), one
`<the exact old line> :: <reason, where the fact now lives>` entry per line, in
`<snap>-explained.txt` (Write tool); step 6 runs the gate with it. **Read
[references/lost-line-gate.md](references/lost-line-gate.md)** for the format
and for restore conflicts.

Then, in the index — matching the shipped post-migration format (`- [Title](topic.md) — <keyword hooks>` for facts; a bare `- <directive>` line for directives):
- **Drop** `history` entries; an entry with open work gets its home first (step 3).
- The lines in `<snap>-protected.txt` stay byte for byte, here and in step 6: never
  reword, shorten or drop one. A post-merge follow-up takes the file the first
  session's last message names.
- **Fact-shaped** entry → collapse to a **routing line ≤200 chars**:
  `- [Title](topic.md) — <keyword hooks>`. **Keep the `[Title](topic.md)`
  link**: it is the route to the topic file.
  The hooks are a short comma-list of symptom keywords, **not** inlined bodies —
  bodies live in the topic file, never in the index line.
  **If the keyword-hook list would push the line past 200 chars, split the
  theme** — carve the overflowing domain into its own topic file + routing line;
  do not drop keywords and do not chain ~24 gotchas onto one fat line.
- **Fact-shaped, graduated to an adopter himmel doc** (its topic file is deleted
  in step 6) → `- <keyword hooks> → docs/internals/<doc>.md`. Use a **bare
  repo-relative path, not `[…](topic.md)` link form** — the step-6 audit counts
  `[title](file.md)` links, so a bare path is (correctly) ignored.
- **Directive-shaped** entry → a resident bare `- <directive> …` line ≤200 chars
  (no topic-file link; it must fire unprompted — see the shape triage in step 3).
- **Compound is not exempt from `guard-memory-capture.sh`** and
  must **not** be launched with its bypass (`MEMORY_CAPTURE_OK=1`) set. The snapshot
  script's restore writes through the shell and needs no bypass; only a hand
  restore through the Write tool does, in a separate session. If a legitimate multi-host fold exceeds the 400B growth cap
  in one write, use the narrow waiver (growth cap relaxed only when *every* line
  passes the 200-char rule), never a blanket bypass.

### 6. Trim topic files; delete only when fully graduated (after the gate)

**Graduate, do not delete a fact you can only recall by symptom.** The topic
file is the primary (tier-2) recall path, and folding a fact to luna is a
tier-3 durability/propagation copy — **not** a reason to delete its topic file.
Delete a topic file **only** when its content is reachable *without* a symptom
qmd query: it graduated to an **adopter-generic himmel doc** (qmd-findable in
the `himmel` collection *and* path-addressable), or its fact is fully carried by
a **resident** directive line. For a fact whose only home is a `luna` note,
**keep a trimmed topic file** (routing line + the distilled body) rather than
deleting it.

For each remaining topic file whose durable content is **confirmed findable**
(step 4), whose index entry is now a pointer (step 5), and which has **fully
graduated to an adopter-generic himmel doc or resident directive** per the guard
above, delete it:

```bash
rm <memdir>/<compounded-topic>.md
```

**Post-slim gate — no dangling links, nothing lost.** After the deletions, every
`[Title](file.md)` link in the store must point at a file that still exists, and
every topic file must be reachable from `MEMORY.md`. Run the audit
and the lost-line check against the pre-pass snapshot with the explained-drops
file from step 5 (one command per tool call; drop `--explained` and its file
when the pass recorded no entry):

```bash
bash <himmel>/scripts/memory/audit-memory-capture.sh --structure
```

```bash
bash <himmel>/scripts/memory/audit-memory-capture.sh --lost-lines <snap> --explained <snap>-explained.txt
```

A `DEAD LINK:` or `DEAD WIKILINK:` line means a topic file was deleted (fully
graduated) but an entry still links it — rewrite that entry to point at where
the fact now lives: `- <hook> → docs/internals/<doc>.md` for an adopter-graduated
fact (a bare repo-relative path, **not** in `[…](…)` link form, so the audit
ignores it), or fold it into a resident directive line (drop the dead
`[…](file.md)` link), then re-run. `--lost-lines` with `--explained` prints only unexplained lines: add an entry for
history dropped on purpose, content findable elsewhere or a line another session
corrected; restore a real loss.
A clean `--structure` and a `--lost-lines` exit 0 are both required.

Leave any file you could not confidently compound (ambiguous, or a
reader's doubt) in place — partial progress is fine and safe. Adopter-generic
items whose docs PR has not merged yet also stay (topic file or collapsed
pointer line) until the post-merge `himmel`-collection re-index finds them
(step 4 caveat). Keep the
snapshot directories until the operator accepts the change they back, then they
can be removed.

### 7. Commit the pass
When both gates are clean (or the pass stops early), commit the store on top of
`pre-pass <key>`: [references/lost-line-gate.md](references/lost-line-gate.md).
The last message names `<snap>-protected.txt` and lists every `wrong` line, old and new, every `open work` line's home, every `repo gap`, every doubt
and, when `--structure` prints `skipped-sensitive` above 0, that number and the names
of the deleted files: a link to one inside such a note is not checked.

## Lesson provenance carry

A mined memory that qualifies as a **lesson** carries its provenance forward:
a trailing `^lesson:<id>` anchor on the landed line, a record appended to the
vault's `lessons.jsonl`, and a `validate-lesson.mjs --capture` PASS **before
step 6 deletes any source topic file** (no PASS, no deletion). **Read
[references/lesson-provenance.md](references/lesson-provenance.md)** for the
exact fields and command.

## When you are building this skill vs running it

This SKILL.md *defines* the compaction. When you are developing the skill (not
running a real compaction), do **not** delete or rewrite any real `MEMORY.md`
topic file.

## Optional: monthly safety-net nudge

A monthly reminder may **nudge, never auto-run** — the pass needs judgement
([references/monthly-nudge.md](references/monthly-nudge.md)).

## Reference

- Lesson provenance schema + validator: [`docs/internals/lesson-provenance.md`](../../../../../docs/internals/lesson-provenance.md).
