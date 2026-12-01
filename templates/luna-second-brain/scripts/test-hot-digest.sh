#!/usr/bin/env bash
# Tests for scripts/hot-digest.sh: the clip pipeline rewrites ONLY the
# "## Pipeline Digest" section of hot.md; the agent-owned "## Active Context"
# section stays byte-identical.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOT_DIGEST="$HERE/hot-digest.sh"

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }

TMP=$(mktemp -d -t hot-digest.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

section() { awk -v h="$2" '$0 == h { on = 1; print; next } on && /^## / { on = 0 } on { print }' "$1"; }
sha_of() { if [ -f "$1" ]; then sha256sum "$1" | cut -d' ' -f1; else echo MISSING; fi; }

if [ ! -f "$HOT_DIGEST" ]; then
    fail "H0 scripts/hot-digest.sh exists" "missing: $HOT_DIGEST"
    echo; echo "1 test(s) failed."; exit 1
fi

printf -- '- 2026-12-02 harvest: 5 ok, 1 partial.\n- 2026-12-02 triage: 6 clips.\n' > "$TMP/body.md"

V="$TMP/v1"; mkdir -p "$V"
{
    printf -- '---\ntype: meta\nai-first: true\nupdated: 2026-11-30\n---\n\n# Hot cache\n\n'
    printf '## Active Context\n<!-- agent-owned: the clip pipeline never edits this section -->\n'
    printf 'Top priority: ship the vault fix.  \n\n- [[10-Projects/foo]] in flight\n\tTabbed line\n\n'
    printf '## Pipeline Digest\n<!-- pipeline-owned: replaced on every run -->\n- stale digest line\n'
} > "$V/hot.md"
section "$V/hot.md" '## Active Context' > "$TMP/active.before"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02; rc=$?
assert_eq "H1 digest update rc" "0" "$rc"
section "$V/hot.md" '## Active Context' > "$TMP/active.after"
assert_eq "H2 the Active Context section is byte-identical" "$(sha_of "$TMP/active.before")" "$(sha_of "$TMP/active.after")"
if section "$V/hot.md" '## Pipeline Digest' | grep -q 'harvest: 5 ok'; then pass "H3 the digest carries the new body"; else fail "H3 the digest carries the new body" "new line absent"; fi
if grep -q 'stale digest line' "$V/hot.md"; then fail "H4 the old digest body is replaced" "stale line survived"; else pass "H4 the old digest body is replaced"; fi
assert_eq "H5 frontmatter updated: is set" "1" "$(grep -c '^updated: 2026-12-02$' "$V/hot.md")"
assert_eq "H6 one digest heading" "1" "$(grep -c '^## Pipeline Digest$' "$V/hot.md")"
first=$(sha_of "$V/hot.md")
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02; rc=$?
assert_eq "H7a second run rc" "0" "$rc"
assert_eq "H7 a second run with the same body is a no-op" "$first" "$(sha_of "$V/hot.md")"

V="$TMP/v2"; mkdir -p "$V"
printf -- '---\nupdated: 2026-11-30\n---\n## Pipeline Digest\n- old\n\n## Notes\nkeep me\n' > "$V/hot.md"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02; rc=$?
assert_eq "H8a rc" "0" "$rc"
assert_eq "H8 a section after the digest is byte-identical" "$(printf '## Notes\nkeep me\n')" "$(section "$V/hot.md" '## Notes')"

V="$TMP/v3"; mkdir -p "$V"
printf -- '---\ntype: meta\n---\n\n## Last Updated\n2026-11-30\n\n## Active Threads\n- a thread\n' > "$V/hot.md"
cp "$V/hot.md" "$TMP/legacy.before"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02
head -c "$(wc -c < "$TMP/legacy.before")" "$V/hot.md" > "$TMP/legacy.prefix"
if cmp -s "$TMP/legacy.before" "$TMP/legacy.prefix"; then pass "H9 legacy hot.md: the old bytes are a prefix of the new file"; else fail "H9 legacy hot.md: the old bytes are a prefix of the new file" "an old byte changed"; fi
assert_eq "H10 legacy hot.md gains the digest section" "1" "$(grep -c '^## Pipeline Digest$' "$V/hot.md")"

V="$TMP/v4"; mkdir -p "$V"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02; rc=$?
assert_eq "H11 no hot.md: rc 0" "0" "$rc"
assert_eq "H12 no hot.md: none is created" "MISSING" "$(sha_of "$V/hot.md")"

V="$TMP/v5"; mkdir -p "$V"
printf -- '---\r\nupdated: 2026-11-30\r\n---\r\n## Pipeline Digest\r\n- old\r\n' > "$V/hot.md"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02; rc=$?
assert_eq "H13 CRLF hot.md: rc" "0" "$rc"
assert_eq "H14 CRLF hot.md: one digest heading, no duplicate" "1" "$(grep -c '^## Pipeline Digest' "$V/hot.md")"
assert_eq "H15 CRLF hot.md: updated: refreshed" "1" "$(grep -c '^updated: 2026-12-02$' "$V/hot.md")"

V="$TMP/v6"; mkdir -p "$V"
printf -- '---\nupdated: 2026-11-30\n---\n## Pipeline Digest\n- old\n' > "$V/real.md"
ln -s real.md "$V/hot.md"
bash "$HOT_DIGEST" "$V" "$TMP/body.md" 2026-12-02 2>/dev/null; rc=$?
assert_eq "H16 a symlinked hot.md is refused" "1" "$rc"
assert_eq "H17 the symlink is still a symlink" "yes" "$([ -L "$V/hot.md" ] && echo yes || echo no)"

echo
if [ "$FAILED" -eq 0 ]; then echo "All hot-digest tests passed."; else echo "$FAILED test(s) failed."; exit 1; fi
