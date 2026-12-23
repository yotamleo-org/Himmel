### Phase 4 — Graduate (move + link-rewrite, atomic per clip)

For each non-deduped eligible clip, in order. The sequence is atomic — on ANY failure, restore the clip to its inbox path and undo partial link edits, then log `✗ … failed (<phase>): …; reverted`.

1. **Compute destination.** `<YYYY-MM>` = first 7 chars of the clip's `date_clipped` (fallback: `harvested_at`; final fallback: `$TODAY`'s month). Dest = `<vault>/Clippings/_done/<YYYY-MM>/<basename>`. `mkdir -p` the month dir.
2. **Collision check.** If dest exists: compare content. Identical → treat as already-graduated (skip, log dedup). Differs → `⊘ … (collision): <dest> exists and differs; left in inbox`, skip.
3. **Enumerate inbound link forms (BEFORE moving).** The old identifier `<OLD>` is the clip's current path relative to `Clippings/` without `.md` (e.g. `@karpathy – 2026-05-25T031232+0200` or `2026-05/@foo – …`). **Clip identifiers routinely contain regex metacharacters (`+`, `(`, `.`, `?`, spaces) — so ALL matching in steps 3, 5, 6 is LITERAL (fixed-string), NEVER regex.** A regex engine reads the `+` in `…031232+0200` as a quantifier and silently fails to match (or matches the wrong span). There are exactly SIX inbound forms — three boundary characters right after `<OLD>`, each in a plain and a `.md`-suffixed variant (the same `sixForms()` set `/triage-clips` Phase 8 uses):
   - `[[Clippings/<OLD>]]`  — plain link (this also covers the daily-note backref `(from [[Clippings/<OLD>]])`)
   - `[[Clippings/<OLD>|`   — aliased link (alias text + `]]` tail follow)
   - `[[Clippings/<OLD>#`   — heading link (`#heading` + `]]` tail follow)
   - `[[Clippings/<OLD>.md]]`, `[[Clippings/<OLD>.md|`, `[[Clippings/<OLD>.md#` — the same three written WITH the extension, which is how `_synthesis/` pages routinely cite clips.
   Find the notes containing ANY of the six with **fixed-string** grep (`-F`, never `-E`):
   ```bash
   grep -rlF \
     -e "[[Clippings/<OLD>]]"    -e "[[Clippings/<OLD>|"    -e "[[Clippings/<OLD>#" \
     -e "[[Clippings/<OLD>.md]]" -e "[[Clippings/<OLD>.md|" -e "[[Clippings/<OLD>.md#" \
     "<vault>" --include='*.md' 2>/dev/null
   ```
   Listing explicit boundary forms is what stops a `<OLD>=foo` move from touching `[[Clippings/foobar]]` — `foobar` matches none of them. The plain `]]` form never matches `.md]]` (the boundary char after `<OLD>` differs), so the six do not collide. Count total occurrences as `{L}`.
   **The `.md` collision is SYMMETRIC — check both directions, refuse, don't guess.** `[[Clippings/foo.md]]` is simultaneously the plain link of a clip literally named `foo.md` (file `foo.md.md`) and the `.md`-suffixed form of a clip named `foo`. Whichever of the two you are processing, rewriting that link may retarget the OTHER one's citation. Both checks below verify the ACTUAL colliding sibling exists — `<OLD>` merely ending in `.md` is not itself ambiguous when no `foo` sibling is present to collide with, and blocking on the string shape alone would strand every legitimate `foo.md.md` clip with no colliding sibling forever:
   - `<OLD>` ends in `.md` AND a sibling clip named `<OLD>` with that trailing `.md` stripped exists — i.e. the file `<vault>/Clippings/<OLD minus trailing .md>.md` is present (this clip is the `foo.md` one, and the sibling `foo` owns the colliding link), **or**
   - a sibling clip named `<OLD>.md` exists — i.e. the file `<vault>/Clippings/<OLD>.md.md` is present (this clip is the `foo` one, and the sibling owns the colliding link).

   In either case skip the clip and log `⊘ … (ambiguous-id): [[Clippings/<OLD>.md]] is claimed by two clips; six-form rewrite cannot disambiguate — rename one of them`. It stays in the inbox and is reported, which is the correct outcome for an identifier the scheme genuinely cannot resolve. **The same guard is required in `/triage-clips` Phase 8**, which uses the identical six-form set — a rule enforced in only one of the two movers leaves the collision fully reachable through the other.

   **Why six and not three (a `.md`-cited link once dangled after graduation).** Phase 1 normalises the `.md` suffix out of the citation index, so a clip cited ONLY as `[[Clippings/foo.md]]` is eligible to graduate. A three-form enumerate+rewrite+verify never looks at that citation: the clip moves to `_done/`, the verify returns zero because it searched for links that were never there, and the synthesis citation is left silently dangling. Enumerate, rewrite and verify must all use the SAME six forms, or "verified clean" means only "clean of the forms we bothered to look for".
   **Basename-only links** `[[<OLD-basename>]]` (WITHOUT the `Clippings/` prefix) are deliberately NOT in this set and are NOT rewritten — Obsidian resolves them by the clip's (unique, timestamped) basename, so they keep resolving after the move. See the basename note in Phase 1.
   **The clip's OWN body is among the step-3 hits.** `/triage-clips` Phase 6 appends a `## Promotion candidate` section to every clip it marks `processed: true` (it skips clips of unknown `type:` — those never get the section, but they also never reach this command since they lack `processed: true`). That section's bi-temporal-anchor bullet contains a literal backticked wikilink — `` `derived_from: [[Clippings/<OLD>]]` `` — as example text for a future promoted note (it is NOT a frontmatter field on the clip). The step-3 fixed-string grep matches that `[[Clippings/<OLD>]]` inside the clip's own body, so the clip returns as one of its own inbound hits. This self-ref must be rewritten too — but at the clip's NEW location after the move, NOT its old inbox path (which no longer exists). See step 5.
4. **Move the file** (`mv` via Bash, NEVER delete+recreate): `mv "<vault>/Clippings/<OLD>.md" "<dest>.md"`.
5. **Rewrite inbound links — LITERAL replacement only.** New identifier `<NEW>` = `_done/<YYYY-MM>/<basename>`. In each note from step 3, replace these six EXACT literal strings. Plain forms map to the no-`.md` target; `.md` forms keep the `.md`. Use the `Edit` tool with literal old/new strings, or a fixed-string replace such as bash `${content//"<literal-old>"/"<literal-new>"}`. **Do NOT use `sed`/`sed -E` or any regex tool — clip names break it (see step 3).**
   - `[[Clippings/<OLD>]]`     →  `[[Clippings/<NEW>]]`
   - `[[Clippings/<OLD>|`      →  `[[Clippings/<NEW>|`
   - `[[Clippings/<OLD>#`      →  `[[Clippings/<NEW>#`
   - `[[Clippings/<OLD>.md]]`  →  `[[Clippings/<NEW>.md]]`
   - `[[Clippings/<OLD>.md|`   →  `[[Clippings/<NEW>.md|`
   - `[[Clippings/<OLD>.md#`   →  `[[Clippings/<NEW>.md#`
   Each replacement preserves whatever `|alias` / `#heading` / `]]` tail followed the boundary, and never touches a prefix-sibling clip.
   **Self-ref remap.** The clip's OWN file is one of the step-3 notes (its Promotion-candidate bullet's backticked `[[Clippings/<OLD>]]`; see step 3), but step 4 just moved it from `<vault>/Clippings/<OLD>.md` to `<dest>.md`. Apply the SAME six literal replacements to the moved clip at its **new** path `<dest>.md` — the backticked `[[Clippings/<OLD>]]` becomes `[[Clippings/<NEW>]]`, a valid self-link into `_done/`. Do NOT try to edit the clip at its old inbox path (gone). This is why the whole-vault verify in step 6 must see zero `[[Clippings/<OLD>]]` survivors: leaving the moved clip's own body un-remapped is a guaranteed false-positive revert.
6. **Verify (LITERAL, boundary-complete).** Re-scan with the SAME six fixed-string forms:
   ```bash
   grep -rlF \
     -e "[[Clippings/<OLD>]]"    -e "[[Clippings/<OLD>|"    -e "[[Clippings/<OLD>#" \
     -e "[[Clippings/<OLD>.md]]" -e "[[Clippings/<OLD>.md|" -e "[[Clippings/<OLD>.md#" \
     "<vault>" --include='*.md' 2>/dev/null
   ```
   MUST return zero matches. Because step 6 uses the identical six forms as step 5, it cannot report clean while an alias, heading, or `.md`-suffixed occurrence survives. If any remain, REVERT (move the file back + undo the link edits) and log `✗ … failed (link-rewrite): <N> stale links remained; reverted`.
7. **Record** in the state file (Phase 6).

The moved clip's body is unchanged except its path AND the self-ref remap in step 5 (its backticked `[[Clippings/<OLD>]]` → `[[Clippings/<NEW>]]` rewrite). Do NOT add any OTHER markers inside it — graduation is recorded by location + the state file.
