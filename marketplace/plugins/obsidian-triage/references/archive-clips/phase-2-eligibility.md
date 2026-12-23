### Phase 2 — Scan eligible clips

Enumerate inbox clips (top of `Clippings/`, with the standard exclusions). A clip is **eligible** when ALL hold:
1. Frontmatter has `^harvested_at:[[:space:]]*\S` (Stage 1 done).
2. Frontmatter has `^processed:[[:space:]]*true[[:space:]]*$` (Stage 2 done).
3. Its identifier (relative-path-no-ext) OR its basename is present in `/tmp/archive-synth-refs.txt` (Stage 3 evidence).

Skip + log `⊘ … (not-eligible): <which condition failed>` for any clip missing one. Sort eligible clips by `date_clipped` ascending. Apply `--limit N`.

If zero eligible: still run Phase 5, report `archive-clips: 0 graduated …`.

**Mid-pipeline exclusion (so a clip owing Phase 8 cannot graduate around it).** A top-level clip whose frontmatter
has `evidence_pending: true` is mid-pipeline — it owes `/triage-clips` a
Phase-8 completion, and that command's Phase-8 debt drain owns it.

**Read these markers frontmatter-scoped, never with a whole-file grep.** Use
the same `fm_true` predicate `/triage-clips` defines (leading, properly closed
`---` block; delimiters matched as `/^---[[:space:]]*$/` so CRLF clips are not
misread). Clip bodies are harvested from external pages, and both markers this
section keys on are control state: a body-forged `evidence_pending: true` would
bar a clip from graduating forever and forge a Stuck-in-inbox entry, while a
body-forged `processed: true` would let an untriaged clip satisfy condition 2.
That is the same trust boundary this change closes on the triage side — a rule
enforced in only one of the two commands leaves the hole reachable through the
other. It is NOT
eligible regardless of the three conditions above, and it MUST NOT enter
Phase 3 dedup: a dedup-skip would collide with the drain (the drain would
move the clip to `_evidence/` and the next `_deferred.md` regeneration would
silently drop its Duplicates entry — the two intents must never share a
clip). Log `⊘ … (stuck): evidence_pending — owes Phase 8, triage owns it`
and record it for Phase 5's Stuck-in-inbox list.

**Stuck-in-inbox tracking.** Under the 3-state model (the evidence pool, filled by triage)
every `processed: true` clip should already be living in `Clippings/_evidence/`
— a top-level survivor of THIS scan that satisfies conditions 1+2 but fails
ONLY condition 3 (`harvested_at` + `processed: true`, not synthesis-cited) is
therefore not "waiting its turn" — it is a clip whose move to `_evidence/`
never completed. With `evidence_pending: true` present, `/triage-clips`' debt
drain will sweep it; WITHOUT the marker it is a legacy clip (triaged before
the marker existed) that is deliberately NOT auto-drained and needs a manual
Phase 8. Log each as `⊘ … (stuck): …` (not `(not-eligible)`) and record every such clip (basename, `triaged_at`, current
`ig_media_pending` value, current `evidence_pending` value) for Phase 5 —
this is what stops the deadlock from being silent.
