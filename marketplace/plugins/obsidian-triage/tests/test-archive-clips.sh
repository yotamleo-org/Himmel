#!/usr/bin/env bash
# Invariant tests for /archive-clips (Stage 4).
#
# Structural: the runbook declares the right tools/gates and the
# inbox-internal exclusions (_synthesis/_done/_deferred) are present in
# ALL FOUR pipeline runbooks.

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
