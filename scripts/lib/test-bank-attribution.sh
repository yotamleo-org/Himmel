#!/usr/bin/env bash
# scripts/lib/test-bank-attribution.sh -- fixture test for usage-attribution.sh.
# Builds synthetic sessions under mktemp -d projects roots
# (never a live vault) covering: a named session (customTitle) with all three
# wake sources plus a streamed turn with a duplicate usage row plus an inline
# sidechain turn; an ai-title-only session; a fully unnamed session; a
# session (second root) using the real `<sessionId>/subagents/*.jsonl`
# layout plus a wake source set BEFORE a --since cutoff that must still
# classify an in-window turn; a session (same root) with an ORPHANED
# subagents/ dir and no top-level file at all; and a session (third root)
# whose --since cutoff carries less fractional precision than its own
# transcript row; and a session (fourth root) alongside a malformed
# transcript file, which must not suppress the good session's row but must
# make the run exit 2 and report the skip on stderr. Also checks --top
# rejects a negative value. Asserts exact expected numbers, including a
# deliberately-wrong RED control so a silently-vacuous assertion would be
# caught.
#
# Platform guard: pure bash 3.2-safe + jq.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${USAGE_ATTRIBUTION_SCRIPT:-$HERE/usage-attribution.sh}"

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

SLUG_DIR="$ROOT/test-slug"
mkdir -p "$SLUG_DIR"

FAIL=0
assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  local hit
  hit=$(printf '%s' "$haystack" | grep -F "$needle") || true
  if [ -z "$hit" ]; then
    echo "FAIL: $label -- expected to find: $needle" >&2
    FAIL=1
  fi
}

SID_A="aaaaaaaa-0000-0000-0000-000000000001"
cat > "$SLUG_DIR/$SID_A.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-A","sessionId":"$SID_A"}
{"type":"bridge-session","sessionId":"$SID_A","ownerAccountUuid":"11111111-aaaa-bbbb-cccc-111111111111"}
{"type":"user","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:01.000Z","message":{"content":"do the thing"}}
{"type":"assistant","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"reqA1","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":20}}}
{"type":"assistant","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"reqA1","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":100,"cache_creation_input_tokens":5,"output_tokens":20}}}
{"type":"user","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:03.000Z","message":{"content":"<cross-session-message from=\"x\">hello</cross-session-message>"}}
{"type":"assistant","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:04.000Z","requestId":"reqA2","message":{"usage":{"input_tokens":11,"cache_read_input_tokens":101,"cache_creation_input_tokens":6,"output_tokens":21}}}
{"type":"user","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:05.000Z","message":{"content":"<task-notification>\n<task-id>t1</task-id>\n</task-notification>"}}
{"type":"assistant","sessionId":"$SID_A","isSidechain":false,"timestamp":"2026-01-01T00:00:06.000Z","requestId":"reqA3","message":{"usage":{"input_tokens":12,"cache_read_input_tokens":102,"cache_creation_input_tokens":7,"output_tokens":22}}}
{"type":"user","sessionId":"$SID_A","isSidechain":true,"timestamp":"2026-01-01T00:00:07.000Z","message":{"content":"subagent prompt"}}
{"type":"assistant","sessionId":"$SID_A","isSidechain":true,"timestamp":"2026-01-01T00:00:08.000Z","requestId":"reqA4","message":{"usage":{"input_tokens":50,"cache_read_input_tokens":500,"cache_creation_input_tokens":25,"output_tokens":100}}}
EOF

SID_B="bbbbbbbb-0000-0000-0000-000000000002"
cat > "$SLUG_DIR/$SID_B.jsonl" <<EOF
{"type":"ai-title","aiTitle":"Session-B-ai","sessionId":"$SID_B"}
{"type":"user","sessionId":"$SID_B","isSidechain":false,"timestamp":"2026-01-01T00:00:01.000Z","message":{"content":"hi"}}
{"type":"assistant","sessionId":"$SID_B","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"reqB1","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":2,"cache_creation_input_tokens":3,"output_tokens":4}}}
EOF

SID_C="cccccccc-0000-0000-0000-000000000003"
cat > "$SLUG_DIR/$SID_C.jsonl" <<EOF
{"type":"user","sessionId":"$SID_C","isSidechain":false,"timestamp":"2026-01-01T00:00:01.000Z","message":{"content":"hi"}}
{"type":"assistant","sessionId":"$SID_C","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"reqC1","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":200,"cache_creation_input_tokens":300,"output_tokens":400}}}
EOF

OUT="$(bash "$SCRIPT" "$ROOT")"

assert_contains "$OUT" "| Session-A | test-slug | 11111111 | 3 | 33 | 303 | 18 | 63 | 1/1/1 | 1 |" "session A main row"
assert_contains "$OUT" "| Session-A (subagents) | test-slug | 11111111 | 1 | 50 | 500 | 25 | 100 | - | - |" "session A subagent row"

assert_contains "$OUT" "| Session-B-ai | test-slug | n/a | 1 | 1 | 2 | 3 | 4 | 1/0/0 | 0 |" "session B row"

assert_contains "$OUT" "| cccccccc | test-slug | n/a | 1 | 100 | 200 | 300 | 400 | 1/0/0 | 0 |" "session C row"

assert_contains "$OUT" "attributed 51.95 % of tokens to named sessions (main + subagent tokens combined)" "attributed percentage"

assert_contains "$OUT" "| **total (subagents)** | | | 1 | 50 | 500 | 25 | 100 | | |" "total (subagents) row"

red_hit=$(printf '%s' "$OUT" | grep -F "attributed 99.99 % of tokens to named sessions") || true
if [ -n "$red_hit" ]; then
  echo "FAIL: RED control did not fail -- assertion harness is vacuous" >&2
  FAIL=1
fi

if ( FAIL=0
     assert_contains "$OUT" "this needle absolutely does not appear anywhere" "assert_contains self-test" >/dev/null 2>&1
     exit "$FAIL" ); then
  echo "FAIL: assert_contains did not detect a missing needle -- assertion helper is vacuous" >&2
  FAIL=1
fi

OUT_SINCE="$(bash "$SCRIPT" "$ROOT" --since 2099-01-01T00:00:00)"
assert_contains "$OUT_SINCE" "attributed 0 % of tokens to named sessions (main + subagent tokens combined)" "--since excludes all fixture rows"

OUT_PROJECT="$(bash "$SCRIPT" "$ROOT" --project test-slug)"
assert_contains "$OUT_PROJECT" "Session-A" "--project keeps the matching slug"

OUT_TOP1="$(bash "$SCRIPT" "$ROOT" --top 1)"
assert_contains "$OUT_TOP1" "Session-A" "--top 1 keeps the highest-token session"
top1_hit=$(printf '%s' "$OUT_TOP1" | grep -F "Session-B-ai") || true
if [ -n "$top1_hit" ]; then
  echo "FAIL: --top 1 did not limit output" >&2
  FAIL=1
fi

ROOT2="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution-2.XXXXXX")"
SLUG_DIR2="$ROOT2/test-slug"
SID_D="dddddddd-0000-0000-0000-000000000004"
mkdir -p "$SLUG_DIR2" "$SLUG_DIR2/$SID_D/subagents"

cat > "$SLUG_DIR2/$SID_D.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-D","sessionId":"$SID_D"}
{"type":"user","sessionId":"$SID_D","isSidechain":false,"timestamp":"2026-02-01T00:00:01.000Z","message":{"content":"<cross-session-message from=\"x\">before cutoff</cross-session-message>"}}
{"type":"assistant","sessionId":"$SID_D","isSidechain":false,"timestamp":"2026-02-01T00:00:10.000Z","requestId":"reqD1","message":{"usage":{"input_tokens":7,"cache_read_input_tokens":8,"cache_creation_input_tokens":9,"output_tokens":10}}}
EOF

cat > "$SLUG_DIR2/$SID_D/subagents/agent-1.jsonl" <<EOF
{"type":"user","sessionId":"$SID_D","isSidechain":true,"timestamp":"2026-02-01T00:00:11.000Z","message":{"content":"subagent prompt"}}
{"type":"assistant","sessionId":"$SID_D","isSidechain":true,"timestamp":"2026-02-01T00:00:12.000Z","requestId":"reqDsub1","message":{"usage":{"input_tokens":20,"cache_read_input_tokens":21,"cache_creation_input_tokens":22,"output_tokens":23}}}
EOF

SID_F="ffffffff-0000-0000-0000-000000000006"
mkdir -p "$SLUG_DIR2/$SID_F/subagents"
cat > "$SLUG_DIR2/$SID_F/subagents/agent-1.jsonl" <<EOF
{"type":"assistant","sessionId":"$SID_F","isSidechain":true,"timestamp":"2026-02-01T00:00:01.000Z","requestId":"reqFsub1","message":{"usage":{"input_tokens":30,"cache_read_input_tokens":31,"cache_creation_input_tokens":32,"output_tokens":33}}}
EOF

trap 'rm -rf "$ROOT" "$ROOT2"' EXIT

OUT_D="$(bash "$SCRIPT" "$ROOT2" --since 2026-02-01T00:00:05.000Z)"
assert_contains "$OUT_D" "| Session-D | test-slug | n/a | 1 | 7 | 8 | 9 | 10 | 0/1/0 | 1 |" "session D wake carries across --since cutoff"
assert_contains "$OUT_D" "| Session-D (subagents) | test-slug | n/a | 1 | 20 | 21 | 22 | 23 | - | - |" "session D real subagent-file layout is scanned"

OUT_F="$(bash "$SCRIPT" "$ROOT2")"
assert_contains "$OUT_F" "| ffffffff (subagents) | test-slug | n/a | 1 | 30 | 31 | 32 | 33 | - | - |" "orphaned subagents/ dir (no sibling top-level file) is scanned"

ROOT3="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution-3.XXXXXX")"
SLUG_DIR3="$ROOT3/test-slug"
SID_E="eeeeeeee-0000-0000-0000-000000000005"
mkdir -p "$SLUG_DIR3"
cat > "$SLUG_DIR3/$SID_E.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-E","sessionId":"$SID_E"}
{"type":"user","sessionId":"$SID_E","isSidechain":false,"timestamp":"2026-03-01T00:00:05.500Z","message":{"content":"hi"}}
{"type":"assistant","sessionId":"$SID_E","isSidechain":false,"timestamp":"2026-03-01T00:00:05.500Z","requestId":"reqE1","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1,"output_tokens":1}}}
EOF

trap 'rm -rf "$ROOT" "$ROOT2" "$ROOT3"' EXIT

OUT_E="$(bash "$SCRIPT" "$ROOT3" --since 2026-03-01T00:00:05Z)"
assert_contains "$OUT_E" "| Session-E | test-slug | n/a | 1 | 1 | 1 | 1 | 1 | 1/0/0 | 0 |" "a lower-precision --since does not exclude a higher-precision in-window row"

TOP_NEG_ERR="$(mktemp "${TMPDIR:-/tmp}/test-bank-attribution-top-neg.XXXXXX")"
top_neg_rc=0
bash "$SCRIPT" "$ROOT" --top -1 >/dev/null 2>"$TOP_NEG_ERR" || top_neg_rc=$?
if [ "$top_neg_rc" -eq 0 ]; then
  echo "FAIL: --top -1 was accepted instead of rejected" >&2
  FAIL=1
fi
assert_contains "$(cat "$TOP_NEG_ERR")" "non-negative integer" "--top -1 is rejected with a clear error"
rm -f "$TOP_NEG_ERR"

ROOT4="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution-4.XXXXXX")"
SLUG_DIR4="$ROOT4/test-slug"
SID_G="99999999-0000-0000-0000-000000000007"
SID_BAD="88888888-0000-0000-0000-000000000008"
mkdir -p "$SLUG_DIR4"
cat > "$SLUG_DIR4/$SID_G.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-G","sessionId":"$SID_G"}
{"type":"user","sessionId":"$SID_G","isSidechain":false,"timestamp":"2026-04-01T00:00:01.000Z","message":{"content":"hi"}}
{"type":"assistant","sessionId":"$SID_G","isSidechain":false,"timestamp":"2026-04-01T00:00:02.000Z","requestId":"reqG1","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":6,"cache_creation_input_tokens":7,"output_tokens":8}}}
EOF
printf '{"type":"user"\n' > "$SLUG_DIR4/$SID_BAD.jsonl"

trap 'rm -rf "$ROOT" "$ROOT2" "$ROOT3" "$ROOT4"' EXIT

BAD_ERR="$(mktemp "${TMPDIR:-/tmp}/test-bank-attribution-bad.XXXXXX")"
bad_rc=0
OUT_G="$(bash "$SCRIPT" "$ROOT4" 2>"$BAD_ERR")" || bad_rc=$?
if [ "$bad_rc" -ne 2 ]; then
  echo "FAIL: a malformed transcript file did not exit 2 (rc=$bad_rc)" >&2
  FAIL=1
fi
assert_contains "$OUT_G" "| Session-G | test-slug | n/a | 1 | 5 | 6 | 7 | 8 | 1/0/0 | 0 |" "the good session's row still prints alongside a malformed file"
assert_contains "$(cat "$BAD_ERR")" "skipped unreadable transcript" "a malformed transcript is reported on stderr, not silently dropped"
rm -f "$BAD_ERR"

ROOT5="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution-5.XXXXXX")"
SLUG_DIR5="$ROOT5/test-slug"
SID_H="aaaa1111-0000-0000-0000-000000000009"
mkdir -p "$SLUG_DIR5"
cat > "$SLUG_DIR5/$SID_H.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-H","sessionId":"$SID_H"}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:01.000Z","message":{"content":"hi"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:02.000Z","requestId":"reqH1","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:03.000Z","message":{"content":"Another Claude session sent a message:\n<cross-session-message from=\"peer\">ping</cross-session-message>"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:04.000Z","requestId":"reqH2","message":{"content":[{"type":"tool_use","name":"Skill","input":{}}],"usage":{"input_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"isMeta":true,"timestamp":"2026-05-01T00:00:05.000Z","message":{"content":[{"type":"text","text":"<skill-body-instructions>do things</skill-body-instructions>"}]}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:06.000Z","requestId":"reqH3","message":{"usage":{"input_tokens":7,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"attachment","sessionId":"$SID_H","timestamp":"2026-05-01T00:00:07.000Z","attachment":{"type":"queued_command","command":"echo hi"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:08.000Z","requestId":"reqH4","message":{"usage":{"input_tokens":9,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"entrypoint":"cli","timestamp":"2026-05-01T00:00:09.000Z","message":{"content":"<command-name>foo</command-name>"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:10.000Z","requestId":"reqH5","message":{"usage":{"input_tokens":11,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"isMeta":true,"timestamp":"2026-05-01T00:00:11.000Z","message":{"content":"<command-name>bar</command-name>"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:12.000Z","requestId":"reqH6","message":{"usage":{"input_tokens":13,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"user","sessionId":"$SID_H","isSidechain":false,"isMeta":true,"timestamp":"2026-05-01T00:00:13.000Z","message":{"content":"[Cross-session idle notice] \"peer-session\", which you asked to be notified about, is idle now -- it finished a turn at 2026-05-01T00:00:12Z"}}
{"type":"assistant","sessionId":"$SID_H","isSidechain":false,"timestamp":"2026-05-01T00:00:14.000Z","requestId":"reqH7","message":{"usage":{"input_tokens":15,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
EOF

trap 'rm -rf "$ROOT" "$ROOT2" "$ROOT3" "$ROOT4" "$ROOT5"' EXIT

OUT_H="$(bash "$SCRIPT" "$ROOT5")"
assert_contains "$OUT_H" "| Session-H | test-slug | n/a | 7 | 160 | 0 | 0 | 0 | 3/2/2 | 0 | 111/5/24 |" "session H: rendered cross-session text, queued_command attachment, skill-body exclusion, isMeta-gated command-body exclusion vs genuine operator slash command, idle-notice classification, first-resp-input"

ROOT6="$(mktemp -d "${TMPDIR:-/tmp}/test-bank-attribution-6.XXXXXX")" || exit 1
SLUG_DIR6="$ROOT6/test-slug"
SID_I="bbbb2222-0000-0000-0000-000000000010"
mkdir -p "$SLUG_DIR6"
cat > "$SLUG_DIR6/$SID_I.jsonl" <<EOF
{"type":"custom-title","customTitle":"Session-I","sessionId":"$SID_I"}
{"type":"assistant","sessionId":"$SID_I","isSidechain":false,"timestamp":"2026-06-01T10:00:00.000Z","requestId":"reqI1","message":{"usage":{"input_tokens":1,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"assistant","sessionId":"$SID_I","isSidechain":false,"timestamp":"2026-06-01T10:00:10.000Z","requestId":"reqI2","message":{"usage":{"input_tokens":2,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"assistant","sessionId":"$SID_I","isSidechain":false,"timestamp":"2026-06-01T10:00:20.000Z","requestId":"reqI3","message":{"usage":{"input_tokens":4,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"assistant","sessionId":"$SID_I","isSidechain":false,"timestamp":"2026-06-01T10:00:30.000Z","requestId":"reqI4","message":{"usage":{"input_tokens":8,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"assistant","sessionId":"$SID_I","isSidechain":false,"requestId":"reqI5","message":{"usage":{"input_tokens":64,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
EOF
mkdir -p "$SLUG_DIR6/$SID_I/subagents"
cat > "$SLUG_DIR6/$SID_I/subagents/agent-1.jsonl" <<EOF
{"type":"assistant","sessionId":"$SID_I","isSidechain":true,"timestamp":"2026-06-01T10:00:12.000Z","requestId":"reqIs1","message":{"usage":{"input_tokens":16,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
{"type":"assistant","sessionId":"$SID_I","isSidechain":true,"timestamp":"2026-06-01T10:00:25.000Z","requestId":"reqIs2","message":{"usage":{"input_tokens":32,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":0}}}
EOF

trap 'rm -rf "$ROOT" "$ROOT2" "$ROOT3" "$ROOT4" "$ROOT5" "$ROOT6"' EXIT

OUT_I="$(bash "$SCRIPT" "$ROOT6" --since 2026-06-01T10:00:05Z --until 2026-06-01T10:00:20Z 2>&1)" \
  || { echo "FAIL: --since/--until run exited non-zero" >&2; FAIL=1; }
assert_contains "$OUT_I" "| Session-I | test-slug | n/a | 1 | 2 | 0 | 0 | 0 | 1/0/0 | 1 |" "--until: the turn before --since, the turn AT --until and the turn after are not counted"
assert_contains "$OUT_I" "| Session-I (subagents) | test-slug | n/a | 1 | 16 | 0 | 0 | 0 | - | - |" "--until: a subagent turn after --until is not counted"
OUT_I2="$(bash "$SCRIPT" "$ROOT6" --until 2026-06-01T10:00:20Z 2>&1)" \
  || { echo "FAIL: --until run exited non-zero" >&2; FAIL=1; }
assert_contains "$OUT_I2" "| Session-I | test-slug | n/a | 2 | 3 | 0 | 0 | 0 | 2/0/0 | 1 |" "--until without --since counts everything before the bound"
if bash "$SCRIPT" "$ROOT6" --until yesterday >/dev/null 2>&1; then
  echo "FAIL: --until accepted a non-timestamp" >&2; FAIL=1
fi
if bash "$SCRIPT" "$ROOT6" --since 2026-06-01T10:00:20Z --until 2026-06-01T10:00:05Z >/dev/null 2>&1; then
  echo "FAIL: --until before --since was accepted" >&2; FAIL=1
fi

if [ "$FAIL" -eq 0 ]; then
  echo "OK: usage-attribution.sh fixture assertions passed"
else
  echo "FAIL: usage-attribution.sh fixture assertions failed" >&2
  exit 1
fi
