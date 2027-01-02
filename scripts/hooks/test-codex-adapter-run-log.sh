#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }
command -v jq >/dev/null 2>&1 || { echo "jq required" >&2; exit 1; }

is() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (got: $1)"; fi }

. "$REPO/scripts/lib/fixture-tempdir.sh"
T="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/.codex" "$T/scripts/hooks"
cp "$REPO/.codex/run-hook.sh" "$REPO/.codex/codex-hook-adapter.sh" "$T/.codex/"
printf 'cat >/dev/null\nexit 0\n' > "$T/scripts/hooks/allow.sh"
printf 'cat >/dev/null\necho "denied-by-fixture" >&2\nexit 2\n' > "$T/scripts/hooks/deny.sh"
printf 'cat >/dev/null\nexit 7\n' > "$T/scripts/hooks/odd.sh"
unset RUN_HOOK_CHAIN_RUN_LOG RUN_HOOK_CHAIN_SKIP_LOG
LOG="$T/.claude/logs/hook-runs.jsonl"
PRE='{"hook_event_name":"PreToolUse","session_id":"00000000-0000-4000-8000-000000000001","tool_use_id":"call_abc123","tool_name":"Bash","tool_input":{"command":"echo hi"}}'

run() { printf '%s' "${STDIN:-$PRE}" | env -u RUN_HOOK_CHAIN_RUN_LOG -u RUN_HOOK_CHAIN_SKIP_LOG bash "$T/.codex/run-hook.sh" --sandbox "$1" 2>/dev/null; }
rows() { [ -f "$LOG" ] && wc -l < "$LOG" | tr -d ' ' || echo 0; }
last() { tail -n 1 "$LOG" 2>/dev/null; }
check() {
  if [ "$(last | jq -r "$2" 2>/dev/null)" = "true" ]; then ok "$1"; else bad "$1 ($(last))"; fi
}

SHAPE='.v == 1 and .origin == "production" and .harness == "codex" and .event == "PreToolUse"
  and .session == "00000000-0000-4000-8000-000000000001" and .callId == "call_abc123" and .tool == "Bash"
  and (.invocation | test("^[0-9a-f]{12}$")) and (.elapsed | type == "number")
  and (.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}\\.[0-9]{3}Z$"))
  and (.host | type == "object") and (.members | type == "array")'

out="$(run allow.sh)"
is "$(rows)" 1 "allowed guard run leaves one row"
check "allow row has the Claude-runner fields plus harness codex" "$SHAPE and .exit == 0"
check "allow row member is allow" '.members == [{member:"allow.sh",occurrence:1,outcome:"allow",elapsed:.members[0].elapsed}]'
is "$out" "" "allowed run still emits nothing to Codex"

out="$(run deny.sh)"
is "$(rows)" 2 "refused guard run leaves one row"
check "deny row has the same shape, exit 2" "$SHAPE and .exit == 2"
check "deny row member is deny/RULE" '.members[0].member == "deny.sh" and .members[0].outcome == "deny" and .members[0].reason == "RULE"'
case "$out" in *'"permissionDecision":"deny"'*denied-by-fixture*) ok "refusal still emits the Codex deny JSON";; *) bad "refusal output changed: $out";; esac

run allow.sh+deny.sh+allow.sh >/dev/null
is "$(rows)" 3 "a chain leaves one row, not one per member"
check "chain row lists members up to the refusal" '[.members[] | "\(.member):\(.outcome)"] == ["allow.sh:allow","deny.sh:deny"]'

run odd.sh >/dev/null
check "a check without a verdict is an error member of a refused run" '.exit == 2 and .members[0].outcome == "error" and .members[0].reason == "EXIT=7"'

mkdir -p "$T/pins" && : > "$T/pins/00000000-0000-4000-8000-000000000001.json"
cat > "$T/.codex/verify-hooks.js" <<'STUB'
for (const file of process.argv.slice(2)) {
  if (file.endsWith('/deny.sh')) process.stderr.write(`changed: ${file}\n`);
  else process.stdout.write(`pinned-ok ${file}\n`);
}
process.exitCode = 2;
STUB
before="$(rows)"
out="$(HIMMEL_HOOK_INTEGRITY_DIR="$T/pins" run allow.sh+deny.sh)"
is "$(rows)" "$((before + 1))" "a call refused by the pin check leaves one row"
check "the row names the changed check as deny/INTEGRITY" "$SHAPE and .exit == 2 and [.members[] | \"\(.member):\(.outcome):\(.reason)\"] == [\"deny.sh:deny:INTEGRITY\"]"
case "$out" in *'"permissionDecision":"deny"'*changed:*) ok "the pin refusal still reaches Codex";; *) bad "pin refusal output changed: $out";; esac
printf 'process.exitCode = 3;\n' > "$T/.codex/verify-hooks.js"
HIMMEL_HOOK_INTEGRITY_DIR="$T/pins" run allow.sh+deny.sh >/dev/null
check "a pin check that did not run is an error of each check, not a changed one" '.exit == 2 and [.members[] | "\(.member):\(.outcome):\(.reason)"] == ["allow.sh:error:EXIT=3","deny.sh:error:EXIT=3"]'
rm -rf "$T/pins" "$T/.codex/verify-hooks.js"

run allow.sh+allow.sh >/dev/null
check "repeated member counts occurrences" '[.members[].occurrence] == [1,2]'
check "run and member durations are nonnegative numbers" '
  [.elapsed, .members[].elapsed] | all(type == "number" and . >= 0)'

before="$(rows)"
STDIN='{"hook_event_name":"PreToolUse","tool_name":"Bash"}' run allow.sh >/dev/null
is "$(rows)" "$before" "no tool_use_id -> no row (same rule as the Claude runner)"

STDIN='{"hook_event_name":"PreToolUse","tool_use_id":"call_1\n","tool_name":"Bash"}' run allow.sh >/dev/null
is "$(rows)" "$before" "a tool_use_id with a trailing newline is not logged"

printf '%s' "$PRE" | RUN_HOOK_CHAIN_SKIP_LOG=1 bash "$T/.codex/run-hook.sh" --sandbox allow.sh >/dev/null 2>&1
is "$(rows)" "$before" "RUN_HOOK_CHAIN_SKIP_LOG suppresses the row"

printf '%s' "$PRE" | RUN_HOOK_CHAIN_RUN_LOG="$T/override.jsonl" bash "$T/.codex/run-hook.sh" --sandbox deny.sh >/dev/null 2>&1
if [ "$(jq -r '.origin' "$T/override.jsonl" 2>/dev/null)" = test ] && [ "$(rows)" = "$before" ]; then
  ok "RUN_HOOK_CHAIN_RUN_LOG redirects the row and marks origin test"
else bad "RUN_HOOK_CHAIN_RUN_LOG override"; fi

printf '%s' "$PRE" | RUN_HOOK_CHAIN_SKIP_LOG=1 RUN_HOOK_CHAIN_RUN_LOG="$T/both.jsonl" bash "$T/.codex/run-hook.sh" --sandbox deny.sh >/dev/null 2>&1
is "$(wc -l < "$T/both.jsonl" 2>/dev/null | tr -d ' ')" 1 "RUN_HOOK_CHAIN_RUN_LOG wins when SKIP_LOG is also set"

if (cd "$T" && RUN_HOOK_CHAIN_SKIP_LOG=1 RUN_HOOK_CHAIN_RUN_LOG=local.jsonl \
    bash .codex/run-hook.sh --sandbox allow.sh <<<'{}' >/dev/null 2>&1) &&
   jq -e '.origin == "test" and .callId == null and .event == null and .exit == 0' "$T/local.jsonl" >/dev/null; then
  ok "a relative test log accepts a run without a call id or event"
else bad "test log without call id or event"; fi

if command -v timeout >/dev/null 2>&1 && mkfifo "$T/blocked.fifo" 2>/dev/null; then
  started="$(date +%s)"
  slow_out="$(printf '%s' "$PRE" | RUN_HOOK_CHAIN_RUN_LOG="$T/blocked.fifo" timeout 20 bash "$T/.codex/run-hook.sh" --sandbox deny.sh 2>/dev/null)"; slow_rc=$?
  took=$(( $(date +%s) - started ))
  case "$slow_out" in *'"permissionDecision":"deny"'*) slow_deny=deny;; *) slow_deny=none;; esac
  is "$slow_rc:$slow_deny" "0:deny" "a log write that blocks forever still returns the refusal"
  if [ "$took" -lt 10 ]; then ok "a blocked log write is bounded (${took}s)"; else bad "a blocked log write took ${took}s"; fi
fi

STDIN='{"hook_event_name":"SessionStart","session_id":"sess-1"}' run allow.sh >/dev/null
is "$(rows)" "$before" "lifecycle events leave no row"

post_out="$(STDIN='{"hook_event_name":"PostToolUse","session_id":"sess-1","tool_use_id":"call_post1","tool_name":"Bash"}' run deny.sh)"
is "$(rows)" "$before" "a PostToolUse advisory is not logged as a refusal"
case "$post_out" in *additionalContext*denied-by-fixture*) ok "PostToolUse advisory output is preserved";; *) bad "PostToolUse advisory output changed: $post_out";; esac

BRK="$(fixture_mktemp_dir)" || exit 1
mkdir -p "$BRK/.codex" "$BRK/scripts/hooks"
cp "$T/.codex/"* "$BRK/.codex/"; cp "$T/scripts/hooks/"* "$BRK/scripts/hooks/"
: > "$BRK/.claude" || exit 1
[ -f "$BRK/.claude" ] || { echo "control fixture .claude was not created" >&2; exit 1; }
want="$(printf '%s' "$PRE" | bash "$T/.codex/run-hook.sh" --sandbox deny.sh 2>/dev/null)"
got="$(printf '%s' "$PRE" | bash "$BRK/.codex/run-hook.sh" --sandbox deny.sh 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$got" = "$want" ] && case "$got" in *'"permissionDecision":"deny"'*) true;; *) false;; esac; then
  ok "control: unwritable log dir, refusal still refuses with identical output"
else bad "control: refusal changed with logging broken (rc=$rc, got=$got)"; fi
got="$(printf '%s' "$PRE" | bash "$BRK/.codex/run-hook.sh" --sandbox allow.sh 2>&1)"; rc=$?
is "$rc:$got" "0:" "control: unwritable log dir, allowed run stays silent"
rm -rf "$BRK"

cat > "$T/scripts/hooks/upper.sh" <<'CHECK'
printf '{"permissionDecision":"DENY"}\n'
CHECK
out="$(printf '%s' "$PRE" | env BASHOPTS=nocasematch RUN_HOOK_CHAIN_RUN_LOG="$T/case.jsonl" \
  bash "$T/.codex/run-hook.sh" --sandbox upper.sh+deny.sh)"
is "$out" "$want" "an inherited nocasematch keeps the first lowercase refusal"

mkdir "$T/bin" || exit 1
for helper in date grep; do
  printf '#!/bin/sh\nexit 1\n' > "$T/bin/$helper"
  chmod +x "$T/bin/$helper" || exit 1
done
printf 'unset EPOCHREALTIME\n' > "$T/clock.sh"
out="$(printf '%s' "$PRE" | BASH_ENV="$T/clock.sh" PATH="$T/bin:$PATH" RUN_HOOK_CHAIN_RUN_LOG="$T/fallback.jsonl" \
  bash "$T/.codex/run-hook.sh" --sandbox deny.sh 2>/dev/null)"
is "$out" "$want" "the fallback clock preserves a refusal when date and grep fail"

if bash -c '[ "${BASH_VERSINFO[0]}" -ge 5 ]'; then
  printf 'unset EPOCHREALTIME\nEPOCHREALTIME=1700000000٫123456\n' > "$T/clock.sh"
  out="$(printf '%s' "$PRE" | BASH_ENV="$T/clock.sh" RUN_HOOK_CHAIN_RUN_LOG="$T/clock.jsonl" \
    bash "$T/.codex/run-hook.sh" --sandbox deny.sh)"
  is "$out" "$want" "a non-ASCII clock separator preserves the refusal"
  is "$(jq -r '.ts' "$T/clock.jsonl")" "2023-11-14T22:13:20.123Z" "the clock retains milliseconds"
  cat > "$T/scripts/hooks/json.sh" <<'CHECK'
printf 'notice\n{"permissionDecision" : "deny"}\n'
CHECK
  out="$(printf '%s' "$PRE" | PATH="$T/bin:$PATH" RUN_HOOK_CHAIN_RUN_LOG="$T/builtin.jsonl" \
    bash "$T/.codex/run-hook.sh" --sandbox json.sh+allow.sh)"
  if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null &&
    jq -e '.exit == 2 and [.members[].member] == ["json.sh"] and (.members[0].elapsed | type == "number")' "$T/builtin.jsonl" >/dev/null; then
    ok "Bash 5 records a JSON refusal and stops the chain even when date and grep fail"
  else bad "lost refusal or timing record when date and grep fail"; fi
fi

if command -v node >/dev/null 2>&1; then
  got="$(LOGF="$LOG" REPO="$REPO" node --input-type=module -e '
    import { readFileSync } from "node:fs";
    const { rollupChain } = await import("file://" + process.env.REPO + "/scripts/eval/worker-digest/chain-incidents.mjs");
    const rows = readFileSync(process.env.LOGF, "utf8").trim().split("\n").map((l) => JSON.parse(l));
    const r = rollupChain({ run: { state: "ok", rows } });
    console.log(r.audit.accepted + " " + r.audit.unverified + " " + r.members["deny.sh"].denials);
  ' 2>&1)"
  is "$got" "8 0 4" "chain-incidents accepts every Codex row unchanged and counts the denials"
else
  echo "  skip chain-incidents read (no node)"
fi

mkdir "$T/count" || exit 1
cat > "$T/counter" <<'COUNTER'
#!/bin/sh
name=${0##*/}
printf '%s\n' "$name" >> "${0%/*}/counts" || exit 3
PATH=${PATH#*:}
export PATH
exec "$name" "$@"
COUNTER
chmod +x "$T/counter" || exit 1
for helper in date grep jq od tr dirname mkdir tee cat; do
  ln -s "$T/counter" "$T/count/$helper" || exit 1
done
cat > "$T/scripts/hooks/quiet.sh" <<'QUIET' || exit 1
IFS= read -r line || :
printf x >> "$CLAUDE_PROJECT_DIR/visited"
QUIET
count_helpers() {
  local title="$1" payload="$2" skip="$3" logged="$4" answer initial limit=0
  initial="$(rows)"
  : > "$T/count/counts" || exit 1
  : > "$T/visited" || exit 1
  if [ "$logged" -eq 1 ] && [ "${BASH_VERSINFO[0]}" -lt 5 ]; then limit=7; fi
  if answer="$(PATH="$T/count:$PATH" RUN_HOOK_CHAIN_SKIP_LOG="$skip" bash "$T/.codex/run-hook.sh" --sandbox \
      quiet.sh+quiet.sh+quiet.sh+quiet.sh+quiet.sh <<< "$payload" 2>&1)" &&
     [ -z "$answer" ] && [ "$(cat "$T/visited")" = xxxxx ] && [ "$(rows)" -eq "$((initial + logged))" ] &&
     awk -v clocks="$limit" -v logged="$logged" '
       { n[$0]++ }
       END {
         exit !(n["jq"] >= 1 && n["jq"] <= 1 + logged && n["cat"] <= 1 &&
                n["date"] <= clocks && n["od"] <= logged && n["tee"] <= logged &&
                !n["grep"] && !n["tr"] && !n["dirname"] && !n["mkdir"])
       }' "$T/count/counts"; then
    ok "$title runs all five checks within the helper limits"
  else bad "$title helper counts ($(sort "$T/count/counts" | uniq -c))"; fi
}
count_helpers "logged call" "$PRE" "" 1
count_helpers "skipped log" "$PRE" 1 0
count_helpers "absent call id" '{"hook_event_name":"PreToolUse"}' "" 0
count_helpers "invalid call id" '{"tool_use_id":"call_1\n"}' "" 0
count_helpers "after the call" '{"hook_event_name":"PostToolUse","tool_use_id":"post"}' "" 0

STDIN="${PRE/00000000-0000-4000-8000-000000000001/sess-1}" run allow.sh >/dev/null
check "a made-up session id is a test row without the test variables" '.origin == "test"'
STDIN="${PRE/call_abc123/c1}" run allow.sh >/dev/null
check "a made-up call id is a test row" '.origin == "test"'
STDIN="${PRE/00000000-0000-4000-8000-000000000001/20261231_010203_ab12cd}" run allow.sh >/dev/null
check "a Hermes session id stays a production row" '.origin == "production"'

cat > "$T/scripts/hooks/memo.sh" <<'EOF'
cat >/dev/null
[ -z "${RS_GLOB_MEMO+x}" ] || exit 2
EOF
RS_GLOB_MEMO=planted GUARD_UNWRAP_DEPTH=1 run memo.sh >/dev/null
check "a check never starts with a remembered glob list from outside the call" '.members[0].outcome == "allow"'

mkdir -p "$T/.git/worktrees/linked" "$T/linked/.codex" "$T/linked/scripts/hooks" || exit 1
printf 'gitdir: %s\n' "$T/.git/worktrees/linked" > "$T/linked/.git"
: > "$T/scripts/hooks/run-hook-with-bash.js"
cp "$T/.codex/run-hook.sh" "$T/.codex/codex-hook-adapter.sh" "$T/linked/.codex/" || exit 1
cp "$T/scripts/hooks/allow.sh" "$T/linked/scripts/hooks/" || exit 1
before="$(rows)"
printf '%s' "$PRE" | bash "$T/linked/.codex/run-hook.sh" --sandbox allow.sh >/dev/null 2>&1
is "$(rows)" "$((before + 1))" "a run in a linked worktree logs into the primary checkout"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
