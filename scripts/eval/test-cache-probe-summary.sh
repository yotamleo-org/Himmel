#!/usr/bin/env bash
# Promise: cache-probe.sh summary returns per-session and fleet JSON with read ratio, ttl/compacted/invalidated rewrite counts and write tokens over a time window.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="$HERE/cache-probe.sh"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || { echo "test-cache-probe-summary: cannot load prim.sh" >&2; exit 1; }
TMP="$(tmpdir)" || { echo "test-cache-probe-summary: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }

cat > "$TMP/mixed.jsonl" <<'JSONL'
{"type":"assistant","timestamp":"2026-01-01T00:00:00.000Z","message":{"id":"m1","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":50000,"cache_creation_input_tokens":1000,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":1000}}}}
{"type":"assistant","timestamp":"2026-01-01T00:01:00.000Z","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":51000,"cache_creation_input_tokens":200,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":200}}}}
{"type":"assistant","timestamp":"2026-01-01T00:01:01.000Z","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":51000,"cache_creation_input_tokens":200,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":200}}}}
{"type":"assistant","timestamp":"2026-01-01T00:07:00.000Z","message":{"id":"m3","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":0,"cache_creation_input_tokens":52000,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":52000}}}}
{"type":"assistant","timestamp":"2026-01-01T00:08:00.000Z","message":{"id":"m4","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":52000,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":500}}}}
{"type":"system","subtype":"compact_boundary","timestamp":"2026-01-01T00:08:30.000Z"}
{"type":"assistant","timestamp":"2026-01-01T00:09:00.000Z","message":{"id":"m5","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":2000,"cache_creation_input_tokens":20000,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":20000}}}}
{"type":"assistant","timestamp":"2026-01-01T00:10:00.000Z","message":{"id":"m6","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":22000,"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":300}}}}
{"type":"assistant","timestamp":"2026-01-01T00:12:00.000Z","message":{"id":"m7","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":21500,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":21500}}}}
{"type":"assistant","timestamp":"2026-01-01T00:13:00.000Z","message":{"id":"m8","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":22500,"cache_creation_input_tokens":100,"cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":100}}}}
JSONL

cat > "$TMP/warm.jsonl" <<'JSONL'
{"type":"assistant","timestamp":"2026-01-01T00:00:00.000Z","message":{"id":"w1","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":40000,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_1h_input_tokens":500,"ephemeral_5m_input_tokens":0}}}}
{"type":"assistant","timestamp":"2026-01-01T00:10:00.000Z","message":{"id":"w2","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":40500,"cache_creation_input_tokens":200,"cache_creation":{"ephemeral_1h_input_tokens":200,"ephemeral_5m_input_tokens":0}}}}
JSONL

out=$(bash "$PROBE" summary "$TMP/mixed.jsonl" "$TMP/warm.jsonl" 2>&1); rc=$?
eq "full summary: exit 0" "$rc" "0"
jq_val() { printf '%s\n' "$1" | jq -rc "$2" 2>/dev/null; }

eq "full summary: schema" "$(jq_val "$out" '.schema')" "1"
eq "full summary: fleet sessions and turns" "$(jq_val "$out" '[.fleet.sessions, .fleet.turns, .fleet.cache_read, .fleet.total_tokens]')" "[2,10,281000,377400]"
eq "full summary: fleet read_ratio" "$(jq_val "$out" '(.fleet.read_ratio * 10000 | round) / 10000')" "0.7446"
eq "full summary: fleet rewrites" "$(jq_val "$out" '[.fleet.rewrites.ttl, .fleet.rewrites.compacted, .fleet.rewrites.invalidated, .fleet.rewrites.total]')" "[1,1,1,3]"
eq "full summary: fleet rewrite_tokens" "$(jq_val "$out" '[.fleet.rewrite_tokens.ttl, .fleet.rewrite_tokens.compacted, .fleet.rewrite_tokens.invalidated, .fleet.rewrite_tokens.total]')" "[52000,20000,21500,93500]"

eq "full summary: mixed counts and dedup" "$(jq_val "$out" '.sessions[] | select(.session=="mixed") | [.turns, .ttl_s, .cache_read, .total_tokens, .rewrites.ttl, .rewrites.compacted, .rewrites.invalidated, .rewrites.total]')" "[8,300,200500,296180,1,1,1,3]"
eq "full summary: mixed read_ratio" "$(jq_val "$out" '.sessions[] | select(.session=="mixed") | (.read_ratio * 10000 | round) / 10000')" "0.677"
eq "full summary: mixed rewrite_tokens" "$(jq_val "$out" '.sessions[] | select(.session=="mixed") | [.rewrite_tokens.ttl, .rewrite_tokens.compacted, .rewrite_tokens.invalidated, .rewrite_tokens.total]')" "[52000,20000,21500,93500]"
eq "full summary: warm counts" "$(jq_val "$out" '.sessions[] | select(.session=="warm") | [.turns, .ttl_s, .cache_read, .total_tokens, .rewrites.total, .rewrite_tokens.total]')" "[2,3600,80500,81220,0,0]"
eq "full summary: warm read_ratio" "$(jq_val "$out" '.sessions[] | select(.session=="warm") | (.read_ratio * 10000 | round) / 10000')" "0.9911"

win=$(bash "$PROBE" summary --since 2026-01-01T00:08:00Z "$TMP/mixed.jsonl" "$TMP/warm.jsonl" 2>&1); rc=$?
eq "windowed summary: exit 0" "$rc" "0"
eq "windowed summary: ttl before window excluded" "$(jq_val "$win" '.sessions[] | select(.session=="mixed") | [.turns, .rewrites.ttl, .rewrites.compacted, .rewrites.invalidated, .rewrite_tokens.total]')" "[5,0,1,1,41500]"
eq "windowed summary: warm has 1 turn in window" "$(jq_val "$win" '.sessions[] | select(.session=="warm") | [.turns, .rewrites.total]')" "[1,0]"

bnd=$(bash "$PROBE" summary --since 2026-01-01T00:07:00Z --until 2026-01-01T00:08:00Z "$TMP/mixed.jsonl" "$TMP/warm.jsonl" 2>&1); rc=$?
eq "boundary summary: exit 0" "$rc" "0"
eq "boundary summary: rewrite across --since still classified as ttl" "$(jq_val "$bnd" '.sessions[] | select(.session=="mixed") | [.turns, .rewrites.ttl, .rewrites.total, .rewrite_tokens.ttl]')" "[2,1,1,52000]"
eq "boundary summary: session with 0 turns in window omitted" "$(jq_val "$bnd" '[.sessions[].session]')" '["mixed"]'

empty=$(bash "$PROBE" summary --since 2026-01-02T00:00:00Z "$TMP/mixed.jsonl" 2>&1); rc=$?
eq "empty window: exit 0" "$rc" "0"
eq "empty window: zero fleet and empty sessions" "$(jq_val "$empty" '[.fleet.sessions, .fleet.read_ratio, (.sessions | length)]')" "[0,null,0]"

bad=$(bash "$PROBE" summary --since notatime "$TMP/mixed.jsonl" 2>&1); rc=$?
eq "bad --since: exit 64" "$rc" "64"
case "$bad" in *"unparseable --since"*) pass "bad --since: names flag" ;; *) fail "bad --since: expected flag error, got '$bad'" ;; esac
emptysince=$(bash "$PROBE" summary --since "" "$TMP/mixed.jsonl" 2>&1); rc=$?
eq "empty --since: exit 64" "$rc" "64"
case "$emptysince" in *"unparseable --since"*) pass "empty --since: names flag" ;; *) fail "empty --since: expected flag error, got '$emptysince'" ;; esac
dupsince=$(bash "$PROBE" summary --since "" --since 0 "$TMP/mixed.jsonl" 2>&1); rc=$?
eq "empty --since followed by valid: exit 64" "$rc" "64"
case "$dupsince" in *"unparseable --since"*) pass "empty --since followed by valid: names flag" ;; *) fail "empty --since followed by valid: expected flag error, got '$dupsince'" ;; esac
rev=$(bash "$PROBE" summary --since 2026-01-02T00:00:00Z --until 2026-01-01T00:00:00Z "$TMP/mixed.jsonl" 2>&1); rc=$?
eq "reversed window: exit 64" "$rc" "64"
case "$rev" in *"--since must be <= --until"*) pass "reversed window: names error" ;; *) fail "reversed window: expected order error, got '$rev'" ;; esac

cp "$TMP/mixed.jsonl" "$TMP/mixed-late1h.jsonl"
printf '%s\n' '{"type":"assistant","timestamp":"2026-01-01T00:16:00.000Z","message":{"id":"m9","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":10,"cache_read_input_tokens":22600,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_1h_input_tokens":500,"ephemeral_5m_input_tokens":0}}}}' >> "$TMP/mixed-late1h.jsonl"
samewin=$(bash "$PROBE" summary "$TMP/mixed-late1h.jsonl" 2>&1); rc=$?
eq "late 1h write in same window: exit 0" "$rc" "0"
eq "late 1h write in same window: earlier 6m gap stays ttl" "$(jq_val "$samewin" '.sessions[0] | [.turns, .ttl_s, .rewrites.ttl, .rewrites.invalidated]')" "[9,3600,1,1]"
late=$(bash "$PROBE" summary --until 2026-01-01T00:15:00Z "$TMP/mixed-late1h.jsonl" 2>&1); rc=$?
eq "late 1h write outside --until: exit 0" "$rc" "0"
eq "late 1h write outside --until: excluded from turns and ttl_s" "$(jq_val "$late" '.sessions[0] | [.turns, .ttl_s, .rewrites.ttl, .rewrites.invalidated]')" "[8,300,1,1]"

printf '{broken json\n' > "$TMP/corrupt.jsonl"
partial=$(bash "$PROBE" summary "$TMP/mixed.jsonl" "$TMP/corrupt.jsonl" 2>/dev/null); rc=$?
eq "corrupt file beside healthy: exit 0" "$rc" "0"
eq "corrupt file beside healthy: keeps healthy session and counts skipped" "$(jq_val "$partial" '[.skipped_files, .fleet.sessions, .sessions[0].session]')" '[1,1,"mixed"]'

echo "test-cache-probe-summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
