---
name: memory-compound
description: Use when memory nears the first 200 lines or 25 KB, whichever comes first — compound it into qmd notes
---

# memory-compound — distil auto-memory into searchable substrate

Lean-invoke skill. Run it when `MEMORY.md` approaches its load limit (the
first 200 lines or 25 KB, whichever comes first — Claude Code loads no more of
the index) or when `audit-memory-capture.sh --structure` reports an over-cap
topic file. The session-load size-limit warning and the SessionStart
index-state notice are the natural cues. It encodes the by-hand 56KB → 16KB compaction as ONE pass. Do **not**
wire this as an
always-on hook — the classification (durable vs disposable), dedupe, and
placement are judgement-heavy, which is exactly why it sits at the
lean-invoke layer.

The documented move it automates: [`docs/luna/compounding.md` §"A second loop:
auto-memory → vault"](../../../../../docs/luna/compounding.md#a-second-loop-auto-memory--vault).

## Safety rails — read first

These are non-negotiable. The pass is zero-loss **only** if you keep this order.

1. **Read-many, write-once (single-writer rule).** Fan out reader subagents
   **READ-ONLY** to mine the topic files in parallel. Exactly ONE writer (you,
   the parent) appends synthesized content to the vault. Never fan parallel
   writes at a shared note. (Single-writer rule: root `CLAUDE.md`.)
   **All landings go on a BRANCH in a worktree — vault AND repo** (operator
   directive 2026-07-14): himmel docs through the normal worktree → PR flow,
   and vault notes via a vault worktree on a `chore/memory-compound-<date>`
   branch (`git -C <vault> worktree add <path-outside-vault> -b <branch>`),
   committed + pushed, and merged by the OPERATOR after review. The vault is
   a single-writer personal repo with no PR gate by design (the
   `.single-writer` convention in root `CLAUDE.md`) — the branch + operator
   merge IS its review step; himmel-side landings keep the full PR + approval
   flow. Never write the live vault checkout or main directly — the branch is
   about trackability and reviewable merges, not parallelism.
2. **Land before you trim.** Append the durable learning to its vault note
   BEFORE you touch `MEMORY.md`, and trim `MEMORY.md` BEFORE deleting any topic
   file.
3. **qmd gate before any deletion.** Re-index (`qmd update` + `qmd embed`) and
   spot-check that the moved content is findable. Delete a topic file **only**
   after its content is confirmed searchable in the vault. No gate pass → no
   deletion.
4. **Snapshot first.** Before the first write, `memory-snapshot.sh take` copies
   the whole store (index and every topic file) and a checkpoint follows each
   step (step 5 of the runbook), so an interrupted or wrong pass rolls back
   without clobbering another writer's edits. If the script is not found, stop:
   never run a pass without a verified snapshot.
5. **Status is disposable, not durable.** PR numbers, "merged", ticket state,
   dates → drop them (already recoverable from Jira, git history, and the
   `sessions/` captures). Only the reusable gotcha / decision compounds.
6. **Run in a DEDICATED session.** A hurried inline trim loses recall hooks,
   and the judgement (what compounds, what is disposable) deserves its own
   context. When the size warning fires mid-task: note it, finish the task,
   run the `himmel-ops:memory-compound` skill in its own session. (Adding a genuinely NEW entry
   mid-task stays fine.) **Cache cost is small, not a reason to defer** — still
   batch the edits into ONE pass; measurement in
   [references/cache-cost.md](references/cache-cost.md).
7. **Memory does not propagate — adopter-generic learnings MUST land in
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
`[A-Za-z0-9]` turned into `-`. The `MEMORY.md` already injected into THIS
session is the authoritative target — do not guess a different store. Three
documented knobs relocate it: `autoMemoryDirectory` (settings),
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
for the procedure (a remote host that is unreachable is a WARN, never a
silent skip; skip cleanly when the station registry is absent).

## Runbook

### 1. Inventory
Run the audit and read its findings (one command per tool call):

```bash
bash <himmel>/scripts/memory/audit-memory-capture.sh --structure
```

```bash
bash <himmel>/scripts/memory/check-memory-truth.sh
```

The audit lists over-cap topic files, unreachable files, dead `[title](file.md)` links
and dead `[[wikilinks]]`, and the load-limit and staleness warnings. The truth
check lists each note line naming a repo path missing on main (`dead-path`) and
each "wait on" / "sync with" ticket the Jira mirror shows Done (`closed-wait`);
it only reports. Hand each listed note to its reader batch: the synthesis
corrects it against main, keeps the old fact as a line starting
`Incident YYYY-MM-DD:` (the check skips its paragraph), and sets `verified:` in its
front matter (docs/operator-conventions.md). The doctor shows the same count as
`C105-memory-truth`. Then read
`<memdir>/MEMORY.md` and list the topic files (`<memdir>/*.md`, excluding
`MEMORY.md`). Each topic file is one fact with frontmatter (`type:` =
`user|feedback|project|reference`). Group the files by theme — environment
traps, harness gotchas, operator conventions, project status, … — so each
reader gets a coherent batch.

### 2. Mine (READ-ONLY fan-out)
Dispatch one **read-only** reader subagent per theme group (`general-purpose`,
`sonnet`, medium, first line `ROUTE: research`). Its brief lists the
**explicit file paths** it reads (never "the memory dir" or a glob): a
reader told to find files drifts to the wrong store. A section is a unit; a
unit over about 2 KB splits at paragraph or bullet boundaries. Each reader
reads its topic files and returns, per file, a structured verdict:

- **durable gotcha / decision** — the reusable learning, distilled to 1–3
  lines, plus the theme it belongs to, any `[[wikilinks]]` it already
  carries, and its **propagation class** — operator-specific vs
  adopter-generic (the step-3 review makes the final call). (Compoundable.)
- **pure status** — ephemeral (PR/ticket/date/"merged"). (Droppable, no
  synthesis.)
- **mixed** — durable core + status chrome; return only the durable core.

Readers write nothing.

### 3. Propagation review + Land (single-writer synthesis)
You (the one writer) append each durable learning to the matching reference
note, **deduping against existing curated content** — extend or sharpen an
existing line rather than appending a near-duplicate.

**The propagation review is mandatory, per item, BEFORE writing.** Auto-memory
and the luna vault never reach another himmel user; defaulting everything to
luna is the documented failure mode. Classify each durable item:
operator-specific → luna vault; adopter-generic → himmel docs via the normal
worktree → PR flow (**when in doubt, himmel docs**); rule/restriction
candidate → file a ticket for the promotion. Then triage by SHAPE (fact /
directive / invocation) to decide where recall happens. **Read
[references/propagation-review.md](references/propagation-review.md) before
landing anything** — it carries the routing table, the luna-path rules and
the shape triage.

**Hub split (a topic file over 8192 bytes).** A keyword match reads the whole
topic file, so an over-cap file becomes a hub plus sub-files:

- Each sub-file is at most about 5 KB (never over 8192 bytes), lives flat in the
  memory dir (no subdirectories), carries its own frontmatter, and is linked
  from the hub as `[title](file.md)`.
- Take the step-5 snapshot first. Do a **pure move first**: sections go to
  sub-files verbatim, and the audit shows no lost line
  (`bash <himmel>/scripts/memory/audit-memory-capture.sh --lost-lines <snap>`).
  Only then strip status chrome (PR numbers, dates, "merged") in a second step.
- A section is a unit and moves whole; one over about 2 KB splits at paragraph
  or bullet boundaries.

### 4. qmd gate — THE GATE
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

**The flag is `-c` / `--collection` (singular) — `--collections` is NOT a qmd flag and is
silently ignored**, so a gate run with it searches everything and "confirms" a
false pass. qmd indexes the PRIMARY checkouts, not worktrees: content landed
on a branch is findable only after the merges, so steps 5–6 of a fully-branched
pass run as a post-merge follow-up. **Read [references/qmd-gate.md](references/qmd-gate.md)**
for the collection scoping and the split gate.

### 5. Slim `MEMORY.md`
Snapshot the whole store before the first write of the pass; snapshots are kept
until the change they back is accepted. **Abort the slim if the snapshot did not
write or does not verify**: never edit the index without a recoverable copy.
`<snap>` is `<home>/.himmel/state/memory-snapshots/<YYYY-MM-DD>-<key>`
(`<home>` from `printenv HOME`, `<key>` a short label for the pass, e.g. `slim`);
a non-zero exit from either command aborts the slim:

```bash
bash <himmel>/scripts/memory/memory-snapshot.sh take <snap>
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
- **Drop** pure-status entries outright.
- **Fact-shaped** entry → collapse to a **routing line ≤200 chars**:
  `- [Title](topic.md) — <keyword hooks>`. **KEEP the `[Title](topic.md)`
  link** — it is the native route to the tier-2 topic file the D7 read-protocol
  reads first (root `CLAUDE.md`: "read the theme topic file its keyword names").
  The hooks are a short comma-list of symptom keywords, **not** inlined bodies —
  bodies live in the topic file, never in the index line.
  **If the keyword-hook list would push the line past 200 chars, SPLIT the
  theme** — carve the overflowing domain into its OWN topic file + routing line;
  do NOT drop keywords and do NOT chain ~24 gotchas onto one fat line. This binds
  compound's OWN output: the 2026-07-16 pass emitted a 1,472-char line — that
  line *is* the store, which `context-architecture.md` forbids.
- **Fact-shaped, graduated to an adopter himmel doc** (its topic file is deleted
  in step 6) → `- <keyword hooks> → docs/internals/<doc>.md`. Use a **bare
  repo-relative path, NOT `[…](topic.md)` link form** — the step-6 audit counts
  `[title](file.md)` links, so a bare path is (correctly) ignored, and there is
  no local topic file for it to point at.
- **Directive-shaped** entry → a resident bare `- <directive> …` line ≤200 chars
  (no topic-file link; it must fire unprompted — see the shape triage in step 3).
- **Compound is NOT exempt from `guard-memory-capture.sh`** and
  must **not** be launched with its bypass (`MEMORY_CAPTURE_OK=1`) set — that
  would reduce it to prose-governed, the layer this design rejects. The snapshot
  script's restore writes through the shell and needs no bypass; only a hand
  restore through the Write tool does, in a separate session. If a legitimate multi-host fold exceeds the 400B growth cap
  in one write, use the narrow waiver (growth cap relaxed only when *every* line
  passes the 200-char rule), never a blanket bypass.

The goal is an index back under budget where every routing line is ≤200 chars
and resolves to where the fact lives: a kept, trimmed topic file (the common,
deterministic recall path), or — for an adopter-graduated fact — the himmel doc
that now carries it. Durable content is additionally graduated to luna/himmel
for durability + reach.

### 6. Trim topic files; delete only when fully graduated (after the gate)

**Graduate, do NOT delete a fact you can only recall by symptom.** The 2026-07-17 spike measured symptom-shaped qmd recall at
**4/10** even inside a scoped collection, while reading the
theme topic file the routing line names is **3/3 deterministic**. So the topic
file is the primary (tier-2) recall path, and folding a fact to luna is a
tier-3 durability/propagation copy — **not** a reason to delete its topic file.
Delete a topic file **only** when its content is reachable *without* a symptom
qmd query: it graduated to an **adopter-generic himmel doc** (qmd-findable in
the `himmel` collection *and* path-addressable), or its fact is fully carried by
a **resident** directive line. For a fact whose only home is a `luna` note,
**keep a trimmed topic file** (routing line + the distilled body) rather than
deleting it. (The full fold-and-trim semantics + the inverted orphan-topic-file
audit run separately from this pass; this guard is the safe floor.)

For each remaining topic file whose durable content is **confirmed findable**
(step 4), whose index entry is now a pointer (step 5), AND which has **fully
graduated to an adopter-generic himmel doc or resident directive** per the guard
above, delete it:

```bash
rm <memdir>/<compounded-topic>.md
```

**Post-slim gate — no dangling links, nothing lost.** Same discipline as the
step-4 qmd gate: a check, not a hope. After the deletions, every
`[Title](file.md)` link in the store must point at a file that still exists, and
every topic file must be reachable from `MEMORY.md` — a link to a just-deleted
topic file is exactly the drift this guard catches. Run the audit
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
status dropped on purpose or content findable elsewhere, restore a real loss.
A clean `--structure` and a `--lost-lines` exit 0 are both required.

Leave any file you could not confidently compound (ambiguous, still-active
project state) in place — partial progress is fine and safe. Adopter-generic
items whose docs PR has not merged yet also stay (topic file or collapsed
pointer line) until the post-merge `himmel`-collection re-index finds them
(step 4 caveat). Keep the
snapshot directories until the operator accepts the change they back, then they
can be removed.

## Lesson provenance carry

A mined memory that qualifies as a **lesson** carries its provenance forward:
a trailing `^lesson:<id>` anchor on the landed line, a record appended to the
vault's `lessons.jsonl`, and a `validate-lesson.mjs --capture` PASS **before
step 6 deletes any source topic file** (no PASS, no deletion). **Read
[references/lesson-provenance.md](references/lesson-provenance.md)** for the
exact fields and command.

## When you are BUILDING this skill vs RUNNING it

This SKILL.md *defines* the compaction. When you are developing the skill (not
running a real compaction), do **not** delete or rewrite any real `MEMORY.md`
topic file — you are shipping the runbook, not executing it.

## Optional: monthly safety-net nudge

A monthly reminder may **nudge, never auto-run** — the pass needs judgement
([references/monthly-nudge.md](references/monthly-nudge.md)).

## Reference

- Documented pass: [`docs/luna/compounding.md`](../../../../../docs/luna/compounding.md#a-second-loop-auto-memory--vault).
- Worked precedent: the by-hand 56KB → 16KB compaction this automates.
- Lesson provenance schema + validator: [`docs/internals/lesson-provenance.md`](../../../../../docs/internals/lesson-provenance.md).
