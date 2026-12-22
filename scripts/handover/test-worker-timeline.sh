#!/usr/bin/env bash
# scripts/handover/test-worker-timeline.sh
#
# Hermetic suite for scripts/handover/worker-timeline.sh. Builds FIXTURE copies of
# each source (worker meta.json, CR ledger JSONL, chain-ledger md) under a temp
# dir and points the script at them via its env overrides — the LIVE sources are
# never touched. Covers: happy path, missing-source degradation, non-UTF8 ledger
# line tolerated, plus since-ts filtering + arg/parse edge cases.
#
# Idiom follows scripts/cr/test-cr-scores.sh: set -uo pipefail, mktemp + trap,
# check/contains/not_contains helpers, ALL PASS / <n> FAILED footer. Prints FULL
# output and an explicit SUITE-EXIT=<rc> line (never tail/head).
#
# bash 3.2-safe (no mapfile/associative arrays). jq + node required.
# shellcheck disable=SC2015  # A && B || C intentional in check()/contains()
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"
LT="$HERE/worker-timeline.sh"

fails=0
check()        { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains()     { grepq "$2" -F "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
matches()      { grepq "$2" -E "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not match [$3]"; fails=$((fails+1)); }; }
not_contains() { grepq "$2" -F "$3" && { echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }
ordered()      { case "$2" in *"$3"*"$4"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$3] must precede [$4]"; fails=$((fails+1)) ;; esac; }

ROOT=$(node -e 'const os=require("os"),fs=require("fs"),p=require("path"); process.stdout.write(fs.mkdtempSync(p.join(os.tmpdir(),"legtl-")).replace(/\\/g,"/"))')
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/claudex-sessions/claudex-fix-1" "$ROOT/claudex-sessions/claudex-fix-2" \
         "$ROOT/claudex-sessions/claudex-fix-4" "$ROOT/claudex-sessions/claudex-fix-0" \
         "$ROOT/claudex-sessions/claudex-fix-3" \
         "$ROOT/state/tester/himmel/specs/plan"

set_mtime() {
  node -e 'const fs=require("fs"); const t=Date.parse(process.argv[2])/1000; fs.utimesSync(process.argv[1], t, t)' "$1" "$2"
}

cat > "$ROOT/claudex-sessions/claudex-fix-1/meta.json" <<'EOF'
{"status":"done","pid":111,"started_at":"2026-08-03T01:00:00Z","lane":"codex","task_name":"fix-1","exit_code":0,"timed_out":false}
EOF
set_mtime "$ROOT/claudex-sessions/claudex-fix-1/meta.json" "2026-08-03T01:05:00Z"

cat > "$ROOT/claudex-sessions/claudex-fix-2/meta.json" <<'EOF'
{"status":"running","pid":222,"started_at":"2026-08-03T01:10:00Z","lane":"codex","task_name":"fix-2","last_output_at":"2026-08-03T01:11:00Z"}
EOF

cat > "$ROOT/claudex-sessions/claudex-fix-0/meta.json" <<'EOF'
{"status":"done","pid":444,"started_at":"2026-08-02T23:00:00Z","lane":"codex","task_name":"fix-0-prewindow","exit_code":0,"timed_out":false}
EOF
set_mtime "$ROOT/claudex-sessions/claudex-fix-0/meta.json" "2026-08-02T23:02:00Z"

cat > "$ROOT/claudex-sessions/claudex-fix-3/meta.json" <<'EOF'
{"status":"done","pid":333,"started_at":"2026-08-03T02:00:00Z","lane":"codex","task_name":"claudex-fix-3","shared_branch":"claudex/fix-3","exit_code":0,"timed_out":false}
EOF
set_mtime "$ROOT/claudex-sessions/claudex-fix-3/meta.json" "2026-08-03T02:08:00Z"

cat > "$ROOT/claudex-sessions/claudex-fix-4/meta.json" <<'EOF'
{"status":"blocked","pid":555,"started_at":"2026-08-03T02:05:00Z","lane":"codex","task_name":"fix-4","exit_code":0}
EOF
set_mtime "$ROOT/claudex-sessions/claudex-fix-4/meta.json" "2026-08-03T02:06:00Z"

cat > "$ROOT/cr-critic-scores.jsonl" <<'EOF'
{"kind":"avail","ts":"2026-08-03T02:01:00Z","branch":"claudex/fix-3","head":"ABC1234","model":"codex","status":"ok"}
{"kind":"avail","ts":"2026-08-03T02:01:30Z","branch":"claudex/fix-3","head":"ABC1234","model":"glm","status":"ok"}
{"kind":"finding","ts":"2026-08-03T02:02:00Z","branch":"claudex/fix-3","head":"ABC1234","model":"codex","finding_id":"c1","severity":"imp","file":"f","line":1,"verdict":"agreed"}
{"kind":"finding","ts":"2026-08-03T02:02:30Z"
{"kind":"usage","ts":"2026-08-03T02:03:00Z","branch":"claudex/fix-3","head":"ABC1234","model":"glm"}
EOF

cat > "$ROOT/chain-ledger.md" <<'EOF'
# Chain ledger fixture
BASELINE abc123 2026-08-03T01:30:00Z init
NOTE this line has no timestamp and must be skipped
TIE_FIRST 2026-08-03T02:20:00Z stable-one
TIE_SECOND 2026-08-03T02:20:00Z stable-two
PHASE_START P1 2026-08-03T02:30:00Z running
EOF
node -e 'const fs=require("fs"); const b=Buffer.concat([Buffer.from("WEIRD "),Buffer.from([255]),Buffer.from(" tag 2026-08-03T01:45:00Z binary-tolerated\n")]); fs.appendFileSync(process.argv[1], b);' "$ROOT/chain-ledger.md"

cat > "$ROOT/state/tester/himmel/specs/plan/2026-07-28-chain-ledger.md" <<'EOF'
RESOLVED_ROOT 2026-08-03T01:35:00Z via-handover-root
EOF

ENVOFF=("WORKER_SESSION_TIMELINE_WORKER_GLM=$ROOT/glm-sessions" "WORKER_SESSION_TIMELINE_WORKER_CLAUDEX=$ROOT/claudex-sessions" "WORKER_SESSION_TIMELINE_CR_LEDGER=$ROOT/cr-critic-scores.jsonl" "WORKER_SESSION_TIMELINE_CHAIN_LEDGER=$ROOT/chain-ledger.md")

run_lt() { env "${ENVOFF[@]}" bash "$LT" "$@"; }

echo "--- 1. happy path ---"
out=$(run_lt 2026-08-03T00:00 2>&1); rc=$?
check "happy path exit 0" "$rc" "0"
contains "worker dispatch row"            "$out" "dispatch codex done"
contains "worker dispatch claudex(codex)" "$out" "dispatch codex done"
contains "worker land row"                "$out" "land done rc=0"
contains "blocked session gets a land row" "$out" "land blocked"
contains "gate avail row"                 "$out" "avail codex"
contains "gate finding row"               "$out" "finding codex imp"
contains "gate row after torn JSONL line"  "$out" "usage glm"
contains "reports torn CR ledger line"     "$out" "CR ledger malformed rows skipped: 1"
contains "ledger BASELINE event"          "$out" "BASELINE"
contains "ledger PHASE_START event"       "$out" "PHASE_START"
ordered "equal timestamp/source rows retain input order" "$out" "TIE_FIRST" "TIE_SECOND"
contains "summary total span"             "$out" "total span:"
contains "fix-1 dispatch->land = 5m00s"   "$out" "5m00s"
contains "fix-3 dispatch->land = 8m00s"   "$out" "8m00s"
contains "gate run per branch names fix-3" "$out" "claudex/fix-3"
matches "gate run for fix-3 = 2m00s"           "$out" 'claudex/fix-3.*run=2m00s'
matches "gate wait-to-first for fix-3 = 1m00s" "$out" 'claudex/fix-3.*wait-to-first=1m00s'
contains "wall-clock summary line"        "$out" "wall-clock:"
contains "waiting percentage"             "$out" "waiting"
contains "running worker flagged never-landed" "$out" "(never landed"
contains "non-UTF8 ledger line produced an event (01:45)" "$out" "08-03 01:45"
not_contains "pre-window worker filtered out" "$out" "fix-0"
not_contains "no-ts ledger line not emitted"  "$out" "must be skipped"

echo "--- retired GLM workers are ignored ---"
mkdir -p "$ROOT/glm-sessions/retired"
cat > "$ROOT/glm-sessions/retired/meta.json" <<'EOF'
{"status":"running","pid":777,"started_at":"2026-08-03T01:00:00Z","lane":"glm","task_name":"retired-glm-worker"}
EOF
out=$(run_lt 2026-08-03T00:00 2>&1); rc=$?
check "retired GLM root does not break the timeline" "$rc" "0"
not_contains "retired GLM sessions emit no dispatches" "$out" "dispatch glm"
not_contains "retired GLM worker absent from summaries" "$out" "retired-glm-worker"

echo "--- 1b. handover-root chain ledger resolution ---"
out=$(env HANDOVER_DIR="$ROOT/state" USER_SLUG=tester \
          WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/glm-sessions" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/claudex-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/cr-critic-scores.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "handover-root resolution exit 0" "$rc" "0"
contains "chain ledger resolved via handover_root" "$out" "RESOLVED_ROOT"

echo "--- 1c. unresolved handover root degradation ---"
out=$(env HANDOVER_DIR="$ROOT/no-state" USER_SLUG=tester \
          WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/glm-sessions" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/claudex-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/cr-critic-scores.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "unresolved handover root still exit 0" "$rc" "0"
contains "reports unresolved chain ledger" "$out" "chain ledger unresolved via handover_root"

echo "--- 1d. same-branch re-dispatch pairing ---"
mkdir -p "$ROOT/redispatch-sessions/session-one" "$ROOT/redispatch-sessions/session-two"
cat > "$ROOT/redispatch-sessions/session-one/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-03T03:00:00Z","lane":"codex","task_name":"round-one","shared_branch":"fix/shared","exit_code":0}
EOF
set_mtime "$ROOT/redispatch-sessions/session-one/meta.json" "2026-08-03T03:03:00Z"
cat > "$ROOT/redispatch-sessions/session-two/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-03T04:00:00Z","lane":"codex","task_name":"round-two","shared_branch":"fix/shared","exit_code":0}
EOF
set_mtime "$ROOT/redispatch-sessions/session-two/meta.json" "2026-08-03T04:07:00Z"
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/redispatch-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "same-branch re-dispatch exit 0" "$rc" "0"
matches "first session pairs with its own land" "$out" 'fix/shared \[session-one\] +3m00s'
matches "second session pairs with its own land" "$out" 'fix/shared \[session-two\] +7m00s'

echo "--- 1e. mktemp failure is fatal ---"
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/no-claudex" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
          TMPDIR="$ROOT/nonexistent-tmpdir" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
if [ "$rc" -ne 0 ]; then
  echo "ok - mktemp failure exits nonzero"
else
  echo "FAIL - mktemp failure exits nonzero: rc=$rc (expected nonzero)"; fails=$((fails+1))
fi
contains "mktemp failure error message" "$out" "mktemp failed"

echo "--- 2. missing-source degradation ---"
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/glm-sessions" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/claudex-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/does-not-exist.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/chain-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "missing source still exit 0" "$rc" "0"
contains "reports missing CR ledger"   "$out" "CR ledger missing:"
contains "worker source still works"   "$out" "dispatch codex done"
contains "ledger source still works"   "$out" "BASELINE"
not_contains "gate source absent"      "$out" "avail codex"

echo "--- 2b. all sources missing ---"
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/no-claudex" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "all-missing still exit 0" "$rc" "0"
not_contains "retired glm root is not a missing source" "$out" "worker(glm) dir missing"
contains "all-missing reports claudex dir" "$out" "worker(claudex) dir missing"
contains "all-missing reports CR ledger"  "$out" "CR ledger missing"
contains "all-missing reports chain ledger" "$out" "chain ledger missing"
contains "all-missing graceful empty msg" "$out" "no events in window"

echo "--- 3. non-UTF8 ledger line tolerated ---"
mkdir -p "$ROOT/utf8-glm/u1"
cat > "$ROOT/utf8-glm/u1/meta.json" <<'EOF'
{"status":"done","pid":9,"started_at":"2026-08-03T01:40:00Z","lane":"codex","task_name":"u1","exit_code":0,"timed_out":false}
EOF
set_mtime "$ROOT/utf8-glm/u1/meta.json" "2026-08-03T01:41:00Z"
printf '# utf8 ledger fixture\n' > "$ROOT/utf8-ledger.md"
node -e 'const fs=require("fs"); const b=Buffer.concat([Buffer.from("ONLY "),Buffer.from([255,254]),Buffer.from(" line 2026-08-03T01:50:00Z survives\n")]); fs.appendFileSync(process.argv[1], b);' "$ROOT/utf8-ledger.md"
out=$(env WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/utf8-glm" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/utf8-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "non-utf8 ledger exit 0" "$rc" "0"
contains "non-utf8 ledger event survives" "$out" "08-03 01:50"
contains "non-utf8 ledger row content emitted" "$out" "ONLY �� line"

echo "--- 4. edge cases ---"
out=$(bash "$LT" 2>&1); rc=$?
check "no-arg non-zero exit" "$rc" "1"
contains "no-arg prints usage" "$out" "Usage:"
out=$(run_lt "not-a-date" 2>&1); rc=$?
check "bad since-ts non-zero exit" "$rc" "1"
contains "bad since-ts error" "$out" "could not parse"
out=$(run_lt 2026-08-03 2>&1); rc=$?
check "date-only since-ts exit 0" "$rc" "0"
contains "date-only since-ts includes post-midnight event" "$out" "fix-1"
out_z=$(run_lt 2026-08-03T00:00Z 2>&1)
out_noz=$(run_lt 2026-08-03T00:00 2>&1)
if grepq "$out_z" -F "fix-1" && grepq "$out_noz" -F "fix-1"; then
  echo "ok - offset-less since-ts treated as UTC (fix-1 in both)"
else
  echo "FAIL - offset-less since-ts treated as UTC (fix-1 in both)"; fails=$((fails+1))
fi

echo "--- 5. pre-window dispatch pairing ---"
mkdir -p "$ROOT/prewin-sessions/handed-over" "$ROOT/prewin-sessions/fresh"
cat > "$ROOT/prewin-sessions/handed-over/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-02T23:00:00Z","lane":"codex","task_name":"handed","exit_code":0}
EOF
set_mtime "$ROOT/prewin-sessions/handed-over/meta.json" "2026-08-03T00:20:00Z"
cat > "$ROOT/prewin-sessions/fresh/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-03T01:00:00Z","lane":"codex","task_name":"fresh","exit_code":0}
EOF
set_mtime "$ROOT/prewin-sessions/fresh/meta.json" "2026-08-03T01:05:00Z"
out=$(env WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/prewin-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "pre-window pairing exit 0" "$rc" "0"
contains "handed-over appears in dispatch->land" "$out" "handed-over"
contains "handed-over full duration 1h20m" "$out" "1h20m"
contains "handed-over marked dispatched pre-window" "$out" "(dispatched pre-window)"
not_contains "pre-window dispatch row absent from table" "$out" "08-02 23:00"
contains "handed-over in-window land shown in table" "$out" "08-03 00:20"
contains "worker-active includes handed-over (25m00s)" "$out" "worker-active 25m00s"

echo "--- 6. lowercase-z normalization ---"
mkdir -p "$ROOT/lowz-sessions/lowz-1"
cat > "$ROOT/lowz-sessions/lowz-1/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-03T01:00:00z","lane":"codex","task_name":"lowz","exit_code":0}
EOF
set_mtime "$ROOT/lowz-sessions/lowz-1/meta.json" "2026-08-03T01:05:00Z"
out=$(env WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/lowz-sessions" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "lowercase-z exit 0" "$rc" "0"
contains "lowercase-z dispatch row shown (not dropped)" "$out" "08-03 01:00:00"
matches "lowercase-z worker pairs lowz [lowz-1] land 5m00s" "$out" 'lowz \[lowz-1\] +5m00s \(land'

echo "--- 7. fractional-second offset honored ---"
printf '# fractional-second offset fixture\n' > "$ROOT/frac-ledger.md"
printf 'FRAC_OFFSET 2026-08-03T13:40:00.5+02:00 honors-offset\n' >> "$ROOT/frac-ledger.md"
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/no-claudex" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/no-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/frac-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "fractional-offset exit 0" "$rc" "0"
contains "fractional-offset event shown (prefix survives)" "$out" "FRAC_OFFSET"
contains "offset honored -> 11:40 UTC" "$out" "08-03 11:40:00"
not_contains "offset stripped misread as 13:40 UTC" "$out" "08-03 13:40:00"

echo "--- 8. gate branch containing '@' shown intact ---"
cat > "$ROOT/at-cr.jsonl" <<'EOF'
{"kind":"avail","ts":"2026-08-03T02:01:00Z","branch":"feat/x@y","head":"ABC1234","model":"codex","status":"ok"}
{"kind":"finding","ts":"2026-08-03T02:02:00Z","branch":"feat/x@y","head":"ABC1234","model":"codex","finding_id":"c1","severity":"imp","file":"f","line":1,"verdict":"agreed"}
EOF
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/no-claudex" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/at-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "'@'-branch exit 0" "$rc" "0"
contains "gate avail row for '@'-branch" "$out" "avail codex"
matches "'@'-branch shown intact in gate run" "$out" 'feat/x@y.*run='

mkdir -p "$ROOT/at-claudex/at-1"
cat > "$ROOT/at-claudex/at-1/meta.json" <<'EOF'
{"status":"done","started_at":"2026-08-03T02:00:00Z","lane":"codex","task_name":"at-1","shared_branch":"feat/x@y","exit_code":0}
EOF
out=$(env WORKER_SESSION_TIMELINE_WORKER_GLM="$ROOT/no-glm" \
          WORKER_SESSION_TIMELINE_WORKER_CLAUDEX="$ROOT/at-claudex" \
          WORKER_SESSION_TIMELINE_CR_LEDGER="$ROOT/at-cr.jsonl" \
          WORKER_SESSION_TIMELINE_CHAIN_LEDGER="$ROOT/no-ledger.md" \
      bash "$LT" 2026-08-03T00:00 2>&1); rc=$?
check "'@'-branch worker exit 0" "$rc" "0"
matches "'@'-branch worker wait-to-first = 1m00s" "$out" 'feat/x@y.*wait-to-first=1m00s'
not_contains "'@'-branch worker wait-to-first not n/a" "$out" "wait-to-first=n/a"

REPO_ROOT="$(cd "$HERE/../.." && pwd)"
own="$ROOT/own-checkout"
mkdir -p "$own/scripts"
cp -r "$REPO_ROOT/scripts/lib" "$own/scripts/lib"
cp -r "$REPO_ROOT/scripts/handover" "$own/scripts/handover"
mkdir -p "$own/state-fixture/ownslug"
printf 'HANDOVER_DIR=%s\nUSER_SLUG=ownslug\n' "$own/state-fixture" > "$own/.env"
foreign="$ROOT/foreign-repo"
mkdir -p "$foreign/nested"
( cd "$foreign" && git init -q )
out=$(cd "$foreign/nested" && env -u HANDOVER_DIR -u USER_SLUG HIMMEL_CONFIG_DIR="$ROOT/no-config" bash "$own/scripts/handover/worker-timeline.sh" 2026-08-03T00:00 2>&1); rc=$?
check "own-checkout .env resolves rc=0" "$rc" "0"
contains "own-checkout's HANDOVER_DIR used, not the foreign CWD repo" "$out" "$own/state-fixture/ownslug"

echo "--- 9. run_lt env overrides survive spaced fixture paths ---"
sp="$ROOT/sp ace"
mkdir -p "$sp"
cp -rp "$ROOT/glm-sessions" "$ROOT/claudex-sessions" "$ROOT/cr-critic-scores.jsonl" "$ROOT/chain-ledger.md" "$sp/"
out=$(ENVOFF=("WORKER_SESSION_TIMELINE_WORKER_GLM=$sp/glm-sessions" "WORKER_SESSION_TIMELINE_WORKER_CLAUDEX=$sp/claudex-sessions" "WORKER_SESSION_TIMELINE_CR_LEDGER=$sp/cr-critic-scores.jsonl" "WORKER_SESSION_TIMELINE_CHAIN_LEDGER=$sp/chain-ledger.md")
      run_lt 2026-08-03T00:00 2>&1); rc=$?
check "spaced-path run_lt exit 0" "$rc" "0"
contains "spaced-path worker land row" "$out" "land done rc=0"
contains "spaced-path gate avail row"  "$out" "avail codex"
contains "spaced-path ledger event"    "$out" "BASELINE"

echo "--- ruled plain-English role name from the UI glossary ---"
out=$(run_lt 2026-08-03T00:00 2>&1); rc=$?
check "glossary-named run exit 0" "$rc" "0"
contains "title uses the ruled name" "$out" "=== Assigned agent timeline (since"
contains "column header uses the ruled name" "$out" "ASSIGNED AGENT/BRANCH"
contains "summary heading uses the ruled name" "$out" "assigned agent dispatch→land:"
not_contains "internal role word is gone from the title" "$out" "=== Worker timeline"

printf '%s' '{"steps":[],"words":[{"internal":"worker, worker","ui":"assigned agent"}]}' > "$ROOT/bad-glossary.json"
out=$(UI_NAMES_FILE="$ROOT/bad-glossary.json" run_lt 2026-08-03T00:00 2>&1); rc=$?
check "malformed glossary fails closed (exit 2)" "$rc" "2"
contains "malformed glossary says why" "$out" "UI glossary is unreadable or malformed"
not_contains "malformed glossary prints no table" "$out" "timeline (since"

rc=0
if [ "$fails" -eq 0 ]; then
  echo "ALL PASS"
else
  echo "$fails FAILED"
  rc=1
fi
echo "SUITE-EXIT=$rc"
exit "$rc"
