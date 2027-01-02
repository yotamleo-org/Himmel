#!/usr/bin/env bash
# scripts/eval/test-cache-probe.sh - suite for scripts/eval/cache-probe.sh over fixtures/cache-probe/<scenario>/*.jsonl (synthetic token counts only).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="$HERE/cache-probe.sh"
FIX="$HERE/fixtures/cache-probe"
EVENT=1767226200
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cache-probe-test.XXXXXX")" || { echo "test-cache-probe: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

scenario() {
  local name="$1" want_verdict="$2" want_rc="$3"; shift 3
  local out rc verdict
  out=$(bash "$PROBE" "$@" "$FIX/$name"/*.jsonl 2>&1); rc=$?
  verdict=$(printf '%s\n' "$out" | sed -n 's/^verdict: \([a-z-]*\).*/\1/p' | head -n 1)
  eq "$name: verdict" "$verdict" "$want_verdict"
  eq "$name: exit code" "$rc" "$want_rc"
  LAST_OUT="$out"
}

scenario no-invalidation not-invalidated 0 invalidation --event "$EVENT"
has "no-invalidation: both sessions kept" "$LAST_OUT" "kept=2 invalidated=0"
has "no-invalidation: a duplicate message row is counted once" "$LAST_OUT" "b	kept	3	3"

scenario real-invalidation invalidated 1 invalidation --event "$EVENT"
has "real-invalidation: b is the invalidated session" "$LAST_OUT" "b	invalidated"
has "real-invalidation: a is still kept" "$LAST_OUT" "a	kept"

scenario compaction-lookalike inconclusive 2 invalidation --event "$EVENT"
has "compaction-lookalike: classed compacted, not invalidated" "$LAST_OUT" "a	compacted"

scenario too-few-turns inconclusive 2 invalidation --event "$EVENT"
has "too-few-turns: classed inconclusive" "$LAST_OUT" "a	inconclusive"

scenario ttl-expiry inconclusive 2 invalidation --event "$EVENT"
has "ttl-expiry: classed ttl, not invalidated" "$LAST_OUT" "a	ttl"

scenario account-switch not-invalidated 0 invalidation --event "$EVENT"
has "account-switch: both sessions kept" "$LAST_OUT" "kept=2 invalidated=0"

scenario late-rewrite-unrelated not-invalidated 0 invalidation --event "$EVENT"
has "late-rewrite-unrelated: classed kept" "$LAST_OUT" "a	kept"

scenario synthetic-row-invalidation not-invalidated 0 invalidation --event "$EVENT"
has "synthetic-row-invalidation: only real turns counted" "$LAST_OUT" "session	kept	3	3	80283	316	81276	310	120"

scenario no-invalidation not-invalidated 0 invalidation --event 2026-01-01T00:10:00Z
: > "$TMP/event-file"
TZ=UTC touch -t 202601010010.00 "$TMP/event-file"
scenario no-invalidation not-invalidated 0 invalidation --event "@$TMP/event-file"

scenario idle-ttl-5m ttl-consistent 0 idle-gap
scenario idle-ttl-1h ttl-consistent 0 idle-gap
scenario idle-ttl-violated ttl-inconsistent 1 idle-gap
scenario idle-none inconclusive 2 idle-gap
scenario idle-compaction-lookalike ttl-consistent 0 idle-gap
has "idle-compaction-lookalike: the compaction pair is excluded" "$LAST_OUT" "cold-expected=1 cold-rewrote=1 warm-expected=3 warm-rewrote=0"
scenario ttl-last-write ttl-consistent 0 idle-gap
has "ttl-last-write: the TTL comes from the last cache write" "$LAST_OUT" "session	300	2	2	3	0"

scenario idle-restart-cause inconclusive 2 idle-gap
has "idle-restart-cause: a removed tool is named" "$LAST_OUT" "rewrite-cause	tools	2026-01-01T00:06:05Z	gap_s=245	entrypoint=t3-code	restart=yes	cause=tools-removed:Artifact	drop=prefix_mismatch:66@2"
has "idle-restart-cause: a changed history message is named" "$LAST_OUT" "rewrite-cause	message	2026-01-01T00:06:05Z	gap_s=245	entrypoint=t3-code	restart=yes	cause=message-changed:1	drop=prefix_mismatch:26@3"
has "idle-restart-cause: no request rows is said, not guessed" "$LAST_OUT" "rewrite-cause	norows	2026-01-01T00:06:05Z	gap_s=245	entrypoint=t3-code	restart=no	cause=no-request-rows	drop=none"
has "idle-restart-cause: the cause lines are not counted as sessions" "$LAST_OUT" "warm-expected=6 warm-rewrote=3"
mkdir "$TMP/odd"
cp "$FIX/idle-restart-cause/tools.jsonl" "$TMP/odd/rewrite-cause.jsonl"
sed 's/"tail":\["h0","h1","h2","h3"\]/"tail":["h0"]/' "$FIX/idle-restart-cause/tools.jsonl" > "$TMP/odd/short.jsonl"
out=$(bash "$PROBE" idle-gap "$TMP/odd"/*.jsonl)
has "idle-restart-cause: a shorter history is named" "$out" "cause=tools-removed:Artifact;history-truncated:1	"
has "idle-restart-cause: a session id equal to the line label is still counted" "$out" "warm-expected=4 warm-rewrote=2"

scenario first-turn-warm warm-start 0 first-turn
scenario first-turn-cold cold-start 1 first-turn
scenario synthetic-first-turn warm-start 0 first-turn
has "synthetic-first-turn: the first real turn is counted" "$LAST_OUT" "session	warm	2	80000	300"

scenario count-audit warm-start 0 first-turn
has "count-audit: first-turn counts" "$LAST_OUT" "warm=2 cold=1"
has "count-audit: first-turn read-ratio" "$LAST_OUT" "read-ratio: 66.8% over 553172 tokens"

scenario forked-copy warm-start 0 first-turn
has "forked-copy: each session starts with its own first request" "$LAST_OUT" "fork	warm	10	55000	2000"
has "forked-copy: a request in both files counts once" "$LAST_OUT" "read-ratio: 73.9% over 138040 tokens"
scenario forked-copy ttl-consistent 0 idle-gap
has "forked-copy: a pause both files hold counts once" "$LAST_OUT" "cold-expected=1 cold-rewrote=1 warm-expected=1 warm-rewrote=0"
scenario forked-copy not-invalidated 0 invalidation --event 2026-01-01T00:08:00Z --min-turns 1
has "forked-copy: an event before the fork is judged in the parent only" "$LAST_OUT" "kept=1 invalidated=0"
out=$(bash "$PROBE" summary "$FIX/forked-copy"/*.jsonl)
eq "forked-copy: summary counts requests, tokens and rewrites once" "$(printf '%s' "$out" | jq -c '.fleet | [.sessions, .turns, .cache_read, .total_tokens, .rewrites.total]')" "[2,4,102000,138040,1]"
scenario count-audit ttl-inconsistent 1 idle-gap
has "count-audit: idle-gap counts" "$LAST_OUT" "cold-expected=3 cold-rewrote=2 warm-expected=4 warm-rewrote=1"
has "count-audit: idle-gap read-ratio" "$LAST_OUT" "read-ratio: 66.8% over 553172 tokens"

mutant() {
  local name="$1" expr="$2"; shift 2
  local want got
  sed "$expr" "$PROBE" > "$TMP/mutant.sh"
  if cmp -s "$PROBE" "$TMP/mutant.sh"; then fail "mutant $name: the edit did not apply"; return; fi
  want=$(bash "$PROBE" "$@" "$FIX/count-audit"/*.jsonl 2>&1 | sed -n '/^read-ratio/p;/^verdict/p')
  got=$(bash "$TMP/mutant.sh" "$@" "$FIX/count-audit"/*.jsonl 2>&1 | sed -n '/^read-ratio/p;/^verdict/p')
  case "$got" in *verdict:*) ;; *) fail "mutant $name: the mutant printed no verdict ($got)"; return;; esac
  if [ "$want" != "$got" ]; then pass "mutant $name: counts move ($got)"; else fail "mutant $name: counts did not move ($got)"; fi
}
# shellcheck disable=SC2016  # the sed expressions name jq variables, which must stay literal
mutant "cold start counted warm" 's/if \$f\.cr > 0 then "warm"/if $f.cr >= 0 then "warm"/' first-turn
# shellcheck disable=SC2016
mutant "sub-60s gaps counted warm" 's/select(\.gap >= 60 and \.gap < \$ttl)/select(.gap >= 0 and .gap < $ttl)/' idle-gap
# shellcheck disable=SC2016
mutant "5m TTL read as 1h" 's/else 300 end) as \$ttl/else 3600 end) as $ttl/' idle-gap
# shellcheck disable=SC2016
mutant "rewrite threshold loosened" 's/\$c\.cr < 0\.5 \* \$p\.cr/$c.cr < 0.1 * $p.cr/' idle-gap
mutant "duplicate message rows kept" 's/map(\.\[0\])/map(.[])/' idle-gap

out=$(bash "$PROBE" 2>&1); rc=$?
eq "no mode: usage error" "$rc" "64"
out=$(bash "$PROBE" bogus "$FIX/no-invalidation/a.jsonl" 2>&1); rc=$?
eq "unknown mode: usage error" "$rc" "64"
out=$(bash "$PROBE" invalidation "$FIX/no-invalidation/a.jsonl" 2>&1); rc=$?
eq "invalidation without --event: usage error" "$rc" "64"
out=$(bash "$PROBE" invalidation --event notatime "$FIX/no-invalidation/a.jsonl" 2>&1); rc=$?
eq "unparseable event: usage error" "$rc" "64"
out=$(bash "$PROBE" first-turn "$TMP/does-not-exist.jsonl" 2>&1); rc=$?
eq "missing file: usage error" "$rc" "64"
out=$(bash "$PROBE" invalidation --event "$EVENT" --turns 0 "$FIX/no-invalidation/a.jsonl" 2>&1); rc=$?
eq "--turns 0: usage error" "$rc" "64"
out=$(bash "$PROBE" invalidation --event "$EVENT" --min-turns 0 "$FIX/no-invalidation/a.jsonl" 2>&1); rc=$?
eq "--min-turns 0: usage error" "$rc" "64"

a=$(bash "$PROBE" invalidation --event "$EVENT" "$FIX/real-invalidation"/*.jsonl)
b=$(bash "$PROBE" invalidation --event "$EVENT" "$FIX/real-invalidation"/*.jsonl)
eq "deterministic output" "$a" "$b"

echo "test-cache-probe: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
