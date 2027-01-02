---
allowed-tools: Bash, Glob, Grep, Read, Edit, Write, Skill
description: Harvest pass over Clippings/ — stamp harvested_at on each new clip; github repos go to luna-ingest. Use for the pipeline's harvest stage.
argument-hint: "[vault-path] [--dry-run] [--limit N] [--fetch-budget N] [--firecrawl-thin] [--firecrawl-budget N]"
---

## Your task

Run an autonomous HARVEST pass over the vault's `Clippings/` folder. For each clip lacking `harvested_at:`, mark it ready for the next pipeline stage (/triage-clips). Default: process every unharvested clip. With `--dry-run`: report the dispatch plan, write nothing. With `--limit N`: stop after N clips (calibration runs).

This command is Stage 1 of the 4-stage clipper pipeline (HARVEST → TRIAGE → SYNTHESIZE → ARCHIVE; Stage 4 was added later). Clip-body pivot (2026-05-26, after the first calibration run): non-github clips rely on the Web Clipper templates having captured rich body content (`## The Idea` for tweets, `## Highlights` + `## Summary` for articles, etc.) — `/harvest-clips` no longer re-fetches via external LLM skills. The original MVP's external-fetch paths (Grok via `/x-read`/`/youtube`, Perplexity via `/research-deep`/`/research`) are deferred to a later playwright-based crawl for clips whose body is thin. Fan-out / recursion / content-dedup remain planned follow-up work.

### Concurrency contract (read this BEFORE every run)

This command is NOT safe while Obsidian has the vault open AND the user is actively editing files in `Clippings/`. The harvest layer writes a much larger section (`## Harvested content`) than `/triage-clips` does — the race window is wider. At the start of every run, print this line so the user can interrupt if needed:

```
harvest-clips: assumed-safe (Obsidian not editing Clippings/). If Obsidian is open with these files, abort now (Ctrl-C).
```

### `--dry-run` hard gate

If `--dry-run` is passed, set `DRY_RUN=1` for the entire run. **Every phase below that would invoke `Edit`, `Write`, or any `Skill` that mutates the vault MUST first check `DRY_RUN`.** When `DRY_RUN=1`, the agent MUST NOT call `Edit`/`Write` and MUST NOT dispatch any harvest skill — only `Read`, `Glob`, `Grep`, read-only `Bash`. Skill dispatch is suppressed because most harvest skills carry their own write paths (e.g. `obsidian-triage:luna-ingest` writes to `30-Resources/Tech/`).

If at any point the agent realizes it has dispatched a skill OR called `Edit`/`Write` while `DRY_RUN=1`, abort immediately with:
```
harvest-clips: DRY-RUN CONTRACT VIOLATION — write/dispatch executed during --dry-run; report this as a bug.
```
Exit non-zero.

### Logging contract (G-7 unified format)

Every per-clip outcome MUST emit exactly one line to stdout BEFORE the final summary, in one of these formats:

- Success: `✓ <clip-filename.md> — harvested via <skill>, {Nb}b content, {Mr} fan-out refs (logged, not followed in MVP), harvest_status=ok`
- Skip (idempotent): `⊘ <clip-filename.md> — skipped (already-harvested): harvested_at=<date> via <skill>`
- Skip (dedup): `⊘ <clip-filename.md> — skipped (url-dedup): canonical URL matches [[Clippings/<other-clip>]]`
- Skip (G-1 privacy): `⊘ <clip-filename.md> — skipped (sensitivity): URL matched <vault>/.harvest-deny or default-deny list`
- Skip (left alone): `⊘ <clip-filename.md> — skipped (left alone): <reason>`. The user switched the source off in `<vault>/.clip-settings.json`, or the note has the user's own form (`clip_form: own`); the batch tool names these clips. Do not dispatch any skill for them, luna-ingest included.
- Skip (frontmatter): `⊘ <clip-filename.md> — skipped (frontmatter): <reason>`
- Partial: `~ <clip-filename.md> — partial (<skill>): <reason — e.g. rate_limited>, retry_count={K}, harvest_status=partial`
- Failed: `✗ <clip-filename.md> — failed (<skill>): <reason>, retry_count={K}, harvest_status=failed`

Clips flagged by the Phase 4.5 injection screen append ` [injection-suspect: <class1>, <class2>]` to their per-clip line (any glyph) — the suffix carries the matched pattern-class names exactly as `--scan-only` prints them. A clip whose screen could not be completed appends ` [injection-screen-error]` instead (fail-closed — Phase 4.5).

The final summary MUST count: `harvest-clips: N ok, M partial, K failed, S skipped. (See ✓ / ⊘ / ~ / ✗ lines above.)` Counts MUST equal the count of glyphs above. If they disagree, abort with a clear error. If F > 0 clips were flagged injection-suspect, append a second summary line listing them: `harvest-clips: F flagged injection-suspect (operator review): <clip-1.md>, <clip-2.md>, …`

Exit codes:
- 0: all clips harvested or skipped successfully
- 1: usage / input error (bad vault path, conflicting flags)
- 2: env unusable (vault not found, lockfile contention, missing required env vars)
- 3: refused under headless claude (the no-headless-claude rule)
- 4: partial run (≥1 clip landed in a **blocking** partial class below, or ≥1 failed); re-run later to retry. Deferred partials alone exit 0.
- 5: catastrophic — abort mid-run; resume-state file written for next run

### Partial classes (a media-pending partial must not block triage) — deferred vs blocking

**Read on demand:** Before deciding whether a clip's outcome is deferred or blocking, and before writing the completion marker. Read `<plugin>/references/harvest-clips/partial-classes.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Date substitution rule

Wherever `YYYY-MM-DD` or `TODAY` appears below, substitute `$(date +%Y-%m-%d)`. Capture once at start: `TODAY=$(date +%Y-%m-%d)`. Wherever an ISO timestamp is needed: `$(date -u +%Y-%m-%dT%H:%M:%SZ)`.

### G-6 — Pre-flight env-var + headless refusal (run FIRST)

**Headless refusal (the no-headless-claude rule).** Before anything else:

```bash
if [ "${CLAUDECODE_HEADLESS:-0}" = "1" ] || [ "${CLAUDE_CODE_ENTRYPOINT:-}" = "cli-print" ]; then
    echo "ERR harvest-clips: refusing to run under headless claude (separate billing bucket)." >&2
    exit 3
fi
```

Detection variable list may grow; refine during calibration cycle 1. Smoke-test in `test-harvest-clips-headless-refuse.sh`.

**Env-var preflight, scrape backends, routing and caps.**

**Read on demand:** At run start, right after the headless refusal above and before the scan (the `gh auth` abort, the key table, the scrape backend order, Firecrawl-unavailable parking, per-site routing and the call caps live there). Read `<plugin>/references/harvest-clips/g-6-env-preflight.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### G-2 — Lockfile + obsidian-github-sync race guard

**Read on demand:** At run start, after G-6 and before the per-clip loop (acquire the lock; release it at the end). Read `<plugin>/references/harvest-clips/g-2-lockfile.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Resolve vault path (Linux and macOS)

Same logic as `/triage-clips`:
1. If `$1` is a directory, use it.
2. Else `$OBSIDIAN_VAULT_PATH` if set.
3. Else `~/Documents/luna`.
4. Else exit 1 with `harvest-clips: vault path not found; pass as $1 or set OBSIDIAN_VAULT_PATH`.

All `find` / `grep` / `cat` use forward-slash paths. Quote every path containing spaces.

Verify `<vault>/Clippings/` exists. If not, exit 0 with `harvest-clips: no Clippings/ folder — nothing to harvest`.

### Scan for unharvested clips

A clip is **unharvested** if its YAML frontmatter does NOT contain a line matching `^harvested_at:[[:space:]]*\S` (case-sensitive, allows any non-blank value). Implementation:

```bash
find "<vault>/Clippings" -maxdepth 2 -type f -name '*.md' \
  -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md' \
  -not -path '*/_evidence/*' -print0 \
  | xargs -0 -I {} sh -c 'grep -qE "^harvested_at:[[:space:]]*\S" "${1}" || echo "${1}"' _ {}
```

Maxdepth 2 captures subfolders. Four inbox-internal names are never source clips and are excluded: `_synthesis/` (`/synthesize-clips` output — `type: synthesis` proposal pages), `_done/` (`/archive-clips` archive of graduated clips, which already completed harvest), `_deferred.md` (`/archive-clips` backlog log), and `_evidence/` (the reviewed-evidence pool, including `_rejected/`; visible to `/synthesize-clips` only). Without these, the scan re-catches derived/archived content every run and pollutes it with `harvest_*` frontmatter. Sort by `date_clipped` ascending (oldest first). Apply `--limit N` cap.

If zero unharvested clips: exit 0 with `harvest-clips: 0 unharvested clips in Clippings/ — nothing to do`.

### G-5 — Resume state contract

State file at `<vault>/.harvest-run-state-$YYYY-MM-DD.jsonl` (one per day; rotate at midnight).

Line format (one JSON-object per line):

```json
{"clip_path": "Clippings/foo.md", "harvest_status": "ok|partial|failed|gave_up|refused_sensitivity|needs_login", "harvest_skill": "x-read", "started_at": "2026-05-26T03:00:00Z", "ended_at": "2026-05-26T03:00:42Z", "retry_count": 0, "last_error": "" }
```

On startup:
- Append-load all today's state-file entries.
- For each unharvested clip in the scan, check the state-file:
  - `harvest_status: ok` → already done; do NOT redispatch (the unharvested-scan should have filtered this, but double-check guards against stale frontmatter).
  - `harvest_status: partial | failed` AND `retry_count < 3` → retry (increment `retry_count` on dispatch).
  - `harvest_status: partial | failed` AND `retry_count >= 3` → mark `gave_up`; emit `⊘` skip line; do NOT dispatch. (CR M1: covers both `partial` and `failed` so rate-limited clips don't loop forever.)
  - `harvest_status: gave_up | dedup | refused_sensitivity | needs_login` → skip.
  - Not in state file → first attempt (`retry_count = 0`).

State-file appends are the canonical record. Frontmatter is the operator-visible cache. The exception is the cross-day retry count of a deferred partial: it lives in the clip's `harvest_defer_count` frontmatter, because this file rotates daily (see "Partial classes" above).

### Per-clip workflow

For each unharvested clip (post-scan + post-state-file filter):

**Phase 1 — Baseline + parse.**
- Read the full file. Compute baseline SHA256.
- Parse frontmatter: `type`, `source`, `author`, `date_clipped`, existing `tags`.
- If frontmatter unparseable OR `type:` missing: log `⊘ <clip> — skipped (frontmatter): <reason>`. Append state-file line with `harvest_status: failed` + `last_error: frontmatter_parse`. Move on.

**Phase 2 — G-1 privacy URL gate.** and **Phase 3 — URL canonicalization + dedup check.**

**Read on demand:** For every clip, after Phase 1: the Phase 2 privacy gate first, then the Phase 3 canonicalization and URL-dedup check. Read `<plugin>/references/harvest-clips/phase-2-3-privacy-canonical.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 4 — Dispatch decision (after the clip-body pivot: no external re-fetch).**

**Read on demand:** For every clip, after the Phase 3 dedup check. Read `<plugin>/references/harvest-clips/phase-4-dispatch.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 4.5 — Injection screen (flag-only — both paths, pre-harvest content only; luna-ingest output is NOT screened by this phase — see the github-ingest re-screen below).**

**Read on demand:** For every clip, on both dispatch paths, after Phase 4 and before Phase 5 writes anything. Read `<plugin>/references/harvest-clips/phase-4-5-injection-screen.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 5 — G-3 single-section-add invariant + write (atomic sequence).**

**Read on demand:** For every clip, after Phase 4.5. Read `<plugin>/references/harvest-clips/phase-5-write.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

**Phase 6 — State-file append.**

Append one JSON line to `<vault>/.harvest-run-state-$YYYY-MM-DD.jsonl` with the final outcome. Lockfile-protect the append.

**Portable lock fallback (CR M6).** `flock(1)` ships on Linux but NOT on macOS. Use atomic-mkdir as the portable lock primitive:

```bash
# Acquire — atomic across platforms (mkdir fails if dir exists).
state_lock="<vault>/.harvest-run-state.lock"
while ! mkdir "$state_lock" 2>/dev/null; do sleep 0.1; done
# (Release in a trap so signals don't leave a stale lock dir.)
trap 'rmdir "$state_lock" 2>/dev/null || true' EXIT INT TERM
# ... append the JSON line ...
rmdir "$state_lock"
trap - EXIT INT TERM
```

The same fallback applies to G-2's `<vault>/.harvest.lock` (line above): use `mkdir` to create the lock dir + a sidecar file inside it carrying PID + ISO timestamp + batch hash. Check liveness via `kill -0 <pid>`.

**Phase 7 — Fan-out scan (MVP: LOG ONLY, do NOT dispatch).**

Scan the harvested body for secondary github URLs. For each unique secondary URL:
- Log the URL count in the `✓` line (`{Mr} fan-out refs`).
- Do NOT dispatch — fan-out crawl is planned follow-up work.
- Append URLs to `<vault>/.harvest-run-fanout-candidates-$YYYY-MM-DD.txt` for that future fan-out crawl to pick up.

### Tracking

After the run, append one line to `<vault>/log.md` (if it exists):
```
## [$TODAY] harvest-clips | N harvested ok, M partial, K failed, S skipped. State file: .harvest-run-state-$TODAY.jsonl
```

### G-8 — Completion marker (no stage runs on a dead harvest) — write LAST, clean runs only

**Read on demand:** Last, once the per-clip loop is finished, on clean runs only. Read `<plugin>/references/harvest-clips/g-8-completion-marker.md` (`<plugin>` is this runbook's plugin root, `marketplace/plugins/obsidian-triage`) in full and follow it exactly as if it were inlined here; do not work from memory of it.

### Notes for the agent

- **Skill invocations**: use the `Skill` tool. Do NOT shell out via `Bash: claude -p` (the no-headless-claude rule).
- **All writes preserve the original clip body.** Phase 5 G-3 invariant enforces this — never overwrite operator hand-edits in `## Why I Saved This` / `## How I Can Use This` / etc.
- **MVP scope:** no fan-out, no recursion, no content-dedup. Those are planned follow-up work.
- **No promotion-target writing.** This command does NOT move clips out of `Clippings/`. The TRIAGE pass (`/triage-clips`) handles promotion candidates separately.
- **This command is autonomous by design.** Do NOT ask the user for confirmation between phases. The design contract is "runs end-to-end and reports."

### Failure modes (calibration cycle 1 will refine)

- Skill returns empty / too-short / structurally-garbage output → `harvest_status: needs_enrichment` (a later enrichment rung will pick this up).
- Skill rate-limited mid-batch → `harvest_status: partial`, run exits rc=4.
- Stale-read mid-pass → skip clip, state-file `partial`, continue.
- All clips refused by G-1 → suggests denylist too aggressive; halt + review.
- Headless detection false-positive → diagnose env-var collision (replan trigger §17).
