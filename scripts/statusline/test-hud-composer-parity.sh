#!/usr/bin/env bash
# Test for scripts/statusline/hud-custom-lines.sh — the spawn-free hud composer
# Hermetic: seeded transcript + seeded economics caches +
# seeded rollup/handover; no git/jira/network beyond the local worktree branch.
# Exit: 0 = all pass, 1 = at least one failed.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
COMPOSER="$DIR/hud-custom-lines.sh"
SEGMENT="$ROOT/where-are-we/statusline-segment.sh"

FAILED=0; PASSED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_DOCTOR_STATE_DIR="$TMP/doctor-state"

spawn_hits=0
strip_comments() { sed -E 's/^[[:space:]]*#.*//; s/([[:space:]])#.*/\1/' "$1"; }
for f in "$COMPOSER" "$SEGMENT"; do
    hit="$(strip_comments "$f" | grep -nE '&[[:space:]]*disown|\([^)]*&[[:space:]]*\)|[^&>|]&[[:space:]]*$' || true)"
    if [ -n "$hit" ]; then
        echo "  detached-spawn pattern in $f:"
        printf '%s\n' "$hit" | sed 's/^/    /'
        spawn_hits=$((spawn_hits + 1))
    fi
done
if [ "$spawn_hits" -eq 0 ]; then
    pass "static no-spawn: composer + segment carry no detached-fork pattern"
else
    fail "static no-spawn: $spawn_hits file(s) carry a detached-fork pattern"
fi

TRANSCRIPT="$TMP/transcript.jsonl"
{
  printf '%s\n' '{"type":"assistant","message":{"usage":{"cache_read_input_tokens":1500000,"cache_creation_input_tokens":60000,"input_tokens":30000}}}'
  printf '%s\n' '{"type":"assistant","message":{"usage":{"cache_read_input_tokens":500000,"cache_creation_input_tokens":40000,"input_tokens":20000}}}'
  printf '%s\n' '{"type":"user","message":{"content":"ignored"}}'
} > "$TRANSCRIPT"

ECON_DIR="$TMP/econ"; mkdir -p "$ECON_DIR"
printf '%s\n' '{"reads":45000000,"writes":12000000,"inputs":3000000}' > "$ECON_DIR/cache-all-stats.json"

branch="$(git -C "$ROOT/.." symbolic-ref --short HEAD 2>/dev/null || true)"
key=""
case "$branch" in
    */*) key="$(printf '%s' "${branch#*/}" | sed -n 's/^\([A-Za-z][A-Za-z]*-[0-9][0-9]*\).*/\1/p' | tr '[:lower:]' '[:upper:]')" ;;
esac
ROLLDIR="$TMP/roll"; mkdir -p "$ROLLDIR"
HROOT="$TMP/handover"; mkdir -p "$HROOT/breadcrumbs"
if [ -n "$key" ]; then
    printf '%s\n' "{\"epic\":\"HIMMEL-654\",\"done\":7,\"total\":20,\"refreshed_at\":\"2026-07-06T00:00:00Z\"}" > "$ROLLDIR/where-are-we-rollup-$key.json"
    printf '%s\n' "{\"version\":1,\"ticket\":\"$key\"}" > "$HROOT/breadcrumbs/$key.json"
fi

WT="$(cd "$ROOT/.." && pwd)"
stdin_json="$(printf '{"model":{"id":"claude-opus-4-8"},"transcript_path":"%s","cwd":"%s"}' "$TRANSCRIPT" "$WT")"

run_composer() {
    printf '%s' "$stdin_json" | \
        HIMMEL_WHERE_ARE_WE_ROLLUP_DIR="$ROLLDIR" HANDOVER_DIR="$HROOT" \
        CLAUDE_ALL_SESSIONS_CACHE_DIR="$ECON_DIR" \
        HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT=30 \
        bash "$COMPOSER" 2>/dev/null
}

econ_row_re='^(session|session~|all|all~|week|month|total) |r:.*w:.*hit:|used:'
sample_rows="$(printf 'session  r:2.0M  w:100k  hit:97%%\nall      r:45.0M  w:12.0M  hit:93%%\ntotal    used:60.0M\n')"
if [ "$(grep -cE "$econ_row_re" <<< "$sample_rows")" = 3 ]; then
    pass "positive control -> the matcher flags all three economics rows"
else
    fail "positive control -> the matcher missed a known economics row"
fi
out="$(run_composer)"
econ_hits="$(grep -E "$econ_row_re" <<< "$out")"; econ_rc=$?
if [ "$econ_rc" -eq 1 ]; then
    pass "no session / all-sessions / total-used row in the render"
else
    fail "grep rc=$econ_rc (0 = a row printed, 2 = matcher error): $econ_hits"
fi

if grepq "$out" -E 'net +[+-]?\$'; then
    fail "no-money -> a '\$' net figure is back: $(printf '%s\n' "$out" | grep -E 'net +[+-]?\$')"
else
    pass "no-money -> no net \$ figure anywhere in the render"
fi
if grepq "$out" -F 'cache:'; then
    fail "no-cache-field -> 'cache:' is back: $(printf '%s\n' "$out" | grep -F 'cache:')"
else
    pass "no-cache-field -> no 'cache:' field anywhere in the render"
fi

if [ -n "$key" ]; then
    seg_line="$(printf '%s' "$stdin_json" | HIMMEL_WHERE_ARE_WE_ROLLUP_DIR="$ROLLDIR" HANDOVER_DIR="$HROOT" \
                bash "$SEGMENT" --cwd "$WT" 2>/dev/null)"
    if [ -n "$seg_line" ] && LC_ALL=C grepq "$out" -F "$seg_line"; then
        pass "WAW parity -> composer emits the segment line verbatim ('$seg_line')"
    else
        fail "WAW parity -> seg='$seg_line' not found in composer out"
    fi
    if grepq "$out" -F 'HIMMEL-654 7/20'; then
        pass "WAW rollup -> 'HIMMEL-654 7/20' present"
    else
        fail "WAW rollup -> epic part missing"
    fi
else
    pass "WAW parity -> SKIPPED (branch '$branch' yields no ticket key)"
fi

SHIFT_TMP="$TMP/cwdshift"
mkdir -p "$SHIFT_TMP/where-are-we"
printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null 2>&1 || true' 'echo "SEG-CWD=$2"' \
    > "$SHIFT_TMP/where-are-we/statusline-segment.sh"
cp -r "$DIR" "$SHIFT_TMP/statusline"
out_shift="$(printf '{"transcript_path":"","cwd":"/expected/cwd"}' | \
    CLAUDE_ALL_SESSIONS_CACHE_DIR="$ECON_DIR" bash "$SHIFT_TMP/statusline/hud-custom-lines.sh" 2>/dev/null)"
if grepq "$out_shift" -F 'SEG-CWD=/expected/cwd'; then
    pass "empty transcript_path -> cwd survives (no leading-empty-field shift)"
else
    fail "empty transcript_path -> cwd shifted: $(printf '%s\n' "$out_shift" | grep -F 'SEG-CWD=' || echo '(no SEG-CWD line)')"
fi
out_off="$(printf '%s' "$stdin_json" | HIMMEL_WHERE_ARE_WE=0 \
    HIMMEL_WHERE_ARE_WE_ROLLUP_DIR="$ROLLDIR" HANDOVER_DIR="$HROOT" \
    CLAUDE_ALL_SESSIONS_CACHE_DIR="$ECON_DIR" bash "$COMPOSER" 2>/dev/null)"
first_line="$(printf '%s\n' "$out_off" | head -n1)"
if ! grepq "$out_off" -F '⎇'; then
    pass "env-knob HIMMEL_WHERE_ARE_WE=0 -> WAW suppressed (first line: '$first_line')"
else
    fail "env-knob HIMMEL_WHERE_ARE_WE=0 -> WAW still present"
fi

out_empty="$(printf '{"model":{"id":"claude-opus-4-8"},"transcript_path":"/nonexistent","cwd":"%s"}' "$WT" | \
    HIMMEL_WHERE_ARE_WE_ROLLUP_DIR="$ROLLDIR" HANDOVER_DIR="$HROOT" \
    HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT=30 \
    CLAUDE_ALL_SESSIONS_CACHE_DIR="$TMP/empty" bash "$COMPOSER" 2>/dev/null)"; rc=$?
grep -qE "$econ_row_re" <<< "$out_empty"; empty_grep_rc=$?
if [ "$rc" -eq 0 ] && [ "$empty_grep_rc" -eq 1 ]; then
    pass "fail-open -> missing transcript and caches: exit 0, no economics row"
else
    fail "fail-open -> rc=$rc grep-rc=$empty_grep_rc out='$out_empty'"
fi

echo "---"
echo "composer: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
