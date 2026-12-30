#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in scripts/cr/test-known-findings.sh
# Test harness for context-fill.sh. Builds a throwaway
# CLAUDE_CONFIG_DIR holding fake session transcripts + fake claude-hud
# snapshots, then asserts the three verdicts the ticket asks for: a fresh
# snapshot reads back exactly, a missing/stale/malformed one fails LOUD with
# an empty stdout, and one session never reads another session's snapshot.
#
# Fixtures are placed via the script's own --cache-path resolver, so the suite
# hashes the same path the HUD does. The end-to-end proof against a REAL running HUD is
# recorded in the PR body, not here - a hermetic suite must not
# depend on a live statusline.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/context-fill.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ctxfill-test.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
fails=0
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
check()        { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains()     { grepq "$2" -F -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() { grepq "$2" -F -e "$3" && { echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }

CFG="$tmp/claude"; export CLAUDE_CONFIG_DIR="$CFG"
mkdir -p "$CFG/projects/C--fixture-repo" "$CFG/plugins/claude-hud/context-cache"
SID_A="aaaaaaaa-1111-2222-3333-444444444444"
SID_B="bbbbbbbb-5555-6666-7777-888888888888"
printf '%s\n' \
  '{"type":"assistant","message":{"usage":{"input_tokens":11000,"output_tokens":999999,"cache_creation_input_tokens":22000,"cache_read_input_tokens":33000}}}' \
  '{"type":"assistant","message":{"content":[{"type":"text","text":"quoted fixture: {\"input_tokens\":999999,\"cache_creation_input_tokens\":999999,\"cache_read_input_tokens\":999999}"}],"usage":{"input_tokens":12000,"output_tokens":888888,"cache_creation_input_tokens":23000,"cache_read_input_tokens":34000}}}' \
  > "$CFG/projects/C--fixture-repo/$SID_A.jsonl"
printf '%s\n' \
  '{"type":"assistant","message":{"usage":{"input_tokens":90000,"output_tokens":777777,"cache_creation_input_tokens":1000,"cache_read_input_tokens":2000}}}' \
  > "$CFG/projects/C--fixture-repo/$SID_B.jsonl"

now_ms() { awk -v s="$(date +%s)" 'BEGIN{printf "%.0f", s*1000}'; }

backdate() {
  local file="$1" epoch="$2" ts
  touch -d "@$epoch" "$file" 2>/dev/null && return 0
  ts="$(date -r "$epoch" +%Y%m%d%H%M.%S 2>/dev/null)" && touch -t "$ts" "$file" 2>/dev/null && return 0
  echo "backdate: cannot set mtime on this platform (neither GNU 'touch -d @' nor BSD 'date -r' + 'touch -t' worked)" >&2
  exit 1
}

snapshot() {
  local usage
  if [ "$#" -ge 6 ]; then
    usage="$6"
  else
    usage='"current_usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":30,"cache_read_input_tokens":40},'
  fi
  printf '{"used_percentage":%s,"remaining_percentage":%s,%s"context_window_size":%s,"saved_at":%s,"session_name":"%s"}' \
    "$1" "$3" "$usage" "$2" "$4" "$5"
}

fixture_probe="$(snapshot 42 500000 58 1788089693000 "worker-A")"
not_contains "fixture builder: no ,} malformation" "$fixture_probe" ',}"'
contains     "fixture builder: closes current_usage then commas" "$fixture_probe" '},"context_window_size"'

place() {
  local path
  path="$(CLAUDE_CODE_SESSION_ID="$1" bash "$SCRIPT" --cache-path)" || return 1
  printf '%s' "$2" > "$path"
  printf '%s\n' "$path"
}

pa="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --cache-path)"
pb="$(CLAUDE_CODE_SESSION_ID="$SID_B" bash "$SCRIPT" --cache-path)"
[ "$pa" != "$pb" ] && echo "ok - distinct sessions get distinct cache keys" \
  || { echo "FAIL - distinct sessions collided on one cache key"; fails=$((fails+1)); }
base_a="$(basename "$pa" .json)"
grep -Eq '^[0-9a-f]{64}$' <<<"$base_a" && echo "ok - cache key is a sha256 hex digest" \
  || { echo "FAIL - cache key is not 64 hex chars: [$base_a]"; fails=$((fails+1)); }
contains "cache path lands in the claude-hud plugin dir" "$pa" "plugins/claude-hud/context-cache"

out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "missing snapshot: exit 4" "$rc" "4"
check "missing snapshot: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "missing snapshot: says UNKNOWN" "$err" "UNKNOWN"
contains "missing snapshot: names the HUD"  "$err" "claude-hud"
contains "missing snapshot: refuses to guess" "$err" "refusing to guess"
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"; rcp=$?
check "missing snapshot: --percent exit 4"        "$rcp" "4"
check "missing snapshot: --percent stdout EMPTY"  "$outp" ""

place "$SID_A" "$(snapshot 42 500000 58 "$(now_ms)" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1)"; rc=$?
check "fresh snapshot: exit 0" "$rc" "0"
contains "fresh: reports 42%"                "$out" "42% of the CONTEXT WINDOW used"
contains "fresh: reports the window size"    "$out" "500000-token window"
contains "fresh: reports free percent"       "$out" "58% free"
contains "fresh: sums resident tokens"       "$out" "100 tokens resident"
contains "fresh: names the session"          "$out" "worker-A"
contains "fresh: disclaims the spend budget" "$out" "NOT the <total_tokens> spend budget"
fresh_stdout="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"
fresh_first_line="${fresh_stdout%%$'\n'*}"
expected_first_line="context-fill: 42% of the CONTEXT WINDOW used (500000-token window) - 58% free, 100 tokens resident, 69000 input tokens this turn"
check "fresh: exact first line includes last assistant input total" \
  "$fresh_first_line" "$expected_first_line"

usage_mutant="$tmp/context-fill-first-assistant-mutant.sh"
sed 's/latest = counters.reduce/if (latest === undefined) latest = counters.reduce/' "$SCRIPT" > "$usage_mutant"
mutant_stdout="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$usage_mutant" 2>/dev/null)"
mutant_first_line="${mutant_stdout%%$'\n'*}"
if [ "$mutant_first_line" != "$expected_first_line" ] && grepq "$mutant_first_line" -F -e '66000 input tokens this turn'; then
  echo "ok - RED control: first-assistant mutant fails the exact latest-assistant output contract"
else
  echo "FAIL - RED control: latest-assistant fixture did not distinguish the first-assistant mutant: [$mutant_first_line]"
  fails=$((fails+1))
fi
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"
check "fresh: --percent prints the bare integer" "$outp" "42"

if [ "$outp" -ge 40 ]; then echo "ok - --percent is usable in an arithmetic threshold test"
else echo "FAIL - --percent not usable as a number"; fails=$((fails+1)); fi

place "$SID_B" "$(snapshot 91 500000 9 "$(now_ms)" "worker-B")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1)"
contains     "isolation: session A still reads its own 42%" "$out" "42%"
not_contains "isolation: session A never sees B's 91%"      "$out" "91%"
not_contains "isolation: session A never sees B's name"     "$out" "worker-B"
outb="$(CLAUDE_CODE_SESSION_ID="$SID_B" bash "$SCRIPT" --percent 2>/dev/null)"
check "isolation: session B reads its own 91" "$outb" "91"
outb_human="$(CLAUDE_CODE_SESSION_ID="$SID_B" bash "$SCRIPT" 2>/dev/null)"
contains "isolation: session B reads its own 93,000-turn input" "$outb_human" "93000 input tokens this turn"
not_contains "isolation: session B never reads A's 69,000-turn input" "$outb_human" "69000 input tokens this turn"

now_s="$(date +%s)"
stale_ms="$(awk -v s="$now_s" 'BEGIN{printf "%.0f", (s-4000)*1000}')"
backdate "$CFG/projects/C--fixture-repo/$SID_A.jsonl" "$((now_s - 4000))"
place "$SID_A" "$(snapshot 42 500000 58 "$stale_ms" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "stale snapshot + transcript usage: exit 5 (estimate)" "$rc" "5"
contains "stale + usage: stdout labels the estimate"  "$out" "~14% (est)"
not_contains "stale + usage: stdout never claims the stale 42%" "$out" "42%"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "stale: says STALE"                     "$err" "STALE"
contains "stale: says treat as UNKNOWN"          "$err" "treat it as UNKNOWN"
contains "stale: labels the last-known number"   "$err" "last known fill was 42%"
contains "stale: says the figure is an ESTIMATE" "$err" "ESTIMATE"
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"; rcp=$?
check "stale + usage: --percent exit 5"       "$rcp" "5"
check "stale + usage: --percent stdout is the labelled estimate" "$outp" "~14% (est)"

SID_N="dddddddd-0000-1111-2222-333333333333"
printf '%s\n' '{"type":"user","message":{"content":"no usage here"}}' \
  > "$CFG/projects/C--fixture-repo/$SID_N.jsonl"
backdate "$CFG/projects/C--fixture-repo/$SID_N.jsonl" "$((now_s - 4000))"
place "$SID_N" "$(snapshot 42 500000 58 "$stale_ms" "worker-N")" > /dev/null
outn="$(CLAUDE_CODE_SESSION_ID="$SID_N" bash "$SCRIPT" --percent 2>/dev/null)"; rcn=$?
check "stale, no transcript usage: --percent exit 3"     "$rcn" "3"
check "stale, no transcript usage: --percent stdout EMPTY" "$outn" ""
place "$SID_A" "$(snapshot 42 0 58 "$stale_ms" "worker-A")" > /dev/null
outn="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"; rcn=$?
check "stale, window 0: --percent exit 3"       "$rcn" "3"
check "stale, window 0: --percent stdout EMPTY" "$outn" ""
place "$SID_A" "$(snapshot 42 500000 58 "$stale_ms" "worker-A")" > /dev/null

outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_MAX_AGE_SECONDS=99999 bash "$SCRIPT" --percent 2>/dev/null)"; rcp=$?
check "stale: widened freshness window reads 42" "$outp" "42"
check "stale: widened freshness window exit 0"   "$rcp" "0"

printf '%s' 'not json at all' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "malformed snapshot: exit 4"          "$rc" "4"
check "malformed snapshot: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "non-JSON payload: says not a JSON object" "$err" "not a JSON object"

printf '%s' '{"context_window_size":500000,"saved_at":1}' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "object without used_percentage: exit 4"          "$rc" "4"
check "object without used_percentage: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "object without used_percentage: says malformed" "$err" "malformed"

printf '%s' 'GARBAGE"used_percentage":42,"saved_at":'"$(now_ms)"',xx' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "non-object payload: exit 4"          "$rc" "4"
check "non-object payload: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "non-object payload: says not a JSON object" "$err" "not a JSON object"
not_contains "non-object payload: never reports the fragment as current" "$out" "42"

printf '%s' '{GARBAGE"used_percentage":42,"saved_at":'"$(now_ms)"'}' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "unanchored key inside braces: exit 4"          "$rc" "4"
check "unanchored key inside braces: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "unanchored key inside braces: says malformed" "$err" "malformed"
not_contains "unanchored key inside braces: never reports the fragment as current" "$out" "42"

printf '%s%s' "$(snapshot 42 500000 58 "$(now_ms)" "worker-A")" "$(snapshot 99 500000 1 "$(now_ms)" "worker-B")" > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "concatenated objects: exit 4"          "$rc" "4"
check "concatenated objects: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "concatenated objects: says more than one top-level object" "$err" "more than one top-level object"
not_contains "concatenated objects: never reports the first object's number"  "$out" "42"
not_contains "concatenated objects: never reports the second object's number" "$out" "99"

place "$SID_A" "$(snapshot 7 200000 93 "$(now_ms)" "worker-A" "")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1)"; rc=$?
check "no current_usage: exit 0" "$rc" "0"
contains     "no current_usage: percent still reported" "$out" "7% of the CONTEXT WINDOW used"
not_contains "no current_usage: no partial token sum"   "$out" "tokens resident"

place "$SID_A" "$(snapshot 64.6 200000 35.4 "$(now_ms)" "worker-A")" > /dev/null
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"
check "fractional percent rounds to an integer" "$outp" "65"

printf '%s' '{"used_percentage":42junk,"remaining_percentage":58,"context_window_size":500000,"saved_at":'"$(now_ms)"',"session_name":"worker-A"}' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "trailing junk on a number: exit 4"          "$rc" "4"
check "trailing junk on a number: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "trailing junk on a number: says malformed" "$err" "malformed"

place "$SID_A" "$(snapshot 150 500000 58 "$(now_ms)" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "out-of-range percentage: exit 4"          "$rc" "4"
check "out-of-range percentage: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "out-of-range percentage: says implausible" "$err" "implausible"

printf '%s' '{"used_percentage":42,"remaining_percentage":58,"context_window_size":500000,"session_name":"worker-A"}' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "no saved_at: exit 4"          "$rc" "4"
check "no saved_at: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "no saved_at: says saved_at" "$err" "saved_at"
not_contains "no saved_at: never reports the number as current" "$out" "42"

stale_ms="$(awk -v s="$(date +%s)" 'BEGIN{printf "%.0f", (s-4000)*1000}')"
place "$SID_A" "$(snapshot 42 500000 58 "$stale_ms" "worker-A")" > /dev/null
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_MAX_AGE_SECONDS=abc bash "$SCRIPT" --percent 2>/dev/null)"; rcp=$?
check "non-numeric freshness window: still STALE (estimate, exit 5)" "$rcp" "5"
check "non-numeric freshness window: stdout is the labelled estimate" "$outp" "~14% (est)"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_MAX_AGE_SECONDS=abc bash "$SCRIPT" --percent 2>&1 >/dev/null)"
contains "non-numeric freshness window: falls back to 900" "$err" "900"

future_ms="$(awk -v s="$(date +%s)" 'BEGIN{printf "%.0f", (s+4000)*1000}')"
place "$SID_A" "$(snapshot 42 500000 58 "$future_ms" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "future saved_at: exit 4"          "$rc" "4"
check "future saved_at: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "future saved_at: says future" "$err" "future"
not_contains "future saved_at: never reports the number as current" "$out" "42"

printf '%s' '{"used_percentage":42,"remaining_percentage":58,"context_window_size":500000,"saved_at":'"$(now_ms)"'.1.2,"session_name":"worker-A"}' > "$pa"
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "malformed saved_at: exit 4"          "$rc" "4"
check "malformed saved_at: stdout is EMPTY" "$out" ""
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "malformed saved_at: says saved_at" "$err" "saved_at"

place "$SID_A" "$(snapshot 40 500000 999 "$(now_ms)" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1)"; rc=$?
check "out-of-range remaining_percentage: exit 0" "$rc" "0"
contains     "out-of-range remaining_percentage: falls back to 100-used" "$out" "60% free"
not_contains "out-of-range remaining_percentage: never prints the bogus value" "$out" "999"

out="$(env -u CLAUDE_CODE_SESSION_ID bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "no session id: exit 4"          "$rc" "4"
check "no session id: stdout is EMPTY" "$out" ""
err="$(env -u CLAUDE_CODE_SESSION_ID bash "$SCRIPT" 2>&1 >/dev/null)"
contains "no session id: says UNKNOWN" "$err" "UNKNOWN"

out="$(CLAUDE_CODE_SESSION_ID="no-such-session-id" bash "$SCRIPT" 2>/dev/null)"; rc=$?
check "unknown session id: exit 4"          "$rc" "4"
check "unknown session id: stdout is EMPTY" "$out" ""

mkproc() {
  local root="$1" pid="$2" comm="$3"; shift 3
  mkdir -p "$root/$pid"
  printf '%s\n' "$comm" > "$root/$pid/comm"
  : > "$root/$pid/environ"
  local v
  for v in "$@"; do printf '%s\0' "$v" >> "$root/$pid/environ"; done
}
PROC="$tmp/proc"
HINT_MARK="inherited CLAUDE_CODE_CHILD_SESSION"

mkproc "$PROC" 4242 claude 'CLAUDE_CODE_SESSION_ID=zz' 'CLAUDE_CODE_CHILD_SESSION=1'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4242 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check    "2545 child session: still exit 4"        "$rc" "4"
contains "2545 child session: hint names the cause" "$err" "$HINT_MARK"
contains "2545 child session: hint names the fix"   "$err" "CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1"
contains "2545 child session: hint says what fails and how to relaunch" "$err" "so claude writes no transcript and context fill cannot be read; relaunch claude with"
not_contains "2545 child session: hint carries no ticket key" "$err" "HIMMEL-"

mkproc "$PROC" 4243 claude 'CLAUDE_CODE_CHILD_SESSION=1' 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4243 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 persistence forced: still exit 4" "$rc" "4"
not_contains "2545 persistence forced: NO hint"      "$err" "$HINT_MARK"

mkproc "$PROC" 4244 claude 'CLAUDE_CODE_SESSION_ID=zz'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4244 CLAUDE_CODE_CHILD_SESSION=1 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 marker only in OUR env: still exit 4" "$rc" "4"
not_contains "2545 marker only in OUR env: NO hint"      "$err" "$HINT_MARK"

mkproc "$PROC" 4245 bash 'CLAUDE_CODE_CHILD_SESSION=1'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4245 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 stale pid on a non-claude process: still exit 4" "$rc" "4"
not_contains "2545 stale pid on a non-claude process: NO hint"      "$err" "$HINT_MARK"

err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=999999 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 no procfs entry: still exit 4" "$rc" "4"
not_contains "2545 no procfs entry: NO hint"      "$err" "$HINT_MARK"

place "$SID_A" "$(snapshot 55 200000 45 "$(now_ms)" "worker-A")" > /dev/null
err="$(env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4242 bash "$SCRIPT" 2>&1 >/dev/null)"
not_contains "2545 resolvable session: NO hint" "$err" "$HINT_MARK"

EVIL_PARENT="$(dirname "$PROC")"
mkproc "$EVIL_PARENT/outside-proc" 9999 claude 'CLAUDE_CODE_CHILD_SESSION=1'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID="../outside-proc/9999" bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 non-numeric pid rejected before filesystem access: still exit 4" "$rc" "4"
not_contains "2545 non-numeric pid rejected before filesystem access: NO hint"      "$err" "$HINT_MARK"

mkproc "$PROC" 4246 claude 'CLAUDE_CODE_CHILD_SESSION=1' 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE='
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4246 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check    "2545 empty persistence value: still exit 4"        "$rc" "4"
contains "2545 empty persistence value: hint STILL fires" "$err" "$HINT_MARK"

mkproc "$PROC" 4247 claude 'CLAUDE_CODE_CHILD_SESSION=1' 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=true'
err="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_FORCE_SESSION_PERSISTENCE CONTEXT_FILL_PROC="$PROC" CLAUDE_PID=4247 bash "$SCRIPT" 2>&1 >/dev/null)"; rc=$?
check        "2545 non-'1' truthy persistence value: still exit 4" "$rc" "4"
not_contains "2545 non-'1' truthy persistence value: NO hint"      "$err" "$HINT_MARK"

ov="$CFG/projects/C--fixture-repo/$SID_A.jsonl"
p_ov="$(CONTEXT_FILL_TRANSCRIPT="$ov" env -u CLAUDE_CODE_SESSION_ID bash "$SCRIPT" --cache-path)"
check "CONTEXT_FILL_TRANSCRIPT resolves the same key as the session id" "$p_ov" "$pa"

p_rel="$(cd "$CFG/projects/C--fixture-repo" && CONTEXT_FILL_TRANSCRIPT="$SID_A.jsonl" env -u CLAUDE_CODE_SESSION_ID bash "$SCRIPT" --cache-path)"
check "relative CONTEXT_FILL_TRANSCRIPT resolves to the same key as absolute" "$p_rel" "$pa"

touch -m "$CFG/projects/C--fixture-repo/$SID_A.jsonl"
lag_ms="$(awk -v s="$(date +%s)" 'BEGIN{printf "%.0f", (s-300)*1000}')"
place "$SID_A" "$(snapshot 38 200000 62 "$lag_ms" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"; rc=$?
check "frozen snapshot: --percent exit 5 (estimate)" "$rc" "5"
contains "frozen snapshot: --percent stdout is a labelled estimate" "$out" "(est)"
not_contains "frozen snapshot: never claims the frozen 38%" "$out" "38%"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "frozen snapshot: says STALE"            "$err" "STALE"
contains "frozen snapshot: names the freeze"      "$err" "frozen"
contains "frozen snapshot: names the HUD skip"    "$err" "skipped"
contains "frozen snapshot: reports the snapshot age" "$err" "age"
contains "frozen snapshot: reports the transcript lag" "$err" "lag"

fresh_ms="$(now_ms)"
place "$SID_A" "$(snapshot 55 200000 45 "$fresh_ms" "worker-A")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"; rc=$?
check "healthy snapshot: --percent exit 0"    "$rc" "0"
check "healthy snapshot: --percent prints 55" "$out" "55"

place "$SID_A" "$(snapshot 55 200000 45 "$(now_ms)" "worker-A")" > /dev/null
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
contains "warn-at: fill 55 warns at default threshold" "$err" "WARNING - 55% of the context window used (>= 50% reminder threshold)"
contains "warn-at: asks for a summary page only" "$err" "Write your state to a summary page; nothing is stopped or restarted for size."

place "$SID_A" "$(snapshot 45 200000 55 "$(now_ms)" "worker-A")" > /dev/null
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" 2>&1 >/dev/null)"
not_contains "warn-at: fill 45 stays silent" "$err" "WARNING"

place "$SID_A" "$(snapshot 55 200000 45 "$(now_ms)" "worker-A")" > /dev/null
outp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>/dev/null)"
check "warn-at: --percent stdout is exactly 55" "$outp" "55"
errp="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent 2>&1 >/dev/null)"
check "warn-at: --percent gains no stderr" "$errp" ""

err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at 90 2>&1 >/dev/null)"
not_contains "warn-at 90: fill 55 stays silent" "$err" "WARNING"

err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at 69000 2>&1 >/dev/null)"
contains "warn-at 69000: warns at the exact input-token threshold" "$err" "WARNING - 69000 input tokens this turn (>= 69000-token reminder threshold)"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at 70000 2>&1 >/dev/null)"
not_contains "warn-at 70000: 69000 input tokens stays silent" "$err" "WARNING"

SID_C="cccccccc-9999-8888-7777-666666666666"
printf '%s\n' \
  '{"type":"assistant","message":{"usage":{"input_tokens":11000,"output_tokens":999999,"cache_creation_input_tokens":22000,"cache_read_input_tokens":33000}}}' \
  'null' \
  '{"type":"assistant","message":{"usage":{"input_tokens":12000,"output_tokens":888888,"cache_creation_input_tokens":23000,"cache_read_input_tokens":34000}}}' \
  > "$CFG/projects/C--fixture-repo/$SID_C.jsonl"
place "$SID_C" "$(snapshot 55 200000 45 "$(now_ms)" "worker-C")" > /dev/null
out="$(CLAUDE_CODE_SESSION_ID="$SID_C" bash "$SCRIPT" --warn-at 69000 2>/dev/null)"; rc=$?
check "warn-at 69000 with a null transcript line: does not crash (exit 0)" "$rc" "0"
err="$(CLAUDE_CODE_SESSION_ID="$SID_C" bash "$SCRIPT" --warn-at 69000 2>&1 >/dev/null)"
contains "warn-at 69000 with a null transcript line: still warns at the correct threshold" "$err" "WARNING - 69000 input tokens this turn (>= 69000-token reminder threshold)"

out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at bogus 2>/dev/null)"; rc=$?
check "warn-at bogus: still exit 0" "$rc" "0"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at bogus 2>&1 >/dev/null)"
contains "warn-at bogus: falls back to 50" "$err" "using 50"
contains "warn-at bogus: still warns at the fallback threshold" "$err" "WARNING - 55%"

err="$(CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_WARN_AT=90 bash "$SCRIPT" 2>&1 >/dev/null)"
not_contains "warn-at env: raised threshold silences fill 55" "$err" "WARNING"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" CONTEXT_FILL_WARN_AT=90 bash "$SCRIPT" --warn-at 50 2>&1 >/dev/null)"
contains "warn-at flag beats env" "$err" "WARNING - 55%"

out="$(bash "$SCRIPT" --warn-at --percent 2>/dev/null)"; rc=$?
check "warn-at swallowing --percent -> exit 2" "$rc" "2"
check "warn-at swallowing --percent: stdout stays empty (no silent human fallback)" "$out" ""
err="$(bash "$SCRIPT" --warn-at --percent 2>&1 >/dev/null)"
contains "warn-at swallowing --percent: same missing-value error" "$err" "--warn-at requires a value"

out="$(bash "$SCRIPT" --warn-at --cache-path 2>/dev/null)"; rc=$?
check "warn-at swallowing --cache-path -> exit 2" "$rc" "2"
check "warn-at swallowing --cache-path: stdout stays empty" "$out" ""

err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at 70 2>&1 >/dev/null)"
not_contains "warn-at 70: fill 55 stays silent (below the raised threshold)" "$err" "WARNING"

out="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at -5 2>/dev/null)"; rc=$?
check "warn-at -5: NOT rejected as a missing value (stays on the numeric-fallback path)" "$rc" "0"
err="$(CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --warn-at -5 2>&1 >/dev/null)"
contains "warn-at -5: falls back to 50 via the existing non-numeric guard" "$err" "ignoring non-numeric --warn-at/CONTEXT_FILL_WARN_AT=-5 - using 50"
contains "warn-at -5: still warns at the fallback threshold" "$err" "WARNING - 55%"

bash "$SCRIPT" --bogus >/dev/null 2>&1; check "unknown option -> exit 2" "$?" "2"
bash "$SCRIPT" --percent --bogus >/dev/null 2>&1; check "trailing argument after --percent -> exit 2" "$?" "2"
bash "$SCRIPT" --cache-path --bogus >/dev/null 2>&1; check "trailing argument after --cache-path -> exit 2" "$?" "2"

bash "$SCRIPT" --percent --cache-path >/dev/null 2>&1; check "conflicting output modes (--percent --cache-path) -> exit 2" "$?" "2"
bash "$SCRIPT" --cache-path --percent >/dev/null 2>&1; check "conflicting output modes (--cache-path --percent) -> exit 2" "$?" "2"
errc="$(bash "$SCRIPT" --percent --cache-path 2>&1 >/dev/null)"
contains "conflicting output modes names both flags" "$errc" "conflicting output modes: --percent and --cache-path"
CLAUDE_CODE_SESSION_ID="$SID_A" bash "$SCRIPT" --percent --percent >/dev/null 2>&1
check "repeating the SAME output mode flag is harmless" "$?" "0"
outh="$(bash "$SCRIPT" --help 2>&1)"; rc=$?
check "--help exit 0" "$rc" "0"
contains "--help names the spend-budget distinction" "$outh" "spend"
contains "--help documents the exit codes"           "$outh" "exit 3 = STALE"
contains "--help documents the estimate exit"         "$outh" "exit 5 = ESTIMATE"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
