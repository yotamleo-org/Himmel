#!/usr/bin/env bash
# test-read-clamp.sh — house-style test harness for read-clamp.sh.
# Platform guard: bash-only -- exercises the bash-only hook above.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HERE/read-clamp.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0

WORK=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK"' EXIT

RUNTIME_DIR="$WORK/xdg-runtime"
mkdir -p "$RUNTIME_DIR"

SMALL_FILE="$WORK/small.txt"
BIG_FILE="$WORK/big.txt"
seq 1 3 > "$SMALL_FILE"
seq 1 10 > "$BIG_FILE"

LINES_ENV="HIMMEL_READ_CLAMP_LINES=5"

run_case() {
    local json="$1" extra_env="${2:-}" runtime="${3:-$RUNTIME_DIR}"
    # shellcheck disable=SC2086 # intentional word-splitting: LINES_ENV/extra_env carry space-separated VAR=val assignments for env
    printf '%s' "$json" | env $LINES_ENV XDG_RUNTIME_DIR="$runtime" $extra_env bash "$HOOK" >"$WORK/stdout" 2>"$WORK/stderr"
    echo "$?"
}

run_case_default() {
    printf '%s' "$1" | env -u HIMMEL_READ_CLAMP_LINES XDG_RUNTIME_DIR="$RUNTIME_DIR" HIMMEL_CONSOLE_LEG=1 bash "$HOOK" >"$WORK/stdout" 2>"$WORK/stderr"
    echo "$?"
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        echo "  stderr: $(cat "$WORK/stderr" 2>/dev/null)"
        FAILED=$((FAILED + 1))
    fi
}

assert_stderr_contains() {
    local label="$1" needle="$2"
    if grep -qF "$needle" "$WORK/stderr" 2>/dev/null; then
        echo "PASS $label (stderr contains \"$needle\")"
    else
        echo "FAIL $label — stderr did not contain \"$needle\": $(cat "$WORK/stderr" 2>/dev/null)"
        FAILED=$((FAILED + 1))
    fi
}

j_read() {
    printf '{"tool_name":"Read","tool_input":{"file_path":%s},"session_id":%s}' \
        "$(printf '%s' "$1" | jq -Rs .)" "$(printf '%s' "$2" | jq -Rs .)"
}

j_read_ranged() {
    printf '{"tool_name":"Read","tool_input":{"file_path":%s,"offset":%s,"limit":%s},"session_id":%s,"tool_use_id":%s}' \
        "$(printf '%s' "$1" | jq -Rs .)" "$2" "$3" "$(printf '%s' "$4" | jq -Rs .)" "$(printf '%s' "${5:-tu-$2-$3}" | jq -Rs .)"
}

from_agy() {
    jq -c '. + {caller_harness:"antigravity"}' <<<"$1"
}

read_ok() {
    jq -cn --arg p "$1" --argjson o "$2" --argjson l "$3" --arg s "$4" --arg t "tu-$2-$3" --argjson tot "$5" '
        {tool_name:"Read", session_id:$s, tool_use_id:$t, tool_input:{file_path:$p, offset:$o, limit:$l},
         tool_response:{type:"text", file:{filePath:$p, content:"x", startLine:$o,
           numLines:([$l, ($tot - $o + 1)] | min), totalLines:$tot}}}' \
        | env XDG_RUNTIME_DIR="$RUNTIME_DIR" HIMMEL_CONSOLE_LEG=1 bash "$HERE/record-read-clamp.sh" >/dev/null 2>&1
}

j_bash() {
    printf '{"tool_name":"Bash","tool_input":{"command":%s},"session_id":%s}' \
        "$(printf '%s' "$1" | jq -Rs .)" "$(printf '%s' "$2" | jq -Rs .)"
}

echo "=== read-clamp.sh test suite ==="

rc=$(run_case "$(j_read "$BIG_FILE" sess-gate)" "HIMMEL_CONSOLE_LEG=0")
assert_rc "gate off allows whole-file read" 0 "$rc"

rc=$(run_case "$(j_read "$BIG_FILE" sess-wholefile)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "whole-file read over limit denies" 2 "$rc"
assert_stderr_contains "whole-file deny names line count" "10 lines"
assert_stderr_contains "whole-file deny names range shape" "offset=<n> limit=<m>"
assert_stderr_contains "whole-file deny names the literal retry" "Retry: Read file_path=$BIG_FILE offset=1 limit=5"
assert_stderr_contains "whole-file deny names the first page" "offset=1 limit=5"
assert_stderr_contains "whole-file deny names the second page" "offset=6 limit=5"
assert_stderr_contains "whole-file deny says read in pages, not stop" "read it in pages"

rc=$(run_case "$(from_agy "$(j_read "$BIG_FILE" sess-agy)")" "HIMMEL_CONSOLE_LEG=1")
assert_rc "Antigravity: whole-file read over limit denies" 2 "$rc"
assert_stderr_contains "Antigravity: deny names its range words" "StartLine=<n> EndLine=<m>"
assert_stderr_contains "Antigravity: deny names the literal retry" "Retry: read_file Path=$BIG_FILE StartLine=1 EndLine=5"
assert_stderr_contains "Antigravity: the last page ends at the last line" "StartLine=6 EndLine=10"
if grep -q "offset" "$WORK/stderr"; then
    echo "FAIL Antigravity: deny names Claude's words: $(cat "$WORK/stderr")"
    FAILED=$((FAILED + 1))
else
    echo "PASS Antigravity: deny leaves out Claude's words"
fi
rc=$(run_case "$(from_agy "$(j_bash "cat $BIG_FILE" sess-agy)")" "HIMMEL_CONSOLE_LEG=1")
assert_rc "Antigravity: cat over limit denies" 2 "$rc"
assert_stderr_contains "Antigravity: cat deny names its range words" "StartLine=1 EndLine=5"
rc=$(run_case "$(from_agy "$(j_read_ranged "$BIG_FILE" 1 5 sess-agy)")" "HIMMEL_CONSOLE_LEG=1")
assert_rc "Antigravity: ranged read allows" 0 "$rc"

rc=$(run_case "$(j_read "$SMALL_FILE" sess-smallfile)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "whole-file read under limit allows" 0 "$rc"

rc=$(run_case "$(j_read_ranged "$BIG_FILE" 1 5 sess-range)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "ranged read allows" 0 "$rc"
rc=$(run_case "$(j_read_ranged "$BIG_FILE" 1 5 sess-range)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "a repeat before the first Read succeeded still allows" 0 "$rc"
read_ok "$BIG_FILE" 1 5 sess-range 10

rc=$(run_case "$(j_read_ranged "$BIG_FILE" 1 5 sess-range)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "identical repeat read denies" 2 "$rc"
assert_stderr_contains "repeat deny names 'already read'" "already read"

rc=$(run_case "$(j_read_ranged "$BIG_FILE" 6 5 sess-range)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "different range of same file allows" 0 "$rc"

rc=$(run_case "$(j_bash "cat $BIG_FILE" sess-bash-cat)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "bash cat over limit denies" 2 "$rc"
assert_stderr_contains "bash cat deny names line count" "10 lines"

rc=$(run_case "$(j_bash "cat \"$BIG_FILE\"" sess-bash-cat-quoted)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "bash cat of a quoted path over limit denies" 2 "$rc"

rc=$(run_case "$(j_bash "cat $BIG_FILE | wc -l" sess-bash-unrec)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "unrecognised bash shape allows" 0 "$rc"

BLOCKER_FILE="$WORK/blocker"
: > "$BLOCKER_FILE"
rc=$(run_case "$(j_read "$BIG_FILE" sess-noruntime)" "HIMMEL_CONSOLE_LEG=1" "$BLOCKER_FILE/nested")
assert_rc "uncreatable runtime dir allows" 0 "$rc"

MISSING_FILE="$WORK/not-yet-created.txt"
rc=$(run_case "$(j_read "$MISSING_FILE" sess-missing)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "read of nonexistent file allows" 0 "$rc"
echo hello > "$MISSING_FILE"
rc=$(run_case "$(j_read "$MISSING_FILE" sess-missing)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "retry after file is created still allows" 0 "$rc"

if [ "$(id -u)" -ne 0 ]; then
    UNREADABLE_FILE="$WORK/unreadable.txt"
    seq 1 10 > "$UNREADABLE_FILE"
    chmod 000 "$UNREADABLE_FILE"
    rc=$(run_case "$(j_read "$UNREADABLE_FILE" sess-unreadable)" "HIMMEL_CONSOLE_LEG=1")
    assert_rc "read of unreadable file allows" 0 "$rc"
    chmod 644 "$UNREADABLE_FILE"
else
    echo "SKIP read of unreadable file allows (running as root; permission bits do not deny)"
fi

FIFO_PATH="$WORK/fifo"
mkfifo "$FIFO_PATH"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh"
# shellcheck disable=SC2086 # intentional word-splitting: LINES_ENV carries a space-separated VAR=val assignment for env
rc=$(printf '%s' "$(j_read "$FIFO_PATH" sess-fifo)" | ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 5} env $LINES_ENV XDG_RUNTIME_DIR="$RUNTIME_DIR" HIMMEL_CONSOLE_LEG=1 bash "$HOOK" >"$WORK/stdout" 2>"$WORK/stderr"; echo "$?")
assert_rc "read of a FIFO allows without blocking" 0 "$rc"

rc=$(run_case "$(j_read "$BIG_FILE" sess-escape)" "HIMMEL_CONSOLE_LEG=1 HIMMEL_READ_CLAMP_OK=1")
assert_rc "escape env allows" 0 "$rc"
assert_stderr_contains "escape env logs bypass" "HIMMEL_READ_CLAMP_OK=1"

MOCKUP_FILE="$WORK/mockup.txt"
seq 1 1613 > "$MOCKUP_FILE"
rc=$(run_case_default "$(j_read "$MOCKUP_FILE" sess-default-mockup)")
assert_rc "default allows a 1613-line whole-file read" 0 "$rc"

HUGE_FILE="$WORK/huge.txt"
seq 1 4500 > "$HUGE_FILE"
rc=$(run_case_default "$(j_read "$HUGE_FILE" sess-default-huge)")
assert_rc "default denies a 4500-line whole-file read" 2 "$rc"
assert_stderr_contains "default deny names line count" "4500 lines"
assert_stderr_contains "default deny names page 1" "offset=1 limit=2000"
assert_stderr_contains "default deny names page 2" "offset=2001 limit=2000"
assert_stderr_contains "default deny names page 3" "offset=4001 limit=2000"

PAGED_FILE="$WORK/paged.txt"
seq 1 100 > "$PAGED_FILE"
rc=$(run_case "$(j_read "$PAGED_FILE" sess-paged)" "HIMMEL_CONSOLE_LEG=1")
assert_rc "many-page file denies" 2 "$rc"
assert_stderr_contains "page 8 is listed" "offset=36 limit=5"
assert_stderr_contains "continuation names the next offset" "then offset=41 limit=5"

rc=$(run_case_default "$(j_read_ranged "$MOCKUP_FILE" 1 800 sess-default-repeat)")
assert_rc "default: first ranged read allows" 0 "$rc"
read_ok "$MOCKUP_FILE" 1 800 sess-default-repeat 1613
rc=$(run_case_default "$(j_read_ranged "$MOCKUP_FILE" 1 800 sess-default-repeat)")
assert_rc "default: identical repeat read still denies" 2 "$rc"
assert_stderr_contains "default: repeat deny names 'already read'" "already read"

echo "==============================="
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
