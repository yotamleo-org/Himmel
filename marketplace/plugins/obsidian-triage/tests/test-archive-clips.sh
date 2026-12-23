#!/usr/bin/env bash
# Invariant + functional tests for /archive-clips (Stage 4).
#
# Structural: the runbook declares the right tools/gates and the
# inbox-internal exclusions (_synthesis/_done/_deferred) are present in
# ALL FOUR pipeline runbooks.
# Functional: the eligibility gate, the boundary-safe link-rewrite, and
# the scan exclusion behave correctly on a temp vault.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CMD_CORE="$PLUGIN_DIR/commands/archive-clips.md"
CMDS="$PLUGIN_DIR/commands"
cmd_dir="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir"' EXIT
runbook_text() {
    local rb="$1" ref_dir="$PLUGIN_DIR/references/${1%.md}"
    cat "$CMDS/$rb" > "$cmd_dir/$rb" || return 1
    if [ -d "$ref_dir" ]; then cat "$ref_dir"/*.md >> "$cmd_dir/$rb" || return 1; fi
    printf '%s\n' "$cmd_dir/$rb"
}
CMD="$(runbook_text archive-clips.md)" || exit 1

LB='[['

fm_true() {
  awk -v k="$2" '
    NR==1 { if ($0 !~ /^---[[:space:]]*$/) { bad=1; exit } ; next }
    $0 ~ /^---[[:space:]]*$/ { closed=1; exit }
    $0 ~ "^" k ":[[:space:]]*true[[:space:]]*$" { found=1 }
    END { exit (found && closed && !bad) ? 0 : 1 }
  ' "$1"
}

pass=0
fail=0
assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1))
    fi
}

echo "Test 1: archive-clips.md exists"
[ -r "$CMD_CORE" ] && exists=yes || exists=no
assert "$CMD_CORE exists" "yes" "$exists"
[ "$exists" = "no" ] && { echo "Results: $pass passed, $fail failed"; exit 1; }

echo "Test 1b: every references/archive-clips file is linked from the command body"
unlinked=""
for ref in "$PLUGIN_DIR"/references/archive-clips/*.md; do
    grep -qF "references/archive-clips/$(basename "$ref")" "$CMD_CORE" || unlinked="$unlinked $(basename "$ref")"
done
assert "no unlinked reference files" "" "$unlinked"

echo "Test 2: frontmatter allowed-tools includes Edit + Write + Bash (move + rewrite need them)"
fm=$(awk '/^---$/{c++; next} c==1' "$CMD")
for tool in Edit Write Bash; do
    if grep -qE "^allowed-tools:.*\b$tool\b" <<<"$fm"; then found=yes; else found=no; fi
    assert "allowed-tools includes $tool" "yes" "$found"
done

echo "Test 3: dry-run hard gate + violation abort"
if grep -qE "DRY_RUN=1" "$CMD" && grep -qF "DRY-RUN CONTRACT VIOLATION" "$CMD"; then dry=yes; else dry=no; fi
assert "dry-run hard gate present" "yes" "$dry"

echo "Test 4: no headless claude invocation pattern (headless claude -p is billed separately)"
if grep -qE '^[^#>]*Bash:[[:space:]]*claude[[:space:]]+(-p|--print|--bg)' "$CMD"; then viol=yes; else viol=no; fi
assert "no Bash: claude invocation" "no" "$viol"

echo "Test 5: headless refusal (exit 3) + lockfile"
if grep -qE "CLAUDECODE_HEADLESS" "$CMD" && grep -qE "exit 3" "$CMD"; then hr=yes; else hr=no; fi
assert "headless refusal present" "yes" "$hr"
if grep -qF ".archive.lock" "$CMD"; then lk=yes; else lk=no; fi
assert "lockfile .archive.lock present" "yes" "$lk"

echo "Test 6: logging glyphs (✓ ⊘ ✗) present"
for g in "✓" "⊘" "✗"; do
    if grep -qF "$g" "$CMD"; then f=yes; else f=no; fi
    assert "glyph $g documented" "yes" "$f"
done

echo "Test 7: eligibility gate names all three conditions"
for cond in "harvested_at" "processed" "_synthesis"; do
    if grep -qF "$cond" "$CMD"; then f=yes; else f=no; fi
    assert "eligibility references $cond" "yes" "$f"
done

echo "Test 8: dedup by harvest_url_canonical documented"
if grep -qF "harvest_url_canonical" "$CMD"; then f=yes; else f=no; fi
assert "dedup uses harvest_url_canonical" "yes" "$f"

echo "Test 9: inbox exclusions present in ALL FOUR runbooks"
for rb in harvest-clips.md triage-clips.md synthesize-clips.md archive-clips.md; do
    f="$(runbook_text "$rb")" || exit 1
    for excl in "_synthesis" "_done" "_deferred"; do
        if grep -qF "$excl" "$f"; then found=yes; else found=no; fi
        assert "$rb references exclusion $excl" "yes" "$found"
    done
    if grep -qE "\-not -path '\*/_done/\*'" "$f"; then found=yes; else found=no; fi
    assert "$rb scan uses -not -path '*/_done/*'" "yes" "$found"
done

lit_sub() {
  local _v="$1" _p="$2" _r="$3" _cur
  eval "_cur=\$$_v"
  _cur=${_cur//"$_p"/$_r}
  eval "$_v=\$_cur"
}

echo "Test 10: FUNCTIONAL — LITERAL boundary-safe link-rewrite on a REALISTIC clip id (metachars)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp"' EXIT
OLD='@karpathy – 2026-05-25T031232+0200'
NEW="_done/2026-05/$OLD"
SIB="$OLD-extra"
{
  printf -- '- plain [[Clippings/%s]]\n'        "$OLD"
  printf -- '- alias [[Clippings/%s|My Clip]]\n' "$OLD"
  printf -- '- heading [[Clippings/%s#Section]]\n' "$OLD"
  printf -- '- backref (from [[Clippings/%s]])\n' "$OLD"
  printf -- '- sibling [[Clippings/%s]]\n'       "$SIB"
} > "$tmp/note.md"

content="$(cat "$tmp/note.md")"
lit_sub content "[[Clippings/$OLD]]" "[[Clippings/$NEW]]"
lit_sub content "${LB}Clippings/$OLD|" "${LB}Clippings/$NEW|"
lit_sub content "${LB}Clippings/$OLD#" "${LB}Clippings/$NEW#"
printf '%s\n' "$content" > "$tmp/note.out"

rewritten=$(grep -cF "[[Clippings/$NEW" "$tmp/note.out")
assert "4 metachar-id links rewritten literally" "4" "$rewritten"
if grep -qF "[[Clippings/$SIB]]" "$tmp/note.out"; then fb=intact; else fb=clobbered; fi
assert "prefix-sibling link NOT clobbered" "intact" "$fb"
if grep -qF "[[Clippings/$NEW|My Clip]]" "$tmp/note.out"; then al=yes; else al=no; fi
assert "alias tail preserved on rewrite" "yes" "$al"
if grep -qF "[[Clippings/$NEW#Section]]" "$tmp/note.out"; then hd=yes; else hd=no; fi
assert "heading tail preserved on rewrite" "yes" "$hd"
stale=$(grep -cF -e "[[Clippings/$OLD]]" -e "[[Clippings/$OLD|" -e "[[Clippings/$OLD#" "$tmp/note.out")
assert "zero stale OLD links remain (literal boundary-complete verify)" "0" "$stale"

echo "Test 11: FUNCTIONAL — scan excludes _done/_synthesis/_deferred, keeps top-level AND subfolder clips"
tmp2="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp" "$tmp2"' EXIT
mkdir -p "$tmp2/Clippings/_done/2026-05" "$tmp2/Clippings/_synthesis" "$tmp2/Clippings/2026-05"
printf -- '---\ntype: tweet\nharvested_at: 2026-05-29\nprocessed: true\n---\nbody\n' > "$tmp2/Clippings/real.md"
printf -- '---\ntype: tweet\nharvested_at: 2026-05-15\nprocessed: true\n---\nsub\n'  > "$tmp2/Clippings/2026-05/subclip.md"
printf -- '---\ntype: tweet\nharvested_at: 2026-05-01\nprocessed: true\n---\nold\n'  > "$tmp2/Clippings/_done/2026-05/archived.md"
printf -- '---\ntype: synthesis\n---\nproposal\n'                                    > "$tmp2/Clippings/_synthesis/concept.md"
printf -- '---\ntype: pipeline-deferred\n---\nbacklog\n'                             > "$tmp2/Clippings/_deferred.md"
scan="$(find "$tmp2/Clippings" -maxdepth 3 -type f -name '*.md' \
  -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md')"
if grep -qF "/real.md" <<<"$scan"; then f=yes; else f=no; fi
assert "scan keeps top-level inbox clip real.md" "yes" "$f"
if grep -qF "/2026-05/subclip.md" <<<"$scan"; then f=yes; else f=no; fi
assert "scan keeps subfolder clip 2026-05/subclip.md (maxdepth reaches it)" "yes" "$f"
for bad in "_done" "_synthesis" "_deferred.md"; do
    if grep -qF "$bad" <<<"$scan"; then f=leaked; else f=excluded; fi
    assert "scan excludes $bad" "excluded" "$f"
done

echo "Test 12: FUNCTIONAL — dedup canonical-URL index normalizes quotes (I3)"
tmp3="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp" "$tmp2" "$tmp3"' EXIT
mkdir -p "$tmp3/Clippings/_done/2026-05"
printf -- '---\nharvest_url_canonical: "https://x.com/a/status/1"\n---\nold\n' > "$tmp3/Clippings/_done/2026-05/done1.md"
grep -rhoE '^harvest_url_canonical:[[:space:]]*\S.*' "$tmp3/Clippings/_done/" 2>/dev/null \
  | sed -E 's/^harvest_url_canonical:[[:space:]]*//; s/^"//; s/"$//' | sort -u > "$tmp3/done-urls.txt"
elig_url="https://x.com/a/status/1"
if grep -qxF "$elig_url" "$tmp3/done-urls.txt"; then dq=match; else dq=miss; fi
assert "quoted _done url normalizes to match unquoted eligible url" "match" "$dq"

echo "Test 13: FUNCTIONAL — clip's OWN self-ref remaps to _done on graduation"
tmp4="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp" "$tmp2" "$tmp3" "$tmp4"' EXIT
OLD4='@karpathy – 2026-05-25T031232+0200'
NEW4="_done/2026-05/$OLD4"
mkdir -p "$tmp4/Clippings/_done/2026-05" "$tmp4/30-Resources/Tech"
make_selfref_clip() {
  {
    printf -- '---\ntype: tweet\nharvested_at: 2026-05-25\nprocessed: true\n---\n'
    printf -- 'body\n\n## Promotion candidate\n'
    # shellcheck disable=SC2016  # backtick text is literal markdown, not a command substitution
    printf -- '- **Bi-temporal anchor:** carry `derived_from: [[Clippings/%s]]` and fresh date.\n' "$OLD4"
  } > "$1"
}
graduate() {
  mv "$tmp4/Clippings/$OLD4.md" "$tmp4/Clippings/$NEW4.md"
  [ -f "$tmp4/Clippings/$NEW4.md" ] && moved=yes || moved=no
  assert "moved clip exists at dest after mv (pre-rewrite guard)" "yes" "$moved"
  for f in "$@"; do
    [ -s "$f" ] || { assert "rewrite target $f non-empty" "yes" "no"; continue; }
    c="$(cat "$f")"
    lit_sub c "[[Clippings/$OLD4]]" "[[Clippings/$NEW4]]"
    lit_sub c "${LB}Clippings/$OLD4|" "${LB}Clippings/$NEW4|"
    lit_sub c "${LB}Clippings/$OLD4#" "${LB}Clippings/$NEW4#"
    lit_sub c "[[Clippings/$OLD4.md]]" "[[Clippings/$NEW4.md]]"
    lit_sub c "${LB}Clippings/$OLD4.md|" "${LB}Clippings/$NEW4.md|"
    lit_sub c "${LB}Clippings/$OLD4.md#" "${LB}Clippings/$NEW4.md#"
    printf '%s\n' "$c" > "$f"
  done
}
verify_clean() {
  grep -rlF \
    -e "[[Clippings/$OLD4]]"    -e "[[Clippings/$OLD4|"    -e "[[Clippings/$OLD4#" \
    -e "[[Clippings/$OLD4.md]]" -e "[[Clippings/$OLD4.md|" -e "[[Clippings/$OLD4.md#" \
    "$tmp4" --include='*.md' 2>/dev/null | wc -l | tr -d ' '
}

make_selfref_clip "$tmp4/Clippings/$OLD4.md"
printf -- '- see [[Clippings/%s]]\n' "$OLD4" > "$tmp4/30-Resources/Tech/note.md"
hits_before=$(grep -rlF -e "[[Clippings/$OLD4]]" -e "[[Clippings/$OLD4|" -e "[[Clippings/$OLD4#" "$tmp4" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "A: step-3 grep sees clip self-ref + inbound note (2 files)" "2" "$hits_before"
graduate "$tmp4/30-Resources/Tech/note.md" "$tmp4/Clippings/$NEW4.md"
if grep -qF "[[Clippings/$NEW4]]" "$tmp4/Clippings/$NEW4.md"; then sr=remapped; else sr=stale; fi
assert "A: moved clip self-ref remapped to _done path" "remapped" "$sr"
assert "A: zero stale OLD links after self-ref remap (no false revert)" "0" "$(verify_clean)"

rm -f "$tmp4/30-Resources/Tech/note.md" "$tmp4/Clippings/$NEW4.md"
make_selfref_clip "$tmp4/Clippings/$OLD4.md"
hits_b=$(grep -rlF -e "[[Clippings/$OLD4]]" -e "[[Clippings/$OLD4|" -e "[[Clippings/$OLD4#" "$tmp4" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "B: step-3 grep sees only the clip itself (1 file)" "1" "$hits_b"
graduate "$tmp4/Clippings/$NEW4.md"
assert "B: zero stale OLD links (self-ref-only graduates cleanly)" "0" "$(verify_clean)"

rm -f "$tmp4/Clippings/$NEW4.md" "$tmp4/30-Resources/Tech/note.md"
mkdir -p "$tmp4/Clippings/_synthesis"
make_selfref_clip "$tmp4/Clippings/$OLD4.md"
printf -- '- cited as [[Clippings/%s.md]] and aliased [[Clippings/%s.md|alias]]\n' "$OLD4" "$OLD4" \
  > "$tmp4/Clippings/_synthesis/theme.md"
hits_c=$(grep -rlF \
  -e "[[Clippings/$OLD4]]"    -e "[[Clippings/$OLD4|"    -e "[[Clippings/$OLD4#" \
  -e "[[Clippings/$OLD4.md]]" -e "[[Clippings/$OLD4.md|" -e "[[Clippings/$OLD4.md#" \
  "$tmp4" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "C: six-form grep sees the .md-cited synthesis page + clip self-ref (2 files)" "2" "$hits_c"
graduate "$tmp4/Clippings/_synthesis/theme.md" "$tmp4/Clippings/$NEW4.md"
assert "C: .md citation rewritten to the _done path, extension preserved" "yes" \
  "$(grep -qF "[[Clippings/$NEW4.md]]" "$tmp4/Clippings/_synthesis/theme.md" && echo yes || echo no)"
assert "C: .md alias form rewritten too" "yes" \
  "$(grep -qF "[[Clippings/$NEW4.md|alias]]" "$tmp4/Clippings/_synthesis/theme.md" && echo yes || echo no)"
assert "C: zero stale OLD links across all six forms (no silently dangling .md citation)" "0" "$(verify_clean)"

echo "Test 14: FUNCTIONAL — _deferred Enricher gaps section counts hosts and omits empty"
tmp5="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp" "$tmp2" "$tmp3" "$tmp4" "$tmp5"' EXIT
mkdir -p "$tmp5/Clippings"
make_gap_clip() {
  printf -- '---\ntype: article\nharvest_enricher_gap: %s\n---\nbody\n' "$2" > "$tmp5/Clippings/$1.md"
}
make_gap_clip a tiktok.com
make_gap_clip b tiktok.com
make_gap_clip c linkedin.com
gap_section="$(
  grep -rhoE '^harvest_enricher_gap:[[:space:]]*\S.*' "$tmp5/Clippings" 2>/dev/null \
    | sed -E 's/^harvest_enricher_gap:[[:space:]]*//; s/^"//; s/"$//' \
    | sort | uniq -c | sort -rn \
    | awk 'BEGIN{print "## Enricher gaps"} {print "- " $2 " — " $1 " clips"}'
)"
first_gap="$(printf '%s\n' "$gap_section" | sed -n '2p')"
second_gap="$(printf '%s\n' "$gap_section" | sed -n '3p')"
assert "Enricher gaps section header rendered" "## Enricher gaps" "$(printf '%s\n' "$gap_section" | sed -n '1p')"
assert "Enricher gaps sorted by count desc: tiktok first" "- tiktok.com — 2 clips" "$first_gap"
assert "Enricher gaps includes linkedin count" "- linkedin.com — 1 clips" "$second_gap"
empty_section="$(
  mkdir -p "$tmp5/empty/Clippings"
  grep -rhoE '^harvest_enricher_gap:[[:space:]]*\S.*' "$tmp5/empty/Clippings" 2>/dev/null \
    | sed -E 's/^harvest_enricher_gap:[[:space:]]*//; s/^"//; s/"$//' \
    | sort | uniq -c | sort -rn \
    | awk 'NF{if(!seen){print "## Enricher gaps"; seen=1} print "- " $2 " — " $1 " clips"}'
)"
assert "Enricher gaps section omitted when empty" "" "$empty_section"

echo "Test 15: FUNCTIONAL — _deferred Stuck-in-inbox section"
tmp6="$(mktemp -d "${TMPDIR:-/tmp}/archive-clips.XXXXXX")" || exit 1; trap 'rm -rf "$cmd_dir" "$tmp" "$tmp2" "$tmp3" "$tmp4" "$tmp5" "$tmp6"' EXIT
mkdir -p "$tmp6/Clippings/_synthesis"
make_stuck_clip() {
  {
    echo "---"
    echo "harvested_at: $2"
    echo "processed: true"
    echo "triaged_at: $2"
    [ -n "$3" ] && printf '%s\n' "$3"
    echo "---"
    echo "body"
  } > "$tmp6/Clippings/$1.md"
}
make_stuck_clip "cleared-hold" "2026-08-03" ""
make_stuck_clip "still-pending" "2026-08-10" "ig_media_pending: true"
make_stuck_clip "cited-elsewhere" "2026-08-05" ""
make_stuck_clip "marker-cited" "2026-08-15" "evidence_pending: true"
printf -- '[[Clippings/cited-elsewhere]]\n[[Clippings/marker-cited]]\n' > "$tmp6/Clippings/_synthesis/page.md"

TODAY_FIXTURE="2026-08-17"
grep -rhoE '\[\[Clippings/[^]|#]+' "$tmp6/Clippings/_synthesis/" 2>/dev/null \
  | sed -E 's/^\[\[Clippings\///; s/\.md$//' | sort -u > "$tmp6/synth-refs.txt"

stuck_section="$(
  for f in "$tmp6/Clippings/"*.md; do
    base="$(basename "$f" .md)"
    grep -q "^harvested_at:[[:space:]]*\S" "$f" || continue
    fm_true "$f" processed || continue
    if fm_true "$f" evidence_pending; then
      epend=true
    else
      epend=absent
      grep -qxF "$base" "$tmp6/synth-refs.txt" && continue
    fi
    triaged="$(grep -m1 '^triaged_at:' "$f" | sed -E 's/^triaged_at:[[:space:]]*//')"
    epoch_of() {
      date -d "$1" +%s 2>/dev/null || date -j -f '%Y-%m-%d' "$1" +%s 2>/dev/null
    }
    days=$(( ( $(epoch_of "$TODAY_FIXTURE") - $(epoch_of "$triaged") ) / 86400 ))
    if fm_true "$f" ig_media_pending; then
      pending=true
    else
      pending=cleared
    fi
    echo "- [[Clippings/$base]] — processed $triaged, ${days}d stuck; ig_media_pending=$pending, evidence_pending=$epend"
  done | sort
)"
assert "cited-elsewhere clip excluded from stuck list" "" \
  "$(printf '%s\n' "$stuck_section" | grep -F 'cited-elsewhere' || true)"
assert "cleared-hold clip rendered with ig_media_pending=cleared" \
  "- [[Clippings/cleared-hold]] — processed 2026-08-03, 14d stuck; ig_media_pending=cleared, evidence_pending=absent" \
  "$(printf '%s\n' "$stuck_section" | grep -F 'cleared-hold')"
assert "still-pending clip rendered with ig_media_pending=true" \
  "- [[Clippings/still-pending]] — processed 2026-08-10, 7d stuck; ig_media_pending=true, evidence_pending=absent" \
  "$(printf '%s\n' "$stuck_section" | grep -F 'still-pending')"
assert "marker clip is excluded from eligibility/dedup and listed stuck DESPITE being synthesis-cited" \
  "- [[Clippings/marker-cited]] — processed 2026-08-15, 2d stuck; ig_media_pending=cleared, evidence_pending=true" \
  "$(printf '%s\n' "$stuck_section" | grep -F 'marker-cited')"

mkdir -p "$tmp6/empty/Clippings/_synthesis"
printf -- '---\nharvested_at: 2026-08-12\nprocessed: true\ntriaged_at: 2026-08-12\n---\nbody\n' \
  > "$tmp6/empty/Clippings/md-cited.md"
printf -- '[[Clippings/md-cited.md]]\n' > "$tmp6/empty/Clippings/_synthesis/page.md"
grep -rhoE '\[\[Clippings/[^]|#]+' "$tmp6/empty/Clippings/_synthesis/" 2>/dev/null \
  | sed -E 's/^\[\[Clippings\///; s/\.md$//' | sort -u > "$tmp6/empty/synth-refs.txt"
empty_stuck_entries="$(
  for f in "$tmp6/empty/Clippings/"*.md; do
    base="$(basename "$f" .md)"
    grep -q "^harvested_at:[[:space:]]*\S" "$f" || continue
    grep -q "^processed:[[:space:]]*true[[:space:]]*$" "$f" || continue
    grep -qxF "$base" "$tmp6/empty/synth-refs.txt" && continue
    echo "unexpected fixture: $base"
  done
)"
if [ -n "$empty_stuck_entries" ]; then
  empty_stuck_render="$empty_stuck_entries"
else
  empty_stuck_render="_(none)_"
fi
assert ".md-cited clip exercises predicate and renders empty stuck section" "_(none)_" "$empty_stuck_render"

echo "Test 16: harvest-completion gate (G-8) documented in all three downstream runbooks"
for rb in triage-clips.md synthesize-clips.md archive-clips.md; do
    f="$CMDS/$rb"
    g8_section=$(awk '/^### G-8/{p=1;next} /^### /{if(p) exit} p' "$f")
    if grep -qF ".harvest.done" "$f"; then found=yes; else found=no; fi
    assert "$rb checks .harvest.done" "yes" "$found"
    if grep -qiF "upstream harvest incomplete" "$f"; then found=yes; else found=no; fi
    assert "$rb aborts with 'upstream harvest incomplete'" "yes" "$found"
    out=$(printf '%s' "$g8_section" | grep -E "Exit 2")
    if [ -n "$out" ]; then found=yes; else found=no; fi
    assert "$rb documents Exit 2 on the gate" "yes" "$found"
    if grep -qiF "fresh only if" "$f"; then found=yes; else found=no; fi
    assert "$rb has no date-freshness wording (marker presence alone gates, since G-2 invalidates at harvest start)" "no" "$found"
done

echo "Test 17: run output separates structurally-stuck clips from retry-next-run skips"
if grep -qF '⊘ <clip-filename.md> — skipped (stuck):' "$CMD"; then found=yes; else found=no; fi
assert "logging contract declares a distinct 'skipped (stuck)' line" "yes" "$found"
if grep -qF 'archive-clips: <T> stuck in inbox' "$CMD"; then found=yes; else found=no; fi
assert "final summary declares the stuck-in-inbox line" "yes" "$found"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -gt 0 ] && exit 1 || exit 0
