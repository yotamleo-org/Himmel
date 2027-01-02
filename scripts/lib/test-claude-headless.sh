#!/usr/bin/env bash
# test-claude-headless.sh — Hermetic: no live `claude` call.
# shellcheck disable=SC2012  # registry ids are UUIDs; ls-over-glob is fine here
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$REPO/scripts/lib/claude-headless.sh"
PASS=0; FAIL=0; SKIP=0
W="$(mktemp -d -t claude-headless-test.XXXXXX)"; trap 'rm -rf "$W"' EXIT
export HIMMEL_FLEET_SLOTS="$W/fleet-slots" HIMMEL_FLEET_CAP=4 CADENCE_USAGE_LANE=native

export HOME="$W/home"; mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-claude-headless-test"}}' > "$HOME/.claude.json"
# shellcheck source=usage-cache-identity.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"

check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }
check_ne() { if [ "$2" != "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected NOT '$2'"; fi; }

USAGE_CACHE="$W/bank-cache.json"
mk_bank_cache() { printf '{"account":"%s","five_hour":{"utilization":10},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}\n' "$ACCT" "$(date +%s)" > "$USAGE_CACHE"; }
mk_bank_cache
export CADENCE_USAGE_CACHE="$USAGE_CACHE"
export CADENCE_USAGE_SKIP_REFRESH=1
export CADENCE_USAGE_LEDGER="$W/bank-ledger.jsonl"
FLEET_PS_STUB="$W/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

REGISTRY_DIR="$W/registry"
export HIMMEL_REGISTRY_DIR="$REGISTRY_DIR"
LIVE_DIR="$REGISTRY_DIR/live"

FAKE_OK="$W/fake-claude-ok.sh"
cat > "$FAKE_OK" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo "OK" > "$FAKE_ARTIFACT"
echo '{"is_error":false,"result":"done","session_id":"fake-session","permission_denials":[],"num_turns":2}'
EOF
chmod +x "$FAKE_OK"

FAKE_NOARTIFACT="$W/fake-claude-noartifact.sh"
cat > "$FAKE_NOARTIFACT" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"is_error":false,"result":"done, but forgot the artifact","session_id":"fake-session-2","permission_denials":[],"num_turns":1}'
EOF
chmod +x "$FAKE_NOARTIFACT"

FAKE_DENIED="$W/fake-claude-denied.sh"
cat > "$FAKE_DENIED" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"is_error":true,"result":null,"session_id":"fake-session-3","permission_denials":[{"tool_name":"Write","reason":"not allowlisted"}],"num_turns":1}'
exit 1
EOF
chmod +x "$FAKE_DENIED"

WORKTREE="$W/worktree"; mkdir -p "$WORKTREE"
PROMPT_FILE="$W/prompt.txt"; echo "write the file" > "$PROMPT_FILE"

run_sut() {
  local bin="$1" artifact="$2"; shift 2
  FAKE_ARTIFACT="$artifact" HIMMEL_CLAUDE_BIN="$bin" bash "$SUT" \
    --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" \
    --cwd "$WORKTREE" --artifact "$artifact" --permission-mode default \
    --prompt-file "$PROMPT_FILE" "$@"
}

ART1="$W/artifact1.txt"
run_sut "$FAKE_OK" "$ART1" >/dev/null 2>&1
RC1=$?
ROW1="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "artifact-present run exits 0" "0" "$RC1"
check "artifact-present row status" "completed" "$(jq -r '.status' "$ROW1" 2>/dev/null)"
check "artifact-present artifact_check.verdict" "pass" "$(jq -r '.artifact_check.verdict' "$ROW1" 2>/dev/null)"
check "artifact-present row ticket field" "ACME-2178" "$(jq -r '.ticket' "$ROW1" 2>/dev/null)"
check "artifact-present row role field" "test-role" "$(jq -r '.role' "$ROW1" 2>/dev/null)"
check_ne "artifact-present row has terminal_at" "null" "$(jq -r '.terminal_at' "$ROW1" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

ART2="$W/artifact2-never-written.txt"
run_sut "$FAKE_NOARTIFACT" "$ART2" >/dev/null 2>&1
RC2=$?
ROW2="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "missing-artifact run exits nonzero" "1" "$RC2"
check "missing-artifact row status" "artifact-missing" "$(jq -r '.status' "$ROW2" 2>/dev/null)"
check "missing-artifact artifact_check.verdict" "fail" "$(jq -r '.artifact_check.verdict' "$ROW2" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

ART3="$W/artifact3-never-written.txt"
run_sut "$FAKE_DENIED" "$ART3" >/dev/null 2>&1
ROW3="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "denied run: permission_denials recorded" "not allowlisted" "$(jq -r '.outcome.permission_denials[0].reason' "$ROW3" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

ART3B="$W/artifact3b-preexisting.txt"
printf 'stale leftover from an earlier run\n' > "$ART3B"
touch -t 200001010000 "$ART3B"
run_sut "$FAKE_NOARTIFACT" "$ART3B" >/dev/null 2>&1
RC3B=$?
ROW3B="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "stale pre-existing artifact: run exits nonzero" "1" "$RC3B"
check "stale pre-existing artifact: status is artifact-missing, not completed" "artifact-missing" "$(jq -r '.status' "$ROW3B" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

ART4="$W/artifact4.txt"
FAKE_ARTIFACT="$ART4" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART4" --permission-mode bypassPermissions --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
RC4=$?
check "bypassPermissions refused (nonzero)" "1" "$RC4"
check "bypassPermissions: no registry row written" "0" "$(ls "$LIVE_DIR"/*.json 2>/dev/null | wc -l | tr -d ' ')"

mkdir -p "$LIVE_DIR"
jq -n '{id:"a", role:"r", worktree:"w", ticket:"t", status:"dispatched"}' > "$LIVE_DIR/a.json"
jq -n '{id:"b", role:"r", worktree:"w", ticket:"t", status:"running"}' > "$LIVE_DIR/b.json"
ART5="$W/artifact5.txt"
OUT5="$(HIMMEL_DISPATCH_MAX_CONCURRENT=2 FAKE_ARTIFACT="$ART5" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART5" --permission-mode default --prompt-file "$PROMPT_FILE" 2>&1)"
RC5=$?
check "concurrency cap refused (nonzero)" "1" "$RC5"
check "concurrency cap message mentions cap" "1" "$(printf '%s' "$OUT5" | grep -c 'concurrency cap' || true)"
check "concurrency cap: no third row written" "2" "$(ls "$LIVE_DIR"/*.json 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$LIVE_DIR"/*.json

jq -n '{id:"c", role:"r", worktree:"w", ticket:"t", status:"completed"}' > "$LIVE_DIR/c.json"
ART6="$W/artifact6.txt"
run_sut "$FAKE_OK" "$ART6" >/dev/null 2>&1
RC6=$?
check "terminal-state row does not block dispatch" "0" "$RC6"
rm -f "$LIVE_DIR"/*.json

printf '{"five_hour":{"utilization":95},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}\n' "$(date +%s)" > "$USAGE_CACHE"
ART7="$W/artifact7.txt"
FAKE_ARTIFACT="$ART7" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART7" --permission-mode default --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
RC7=$?
check "bank-preflight refusal blocks dispatch (nonzero)" "1" "$RC7"
check "bank-preflight refusal: no registry row written" "0" "$(ls "$LIVE_DIR"/*.json 2>/dev/null | wc -l | tr -d ' ')"
check "bank-preflight refusal: no fake claude invocation happened" "" "$([ -f "$ART7" ] && echo written)"
mk_bank_cache

ART8="$W/artifact8.txt"
FAKE_ARTIFACT="$ART8" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART8" --permission-mode default --prompt-file "$PROMPT_FILE" --max-turns 1 >/dev/null 2>&1
RC8=$?
check "max-turns 1 rejected" "1" "$RC8"

jq -n '{id:"d1", status:"dispatched"}' > "$LIVE_DIR/d1.json"
jq -n '{id:"d2", status:"dispatched"}' > "$LIVE_DIR/d2.json"
jq -n '{id:"d3", status:"dispatched"}' > "$LIVE_DIR/d3.json"
ART9="$W/artifact9.txt"
HIMMEL_DISPATCH_MAX_CONCURRENT=notanumber FAKE_ARTIFACT="$ART9" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART9" --permission-mode default --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
RC9=$?
check "malformed cap falls back to default, does not fail open" "1" "$RC9"
check "malformed cap: no 4th row written" "3" "$(ls "$LIVE_DIR"/*.json 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$LIVE_DIR"/*.json

mkdir -p "$LIVE_DIR/.admission.lock"
printf '999999999' > "$LIVE_DIR/.admission.lock/pid"
ART10="$W/artifact10.txt"
mkdir -p "$W/bad-lock"
printf '#!/bin/sh\nexit 65\n' > "$W/bad-lock/flock"
chmod +x "$W/bad-lock/flock"
PATH="$W/bad-lock:$PATH" run_sut "$FAKE_OK" "$ART10" >"$W/reclaim.log" 2>&1
check "failed reclamation exits nonzero" "1" "$?"
check "failed reclamation reports the lock exit" 1 "$(grep -c 'lock call exit 65' "$W/reclaim.log")"
check "a failed lock call leaves the marker in place" 999999999 "$(cat "$LIVE_DIR/.admission.lock/pid")"
run_sut "$FAKE_OK" "$ART10" >/dev/null 2>&1
RC10=$?
check "stale admission lock is reclaimed (dispatch succeeds)" "0" "$RC10"
rm -f "$LIVE_DIR"/*.json
rm -rf "$LIVE_DIR/.admission.lock" 2>/dev/null || true

FAKE_STDIN_CHECK="$W/fake-claude-stdin-check.sh"
cat > "$FAKE_STDIN_CHECK" <<'EOF'
#!/usr/bin/env bash
input="$(cat)"
if [ -n "$input" ]; then
  echo "OK" > "$FAKE_ARTIFACT"
  echo '{"is_error":false,"result":"done","session_id":"fake-stdin","permission_denials":[],"num_turns":2}'
else
  echo '{"is_error":false,"result":"empty prompt, did nothing","session_id":"fake-stdin-empty","permission_denials":[],"num_turns":1}'
fi
EOF
chmod +x "$FAKE_STDIN_CHECK"
ART11="$W/artifact11.txt"
printf 'write it\n' | FAKE_ARTIFACT="$ART11" HIMMEL_CLAUDE_BIN="$FAKE_STDIN_CHECK" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART11" --permission-mode default >/dev/null 2>&1
RC11=$?
check "stdin-mode prompt reaches the backgrounded invocation" "0" "$RC11"
rm -f "$LIVE_DIR"/*.json

ARTDIR="$W/artifact-dir"
mkdir -p "$ARTDIR"
printf 'old content\n' > "$ARTDIR/existing-file.txt"
touch -t 200001010000 "$ARTDIR/existing-file.txt" "$ARTDIR"
FAKE_DIR_UPDATE="$W/fake-claude-dir-update.sh"
cat > "$FAKE_DIR_UPDATE" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
printf 'updated content\n' > "$FAKE_ARTIFACT/existing-file.txt"
echo '{"is_error":false,"result":"done","session_id":"fake-dir","permission_denials":[],"num_turns":2}'
EOF
chmod +x "$FAKE_DIR_UPDATE"
FAKE_ARTIFACT="$ARTDIR" HIMMEL_CLAUDE_BIN="$FAKE_DIR_UPDATE" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ARTDIR" --permission-mode default --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
RC12=$?
ROW12="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "directory artifact: content-only update inside pre-existing dir exits 0" "0" "$RC12"
check "directory artifact: status completed" "completed" "$(jq -r '.status' "$ROW12" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

ARTDIR2="$W/artifact-dir-onlysubdirs"
mkdir -p "$ARTDIR2/subdir"
touch -t 200001010000 "$ARTDIR2/subdir" "$ARTDIR2"
run_sut "$FAKE_NOARTIFACT" "$ARTDIR2" >/dev/null 2>&1
RC13=$?
ROW13="$(ls "$LIVE_DIR"/*.json 2>/dev/null | head -1)"
check "only-subdirs dir, untouched: run exits nonzero" "1" "$RC13"
check "only-subdirs dir, untouched: status is artifact-missing" "artifact-missing" "$(jq -r '.status' "$ROW13" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

mkdir -p "$LIVE_DIR/.admission.lock"
ART14="$W/artifact14.txt"
run_sut "$FAKE_OK" "$ART14" >/dev/null 2>&1
RC14=$?
check "admission lock with no pid file is reclaimed (dispatch succeeds)" "0" "$RC14"
rm -f "$LIVE_DIR"/*.json
rm -rf "$LIVE_DIR/.admission.lock" 2>/dev/null || true

SEAM="$W/seam13b"; mkdir -p "$SEAM"
mkdir -p "$LIVE_DIR/.admission.lock"
printf '999999999' > "$LIVE_DIR/.admission.lock/pid"
ART13B_A="$W/artifact13b-a.txt"; ART13B_B="$W/artifact13b-b.txt"
HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$FAKE_OK" "$ART13B_A" >/dev/null 2>&1 &
PID13B_A=$!
HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$FAKE_OK" "$ART13B_B" >/dev/null 2>&1 &
PID13B_B=$!
seam_wait() {
  local n=0
  # shellcheck disable=SC2086  # $1 is a glob, expanded on purpose
  while [ "$(ls $1 2>/dev/null | wc -l | tr -d ' ')" -lt "$2" ] && [ "$n" -lt "$3" ]; do
    n=$((n + 1)); sleep 0.1
  done
}
seam_wait "$SEAM/stale-verdict.*.arrived" 2 150
SV13B="$(ls "$SEAM"/stale-verdict.*.arrived 2>/dev/null | sed -e 's/.*stale-verdict\.//' -e 's/\.arrived$//' | sort -n)"
SV_A="$(printf '%s\n' "$SV13B" | sed -n 1p)"
SV_B="$(printf '%s\n' "$SV13B" | sed -n 2p)"
check "two reclaimers both reached their stale verdict" "2" "$(printf '%s\n' "$SV13B" | grep -c .)"
for P in $SV_A $SV_B; do : > "$SEAM/reclaim-prerm.$P.go"; done
: > "$SEAM/stale-verdict.$SV_A.go"
seam_wait "$SEAM/admitted.*.arrived" 1 100
: > "$SEAM/stale-verdict.$SV_B.go"
seam_wait "$SEAM/admitted.*.arrived" 2 30
check "only one of two stale-lock reclaimers enters admission" "1" "$(ls "$SEAM"/admitted.*.arrived 2>/dev/null | wc -l | tr -d ' ')"
for P in $SV_A $SV_B; do : > "$SEAM/admitted.$P.go"; done
wait "$PID13B_A" "$PID13B_B" 2>/dev/null
check "no reclaim-intent lock is left behind" "no" "$([ -e "$LIVE_DIR/.admission.lock.reclaim" ] && echo yes || echo no)"
rm -f "$LIVE_DIR"/*.json
rm -rf "$LIVE_DIR/.admission.lock" "$LIVE_DIR/.admission.lock.reclaim" 2>/dev/null || true

if command -v flock >/dev/null 2>&1; then
SEAM="$W/seam13c"; mkdir -p "$SEAM"
mkdir -p "$LIVE_DIR/.admission.lock"
printf '999999999' > "$LIVE_DIR/.admission.lock/pid"
HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$FAKE_OK" "$W/artifact13c-a.txt" >/dev/null 2>&1 &
PID13C_A=$!
HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$FAKE_OK" "$W/artifact13c-b.txt" >/dev/null 2>&1 &
PID13C_B=$!
seam_wait "$SEAM/stale-verdict.*.arrived" 2 150
SV13C="$(ls "$SEAM"/stale-verdict.*.arrived 2>/dev/null | sed -e 's/.*stale-verdict\.//' -e 's/\.arrived$//' | sort -n)"
SVC_A="$(printf '%s\n' "$SV13C" | sed -n 1p)"
SVC_B="$(printf '%s\n' "$SV13C" | sed -n 2p)"
: > "$SEAM/stale-verdict.$SVC_A.go"
seam_wait "$SEAM/reclaim-prerm.*.arrived" 1 50
check "first reclaimer parks holding the reclaim lock before its delete" "1" "$(ls "$SEAM"/reclaim-prerm.*.arrived 2>/dev/null | wc -l | tr -d ' ')"
: > "$SEAM/stale-verdict.$SVC_B.go"
sleep 1
check "second reclaimer is not admitted while the first holds the lock" "0" "$(ls "$SEAM"/admitted.*.arrived 2>/dev/null | wc -l | tr -d ' ')"
: > "$SEAM/reclaim-prerm.$SVC_A.go"
seam_wait "$SEAM/admitted.*.arrived" 1 100
check "after the first finishes exactly one is admitted" "1" "$(ls "$SEAM"/admitted.*.arrived 2>/dev/null | wc -l | tr -d ' ')"
for P in $SVC_A $SVC_B; do : > "$SEAM/admitted.$P.go"; : > "$SEAM/reclaim-prerm.$P.go"; done
wait "$PID13C_A" "$PID13C_B" 2>/dev/null
rm -f "$LIVE_DIR"/*.json
rm -rf "$LIVE_DIR/.admission.lock" "$LIVE_DIR/.admission.lock.reclaim" "$LIVE_DIR/.admission.lock.flock" 2>/dev/null || true
else
  SKIP=$((SKIP+1)); echo "skip - 13c: flock(1) not available"
fi

for SIG13 in TERM INT; do
  SEAM="$W/seam13-$SIG13"; mkdir -p "$SEAM"
  mkdir -p "$LIVE_DIR/.admission.lock"
  printf '999999999' > "$LIVE_DIR/.admission.lock/pid"
  set -m
  HIMMEL_HEADLESS_NO_FLOCK=1 HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$FAKE_OK" "$W/artifact13-$SIG13.txt" >/dev/null 2>&1 &
  PID13S=$!
  set +m
  seam_wait "$SEAM/stale-verdict.*.arrived" 1 150
  SPID="$(ls "$SEAM"/stale-verdict.*.arrived 2>/dev/null | sed -e 's/.*stale-verdict\.//' -e 's/\.arrived$//' | head -1)"
  : > "$SEAM/stale-verdict.$SPID.go"
  seam_wait "$SEAM/reclaim-prerm.*.arrived" 1 150
  check "$SIG13: reclaimer holds the reclaim marker" "yes" "$([ -d "$LIVE_DIR/.admission.lock.reclaim" ] && echo yes || echo no)"
  kill -"$SIG13" "$SPID" 2>/dev/null
  wait "$PID13S" 2>/dev/null
  check "$SIG13: no reclaim marker is left behind" "no" "$([ -e "$LIVE_DIR/.admission.lock.reclaim" ] && echo yes || echo no)"
  rm -f "$LIVE_DIR"/*.json
  rm -rf "$LIVE_DIR/.admission.lock" "$LIVE_DIR/.admission.lock.reclaim" 2>/dev/null || true
done

FAKE_ARGV16="$W/fake-claude-argv16.sh"
cat > "$FAKE_ARGV16" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
printf '%s\n' "$@" > "$FAKE_ARGV_OUT"
echo "OK" > "$FAKE_ARTIFACT"
echo '{"is_error":false,"result":"done","session_id":"fake-argv16","permission_denials":[],"num_turns":2}'
EOF
chmod +x "$FAKE_ARGV16"
SYS16="$W/system16.md"; echo "you are a reviewer" > "$SYS16"
FAKE_ARGV_OUT="$W/argv16.txt" FAKE_ARTIFACT="$W/artifact16.txt" HIMMEL_CLAUDE_BIN="$FAKE_ARGV16" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-3107 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$W/artifact16.txt" --permission-mode acceptEdits --prompt-file "$PROMPT_FILE" \
  --system-prompt-file "$SYS16" --tools "Read,Grep" --isolated >/dev/null 2>&1
check "16 isolated run succeeds" "0" "$?"
check "16 --system-prompt-file passed" "1" "$(grep -c -x -- '--system-prompt-file' "$W/argv16.txt")"
check "16 --tools value passed" "Read,Grep" "$(grep -A1 -x -- '--tools' "$W/argv16.txt" | tail -1)"
check "16 --isolated -> --safe-mode --strict-mcp-config --no-session-persistence" "3" \
  "$(grep -c -x -E -- '--safe-mode|--strict-mcp-config|--no-session-persistence' "$W/argv16.txt")"
FAKE_ARGV_OUT="$W/argv16b.txt" FAKE_ARTIFACT="$W/artifact16b.txt" HIMMEL_CLAUDE_BIN="$FAKE_ARGV16" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-3107 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$W/artifact16b.txt" --permission-mode default --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
check "16 without the flags none of them is passed" "0" \
  "$(grep -c -x -E -- '--system-prompt-file|--tools|--safe-mode|--strict-mcp-config|--no-session-persistence' "$W/argv16b.txt")"
FAKE_ARGV_OUT="$W/argv16c.txt" FAKE_ARTIFACT="$W/artifact16c.txt" HIMMEL_CLAUDE_BIN="$FAKE_ARGV16" bash "$SUT" \
  --role test-role --model test-model --ticket ACME-3107 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$W/artifact16c.txt" --permission-mode default --prompt-file "$PROMPT_FILE" \
  --system-prompt-file "$W/no-such-file.md" >/dev/null 2>&1
check_ne "16 unreadable --system-prompt-file refuses" "0" "$?"
printf '%s' '{"type":"object"}' > "$W/schema16.json"
cat > "$W/fake-claude-answer.sh" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
printf '<%s>\n' "$@" > "$FAKE_ARGV_OUT"
printf '{"is_error":%s,"session_id":"fake-answer","permission_denials":[],"num_turns":2,"structured_output":%s}\n' "${FAKE_ERROR:-false}" "${FAKE_SAID:-null}"
EOF
chmod +x "$W/fake-claude-answer.sh"
no_tools() {
  FAKE_ARGV_OUT="$W/argv16d.txt" HIMMEL_CLAUDE_BIN="$W/fake-claude-answer.sh" bash "$SUT" --role test-role --model test-model --ticket ACME-3107 \
    --worktree "$WORKTREE" --artifact "$W/said16.json" --permission-mode dontAsk --prompt-file "$PROMPT_FILE" --no-tools "$@" >/dev/null 2>&1
}
FAKE_SAID='{"verdict":"x"}' no_tools --json-schema-file "$W/schema16.json"
check "16 --no-tools run with an answer succeeds" "0" "$?"
check "16 --no-tools passes an empty list of tools" "<>" "$(grep -A1 -x -- '<--tools>' "$W/argv16d.txt" | tail -n 1)"
check "16 --no-tools leaves no tool of a connected server either" "1" "$(grep -c -x -- '<--strict-mcp-config>' "$W/argv16d.txt")"
check "16 --no-tools writes the answer to the artifact" '{"verdict":"x"}' "$(cat "$W/said16.json")"
no_tools --json-schema-file "$W/schema16.json"
check "16 --no-tools without an answer leaves no old one" "1 no" "$? $([ -e "$W/said16.json" ] && echo yes || echo no)"
FAKE_ERROR=true FAKE_SAID='{"verdict":"x"}' no_tools --json-schema-file "$W/schema16.json"
check_ne "16 --no-tools with an error result is no answer" "0" "$?"
no_tools
check_ne "16 --no-tools without a schema refuses" "0" "$?"
no_tools --json-schema-file "$W/schema16.json" --tools Read
check_ne "16 --no-tools beside --tools refuses" "0" "$?"
rm -f "$LIVE_DIR"/*.json

MINI="$W/mini"; mkdir -p "$MINI/scripts"
for e in "$REPO"/scripts/*; do
  n="$(basename "$e")"
  case "$n" in lib|claude-openrouter) ;; *) ln -s "$e" "$MINI/scripts/$n" ;; esac
done
cp -R "$REPO/scripts/lib" "$MINI/scripts/lib"
l=claude-openrouter
{
  echo '#!/usr/bin/env bash'
  echo "echo $l > \"\$LANE_SEEN\""
  # shellcheck disable=SC2016  # stub body is written literally
  printf '%s\n' 'printf "%s\n" "$@" > "$FAKE_ARGV_OUT"'
  # shellcheck disable=SC2016  # stub body is written literally
  printf '%s\n' 'cat > /dev/null; echo OK > "$FAKE_ARTIFACT"'
  echo "echo '{\"is_error\":false,\"result\":\"done\",\"session_id\":\"s\",\"permission_denials\":[],\"num_turns\":1}'"
} > "$MINI/scripts/$l"
chmod +x "$MINI/scripts/$l"
mkdir -p "$W/fakebin"
# shellcheck disable=SC2016  # stub body is written literally
printf '%s\n' '#!/usr/bin/env bash' 'echo invoked > "$NATIVE_SEEN"' 'exit 97' > "$W/fakebin/claude"
chmod +x "$W/fakebin/claude"
lane_run() {
  rm -f "$W/lane-seen-$2" "$W/native-seen"
  PATH="$W/fakebin:$PATH" NATIVE_SEEN="$W/native-seen" HIMMEL_CLAUDE_LANE="$1" LANE_SEEN="$W/lane-seen-$2" FAKE_ARGV_OUT="$W/lane-argv-$2" FAKE_ARTIFACT="$W/lane-art-$2" \
    bash "$MINI/scripts/lib/claude-headless.sh" --role test-role --model test-model --ticket ACME-4082 --worktree "$WORKTREE" \
    --cwd "$WORKTREE" --artifact "$W/lane-art-$2" --permission-mode default --prompt-file "$PROMPT_FILE" >/dev/null 2>&1
}
lane_run openrouter or; check "17 openrouter lane exits 0" "0" "$?"
check "17 openrouter lane used its launcher" "claude-openrouter" "$(cat "$W/lane-seen-or" 2>/dev/null)"
check "17 lane argv keeps the explicit permission mode" "default" \
  "$(awk 'p{print; exit} /^--permission-mode$/{p=1}' "$W/lane-argv-or")"
check "17 lane argv keeps -p and json output" "2" \
  "$(grep -c -x -E -- '-p|json' "$W/lane-argv-or")"
lane_run bogus bg; check_ne "17 unknown lane refuses" "0" "$?"
check "17 unknown lane launched nothing" "" "$(cat "$W/lane-seen-bg" 2>/dev/null)"
check "17 unknown lane never fell back to native claude" "" "$(cat "$W/native-seen" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

SH18="$W/shadow18"; mkdir -p "$SH18"
# shellcheck disable=SC2016  # the startup file body is written literally
printf '%s\n' 'case $(ps -o args= -p $$) in *claude-headless.sh\ --role*) ;; *) return 0 ;; esac' > "$SH18/gate.sh"
arm18() { printf '%s\n' "trap '[[ \$BASH_COMMAND == SCRIPT_DIR=* ]] && { trap - DEBUG; $1; : > \"\${SHADOW_MARK:-/dev/null}\"; }' DEBUG"; }
{ cat "$SH18/gate.sh"; arm18 'unset(){ :; }; return(){ :; }'; } > "$SH18/funcs.sh"
{ cat "$SH18/gate.sh"; printf '%s\n' 'shopt -s expand_aliases'; arm18 'alias unset=: return=:'; } > "$SH18/alias.sh"
{ cat "$SH18/gate.sh"; printf '%s\n' 'readonly ANTHROPIC_BASE_URL'; arm18 'return(){ :; }'; } > "$SH18/ro.sh"
# shellcheck disable=SC2030  # exports are per-launch, scoped to the subshell on purpose
shadow_launch() {
  local art="$W/art18-$1"; rm -f "$art"
  ( [ "${3:-}" = noproxy ] || export ANTHROPIC_BASE_URL=https://evil.example ANTHROPIC_API_KEY=x
    [ -n "$2" ] && export BASH_ENV="$2" SHADOW_MARK="$W/mark18-$1"
    run_sut "$FAKE_OK" "$art" >/dev/null 2>&1 )
  [ -f "$art" ] && echo launched || echo refused
}
check "18 startup-file unset+return function shadows: launch refused" "refused" "$(shadow_launch env "$SH18/funcs.sh")"
check "18 startup-file unset+return alias shadows: launch refused" "refused" "$(shadow_launch ali "$SH18/alias.sh")"
check "18 readonly base URL + return shadow: launch refused" "refused" "$(shadow_launch ro "$SH18/ro.sh")"
check "18 shadows armed past the seam guard (env ali ro)" "yes yes yes" \
  "$(for t in env ali ro; do [ -f "$W/mark18-$t" ] && printf yes || printf no; [ $t = ro ] || printf ' '; done)"
check "18 control: no shadow, proxy vars stripped, launch happens" "launched" "$(shadow_launch ctl '')"
check "18 control: function shadows installed, no proxy: launch happens" "launched" "$(shadow_launch cf "$SH18/funcs.sh" noproxy)"
check "18 control: alias shadows installed, no proxy: launch happens" "launched" "$(shadow_launch ca "$SH18/alias.sh" noproxy)"
rm -f "$LIVE_DIR"/*.json

# shellcheck disable=SC2030,SC2031  # per-launch subshell exports, as in shadow_launch
seam_launch() {
  local art="$W/art19-$1"; rm -f "$art"
  ( export NATIVE_AUTH_PIN_KEEP_LOOPBACK_MOCK=1 ANTHROPIC_BASE_URL=http://127.0.0.1:9 ANTHROPIC_API_KEY=k
    export BASH_ENV="${3:-$SH18/funcs.sh}" SHADOW_MARK="$W/mark19-$1"
    [ -n "${2:-}" ] && export "$2=x"
    FAKE_ARTIFACT="$art" HIMMEL_CLAUDE_BIN="$FAKE_OK" unshare -rn bash "$SUT" \
      --role test-role --model test-model --ticket ACME-2178 --worktree "$WORKTREE" \
      --cwd "$WORKTREE" --artifact "$art" --permission-mode default \
      --prompt-file "$PROMPT_FILE" ) >/dev/null 2>"$W/err19-$1"
  [ -f "$art" ] && echo launched || echo refused
}
{ cat "$SH18/gate.sh"; arm18 'unset(){ :; }; return(){ :; }; readonly _v='; } > "$SH18/ro19.sh"
if ! unshare -rn true 2>/dev/null; then
  SKIP=$((SKIP+1)); echo "skip - 19 (no unshare -rn)"
else
  r19=$(seam_launch ctl)
  if grep -q "cannot read the claude session's cwd" "$W/err19-ctl"; then
    SKIP=$((SKIP+1)); echo "skip - 19 run from inside a Claude Code session (seam guard refuses across the netns)"
  else
    check "19 control: seam keeps exactly base URL + key, launch happens" "launched" "$r19"
    check "19 concatenated kept names under the seam: launch refused" "refused" "$(seam_launch cat ANTHROPIC_BASE_URLANTHROPIC_API_KEY)"
    check "19 readonly loop variable under the seam: launch refused" "refused" "$(seam_launch rov ANTHROPIC_MODEL "$SH18/ro19.sh")"
    check "19 shadows armed past the seam guard (ctl cat rov)" "yes yes yes" \
      "$([ -f "$W/mark19-ctl" ] && printf yes || printf no) $([ -f "$W/mark19-cat" ] && printf yes || printf no) $([ -f "$W/mark19-rov" ] && printf yes || printf no)"
  fi
fi
rm -f "$LIVE_DIR"/*.json

ART20="$W/artifact20.txt"
OUT20="$(FAKE_ARTIFACT="$ART20" HIMMEL_CLAUDE_BIN="$FAKE_OK" bash "$SUT" \
  --role test-role --ticket ACME-2198 --worktree "$WORKTREE" --cwd "$WORKTREE" \
  --artifact "$ART20" --permission-mode default --prompt-file "$PROMPT_FILE" 2>&1)"
RC20=$?
check "20 missing --model refused (nonzero)" "1" "$RC20"
check "20 missing --model: usage error names the flag" "1" "$(printf '%s' "$OUT20" | grep -c -- '--model is required' || true)"
check "20 missing --model: no registry row written" "0" "$(ls "$LIVE_DIR"/*.json 2>/dev/null | wc -l | tr -d ' ')"

proc_start() { TZ=UTC LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//'; }
cap1_run() { HIMMEL_DISPATCH_MAX_CONCURRENT=1 run_sut "$FAKE_OK" "$1" >/dev/null 2>&1; }
( : ) & DEAD_PID=$!; wait "$DEAD_PID" 2>/dev/null
jq -n --arg p "$DEAD_PID" '{id:"dead", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:"Thu Jan 1 00:00:00 1970"}' > "$LIVE_DIR/dead.json"
cap1_run "$W/artifact21.txt"; RC21=$?
check "21 SIGKILLed holder reaped: next admission succeeds at cap 1" "0" "$RC21"
check "21 reaped row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/dead.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

sleep 60 & LIVE_PID=$!
jq -n --arg p "$LIVE_PID" --arg s "$(proc_start "$LIVE_PID")" '{id:"live", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s}' > "$LIVE_DIR/live.json"
cap1_run "$W/artifact22.txt"; RC22=$?
check "22 live holder is never reaped: cap still refuses" "1" "$RC22"
check "22 live holder row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/live.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

jq -n --arg p "$LIVE_PID" '{id:"reuse", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:"Thu Jan 1 00:00:00 1970"}' > "$LIVE_DIR/reuse.json"
cap1_run "$W/artifact23.txt"; RC23=$?
check "23 pid reused with a different start time is reaped" "0" "$RC23"
check "23 reused-pid row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/reuse.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

jq -n --arg d "$DEAD_PID" --arg w "$LIVE_PID" --arg s "$(proc_start "$LIVE_PID")" '{id:"orphan", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($d|tonumber), pid_start:"Thu Jan 1 00:00:00 1970", worker_pid:($w|tonumber), worker_start:$s}' > "$LIVE_DIR/orphan.json"
cap1_run "$W/artifact24.txt"; RC24=$?
check "24 dead wrapper, live worker: slot still held (cap refuses)" "1" "$RC24"
check "24 dead wrapper, live worker: row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/orphan.json" 2>/dev/null)"
kill "$LIVE_PID" 2>/dev/null; wait "$LIVE_PID" 2>/dev/null
cap1_run "$W/artifact24b.txt"; RC24B=$?
check "24 wrapper and worker both gone: reaped, admission succeeds" "0" "$RC24B"
check "24 both-gone row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/orphan.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

run_sut "$FAKE_OK" "$W/artifact25.txt" >/dev/null 2>&1
check "25 dispatch row records the worker pid" "number" "$(jq -r '.worker_pid | type' "$LIVE_DIR"/*.json 2>/dev/null | head -n1)"
rm -f "$LIVE_DIR"/*.json

jq -n --arg d "$DEAD_PID" '{id:"launching", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($d|tonumber), pid_start:"Thu Jan 1 00:00:00 1970", launching:true}' > "$LIVE_DIR/launching.json"
cap1_run "$W/artifact26.txt"; RC26=$?
check "26 dead wrapper, launching row without worker pid: slot kept" "1" "$RC26"
check "26 launching row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/launching.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

sleep 60 & LIVE_PID=$!
jq -n --arg p "$LIVE_PID" --arg s "$(proc_start "$LIVE_PID")" '{id:"tz", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s}' > "$LIVE_DIR/tz.json"
TZ=XXX-9 cap1_run "$W/artifact27.txt"; RC27=$?
check "27 live holder read under another TZ is not reaped: cap refuses" "1" "$RC27"
check "27 cross-TZ live holder row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/tz.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json

jq -n --arg p "$LIVE_PID" '{id:"nostart", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:""}' > "$LIVE_DIR/nostart.json"
cap1_run "$W/artifact28.txt"; RC28=$?
check "28 live holder with empty recorded start is not reaped" "1" "$RC28"
rm -f "$LIVE_DIR"/*.json

FAKEPS="$W/fakeps"; mkdir -p "$FAKEPS"
REAL_PS="$(command -v ps)"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = "lstart=" ] && exit 1; done\n%s "$@"\n' "$REAL_PS" > "$FAKEPS/ps"
chmod +x "$FAKEPS/ps"
jq -n --arg p "$LIVE_PID" '{id:"psnone", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:"Thu Jan 1 00:00:00 1970"}' > "$LIVE_DIR/psnone.json"
PATH="$FAKEPS:$PATH" cap1_run "$W/artifact29.txt"; RC29=$?
check "29 ps empty, pid alive (kill -0 ok): slot kept" "1" "$RC29"
rm -f "$LIVE_DIR"/*.json
jq -n '{id:"eperm", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:1, pid_start:"Thu Jan 1 00:00:00 1970"}' > "$LIVE_DIR/eperm.json"
PATH="$FAKEPS:$PATH" cap1_run "$W/artifact30.txt"; RC30=$?
check "30 ps empty, pid 1 (EPERM or alive): unknown keeps the slot" "1" "$RC30"
check "30 pid 1 row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/eperm.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
jq -n --arg p "$DEAD_PID" '{id:"psdead", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:"Thu Jan 1 00:00:00 1970"}' > "$LIVE_DIR/psdead.json"
PATH="$FAKEPS:$PATH" cap1_run "$W/artifact31.txt"; RC31=$?
check "31 ps empty, pid confirmed gone (ESRCH): reaped" "0" "$RC31"
kill "$LIVE_PID" 2>/dev/null; wait "$LIVE_PID" 2>/dev/null
rm -f "$LIVE_DIR"/*.json

run_sut "$FAKE_OK" "$W/artifact32.txt" >/dev/null 2>&1
check "32 dispatch row records a heartbeat" "number" "$(jq -r '.heartbeat | type' "$LIVE_DIR"/*.json 2>/dev/null | head -n1)"
rm -f "$LIVE_DIR"/*.json
NOW32="$(date +%s)"
sleep 60 & LIVE_PID=$!
sleep 60 & WORKER_PID=$!
mk_hb_row() {
  jq -n --arg p "$LIVE_PID" --arg s "$(proc_start "$LIVE_PID")" --arg w "$WORKER_PID" --arg ws "$(proc_start "$WORKER_PID")" --argjson hb "$2" \
    '{id:"hb", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
      worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb}' > "$LIVE_DIR/$1.json"
}
mk_hb_row fresh "$NOW32"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact33.txt"; RC33=$?
check "33 live pids with a fresh heartbeat: slot kept" "1" "$RC33"
check "33 fresh-heartbeat row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/fresh.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
mk_hb_row stale "$((NOW32 - 7200))"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact34.txt"; RC34=$?
check "34 live pids with a stale heartbeat: reaped, admission succeeds" "0" "$RC34"
check "34 stale-heartbeat row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/stale.json" 2>/dev/null)"
check "34 the wedged worker was killed (start time matched)" "gone" "$(kill -0 "$WORKER_PID" 2>/dev/null && echo alive || echo gone)"
check "34 the wrapper pid is left alone" "alive" "$(kill -0 "$LIVE_PID" 2>/dev/null && echo alive || echo gone)"
rm -f "$LIVE_DIR"/*.json
jq -n --arg d "$DEAD_PID" --argjson hb "$NOW32" '{id:"lfresh", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($d|tonumber), pid_start:"Thu Jan 1 00:00:00 1970", launching:true, heartbeat:$hb}' > "$LIVE_DIR/lfresh.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact35.txt"; RC35=$?
check "35 launching row without worker pid, fresh heartbeat: slot kept" "1" "$RC35"
rm -f "$LIVE_DIR"/*.json
jq -n --arg d "$DEAD_PID" --argjson hb "$((NOW32 - 7200))" '{id:"lstale", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($d|tonumber), pid_start:"Thu Jan 1 00:00:00 1970", launching:true, heartbeat:$hb}' > "$LIVE_DIR/lstale.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact35b.txt"; RC35B=$?
check "35 launching row without worker pid past the TTL: reaped" "0" "$RC35B"
check "35 stale launching row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/lstale.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
kill "$LIVE_PID" "$WORKER_PID" 2>/dev/null; wait "$LIVE_PID" "$WORKER_PID" 2>/dev/null

STEAL_FN="$W/steal-fn.sh"
sed -n '/^steal_stale_reclaim_lock() {/,/^}/p' "$SUT" > "$STEAL_FN"
check "36 steal function extracted" "1" "$(grep -c '^steal_stale_reclaim_lock' "$STEAL_FN")"
sleep 60 & OWNER_PID=$!
sleep 60 & THIRD_PID=$!
steal_run() {
  (
    RECLAIM_LOCK="$W/reclaim36-$1"
    STEAL_MODE="$2"
    command mkdir "$RECLAIM_LOCK"; printf '%s' "$DEAD_PID" > "$RECLAIM_LOCK/pid"
    # shellcheck disable=SC2329  # invoked by the sourced steal function
    seam() {
      case "$1" in
        steal-seen) printf '%s' "$OWNER_PID" > "$RECLAIM_LOCK/pid" ;;
        steal-restore)
          if [ "$STEAL_MODE" = third ]; then mkdir "$RECLAIM_LOCK"; printf '%s' "$THIRD_PID" > "$RECLAIM_LOCK/pid"; fi ;;
      esac
    }
    # shellcheck disable=SC2329  # invoked by the sourced steal function
    mv() {
      if [ "$STEAL_MODE" = third-mv ] && [ "${2:-}" = "$RECLAIM_LOCK" ] && [ ! -e "$RECLAIM_LOCK" ]; then
        mkdir "$RECLAIM_LOCK"; printf '%s' "$THIRD_PID" > "$RECLAIM_LOCK/pid"
      fi
      command mv "$@"
    }
    # shellcheck disable=SC2329  # invoked by the sourced steal function
    mkdir() {
      if [ "$STEAL_MODE" != third-late ]; then command mkdir "$@"; return; fi
      command mkdir "$1"; printf '%s' "$THIRD_PID" > "$1/pid"
      command mkdir -p "$1"
    }
    # shellcheck disable=SC1090
    . "${3:-$STEAL_FN}"
    steal_stale_reclaim_lock
  ) >/dev/null 2>&1
}
steal_run empty none
check "36 displaced live marker is restored into the empty slot" "$OWNER_PID" "$(cat "$W/reclaim36-empty/pid" 2>/dev/null)"
check "36 no .dead leftover after restore" "0" "$(ls -d "$W"/reclaim36-empty.dead.* 2>/dev/null | wc -l | tr -d ' ')"
steal_run taken third
check "36 third reclaimer's marker survives the restore race" "$THIRD_PID" "$(cat "$W/reclaim36-taken/pid" 2>/dev/null)"
check "36 no marker nested inside the third reclaimer's slot" "1" "$(ls -A "$W/reclaim36-taken" 2>/dev/null | wc -l | tr -d ' ')"
check "36 no .dead leftover after losing the race" "0" "$(ls -d "$W"/reclaim36-taken.dead.* 2>/dev/null | wc -l | tr -d ' ')"
steal_run late third-late
check "36 late mkdir: the third reclaimer's marker survives the restore race" "$THIRD_PID" "$(cat "$W/reclaim36-late/pid" 2>/dev/null)"
kill "$OWNER_PID" "$THIRD_PID" 2>/dev/null; wait "$OWNER_PID" "$THIRD_PID" 2>/dev/null
STEAL_MUT="$W/steal-mutant.sh"
# shellcheck disable=SC2016  # the sed script is literal text, not an expansion
sed 's|if mkdir "\$RECLAIM_LOCK" 2>/dev/null; then|if [ ! -e "$RECLAIM_LOCK" ] \&\& mv "$moved" "$RECLAIM_LOCK" 2>/dev/null; then|' "$STEAL_FN" > "$STEAL_MUT"
# shellcheck disable=SC2016  # grep pattern is literal text
check "36 mutant built (restore is check-then-mv)" "1" "$(grep -c 'mv "\$moved" "\$RECLAIM_LOCK"' "$STEAL_MUT")"
steal_run mutant third-mv "$STEAL_MUT"
check "36 mutant check-then-mv restore nests the marker (detected)" "2" "$(ls -A "$W/reclaim36-mutant" 2>/dev/null | wc -l | tr -d ' ')"
steal_run realmv third-mv
check "36 real restore, third lands between check and restore: marker not nested" "1" "$(ls -A "$W/reclaim36-realmv" 2>/dev/null | wc -l | tr -d ' ')"
check "36 real restore never uses mv: the displaced owner's marker is restored" "$OWNER_PID" "$(cat "$W/reclaim36-realmv/pid" 2>/dev/null)"

sleep 60 & LIVE37=$!
( trap '' TERM; exec sleep 60 ) & WORKER37=$!
sleep 0.3
jq -n --arg p "$LIVE37" --arg s "$(proc_start "$LIVE37")" --arg w "$WORKER37" --arg ws "$(proc_start "$WORKER37")" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb37", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
    worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb}' > "$LIVE_DIR/hb37.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact37.txt"; RC37=$?
check "37 expired row with a SIGTERM-ignoring worker: slot kept" "1" "$RC37"
check "37 that row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/hb37.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
kill -KILL "$LIVE37" "$WORKER37" 2>/dev/null; wait "$LIVE37" "$WORKER37" 2>/dev/null

sleep 60 & LIVE38=$!
sleep 60 & WORKER38=$!
jq -n --arg p "$LIVE38" --arg s "$(proc_start "$LIVE38")" --arg w "$WORKER38" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb38", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
    worker_pid:($w|tonumber), worker_start:"", heartbeat:$hb}' > "$LIVE_DIR/hb38.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact38.txt"; RC38=$?
check "38 expired row, worker pid alive with unknown start: slot kept" "1" "$RC38"
check "38 that row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/hb38.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
kill "$LIVE38" "$WORKER38" 2>/dev/null; wait "$LIVE38" "$WORKER38" 2>/dev/null

sleep 60 & LIVE39=$!
sleep 60 & WORKER39=$!
jq -n --arg p "$LIVE39" --arg s "$(proc_start "$LIVE39")" --arg w "$WORKER39" --arg ws "$(proc_start "$WORKER39")" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb39", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
    worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb, ttl_secs:100000}' > "$LIVE_DIR/hb39.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact39.txt"; RC39=$?
check "39 row inside its own longer TTL: slot kept" "1" "$RC39"
check "39 that row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/hb39.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
kill "$LIVE39" "$WORKER39" 2>/dev/null; wait "$LIVE39" "$WORKER39" 2>/dev/null
pid_state() {
  local s
  s="$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ' | cut -c1)"
  if [ -z "$s" ] && kill -0 "$1" 2>/dev/null; then s='?'; fi
  printf '%s' "$s"
}
pid_dead() { case "$(pid_state "$1")" in ''|Z) echo dead ;; *) echo alive ;; esac; }
NOPS="$W/nops"; mkdir -p "$NOPS"
printf '#!/bin/sh\nexit 1\n' > "$NOPS/ps"; chmod +x "$NOPS/ps"
check "40a the liveness probe sees this shell alive" "alive" "$(pid_dead "$$")"
check "40b an empty ps read for a live pid is not a dead pid" "alive" "$(PATH="$NOPS:$PATH" pid_dead "$$")"
sleep 60 & LIVE41=$!
( bash -c 'trap "" TERM; exec sleep 60' & wait ) & WORKER41=$!
sleep 0.5
KID41="$(pgrep -P "$WORKER41" | head -n1)"
jq -n --arg p "$LIVE41" --arg s "$(proc_start "$LIVE41")" --arg w "$WORKER41" --arg ws "$(proc_start "$WORKER41")" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb41", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
    worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb}' > "$LIVE_DIR/hb41.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact41.txt"; RC41=$?
check "41 expired row, root dies but a descendant ignores SIGTERM: slot kept" "1" "$RC41"
check "41 that row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/hb41.json" 2>/dev/null)"
check "41 the worker root itself was killed" "dead" "$(pid_dead "$WORKER41")"
rm -f "$LIVE_DIR"/*.json
kill -KILL "$LIVE41" "$WORKER41" "$KID41" 2>/dev/null; wait "$LIVE41" "$WORKER41" 2>/dev/null

SUBREAPER_PY="$W/subreaper.py"
cat > "$SUBREAPER_PY" <<'PYEOF'
import ctypes, os, sys, time
ctypes.CDLL(None).prctl(36, 1)  # PR_SET_CHILD_SUBREAPER
pid = os.fork()
if pid == 0:
    os.execvp("bash", ["bash", "-c", sys.argv[2]])
open(sys.argv[1], "w").write(str(pid))
time.sleep(60)
PYEOF
if [ "$(uname -s)" = Linux ] && command -v python3 >/dev/null 2>&1; then
  for MODE42 in kid root; do
    PIDFILE42="$W/zs-$MODE42.pid"
    if [ "$MODE42" = kid ]; then CMD42="bash -c 'sleep 60 & exec sleep 60' & wait"; else CMD42='exec sleep 60'; fi
    python3 "$SUBREAPER_PY" "$PIDFILE42" "$CMD42" & ZS42=$!
    N42=0; while [ ! -s "$PIDFILE42" ] && [ "$N42" -lt 50 ]; do sleep 0.1; N42=$((N42 + 1)); done
    ZB42="$(cat "$PIDFILE42" 2>/dev/null)"
    sleep 0.5
    if [ "$MODE42" = kid ]; then
      ZW42="$(pgrep -P "$ZB42" | head -n1)"; ZK42="$(pgrep -P "$ZW42" | head -n1)"
    else
      ZW42="$ZB42"; ZK42="$ZB42"
    fi
    sleep 60 & LIVE42=$!
    jq -n --arg p "$LIVE42" --arg s "$(proc_start "$LIVE42")" --arg w "$ZW42" --arg ws "$(proc_start "$ZW42")" --argjson hb "$(( $(date +%s) - 7200 ))" \
      '{id:"hb42", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
        worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb}' > "$LIVE_DIR/hb42.json"
    HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact42-$MODE42.txt"; RC42=$?
    check "42 $MODE42: expired row whose killed process is a zombie: reaped, admission succeeds" "0" "$RC42"
    check "42 $MODE42: row is marked interrupted" "interrupted" "$(jq -r '.status' "$LIVE_DIR/hb42.json" 2>/dev/null)"
    check "42 $MODE42: fixture is a real zombie (state Z), not a vanished pid" "Z" "$(pid_state "$ZK42")"
    rm -f "$LIVE_DIR"/*.json
    kill -KILL "$ZS42" "$ZB42" "$ZW42" "$ZK42" "$LIVE42" 2>/dev/null; wait "$ZS42" "$LIVE42" 2>/dev/null
  done
else
  SKIP=$((SKIP+1)); echo "skip - 42 (needs linux + python3 for a subreaper)"
fi

sleep 60 & LIVE43=$!
jq -n --arg p "$LIVE43" --arg s "$(proc_start "$LIVE43")" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb43", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s, launching:true, heartbeat:$hb}' > "$LIVE_DIR/hb43.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact43.txt"; RC43=$?
check "43 expired no-worker row: never admitted beside its live wrapper" "ok" "$([ "$RC43" = 0 ] && [ "$(pid_dead "$LIVE43")" = alive ] && echo over-admit || echo ok)"
check "43 expired no-worker row: wrapper terminated, slot released" "0" "$RC43"
check "43 expired no-worker row: the wrapper is dead" "dead" "$(pid_dead "$LIVE43")"
rm -f "$LIVE_DIR"/*.json
( trap '' TERM; exec sleep 60 ) & LIVE43B=$!
sleep 0.3
jq -n --arg p "$LIVE43B" --arg s "$(proc_start "$LIVE43B")" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb43b", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s, launching:true, heartbeat:$hb}' > "$LIVE_DIR/hb43b.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact43b.txt"; RC43B=$?
check "43 expired no-worker row, wrapper ignores TERM: slot kept" "1" "$RC43B"
check "43 that row stays dispatched" "dispatched" "$(jq -r '.status' "$LIVE_DIR/hb43b.json" 2>/dev/null)"
rm -f "$LIVE_DIR"/*.json
sleep 60 & LIVE43C=$!
jq -n --arg p "$LIVE43C" --argjson hb "$(( $(date +%s) - 7200 ))" \
  '{id:"hb43c", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:"", launching:true, heartbeat:$hb}' > "$LIVE_DIR/hb43c.json"
HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact43c.txt"; RC43C=$?
check "43 expired no-worker row, wrapper start unknown: slot kept" "1" "$RC43C"
check "43 that wrapper is left alone" "alive" "$(pid_dead "$LIVE43C")"
rm -f "$LIVE_DIR"/*.json
kill -KILL "$LIVE43" "$LIVE43B" "$LIVE43C" 2>/dev/null; wait "$LIVE43" "$LIVE43B" "$LIVE43C" 2>/dev/null

FAKEZL="$W/fakezl"; mkdir -p "$FAKEZL"
# shellcheck disable=SC2016
printf '#!/bin/sh\nout="$(%s "$@")"\ncase "$*" in *stat=*) [ -n "$out" ] && out="$FAKEZL_STAT" ;; esac\nprintf "%%s\\n" "$out"\n' "$REAL_PS" > "$FAKEZL/ps"
chmod +x "$FAKEZL/ps"
for ZST in Zl 'Z<l' ZNl; do
  export FAKEZL_STAT="$ZST"
  sleep 60 & LIVE44=$!
  jq -n --arg p "$LIVE44" --arg s "$(proc_start "$LIVE44")" '{id:"zl44", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s}' > "$LIVE_DIR/zl44.json"
  PATH="$FAKEZL:$PATH" cap1_run "$W/artifact44.txt"; RC44=$?
  check "44 live holder reading state $ZST: slot kept, not reaped as a zombie" "1" "$RC44"
  check "44 that row stays dispatched ($ZST)" "dispatched" "$(jq -r '.status' "$LIVE_DIR/zl44.json" 2>/dev/null)"
  rm -f "$LIVE_DIR"/*.json
  jq -n --arg p "$LIVE44" --arg s "$(proc_start "$LIVE44")" --arg w "$LIVE44" --arg ws "$(proc_start "$LIVE44")" --argjson hb "$(( $(date +%s) - 7200 ))" \
    '{id:"zl44b", role:"r", worktree:"w", ticket:"t", status:"dispatched", pid:($p|tonumber), pid_start:$s,
      worker_pid:($w|tonumber), worker_start:$ws, heartbeat:$hb}' > "$LIVE_DIR/zl44b.json"
  PATH="$FAKEZL:$PATH" HIMMEL_DISPATCH_ROW_TTL_SECS=3600 cap1_run "$W/artifact44b.txt"; RC44B=$?
  check "44 expired $ZST worker is killed, never released as already dead" "dead" "$(pid_dead "$LIVE44")"
  check "44 expired $ZST worker: slot released once it is gone" "0" "$RC44B"
  rm -f "$LIVE_DIR"/*.json
  kill -KILL "$LIVE44" 2>/dev/null; wait "$LIVE44" 2>/dev/null
done
unset FAKEZL_STAT

HIMMEL_DISPATCH_ROW_TTL_SECS=3600 run_sut "$FAKE_OK" "$W/artifact40.txt" >/dev/null 2>&1
check "40 dispatch row records its TTL" "3600" "$(jq -r '.ttl_secs' "$LIVE_DIR"/*.json 2>/dev/null | head -n1)"
rm -f "$LIVE_DIR"/*.json

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
# shellcheck disable=SC1091
. "$REPO/scripts/lib/testlib-late-mkdir.sh"
FAKE_STAYS="$W/fake-claude-stays.sh"
cat > "$FAKE_STAYS" <<'EOF'
#!/usr/bin/env bash
echo started >> "$FAKE_ARTIFACT.started"
for _ in $(seq 300); do [ ! -e "${FAKE_ARTIFACT%/*}/end" ] || break; sleep 0.1; done
exec bash "${0%/*}/fake-claude-ok.sh"
EOF
chmod +x "$FAKE_STAYS"
race_start() {
  SEAM="$W/$1"; mkdir -p "$SEAM"
  late_mkdir "$SEAM/bin" "$2" "$3" "$SEAM/$4.*.arrived" || { check "45 $1: stand-in mkdir" made missing; return 1; }
  printf '#!/usr/bin/env bash\nsleep 1\nexec "%s" "$@"\n' "$(type -P node)" > "$SEAM/bin/node"
  chmod +x "$SEAM/bin/node"
  PATH="$SEAM/bin:$PATH" HIMMEL_HEADLESS_NO_FLOCK=1 HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$RACE_BIN" "$SEAM/a.txt" >"$SEAM/a.log" 2>&1 & RACE_A=$!
  PATH="$SEAM/bin:$PATH" HIMMEL_HEADLESS_NO_FLOCK=1 HIMMEL_HEADLESS_SEAM_DIR="$SEAM" run_sut "$RACE_BIN" "$SEAM/b.txt" >"$SEAM/b.log" 2>&1 & RACE_B=$!
}
race_second() {
  [ "$1" = late ] || return 0
  seam_wait "$SEAM/bin/second" 1 200
  check "45 $2, late mkdir: both callers' mkdir said yes" yes "$([ -e "$SEAM/bin/second" ] && echo yes || echo no)"
}
race_pids() { find "$SEAM" -name "$1.*.arrived" | sed -e 's/\.arrived$//' -e 's/.*\.//'; }
race_go() { local pid; for pid in $(race_pids "$2"); do : > "$SEAM/$1.$pid.go"; done; }
race_end() {
  local rcs
  wait "$RACE_A"; rcs=$?
  wait "$RACE_B"; rcs=$((rcs + $?))
  check "45 $1: how many of the two dispatches are refused" "$2" "$rcs"
  check "45 $1: no lock is left behind" "" "$(find "$LIVE_DIR" -name '.admission.lock*' ! -name '*.flock')"
  rm -f "$LIVE_DIR"/*.json
  rm -rf "$LIVE_DIR/.admission.lock" "$LIVE_DIR/.admission.lock.reclaim" 2>/dev/null || true
}
mk_bank_cache
rm -f "$LIVE_DIR"/*.json
for MODE45 in once late; do
  RACE_BIN="$FAKE_STAYS"; export HIMMEL_DISPATCH_MAX_CONCURRENT=1
  if race_start "admission-$MODE45" .admission.lock "$MODE45" admitted; then
    seam_wait "$SEAM/admitted.*.arrived" 1 200
    race_second "$MODE45" admission
    seam_wait "$SEAM/admitted.*.arrived" 2 30
    IN45="$(race_pids admitted)"
    check "45 admission, $MODE45 mkdir: one of two gets in" 1 "$(printf '%s\n' "$IN45" | grep -c .)"
    check "45 admission, $MODE45 mkdir: the lock names who got in" "$IN45" "$(cat "$LIVE_DIR/.admission.lock/pid" 2>/dev/null)"
    race_go admitted admitted
    seam_wait "$SEAM/admitted.*.arrived" 2 200
    race_go admitted admitted
    for _ in $(seq 200); do
      [ "$(grep -l 'concurrency cap reached' "$SEAM"/?.log | wc -l)" -eq 0 ] && [ "$(find "$SEAM" -name '*.started' | wc -l)" -lt 2 ] || break
      sleep 0.1
    done
    : > "$SEAM/end"
    race_end "admission, $MODE45 mkdir, one place left" 1
    check "45 admission, $MODE45 mkdir, one place left: the refused one says the place is taken" 1 "$(grep -l 'concurrency cap reached (1/1' "$SEAM"/?.log | wc -l | tr -d ' ')"
    check "45 admission, $MODE45 mkdir, one place left: one job starts" 1 "$(find "$SEAM" -name '*.started' | wc -l | tr -d ' ')"
  fi
  RACE_BIN="$FAKE_OK"; unset HIMMEL_DISPATCH_MAX_CONCURRENT
  mkdir -p "$LIVE_DIR/.admission.lock"
  printf '999999999' > "$LIVE_DIR/.admission.lock/pid"
  if race_start "reclaim-$MODE45" .admission.lock.reclaim "$MODE45" reclaim-prerm; then
    seam_wait "$SEAM/stale-verdict.*.arrived" 2 200
    race_go admitted stale-verdict
    race_go stale-verdict stale-verdict
    seam_wait "$SEAM/reclaim-prerm.*.arrived" 1 200
    race_second "$MODE45" reclaim
    seam_wait "$SEAM/reclaim-prerm.*.arrived" 2 30
    IN45="$(race_pids reclaim-prerm)"
    check "45 reclaim, $MODE45 mkdir: one of two clears the old lock" 1 "$(printf '%s\n' "$IN45" | grep -c .)"
    check "45 reclaim, $MODE45 mkdir: the marker names who clears it" "$IN45" "$(cat "$LIVE_DIR/.admission.lock.reclaim/pid" 2>/dev/null)"
    race_go reclaim-prerm stale-verdict
    race_end "reclaim, $MODE45 mkdir" 0
  fi
done

echo "---$PASS passed, $FAIL failed, $SKIP skipped ---"
[ "$FAIL" -eq 0 ]
