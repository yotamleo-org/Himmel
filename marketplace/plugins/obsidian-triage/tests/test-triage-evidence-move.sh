#!/usr/bin/env bash
# Functional tests for /triage-clips Phase 8 — move processed clip to
# Clippings/_evidence/ with boundary-safe inbound-link rewrite.
#
# Mirrors test-archive-clips.sh Tests 10+13 in style: simulates the
# move+rewrite algorithm directly in shell on a hermetic temp vault,
# then asserts end-state rather than invoking the LLM agent.
#
# TDD: these tests were written BEFORE Phase 8 was added to triage-clips.md.
# The shell logic tested here IS the algorithm Phase 8 specifies.

set -u -o pipefail

pass=0
fail=0
assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ID='@karpathy – 2026-05-25T031232+0200'
BASENAME="$ID"
OLD="$ID"
NEW="_evidence/$BASENAME"
SIB="$ID-extra"

mkdir -p "$tmp/Clippings/_evidence"
mkdir -p "$tmp/Clippings/_synthesis"
mkdir -p "$tmp/50-Journal/Daily"
mkdir -p "$tmp/30-Resources/Tech"

{
    printf -- '---\ntype: research\nharvested_at: 2026-05-25\nprocessed: true\n'
    printf -- 'triaged_at: 2026-05-25\nevidence_kind:\n  - concepts\n  - tools\n---\n'
    printf -- 'body\n\n## Promotion candidate\n'
    # shellcheck disable=SC2016  # backtick is literal markdown text, not command substitution
    printf -- '- **Bi-temporal anchor:** carry `derived_from: [[Clippings/%s]]` and fresh date.\n' "$ID"
} > "$tmp/Clippings/$ID.md"

{
    printf -- '---\ndate: 2026-05-25\ntype: daily\n---\n\n## Actions from clips\n'
    printf -- '- [ ] do thing (from [[Clippings/%s]])\n' "$ID"
} > "$tmp/50-Journal/Daily/2026-05-25.md"

{
    printf -- '- see [[Clippings/%s]]\n' "$ID"
    printf -- '- alias [[Clippings/%s|Karpathy Note]]\n' "$ID"
} > "$tmp/30-Resources/Tech/review.md"

printf -- '- cite [[Clippings/%s#Key Ideas]]\n' "$ID" > "$tmp/30-Resources/Tech/headed.md"

{
    printf -- '- plain md: [[Clippings/%s.md]]\n' "$ID"
    printf -- '- alias md: [[Clippings/%s.md|Karpathy Thread]]\n' "$ID"
    printf -- '- heading md: [[Clippings/%s.md#Key Ideas]]\n' "$ID"
} > "$tmp/Clippings/_synthesis/synth.md"

{
    printf -- '- link [[Clippings/%s]]\n' "$SIB"
    printf -- '- linkmd [[Clippings/%s.md]]\n' "$SIB"
} > "$tmp/Clippings/$SIB.md"

echo "Test 1: step-3 grep finds all inbound link files (self-ref + daily + external + heading + .md synthesis)"
hits=$(grep -rlF \
    -e "[[Clippings/$OLD]]" \
    -e "[[Clippings/$OLD|" \
    -e "[[Clippings/$OLD#" \
    -e "[[Clippings/$OLD.md]]" \
    -e "[[Clippings/$OLD.md|" \
    -e "[[Clippings/$OLD.md#" \
    "$tmp" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "step-3 grep finds 5 inbound link files before move (incl .md synthesis)" "5" "$hits"

echo "Test 1b: .md-form synthesis page IS among the step-3 hits (non-vacuous .md enumerate)"
if grep -lF \
    -e "[[Clippings/$OLD.md]]" \
    -e "[[Clippings/$OLD.md|" \
    -e "[[Clippings/$OLD.md#" \
    "$tmp/Clippings/_synthesis/synth.md" >/dev/null 2>&1; then f=found; else f=missed; fi
assert "synthesis .md citation enumerated by six-form grep" "found" "$f"

echo "Test 2: prefix-sibling NOT in step-3 hits (boundary-complete correctness, incl .md)"
hits_sib=$(grep -rlF \
    -e "[[Clippings/$OLD]]" \
    -e "[[Clippings/$OLD|" \
    -e "[[Clippings/$OLD#" \
    -e "[[Clippings/$OLD.md]]" \
    -e "[[Clippings/$OLD.md|" \
    -e "[[Clippings/$OLD.md#" \
    "$tmp/Clippings/$SIB.md" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "prefix-sibling excluded from step-3 hits (boundary safe, incl .md)" "0" "$hits_sib"

CLIP_OLD_PATH="$tmp/Clippings/$ID.md"

INBOUND_LIST="$tmp/inbound.txt"
grep -rlF \
    -e "[[Clippings/$OLD]]" \
    -e "[[Clippings/$OLD|" \
    -e "[[Clippings/$OLD#" \
    -e "[[Clippings/$OLD.md]]" \
    -e "[[Clippings/$OLD.md|" \
    -e "[[Clippings/$OLD.md#" \
    "$tmp" --include='*.md' 2>/dev/null > "$INBOUND_LIST" || true

mv "$tmp/Clippings/$OLD.md" "$tmp/Clippings/$NEW.md"

echo "Test 3: clip moved to Clippings/_evidence/<basename>.md"
moved=$([ -f "$tmp/Clippings/$NEW.md" ] && echo yes || echo no)
assert "clip moved to Clippings/_evidence/<basename>.md" "yes" "$moved"

echo "Test 4: clip gone from top-level Clippings/"
gone=$([ ! -f "$tmp/Clippings/$OLD.md" ] && echo yes || echo no)
assert "clip gone from top-level Clippings/" "yes" "$gone"

lit_sub() {
  local _v="$1" _p="$2" _r="$3" _cur
  eval "_cur=\$$_v"
  _cur=${_cur//"$_p"/$_r}
  eval "$_v=\$_cur"
}

while IFS= read -r f; do
    rewrite_at="$f"
    if [ "$f" = "$CLIP_OLD_PATH" ]; then
        rewrite_at="$tmp/Clippings/$NEW.md"
    fi
    [ -f "$rewrite_at" ] || continue
    c="$(cat "$rewrite_at")"
    lit_sub c "[[Clippings/$OLD]]" "[[Clippings/$NEW]]"
    lit_sub c "[[Clippings/$OLD|" "[[Clippings/$NEW|"
    lit_sub c "[[Clippings/$OLD#" "[[Clippings/$NEW#"
    lit_sub c "[[Clippings/$OLD.md]]" "[[Clippings/$NEW.md]]"
    lit_sub c "[[Clippings/$OLD.md|" "[[Clippings/$NEW.md|"
    lit_sub c "[[Clippings/$OLD.md#" "[[Clippings/$NEW.md#"
    printf '%s\n' "$c" > "$rewrite_at"
done < "$INBOUND_LIST"

echo "Test 5: daily backref rewritten to [[Clippings/_evidence/<basename>]]"
daily="$tmp/50-Journal/Daily/2026-05-25.md"
if grep -qF "[[Clippings/$NEW]]" "$daily"; then f=yes; else f=no; fi
assert "daily backref rewritten to [[Clippings/$NEW]]" "yes" "$f"

echo "Test 6: external note plain link rewritten"
ext="$tmp/30-Resources/Tech/review.md"
if grep -qF "[[Clippings/$NEW]]" "$ext"; then f=yes; else f=no; fi
assert "external note plain link rewritten" "yes" "$f"

echo "Test 7: external note alias link rewritten (tail preserved)"
if grep -qF "[[Clippings/$NEW|Karpathy Note]]" "$ext"; then f=yes; else f=no; fi
assert "external note alias tail preserved on rewrite" "yes" "$f"

echo "Test 7b: heading-anchored link rewritten (# form, tail preserved) — non-vacuous # coverage"
headed="$tmp/30-Resources/Tech/headed.md"
if grep -qF "[[Clippings/$NEW#Key Ideas]]" "$headed"; then f=yes; else f=no; fi
assert "external note heading tail preserved on rewrite (# form)" "yes" "$f"

synth="$tmp/Clippings/_synthesis/synth.md"
echo "Test 7c: .md]] synthesis citation rewritten to _evidence/<base>.md]] (suffix preserved)"
if grep -qF "[[Clippings/$NEW.md]]" "$synth"; then f=yes; else f=no; fi
assert ".md]] citation → [[Clippings/$NEW.md]]" "yes" "$f"

echo "Test 7d: .md|alias synthesis citation rewritten (suffix + alias tail preserved)"
if grep -qF "[[Clippings/$NEW.md|Karpathy Thread]]" "$synth"; then f=yes; else f=no; fi
assert ".md|alias citation → [[Clippings/$NEW.md|Karpathy Thread]]" "yes" "$f"

echo "Test 7e: .md#heading synthesis citation rewritten (suffix + heading tail preserved)"
if grep -qF "[[Clippings/$NEW.md#Key Ideas]]" "$synth"; then f=yes; else f=no; fi
assert ".md#heading citation → [[Clippings/$NEW.md#Key Ideas]]" "yes" "$f"

echo "Test 8: moved clip self-ref remapped at new path"
dest="$tmp/Clippings/$NEW.md"
if grep -qF "[[Clippings/$NEW]]" "$dest"; then f=remapped; else f=stale; fi
assert "moved clip self-ref remapped to _evidence path" "remapped" "$f"

echo "Test 9: prefix-sibling NOT touched"
if grep -qF "[[Clippings/$SIB]]" "$tmp/Clippings/$SIB.md"; then f=intact; else f=clobbered; fi
assert "prefix-sibling [[Clippings/$SIB]] intact" "intact" "$f"

echo "Test 9b: sibling .md form NOT touched (boundary guard, .md)"
if grep -qF "[[Clippings/$SIB.md]]" "$tmp/Clippings/$SIB.md"; then f=intact; else f=clobbered; fi
assert "prefix-sibling [[Clippings/$SIB.md]] intact" "intact" "$f"

echo "Test 10: boundary-complete verify — zero stale OLD links across vault (SIX forms)"
stale=$(grep -rlF \
    -e "[[Clippings/$OLD]]" \
    -e "[[Clippings/$OLD|" \
    -e "[[Clippings/$OLD#" \
    -e "[[Clippings/$OLD.md]]" \
    -e "[[Clippings/$OLD.md|" \
    -e "[[Clippings/$OLD.md#" \
    "$tmp" --include='*.md' 2>/dev/null | wc -l | tr -d ' ')
assert "zero stale [[Clippings/<OLD>]] (literal six-form boundary-complete verify)" "0" "$stale"

echo "Test 11: triage scan (maxdepth 2, -not -path '*/_evidence/*') excludes moved clip"
triage_scan=$(find "$tmp/Clippings" -maxdepth 2 -type f -name '*.md' \
    -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md' \
    -not -path '*/_evidence/*' 2>/dev/null)
if grep -qF "/$ID.md" <<<"$triage_scan"; then f=leaked; else f=excluded; fi
assert "triage scan excludes moved clip" "excluded" "$f"

echo "Test 12: archive eligibility scan (maxdepth 3) also excludes moved clip"
archive_scan=$(find "$tmp/Clippings" -maxdepth 3 -type f -name '*.md' \
    -not -path '*/_synthesis/*' -not -path '*/_done/*' -not -name '_deferred.md' \
    -not -path '*/_evidence/*' 2>/dev/null)
if grep -qF "/$ID.md" <<<"$archive_scan"; then f=leaked; else f=excluded; fi
assert "archive scan excludes moved clip (_evidence/ excluded)" "excluded" "$f"

echo "Test 13: sibling remains visible in scans (not accidentally excluded)"
if grep -qF "/$SIB.md" <<<"$triage_scan"; then f=visible; else f=missing; fi
assert "prefix-sibling still visible in triage scan" "visible" "$f"

PLAIN='plain-processed-clip'
PEND='pending-ig-clip'
printf -- '---\ntype: article\nprocessed: true\ntriaged_at: 2026-07-08\n---\nplain body\n' \
    > "$tmp/Clippings/$PLAIN.md"
printf -- '---\ntype: article\nprocessed: true\ntriaged_at: 2026-07-08\nig_media_pending: true\n---\npending body\n' \
    > "$tmp/Clippings/$PEND.md"

for base in "$PLAIN" "$PEND"; do
    src="$tmp/Clippings/$base.md"
    if grep -qE '^ig_media_pending:[[:space:]]*true' "$src"; then
        continue
    fi
    mv "$src" "$tmp/Clippings/_evidence/$base.md"
done

echo "Test 14: step-0 filter -- plain processed clip lands in _evidence/"
moved_plain=$([ -f "$tmp/Clippings/_evidence/$PLAIN.md" ] && [ ! -f "$tmp/Clippings/$PLAIN.md" ] && echo yes || echo no)
assert "plain processed clip moved to _evidence/ (not held)" "yes" "$moved_plain"

echo "Test 15: step-0 filter -- ig_media_pending clip stays in Clippings/ (held)"
held_pend=$([ -f "$tmp/Clippings/$PEND.md" ] && [ ! -f "$tmp/Clippings/_evidence/$PEND.md" ] && echo yes || echo no)
assert "ig_media_pending clip stays in inbox (Phase-8 step-0 hold)" "yes" "$held_pend"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -gt 0 ] && exit 1 || exit 0
