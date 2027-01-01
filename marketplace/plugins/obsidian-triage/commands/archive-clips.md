---
allowed-tools: Bash, Glob, Grep, Read, Edit, Write
description: Archive pass (clipper stage 4) — move fully processed clips to Clippings/_done/, rewriting inbound links. Use for the pipeline's archive stage.
argument-hint: "[vault-path] [--dry-run] [--limit N]"
---

## Your task

Run an autonomous ARCHIVE pass over the vault's `Clippings/` folder. The **inbox now drains at TRIAGE** (triage moves processed clips to `Clippings/_evidence/`); with the 3-state model, graduation to `Clippings/_done/<YYYY-MM>/` is now **optional terminal housekeeping / de-clutter — not the inbox drainer**. A default run graduates **~nothing** after Phase 1: eligible clips have already been moved to `_evidence/` (excluded from archive's scans by the evidence-pool scan guards), so few top-level stragglers remain. Archive **never reads / never graduates** `Clippings/_evidence/` — the pool is owned by triage and synthesize. Also (re)generate `Clippings/_deferred.md` — the running list of work the pipeline logged but deliberately did not do.

This is **Stage 4** of the clipper pipeline (HARVEST → TRIAGE → SYNTHESIZE → **ARCHIVE**). Run it AFTER `/synthesize-clips`, because the graduation gate (for any stragglers still at the top-level inbox) depends on synthesis pages existing and wikilinking their evidence clips.

**Deferred Phase-2 opt-in:** when `promoted_to:` is set on a fully-absorbed evidence clip by Phase-2 code, a future `--graduate-absorbed` flag will graduate it from `_evidence/` to `_done/`; that path is not built in Phase 1 (no clip carries `promoted_to:` yet).

Default: process every eligible clip. With `--dry-run`: report the move + link-rewrite + dedup plan and the `_deferred.md` it would write, touch nothing. With `--limit N`: stop after N graduations (calibration runs).

### Concurrency contract (read this BEFORE every run)

NOT safe while Obsidian has the vault open AND the user is editing `Clippings/`, `_synthesis/`, or today's daily note. This command MOVES files and REWRITES wikilinks across many notes — the race window spans the whole vault, not one folder. At the start of every run, print:

```
archive-clips: assumed-safe (Obsidian not editing the vault). This pass MOVES clips and REWRITES links across notes. If Obsidian is open on these files, abort now (Ctrl-C).
```

### `--dry-run` hard gate

If `--dry-run` is passed, set `DRY_RUN=1` for the entire run. **Every phase below that would invoke `Edit` or `Write` (including the file move and the `_deferred.md` write) MUST first check `DRY_RUN`.** When `DRY_RUN=1`, the agent MUST NOT call `Edit`/`Write` and MUST NOT move any file — only `Read`, `Glob`, `Grep`, read-only `Bash`.

If the agent realizes it mutated anything while `DRY_RUN=1`, abort immediately with:
```
archive-clips: DRY-RUN CONTRACT VIOLATION — write/move executed during --dry-run; report this as a bug.
```
Exit non-zero.

### Logging contract

Every per-clip outcome MUST emit exactly one line to stdout BEFORE the final summary:

- Graduated: `✓ <clip-filename.md> — graduated → Clippings/_done/<YYYY-MM>/, {L} inbound links rewritten`
- Skip (not eligible): `⊘ <clip-filename.md> — skipped (not-eligible): <missing — harvested_at | processed | in-synthesis>`
- Skip (stuck): `⊘ <clip-filename.md> — skipped (stuck): <evidence_pending — triage drains it | legacy, needs manual Phase 8 | not synthesis-cited, never moved to _evidence/>; NOT a retry-next-run skip, listed in _deferred.md § Stuck in inbox` — emitted for every Phase 2 stuck-in-inbox clip INSTEAD of the generic `(not-eligible)` line; counts toward `S`.
- Skip (dedup): `⊘ <clip-filename.md> — skipped (dedup): canonical URL matches <[[…done clip]] | sibling in batch>; left in inbox for operator`
- Skip (collision): `⊘ <clip-filename.md> — skipped (collision): <dest path> already exists and differs; left in inbox`
- Failed: `✗ <clip-filename.md> — failed (<phase>): <reason>; reverted`

The final summary is two lines (three when any clip is stuck):
1. `archive-clips: N graduated, D deduped, S skipped, F failed. (See ✓ / ⊘ / ✗ lines above.)` — `N`/`D`/`S`/`F` MUST equal the count of `✓` / `⊘`(dedup) / `⊘`(other) / `✗` per-clip glyph lines respectively. If they disagree, abort with a clear error.
2. `archive-clips: _deferred.md written with <X> fan-out, <Y> tail-skipped, <Z> safety entries.` — `X`/`Y`/`Z` are the entry counts written into `_deferred.md` in Phase 5 (sourced from external records, NOT from per-clip glyph lines), so this line is NOT cross-checked against the glyphs.
3. Only when ≥1 clip was logged `(stuck)`: `archive-clips: <T> stuck in inbox (structurally ineligible, will not clear by re-running) — see _deferred.md § Stuck in inbox.` — `T` MUST equal the count of `(stuck)` lines. This keeps a quiet `0 graduated, S skipped, 0 failed` from reading as a healthy no-op while clips are stuck.

Exit codes:
- 0: all eligible clips graduated or correctly skipped; `_deferred.md` written
- 1: usage / input error (bad vault path, conflicting flags)
- 2: env unusable (vault not found, lock contention)
- 3: refused under headless claude (the no-headless-claude rule)
- 4: partial — ≥1 clip failed mid-move and was reverted; re-run to retry
- 5: catastrophic — aborted mid-run; state file written for next run

### Date substitution rule

Wherever `YYYY-MM-DD` or `TODAY` appears, substitute `$(date +%Y-%m-%d)`. Capture once: `TODAY=$(date +%Y-%m-%d)`. The per-clip destination month `<YYYY-MM>` is derived from EACH CLIP's `date_clipped` (NOT today) — see Phase 4.

### G-6 — Pre-flight headless refusal (run FIRST)

```bash
if [ "${CLAUDECODE_HEADLESS:-0}" = "1" ] || [ "${CLAUDE_CODE_ENTRYPOINT:-}" = "cli-print" ]; then
    echo "ERR archive-clips: refusing to run under headless claude (no-headless-claude rule)." >&2
    exit 3
fi
```

### G-2 — Lockfile

Acquire sentinel lock `<vault>/.archive.lock` (atomic-mkdir, portable across Git Bash — `flock` is not available there):
```bash
lockdir="<vault>/.archive.lock"
if ! mkdir "$lockdir" 2>/dev/null; then
    echo "archive-clips: another archive run is active (or stale lock at $lockdir); wait or remove it." >&2
    exit 2
fi
trap 'rmdir "$lockdir" 2>/dev/null || true' EXIT INT TERM
```
Also coordinate with the harvest stage: if `<vault>/.harvest.lock` exists (a harvest run is active), abort with exit 2 — do not interleave a move pass with a write pass. (Triage has no lockfile to check; the operator is responsible for not running `/triage-clips` and `/archive-clips` concurrently — the concurrency banner above states this.)

### Resolve vault path (cross-platform)

Same logic as `/triage-clips`:
1. If `$1` is a directory, use it. 2. Else `$OBSIDIAN_VAULT_PATH`. 3. Else `~/Documents/luna`. 4. Else exit 1 with `archive-clips: vault path not found; pass as $1 or set OBSIDIAN_VAULT_PATH`.

All `find`/`grep`/`mv` use forward-slash paths; quote every path containing spaces. Verify `<vault>/Clippings/` exists; else exit 0 with `archive-clips: no Clippings/ — nothing to archive`.

### G-8 — Harvest-completion gate (no stage runs on a dead harvest) — run FIRST after vault resolution

archive-clips graduates clips whose eligibility ultimately traces back to a completed harvest. A hard-killed `/harvest-clips` mid-run leaves that state partial — graduating over it can move clips that were never cleanly processed. Before scanning:

If `<vault>/.harvest.done` does not exist: abort with `archive-clips: upstream harvest incomplete — <vault>/.harvest.done not found; run /harvest-clips first.` Exit 2. No date-freshness check: G-2 invalidates the marker at the START of every harvest run, so its mere presence already means "the most recent harvest that started finished cleanly" — a night where harvest exits early without running (bank-threshold skip) leaves yesterday's marker valid, and that is correct.

No operator override flag — keep it minimal; re-running `/harvest-clips` clears the gate.

### Inbox-folder convention (shared with all pipeline stages)

These names under `Clippings/` are NEVER source clips and MUST be excluded from any clip scan:
- `_synthesis/` — `/synthesize-clips` output (proposal pages).
- `_done/` — this command's archive destination (already-graduated clips).
- `_deferred.md` — this command's deferred-work log.
- `_evidence/` — the reviewed-evidence pool: `Clippings/_evidence/` and its `_rejected/` subfolder hold clips that have been manually reviewed and promoted; excluded from inbox/eligibility scans. Archive **never reads / never graduates** `Clippings/_evidence/` (belt-and-suspenders: the pool is owned by triage/synthesize). (`/synthesize-clips` intentionally keeps visibility into `_evidence/`.)

The canonical clip scan (used by harvest/triage/archive) is:
```bash
find "<vault>/Clippings" -maxdepth 3 -type f -name '*.md' \
  -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md' \
  -not -path '*/_evidence/*' -print0
```
(`maxdepth 3` so `_done/<YYYY-MM>/<clip>.md` is reachable when this command itself needs to read the archive for dedup — but the ELIGIBILITY scan in Phase 2 stays at the inbox top level and applies the same exclusions.)

### Phase 1 — Build the synthesis-link index (run ONCE)

Parse every `Clippings/_synthesis/*.md` for wikilinks pointing at clips. A clip is "in a synthesis" if a synthesis page links it.

```bash
# Collect referenced clip identifiers (relative path under Clippings/, no .md).
grep -rhoE '\[\[Clippings/[^]|#]+' "<vault>/Clippings/_synthesis/" 2>/dev/null \
  | sed -E 's/^\[\[Clippings\///; s/\.md$//' \
  | sort -u > /tmp/archive-synth-refs.txt
```
Each line is a clip identifier RELATIVE to `Clippings/` without extension (e.g. `@karpathy – 2026-05-25T031232+0200` or `2026-05/foo`). Stripping an optional trailing `.md` means clips cited with that extension now satisfy condition 3 and can graduate, rather than being reported as stuck. Also tolerate basename-only links `[[<name>]]` by indexing each clip's basename as a fallback eligibility key — a synthesis page that links a clip by bare basename still counts as evidence. Note the asymmetry with Phase 4: basename-only links are used for *eligibility* but are NOT rewritten on move, because Obsidian resolves `[[<basename>]]` by the clip's unique timestamped basename regardless of folder, so they keep resolving after the clip lands in `_done/`. Only the path-qualified `[[Clippings/…]]` form breaks on a move and must be rewritten. (This relies on clip basenames being unique — they are, since the Web Clipper templates stamp a timestamp into every filename.) If `_synthesis/` is absent or empty: no clip is eligible → skip straight to Phase 5 (`_deferred.md`) and report `0 graduated`.

### Phase 2 — Scan eligible clips

**Read on demand:** After Phase 1, to decide which clips are eligible, which are mid-pipeline or stuck, and what to log for each. Read `<plugin>/references/archive-clips/phase-2-eligibility.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Phase 3 — Dedup (before any move)

**Read on demand:** After Phase 2, before any move. Read `<plugin>/references/archive-clips/phase-3-dedup.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Phase 4 — Graduate (move + link-rewrite, atomic per clip)

**Read on demand:** For each non-deduped eligible clip, before the first move. Read `<plugin>/references/archive-clips/phase-4-graduate.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Phase 5 — (Re)generate `Clippings/_deferred.md`

**Read on demand:** After Phase 4 (also when zero clips are eligible), before writing `_deferred.md`. Read `<plugin>/references/archive-clips/phase-5-deferred.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Phase 6 — State file + tracking

Append one JSON line per graduated/deduped/failed clip to `<vault>/.archive-run-state-$TODAY.jsonl`:
```json
{"clip_path": "Clippings/foo.md", "action": "graduated|dedup|skip|failed", "dest": "Clippings/_done/2026-05/foo.md", "links_rewritten": 7, "ended_at": "<UTC ISO>", "reason": ""}
```
Lock the append (atomic-mkdir, same as G-2). Then append to `<vault>/log.md` (if present):
```
## [$TODAY] archive-clips | N graduated → _done/, D deduped, S skipped, F failed. _deferred.md regenerated.
```

### Update hot.md (the Tier-2 hot cache)

After Phase 6, update the pipeline-owned `## Pipeline Digest` section of `<vault>/hot.md` (the Tier-2 hot cache — see the vault `_CLAUDE.md` "Active Context" section). **Never rewrite the whole file**: `## Active Context` and every other section belong to agents and stay byte-identical. Write the refreshed digest body (Last Updated / Key Recent Facts / Recent Changes / Active Threads reflecting this run, under `###` headings — a `## ` heading would end the section; under ~300 words) to a temp file, then run `bash <vault>/scripts/hot-digest.sh <vault> <temp-file> $TODAY`. It replaces only the digest section and refreshes the frontmatter `updated:` line when one exists. If `<vault>/scripts/hot-digest.sh` is missing, skip this update (never rewrite the file) and tell the operator to run `/luna-upgrade`. Skip when `DRY_RUN=1` or `hot.md` does not exist.

### Notes for the agent

- This command is autonomous — do NOT ask for confirmation between phases.
- The ONLY destructive op is `mv` (relocate); never `rm` a clip. Reverting a failed graduation means moving the file back + undoing link edits.
- Link-rewrite is the risk surface — always re-verify zero stale `[[Clippings/<OLD>]]` links remain before declaring a clip graduated; revert otherwise.
- No `claude -p` / `--print` / `--bg` / Anthropic API (the no-headless-claude rule). This command makes no external calls.
- `_done/` and `_deferred.md` are inbox-scan exclusions in EVERY pipeline stage (harvest/triage/synthesize/archive) — see the Inbox-folder convention above.
