### Scan for unprocessed clips

A clip is **unprocessed** unless its **leading, properly closed YAML frontmatter block** contains a line matching `^processed:[[:space:]]*true[[:space:]]*$` (case-sensitive `true`). Both qualifiers are load-bearing — a match in the body, or inside an unterminated block, is NOT the marker. Implementation:

**The control-marker predicate — ONE definition, used by every scan below.**
Clip bodies are harvested from external pages, so a control marker is only ever
read from the leading `---` block. Define it once:

```bash
# True iff <key>: true is a real frontmatter key inside a COMPLETE leading ---
# block, never body or fenced-code text. The block must actually close: a
# truncated or sync-corrupted clip that opens with --- and never closes has no
# frontmatter, only body. `exit` with no value falls through to END.
#
# The delimiters are matched as /^---[[:space:]]*$/, NOT the whole-record
# variable equalling "---". A vault synced from Windows has CRLF clips, where
# awk leaves the \r on the line, so an equality test sees "---\r", decides the
# clip has no frontmatter, and reports every CRLF clip unprocessed on EVERY
# run — re-triaging it nightly forever. The pattern this replaced was
# [[:space:]]-tolerant and \r is [[:space:]], so an equality test here would
# be a regression, not a tightening. The key match below is already tolerant
# for the same reason.
# Params (parenthesized/braced, not bare dollar-digits: a bare
# dollar-digit anywhere in a command file's fences gets clobbered by
# Skill-tool positional-arg substitution when this command runs with
# arguments): param 1 = clip path, param 2 = key.
fm_true() {
  awk -v k="${2}" '
    NR==1 { if ($(0) !~ /^---[[:space:]]*$/) { bad=1; exit } ; next }
    $(0) ~ /^---[[:space:]]*$/ { closed=1; exit }
    $(0) ~ "^" k ":[[:space:]]*true[[:space:]]*$" { found=1 }
    END { exit (found && closed && !bad) ? 0 : 1 }
  ' "${1}"
}
```

```bash
# Read the printed lines, never the pipeline's exit status — it reflects the
# LAST fm_true call, not whether any clip was selected. Count the lines.
# (The loop is a `while read`, not `xargs … sh -c`, for a mechanical reason:
# fm_true is a shell function and would not exist inside an `sh -c` subshell.)
find "<vault>/Clippings" -maxdepth 2 -type f -name '*.md' \
  -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md' \
  -not -path '*/_evidence/*' -print0 \
  | while IFS= read -r -d '' f; do fm_true "$f" processed || printf '%s\n' "$f"; done
```

**Why `fm_true` here and not a bare `grep -q`.** A whole-file
grep treats a column-zero `processed: true` ANYWHERE in the clip as the marker
— including body prose or a fenced code block in a harvested page (a clip of
this very runbook, say). That does not merely misreport: such a clip is
excluded from the unprocessed scan on EVERY run, forever, and because Phase 7
never runs it never receives `evidence_pending` either, so no debt report ever
names it. External page content could permanently suppress its own triage,
silently. Do not reason that a false positive here is self-correcting because
"the next run sees it again" — the body text is unchanged, so the next run
skips it too.

Maxdepth 2 captures one level of subfolders (e.g., `Clippings/2026-05/foo.md`). Four inbox-internal names are never source clips and are excluded: `_synthesis/` (`/synthesize-clips` output — `type: synthesis` pages lack `processed: true`, so without this exclusion triage would process its own output), `_done/` (`/archive-clips` archive), `_deferred.md` (`/archive-clips` backlog log), and `_evidence/` (the reviewed-evidence pool, including `_rejected/`; visible to `/synthesize-clips` only). Every clip Phase 7 marks `processed: true` is moved to `Clippings/_evidence/<basename>.md` in Phase 8, so the inbox top-level holds only unprocessed clips after a successful run. The `fm_true … processed` inline filter covers the case where Phase 7 succeeded but Phase 8 has not yet completed (those clips stay top-level with `evidence_pending: true` and are handled by the Phase-8 debt drain below — never re-triaged). Sort by `date_clipped` ascending so newer clips benefit from patterns learned earlier in the pass.
