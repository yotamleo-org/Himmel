#!/usr/bin/env bash
# test-session-analyzer.sh — Tests for scripts/insights/session-analyzer.sh.
#
# Usage: bash scripts/insights/test-session-analyzer.sh
#
# Cases covered:
#   1. subagent-exclusion : transcripts under subagents/ are NOT counted
#   2. session-count      : correct total count (excludes subagents)
#   3. date-range         : min FIRST_TS → max LAST_TS in report header
#   4. per-month buckets  : correct YYYY-MM → count breakdown
#   5. friction-signals   : guardrail denial marker detected and reported
#   6. --since filter     : sessions before date are excluded from count
#   7. --out flag         : output goes to file, not stdout
#   8. --help             : exits 0 and prints usage
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
#
# bash 3.2-safe; shellcheck-clean.

set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANALYZER="$SCRIPT_DIR/session-analyzer.sh"

[ -f "$ANALYZER" ] || { printf 'FAIL: session-analyzer.sh not found at %s\n' "$ANALYZER"; exit 1; }

PASS=0
FAIL=0
TMP_ROOT=""

cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() {
    printf '  FAIL: %s\n' "$1"
    if [ $# -ge 2 ]; then printf '        %s\n' "$2"; fi
    FAIL=$((FAIL + 1))
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then
        pass "$label"
    else
        fail "$label" "missing: $needle"
    fi
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    if grepq "$haystack" -F -- "$needle"; then
        fail "$label" "unexpected: $needle"
    else
        pass "$label"
    fi
}

TMP_ROOT="$(mktemp -d)"

PROJ_ROOT="$TMP_ROOT/projects"
mkdir -p "$PROJ_ROOT/proj-alpha/subagents"
mkdir -p "$PROJ_ROOT/proj-beta"

_write_jsonl() {
    local path="$1" first_ts="$2" last_ts="$3" cwd="$4" extra="$5"
    printf '{"type":"system","timestamp":"%s","cwd":"%s","sessionId":"%s"}\n' \
        "$first_ts" "$cwd" "$(basename "$path" .jsonl)" > "$path"
    printf '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"hello"}]},"timestamp":"%s"}\n' \
        "$first_ts" >> "$path"
    if [ -n "$extra" ]; then
        printf '%s\n' "$extra" >> "$path"
    fi
    printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"ok"}]},"timestamp":"%s"}\n' \
        "$last_ts" >> "$path"
}

_write_jsonl \
    "$PROJ_ROOT/proj-alpha/session-jan-01.jsonl" \
    "2026-01-10T08:00:00Z" "2026-01-10T09:00:00Z" \
    "/tmp/proj-alpha" ""

_write_jsonl \
    "$PROJ_ROOT/proj-alpha/session-jan-02.jsonl" \
    "2026-01-20T10:00:00Z" "2026-01-20T11:00:00Z" \
    "/tmp/proj-alpha" ""

FRICTION_LINE='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Error: Permission denied by block-edit-on-main hook"}]},"timestamp":"2026-02-05T14:30:00Z"}'
_write_jsonl \
    "$PROJ_ROOT/proj-alpha/session-feb-01.jsonl" \
    "2026-02-05T14:00:00Z" "2026-02-05T15:00:00Z" \
    "/tmp/proj-alpha" "$FRICTION_LINE"

_write_jsonl \
    "$PROJ_ROOT/proj-beta/session-feb-02.jsonl" \
    "2026-02-15T09:00:00Z" "2026-02-15T10:00:00Z" \
    "/tmp/proj-beta" ""

_write_jsonl \
    "$PROJ_ROOT/proj-alpha/subagents/subagent-001.jsonl" \
    "2026-01-15T12:00:00Z" "2026-01-15T12:30:00Z" \
    "/tmp/proj-alpha" ""

printf '\nCase 1-4: session count, date range, monthly buckets, subagent exclusion\n'

REPORT="$(bash "$ANALYZER" --projects-dir "$PROJ_ROOT" 2>&1)"

if grepq "$REPORT" -E 'Sessions analyzed: *4($|[^0-9])'; then
    pass "session-count: 4 non-subagent sessions counted"
elif grepq "$REPORT" -E '[Ss]essions.*: *4($|[^0-9])'; then
    pass "session-count: 4 non-subagent sessions counted (variant format)"
else
    fail "session-count: expected 4 sessions" "$(printf '%s' "$REPORT" | grep -i session | head -5)"
fi

assert_not_contains "subagent-exclusion: 5 not reported as total" "5 sessions" "$REPORT"

assert_contains "date-range: min date present" "2026-01-10" "$REPORT"
assert_contains "date-range: max date present" "2026-02-15" "$REPORT"

assert_contains "per-month: 2026-01 bucket" "2026-01" "$REPORT"
assert_contains "per-month: 2026-02 bucket" "2026-02" "$REPORT"
if grepq "$REPORT" "2026-01.*2" || grepq "$REPORT" "2.*2026-01"; then
    pass "per-month: 2026-01 count=2"
else
    fail "per-month: 2026-01 should have count 2" "$(printf '%s' "$REPORT" | grep '2026-01')"
fi
if grepq "$REPORT" "2026-02.*2" || grepq "$REPORT" "2.*2026-02"; then
    pass "per-month: 2026-02 count=2"
else
    fail "per-month: 2026-02 should have count 2" "$(printf '%s' "$REPORT" | grep '2026-02')"
fi

printf '\nCase 5: friction signals (block-edit-on-main)\n'

assert_contains "friction: block-edit-on-main detected" "block-edit-on-main" "$REPORT"

printf '\nCase 6: --since filter\n'

REPORT6="$(bash "$ANALYZER" --projects-dir "$PROJ_ROOT" --since 2026-02-01 2>&1)"

if grepq "$REPORT6" -E 'Sessions analyzed: *2($|[^0-9])'; then
    pass "--since: 2 sessions counted from 2026-02 onward"
elif grepq "$REPORT6" -E '[Ss]essions.*: *2($|[^0-9])'; then
    pass "--since: 2 sessions counted from 2026-02 onward (variant format)"
else
    fail "--since: expected 2 sessions from 2026-02-01 onward" \
        "$(printf '%s' "$REPORT6" | grep -i session | head -5)"
fi

assert_not_contains "--since: 2026-01 bucket absent" "2026-01" "$REPORT6"

printf '\nCase 7: --out flag\n'

OUT_FILE="$TMP_ROOT/report.md"
bash "$ANALYZER" --projects-dir "$PROJ_ROOT" --out "$OUT_FILE" >/dev/null 2>&1
if [ -f "$OUT_FILE" ] && [ -s "$OUT_FILE" ]; then
    pass "--out: report written to file"
else
    fail "--out: report file missing or empty"
fi

if grep -qF "2026-01" "$OUT_FILE"; then
    pass "--out: file contains expected content"
else
    fail "--out: file missing expected content"
fi

printf '\nCase 8: --help\n'

HELP_OUT="$(bash "$ANALYZER" --help 2>&1)"
HELP_EC=$?
if [ "$HELP_EC" -eq 0 ]; then
    pass "--help: exits 0"
else
    fail "--help: expected exit 0, got $HELP_EC"
fi
assert_contains "--help: mentions --projects-dir" "--projects-dir" "$HELP_OUT"
assert_contains "--help: mentions --since" "--since" "$HELP_OUT"

printf '\nCase 9: value-option missing-argument guard\n'

for _opt in --projects-dir --out --since; do
    _err="$(bash "$ANALYZER" "$_opt" 2>&1)"
    _ec=$?
    if [ "$_ec" -ne 0 ] && grepq "$_err" -F "requires a value"; then
        pass "missing-arg: $_opt errors cleanly (exit $_ec)"
    else
        fail "missing-arg: $_opt should error with 'requires a value'" "$_err"
    fi
done

printf '\nCase 10: genuine-block vs mention discrimination\n'

PROJ_ROOT2="$TMP_ROOT/projects2"
mkdir -p "$PROJ_ROOT2/proj-x"

BLOCK_MAIN='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Tool result: ⛔ block-edit-on-main: refusing to edit x.sh — its repo is on main/master."}]},"timestamp":"2026-03-01T10:00:00Z"}'
TRAILER='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"commit body — Platforms tested: Windows ; Security reviewed: manual ; shellcheck passed clean"}]},"timestamp":"2026-03-02T10:00:00Z"}'
BLOCK_PUSH='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"⛔ platforms-check: this push touches cross-platform-sensitive files but no Platforms tested: attestation found. ⛔ security-review: this push touches non-docs code but no Security reviewed: attestation."}]},"timestamp":"2026-03-03T10:00:00Z"}'
BLOCK_PRECOMMIT='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"pre-commit hook failed: trailing-whitespace - hook id: trailing-whitespace - exit code: 1"}]},"timestamp":"2026-03-04T10:00:00Z"}'
BLOCK_SECRETS='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"⛔ block-read-secrets: refusing Read of secret file: config/.env"}]},"timestamp":"2026-03-05T10:00:00Z"}'
MENTION_SHELLCHECK='{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"discussion: a shellcheck error came up earlier but the commit went through fine"}]},"timestamp":"2026-03-06T10:00:00Z"}'

_write_jsonl "$PROJ_ROOT2/proj-x/s-block-main.jsonl"      "2026-03-01T09:00:00Z" "2026-03-01T11:00:00Z" "/tmp/proj-x" "$BLOCK_MAIN"
_write_jsonl "$PROJ_ROOT2/proj-x/s-trailer.jsonl"         "2026-03-02T09:00:00Z" "2026-03-02T11:00:00Z" "/tmp/proj-x" "$TRAILER"
_write_jsonl "$PROJ_ROOT2/proj-x/s-block-push.jsonl"      "2026-03-03T09:00:00Z" "2026-03-03T11:00:00Z" "/tmp/proj-x" "$BLOCK_PUSH"
_write_jsonl "$PROJ_ROOT2/proj-x/s-precommit.jsonl"       "2026-03-04T09:00:00Z" "2026-03-04T11:00:00Z" "/tmp/proj-x" "$BLOCK_PRECOMMIT"
_write_jsonl "$PROJ_ROOT2/proj-x/s-secrets-block.jsonl"   "2026-03-05T09:00:00Z" "2026-03-05T11:00:00Z" "/tmp/proj-x" "$BLOCK_SECRETS"
_write_jsonl "$PROJ_ROOT2/proj-x/s-shellcheck-ment.jsonl" "2026-03-06T09:00:00Z" "2026-03-06T11:00:00Z" "/tmp/proj-x" "$MENTION_SHELLCHECK"

REPORT10="$(bash "$ANALYZER" --projects-dir "$PROJ_ROOT2" 2>&1)"

assert_contains "genuine-block: friction table has Genuine Blocks column" "Genuine Blocks" "$REPORT10"

if grepq "$REPORT10" -E 'block-edit-on-main *\| *1 *\| *1 *\|'; then
    pass "genuine-block: block-edit-on-main mentions=1 genuine=1"
else
    fail "genuine-block: block-edit-on-main should be 1/1" "$(printf '%s' "$REPORT10" | grep 'block-edit-on-main')"
fi

if grepq "$REPORT10" -E 'platforms-tested-gate *\| *2 *\| *1 *\|'; then
    pass "genuine-block: platforms-tested-gate mentions=2 genuine=1 (trailer excluded)"
else
    fail "genuine-block: platforms-tested-gate should be 2/1" "$(printf '%s' "$REPORT10" | grep 'platforms-tested-gate')"
fi

if grepq "$REPORT10" -E 'security-reviewed-gate *\| *2 *\| *1 *\|'; then
    pass "genuine-block: security-reviewed-gate mentions=2 genuine=1 (trailer excluded)"
else
    fail "genuine-block: security-reviewed-gate should be 2/1" "$(printf '%s' "$REPORT10" | grep 'security-reviewed-gate')"
fi

if grepq "$REPORT10" -E 'pre-commit-failure *\| *1 *\| *1 *\|'; then
    pass "genuine-block: pre-commit-failure mentions=1 genuine=1 (dash-pattern guard)"
else
    fail "genuine-block: pre-commit-failure should be 1/1" "$(printf '%s' "$REPORT10" | grep 'pre-commit-failure')"
fi

if grepq "$REPORT10" -E 'block-read-secrets *\| *1 *\| *1 *\|'; then
    pass "genuine-block: block-read-secrets mentions=1 genuine=1"
else
    fail "genuine-block: block-read-secrets should be 1/1" "$(printf '%s' "$REPORT10" | grep 'block-read-secrets')"
fi

if grepq "$REPORT10" -E 'shellcheck-failure *\| *1 *\| *0 *\|'; then
    pass "genuine-block: shellcheck-failure mentions=1 genuine=0 (zero-genuine default)"
else
    fail "genuine-block: shellcheck-failure should be 1/0" "$(printf '%s' "$REPORT10" | grep 'shellcheck-failure')"
fi

assert_contains "genuine-block: Top Sessions renders a genuine-block session" "s-block-push.jsonl" "$REPORT10"
assert_not_contains "genuine-block: Top Sessions omits the mention-only session" "s-shellcheck-ment.jsonl" "$REPORT10"

printf '\nCase: a broken line in one transcript\n'
BROKEN_ROOT="$TMP_ROOT/broken"
mkdir -p "$BROKEN_ROOT/proj-a"
_write_jsonl "$BROKEN_ROOT/proj-a/session-1.jsonl" \
    "2026-03-01T08:00:00Z" "2026-03-01T09:00:00Z" "/tmp/proj-a" '{"type":"assistant","message":'
_write_jsonl "$BROKEN_ROOT/proj-a/session-2.jsonl" \
    "2026-04-02T08:00:00Z" "2026-04-02T09:00:00Z" "/tmp/proj-a" ""
REPORT_BROKEN="$(bash "$ANALYZER" --projects-dir "$BROKEN_ROOT" 2>&1)"
assert_contains "broken-line: the next session is still counted" "2026-04" "$REPORT_BROKEN"

printf '\n====================================\n'
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '====================================\n'

[ "$FAIL" -gt 0 ] && exit 1 || exit 0
