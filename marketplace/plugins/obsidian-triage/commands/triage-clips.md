---
allowed-tools: Bash, Glob, Grep, Read, Edit, Write
description: Triage pass over Clippings/ — summarize, tag, suggest related notes, extract action items, mark processed. Use for the pipeline's triage stage.
argument-hint: "[vault-path] [--dry-run] [--limit N]"
---

## Your task

Run an autonomous triage pass over the vault's `Clippings/` folder. Default: process every unprocessed clip. With `--dry-run`: report what would change, write nothing. With `--limit N`: stop after N clips (useful for first-time calibration runs).

### Concurrency contract (read this BEFORE every run)

This command is NOT safe while Obsidian has the vault open AND the user is actively editing files in `Clippings/` or today's daily note. Obsidian's auto-save races against the agent's writes — last write wins, mutations vanish silently. There is no reliable cross-platform IPC to detect Obsidian holding a file open.

At the start of every run, print this line so the user can interrupt if needed:

```
triage-clips: assumed-safe (Obsidian not editing Clippings/ or today's daily note). If Obsidian is open with these files, abort now (Ctrl-C).
```

### `--dry-run` hard gate

If `--dry-run` is passed, set `DRY_RUN=1` for the entire run. **Every phase below that would invoke `Edit` or `Write` MUST first check `DRY_RUN`.** When `DRY_RUN=1`, the agent MUST NOT call `Edit` or `Write` at all — only `Read`, `Glob`, `Grep`, and read-only `Bash` (e.g., `date +%Y-%m-%d`).

If at any point the agent realizes it has called `Edit` or `Write` while `DRY_RUN=1`, abort immediately with:
```
triage-clips: DRY-RUN CONTRACT VIOLATION — write executed during --dry-run; report this as a bug.
```
Exit non-zero.

### Logging contract

Every per-clip outcome MUST emit exactly one line to stdout BEFORE the final summary, in one of these formats:

- Success (phases 1–7 + move): `✓ <clip-filename.md> — {summary-len}c summary, {N} tags, {M} related, {K} actions → daily, promotion → <folder> → _evidence/, {L} links rewritten`
- Skip: `⊘ <clip-filename.md> — skipped (<phase>): <reason>`
- Where `<phase>` is one of: `phase-0-baseline`, `phase-1-read`, `phase-2-summary`, `phase-3-tags`, `phase-4-related`, `phase-5-actions`, `phase-6-promotion`, `phase-7-mark`, `phase-8-move`, `frontmatter`.

The `{L}` count in the success line is the number of link occurrences rewritten across all inbound files during Phase 8. The ✓ line is emitted when Phase 8 completes, OR when Phase 8 is deliberately held at step 0 by `ig_media_pending` — in which case the line MUST carry the `→ stays in inbox (ig_media_pending), evidence_pending set` segment, because ✓ then means "Phases 1-7 are done and final", never "this clip owes nothing". If Phase 8 fails mid-way, the clip logs `⊘ … skipped (phase-8-move): …; will resume next run (evidence_pending set)` instead and counts toward `M` (forward-only — see Phase 8). A held clip is counted in `N` but is ALSO counted in the `K clips still owe Phase 8` line below — the two counts answer different questions ("was this clip triaged?" vs "does it still owe a move?"), and a held clip is legitimately yes to both. Never let a ✓ stand alone as evidence that no debt remains.

The final summary MUST count: `triage-clips: N processed, M skipped. (See ✓ / ⊘ lines above.)` — and `M` MUST equal the number of `⊘` lines. If they disagree, that's a bug — abort with a clear error. When any clip still carries `evidence_pending: true` after the pass (a skipped drain, a failed Phase 8, or an active `ig_media_pending` hold), append one more line: `triage-clips: K clips still owe Phase 8 (evidence_pending)` — undrained debt is reported, never silent.

### Date substitution rule (applies everywhere a date appears below)

Wherever you see the literal token `YYYY-MM-DD` in instructions below — including inside YAML examples and HTML comments embedded in clip annotations — substitute the actual output of `date +%Y-%m-%d`. **Do NOT write the literal string `YYYY-MM-DD` into any file.** Capture today's date ONCE at the start of the run (e.g., `TODAY=$(date +%Y-%m-%d)`) and reuse.

### Resolve vault path (cross-platform: Linux / macOS / Windows-Git-Bash)

1. If `$1` is a directory, use it. Accept any form: Linux/macOS absolute (`/home/user/luna`, `/Users/user/Documents/luna`), Windows absolute via Git Bash (`/c/Users/user/Documents/luna` or `C:/Users/user/Documents/luna`), or `~/Documents/luna` (expands per shell on every platform).
2. Else if `$OBSIDIAN_VAULT_PATH` is set and exists, use that.
3. Else try `~/Documents/luna` (Luna default — the canonical Luna vault path per himmel `docs/setup/new-machine.md` §5). On Windows-Git-Bash this resolves to `/c/Users/<user>/Documents/luna`; on Linux/macOS to `/home/<user>/Documents/luna` or `/Users/<user>/Documents/luna`.
4. If none found, exit 1 with: `triage-clips: vault path not found; pass as $1 or set OBSIDIAN_VAULT_PATH`.

**Cross-platform path handling:**
- All `find` / `grep` / `cat` invocations MUST use forward-slash paths (`/`). Git Bash for Windows accepts forward slashes natively; the agent should NOT convert to backslashes even for Windows.
- File paths containing spaces (common in Luna: `Sample tweet by jane.md`) MUST be quoted in every bash invocation. `"$vault/Clippings/$clip"` NOT `$vault/Clippings/$clip`.
- The `Edit` and `Write` tools take absolute paths in either Windows (`C:\Users\...`) or POSIX form (`/c/Users/...`) — both work. Prefer forward-slash form for portability in command output / logs.
- File names with non-ASCII chars (Unicode titles): handled by the underlying tools — no special treatment needed, just keep them quoted.

Verify `<vault>/Clippings/` exists (using the same path form throughout the run). If not, exit 0 with: `triage-clips: no Clippings/ folder — nothing to triage`.

### G-8 — Harvest-completion gate (no stage runs on a dead harvest) — run FIRST after vault resolution

triage-clips consumes harvest output (`harvested_at` + the `## Harvested content` body). A hard-killed `/harvest-clips` mid-run leaves that state partial — running triage against it corrupts downstream output. Before scanning:

If `<vault>/.harvest.done` does not exist: abort with `triage-clips: upstream harvest incomplete — <vault>/.harvest.done not found; run /harvest-clips first.` Exit 2. No date-freshness check: G-2 invalidates the marker at the START of every harvest run, so its mere presence already means "the most recent harvest that started finished cleanly" — a night where harvest exits early without running (bank-threshold skip) leaves yesterday's marker valid, and that is correct.

No operator override flag — keep it minimal; re-running `/harvest-clips` clears the gate.

### Scan for unprocessed clips

**Read on demand:** At the point this runbook reaches the scan (the `fm_true` control-marker predicate is defined there and is reused by every scan; the zero-count exit rule that follows stays here). Read `<plugin>/references/triage-clips/scan-unprocessed.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Do NOT exit here on a zero count.** The exit decision belongs after the
Phase-8 debt drain below, because the two sets are independent: a night with
zero *unprocessed* clips can still have clips owing a Phase-8 completion.
Exiting on the unprocessed count alone would skip the drain in exactly the
pure-debt state it exists for — the holds clear, no new clips arrive that
night, and the debt stays unpaid.

### Phase-8 debt drain (a clip owing Phase 8 must not stay stuck in the inbox)

**Read on demand:** Run this drain at the point this runbook reaches it (before the per-clip loop, in every run including `--dry-run`, which previews it per the reference; a drain-only pass may skip Phase 0). Read `<plugin>/references/triage-clips/phase-8-debt-drain.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Phase 0 — Build vault index (run ONCE before the per-clip loop)

**Read on demand:** Once, before the per-clip loop (a drain-only pass may skip it). Read `<plugin>/references/triage-clips/phase-0-vault-index.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Per-clip workflow

For each unprocessed clip:

**Fan-out (subagents) — `triage-mark-processed.py`, no other route (so subagents keep the stale-read check and the move).**
If you split
the per-clip loop across subagents, each subagent brief MUST include this rule
verbatim: *track `LAST_WRITE_SHA` (64-hex SHA256 of the clip after your own last
write), and mark + move each clip ONLY with
`python3 "<plugin>/tools/triage-mark-processed.py" "<vault>" "<clip>" --expect-sha "$LAST_WRITE_SHA"`
(plus `--summary-basis url-only` when the summary is URL-only); never edit
`processed:` / `evidence_*` keys by hand, never move a clip yourself, never
write a helper script that does either, and return the tool's result line for
every clip.* Give each subagent a disjoint clip list. Phase 5's daily-note write
and the end-of-pass steps stay with the parent (one writer per file). A
subagent that cannot run the tool returns the clip as unfinished; it does not
improvise.

**Phases 1–5 — Read + baseline capture, Summarize, Tag inference, Related Notes inference, Action item extraction.**

**Read on demand:** For every clip, at the start of the per-clip workflow, before Phase 6 (it also holds the injection-suspect metadata-only handling, which applies to flagged clips across Phases 2-5). Read `<plugin>/references/triage-clips/phases-1-5-annotate.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 6 — Promotion candidate annotation.**

**Read on demand:** In the per-clip workflow, for every clip, after Phase 5. Read `<plugin>/references/triage-clips/phase-6-promotion.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 7 — Mark processed (with stale-read guard + placement contract) — through `tools/triage-mark-processed.py`, never by hand.**

**Read on demand:** For every clip, after Phase 6, BEFORE making the call — the call continues straight into Phase 8, so also read the Phase 8 reference named below first. A clip is marked processed ONLY through `triage-mark-processed.py` — never by hand. Read `<plugin>/references/triage-clips/phase-7-mark-processed.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 8 — Move to evidence pool (runs ONLY after Phase 7 successfully marked `processed: true`) — inside the same `triage-mark-processed.py` call.**

**Read on demand:** Load this together with Phase 7's reference, BEFORE the Phase 7 call, because that call executes Phase 8 (under `--dry-run` it writes nothing and still emits Phase 8's `⊘` line). The move itself happens only for a clip Phase 7 marked `processed: true`; never before. Read `<plugin>/references/triage-clips/phase-8-evidence-move.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Daily timeline (runs ONCE after the per-clip loop)

**Read on demand:** Once, after the per-clip loop has finished. Read `<plugin>/references/triage-clips/daily-timeline.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Tracking

After the run, append one line to `<vault>/log.md` (if it exists), substituting `TODAY`:
```
## [TODAY] triage-clips | Processed N clips: X newly tagged, Y action items → daily note, Z promotion candidates flagged
```

### Update hot.md (the Tier-2 hot cache)

After Tracking, update the pipeline-owned `## Pipeline Digest` section of `<vault>/hot.md` (the Tier-2 hot cache — see the vault `_CLAUDE.md` "Active Context" section). **Never rewrite the whole file**: `## Active Context` and every other section belong to agents and stay byte-identical. Write the refreshed digest body (Last Updated / Key Recent Facts / Recent Changes / Active Threads reflecting this run, under `###` headings — a `## ` heading would end the section; under ~300 words) to a temp file, then run `bash <vault>/scripts/hot-digest.sh <vault> <temp-file> TODAY`. It replaces only the digest section and refreshes the frontmatter `updated:` line when one exists. If `<vault>/scripts/hot-digest.sh` is missing, skip this update (never rewrite the file) and tell the operator to run `/luna-upgrade`. Skip when `DRY_RUN=1` or `hot.md` does not exist.

### Notes for the agent

- **Skill invocations**: when this runbook says "use the `obsidian:obsidian-markdown` skill" or "use the `claude-obsidian:wiki-query` skill", invoke them via the `Skill` tool with the literal name as the `skill` argument. Do NOT write `[[skill-name]]` wikilink syntax into any file or treat it as a skill reference — that's vault-link syntax, not skill-invocation syntax.

- **For OFM syntax** (wikilinks, callouts, properties): prefer the `obsidian:obsidian-markdown` skill if installed. If the user has only the conservative subset installed (no `obsidian:` plugin), use this fallback: `[[link-target]]` for wikilinks, `> [!note]\n> body` for callouts, YAML frontmatter for properties. Do NOT invent syntax beyond this subset — if uncertain, write plain markdown and log `triage-clips: <clip> — used plain markdown for OFM construct (install kepano/obsidian-skills for full OFM support)`.

- **For richer link-graph traversal in Phase 4**: prefer the `claude-obsidian:wiki-query` skill if installed. Otherwise use the grep-based proximity described above.

- This command is autonomous by design. Do NOT ask the user for confirmation between phases or per clip — the design contract is "runs end-to-end and reports."

- All writes preserve the original clip body. Never overwrite the source URL, the clipped content, or fields the user has manually edited (the Phase 7 stale-read guard enforces this).
