### Phase 3 — Dedup (before any move)

Build a canonical-URL index of clips ALREADY archived:
```bash
grep -rhoE '^harvest_url_canonical:[[:space:]]*\S.*' "<vault>/Clippings/_done/" 2>/dev/null \
  | sed -E 's/^harvest_url_canonical:[[:space:]]*//; s/^"//; s/"$//' | sort -u > /tmp/archive-done-urls.txt
```
(The `s/^"//; s/"$//` strips surrounding quotes so a quoted `harvest_url_canonical: "https://…"` in one clip still string-matches an unquoted value in another — normalize both the index AND each eligible clip's value the same way before comparing.)

For each eligible clip, read its `harvest_url_canonical:` (normalized as above). Then:
> **Title fallback is opt-out, not default.** If `harvest_url_canonical:` is absent, do NOT silently fall back to `title:` — two genuinely different clips can share a generic title (e.g. a repo/page both titled "GitHub") and would be wrongly deduped (declined graduation, stuck in inbox). Instead, when the canonical URL is missing, treat the clip as **not a dedup candidate** (graduate it normally) and note it in `_deferred.md` § Duplicates as "unverifiable-dedup: no canonical URL". Dedup acts ONLY on an exact canonical-URL match.
- **Already archived:** canonical URL ∈ `/tmp/archive-done-urls.txt` → it is a duplicate of an already-graduated clip. Do NOT move (avoid two copies). Log `⊘ … (dedup): canonical URL matches [[Clippings/_done/<…>]]; left in inbox for operator`. Record it in `_deferred.md` § Duplicates.
- **Sibling dup in this batch:** two eligible clips share a canonical URL → keep the one with the EARLIER `date_clipped` as canonical (graduate it normally), and dedup-skip the rest with `⊘ … (dedup): canonical URL matches sibling <[[name]]> in batch; left in inbox`.

Dedup NEVER deletes a clip. It only declines to move duplicates, surfacing them for operator review.
