#!/usr/bin/env bash
# Promise: Codex checks receive the project and input for this call and return the right decision.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HOOKS="$(cd "$(dirname "$0")" && pwd)"
WRAPPER="$HOOKS/../../.codex/run-hook.sh"
ADAPTER="$HOOKS/../../.codex/codex-hook-adapter.sh"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

[ -f "$WRAPPER" ] || { echo "wrapper not found: $WRAPPER" >&2; exit 1; }
[ -f "$ADAPTER" ] || { echo "adapter not found: $ADAPTER" >&2; exit 1; }

. "$HOOKS/../lib/prim.sh"
scratch="$(tmpdir)" || exit 1
trap 'rm -rf "$scratch"' EXIT
T="$scratch/project with spaces"
mkdir -p "$T/.codex" "$T/scripts/hooks" || exit 1
cp "$WRAPPER" "$ADAPTER" "$T/.codex/" || exit 1
TC="$(cd "$T" && pwd)" || exit 1

SCHEMAS="$HOOKS/fixtures/codex-hook-schemas"
SCHEMA_CHECK="$HOOKS/../himmel/testlib-schema-lite.mjs"

refusal_text() {
  local schema="$SCHEMAS/pre-tool-use.command.output.schema.json"
  [ "$1" != PermissionRequest ] || schema="$SCHEMAS/permission-request.command.output.schema.json"
  printf '%s' "$2" > "$T/answer.json"
  node "$SCHEMA_CHECK" "$schema" "$T/answer.json" >/dev/null 2>&1 || return 1
  jq -er --arg ev "$1" '.hookSpecificOutput | select(.hookEventName == $ev)
    | if $ev == "PermissionRequest" then select(.decision.behavior == "deny") | .decision.message
      else select(.permissionDecision == "deny") | .permissionDecisionReason end' "$T/answer.json"
}

cat > "$T/scripts/hooks/dummy.sh" <<'EOF'
read -r line || true
echo "PROJDIR=[$CLAUDE_PROJECT_DIR]"
echo "STDIN=[$line]"
exit 0
EOF
sout="$(printf 'fromstdin\n' | bash "$T/.codex/run-hook.sh" dummy.sh 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ]; then ok "non-block -> adapter exits 0 (proceeds cleanly)"; else bad "non-block -> adapter exits 0 (got $rc)"; fi
if [ -z "$sout" ]; then ok "non-block guardrail stdout NOT forwarded to Codex stdout (swallowed)"; else bad "non-block stdout must not reach Codex stdout ($sout)"; fi
out="$(printf 'fromstdin\n' | bash "$T/.codex/run-hook.sh" dummy.sh 2>&1)"; rc=$?
case "$out" in
  *"PROJDIR=[$TC]"*) ok "CLAUDE_PROJECT_DIR derived from wrapper location + exported (advisory stderr)";;
  *) bad "CLAUDE_PROJECT_DIR derived ($out)";;
esac
case "$out" in
  *"STDIN=[fromstdin]"*) ok "stdin forwarded to the guardrail (advisory stderr)";;
  *) bad "stdin forwarded ($out)";;
esac

relative="$(cd "$scratch" && bash 'project with spaces/.codex/run-hook.sh' --sandbox dummy.sh <<<'{}' 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$relative" = "PROJDIR=[$TC]"$'\n''STDIN=[{"himmel_lane":"codex"}]' ]; then
  ok "a relative wrapper path with spaces finds its own project"
else bad "relative wrapper path with spaces (rc=$rc, out=$relative)"; fi

fout="$(printf 'fromstdin\n' | bash "$T/.codex/run-hook.sh" --sandbox dummy.sh 2>&1)"; frc=$?
if [ "$frc" -eq 0 ]; then ok "explicit --sandbox flag -> adapter exits 0 (proceeds cleanly)"; else bad "explicit --sandbox flag -> adapter exits 0 (got $frc)"; fi
case "$fout" in
  *"STDIN=[fromstdin]"*) ok "explicit --sandbox flag still forwards stdin";;
  *) bad "explicit --sandbox flag still forwards stdin ($fout)";;
esac

lout="$(printf 'fromstdin\n' | bash "$T/.codex/run-hook.sh" --sandbox --lifecycle dummy.sh 2>&1)"; lrc=$?
if [ "$lrc" -eq 0 ]; then ok "--lifecycle flag -> adapter exits 0 (proceeds cleanly)"; else bad "--lifecycle flag -> adapter exits 0 (got $lrc)"; fi
case "$lout" in
  *"STDIN=[fromstdin]"*) ok "--lifecycle flag is stripped, not passed to the guardrail";;
  *) bad "--lifecycle flag is stripped, not passed to the guardrail ($lout)";;
esac
pout="$(printf '{}\n' | bash "$T/.codex/run-hook.sh" --sandbox --lifecycle nonexistent-guardrail.sh 2>&1)"; prc=$?
if [ "$prc" -eq 1 ]; then ok "--lifecycle adapter precondition -> honest rc 1"; else bad "--lifecycle adapter precondition -> honest rc 1 (got $prc)"; fi
if grepq "$pout" -F -e 'permissionDecision'; then
  bad "--lifecycle adapter precondition must not emit a deny envelope ($pout)"
else ok "--lifecycle adapter precondition emits no deny envelope"; fi
iout="$(printf '{}\n' | HIMMEL_CODEX_HOOK_LIFECYCLE=1 bash "$T/.codex/run-hook.sh" --sandbox nonexistent-guardrail.sh 2>&1)"; irc=$?
if [ "$irc" -eq 0 ] && grepq "$iout" -F -e '"permissionDecision":"deny"'; then
  ok "inherited HIMMEL_CODEX_HOOK_LIFECYCLE does not promote a gate hook"
else bad "inherited HIMMEL_CODEX_HOOK_LIFECYCLE promoted a gate hook (rc=$irc, out=$iout)"; fi

cat > "$T/scripts/hooks/allowdummy.sh" <<'EOF'
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","updatedInput":{"command":"rtk git status"},"permissionDecisionReason":"safe"}}'
exit 0
EOF
aout="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}' | bash "$T/.codex/run-hook.sh" --sandbox allowdummy.sh 2>/dev/null)"; arc=$?
if [ "$arc" -eq 0 ] && [ -z "$aout" ]; then ok "allow/updatedInput envelope swallowed (empty stdout, rc 0)"; else bad "allow envelope must be swallowed (rc=$arc, out=$aout)"; fi

cat > "$T/scripts/hooks/denyspace.sh" <<'EOF'
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision": "deny"}}'
exit 0
EOF
cat > "$T/scripts/hooks/denytab.sh" <<'EOF'
cat >/dev/null
printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":\t"deny"}}\n'
exit 0
EOF
dsout="$(printf '{"hook_event_name":"PreToolUse"}\n' | bash "$T/.codex/run-hook.sh" --sandbox denyspace.sh)"; dsrc=$?
if [ "$dsrc" -eq 0 ]; then ok "stdout deny (space after colon) -> wrapper exits 0"; else bad "stdout deny (space after colon) -> wrapper exits 0 (got $dsrc)"; fi
case "$dsout" in
  *'"permissionDecision":"deny"'*) ok "stdout deny (space after colon) is detected, not swallowed";;
  *) bad "stdout deny (space after colon) must be detected, not swallowed ($dsout)";;
esac
dtout="$(printf '{"hook_event_name":"PreToolUse"}\n' | bash "$T/.codex/run-hook.sh" --sandbox denytab.sh)"; dtrc=$?
if [ "$dtrc" -eq 0 ]; then ok "stdout deny (tab after colon) -> wrapper exits 0"; else bad "stdout deny (tab after colon) -> wrapper exits 0 (got $dtrc)"; fi
case "$dtout" in
  *'"permissionDecision":"deny"'*) ok "stdout deny (tab after colon) is detected, not swallowed";;
  *) bad "stdout deny (tab after colon) must be detected, not swallowed ($dtout)";;
esac

cat > "$T/scripts/hooks/blocker.sh" <<'EOF'
read -r line || true
echo "blocking-reason-xyz" >&2
exit 2
EOF
bout="$(printf '{"hook_event_name":"PermissionRequest"}\n' | bash "$T/.codex/run-hook.sh" blocker.sh)"; brc=$?
if [ "$brc" -eq 0 ]; then ok "block -> wrapper exits 0 (decision is in stdout JSON)"; else bad "block -> wrapper exits 0 (got $brc)"; fi
if refusal_text PermissionRequest "$bout" >/dev/null; then ok "block -> a refusal in Codex's form for a permission request"
else bad "block -> a refusal in Codex's form for a permission request ($bout)"; fi
case "$bout" in
  *"blocking-reason-xyz"*) ok "block -> guardrail stderr becomes the deny reason";;
  *) bad "block -> guardrail stderr becomes the deny reason ($bout)";;
esac
case "$bout" in
  *'"hookEventName":"PermissionRequest"'*) ok "block -> hookEventName mirrors the inbound event";;
  *) bad "block -> hookEventName mirrors the inbound event ($bout)";;
esac

pout="$(printf '{"hook_event_name":"PostToolUse"}\n' | bash "$T/.codex/run-hook.sh" blocker.sh)"; prc=$?
if [ "$prc" -eq 0 ]; then ok "PostToolUse exit-2 -> wrapper exits 0 (signal is in stdout JSON)"; else bad "PostToolUse exit-2 -> wrapper exits 0 (got $prc)"; fi
case "$pout" in
  *'"hookEventName":"PostToolUse"'*) ok "PostToolUse exit-2 -> hookEventName mirrors PostToolUse";;
  *) bad "PostToolUse exit-2 -> hookEventName mirrors PostToolUse ($pout)";;
esac
case "$pout" in
  *'"additionalContext"'*) ok "PostToolUse exit-2 -> surfaces additionalContext";;
  *) bad "PostToolUse exit-2 -> surfaces additionalContext ($pout)";;
esac
case "$pout" in
  *permissionDecision*) bad "PostToolUse exit-2 -> must NOT emit a permission decision ($pout)";;
  *) ok "PostToolUse exit-2 -> no bogus permissionDecision";;
esac
case "$pout" in
  *"blocking-reason-xyz"*) ok "PostToolUse exit-2 -> guardrail stderr becomes the additionalContext reason";;
  *) bad "PostToolUse exit-2 -> guardrail stderr becomes the additionalContext reason ($pout)";;
esac

ssout="$(printf '{"hook_event_name":"SessionStart"}\n' | bash "$T/.codex/run-hook.sh" blocker.sh)"; ssrc=$?
if [ "$ssrc" -eq 0 ]; then ok "SessionStart exit-2 -> wrapper exits 0"; else bad "SessionStart exit-2 -> wrapper exits 0 (got $ssrc)"; fi
case "$ssout" in
  *'"hookEventName":"SessionStart"'*) ok "SessionStart exit-2 -> hookEventName mirrors SessionStart";;
  *) bad "SessionStart exit-2 -> hookEventName mirrors SessionStart ($ssout)";;
esac
case "$ssout" in
  *'"additionalContext"'*"blocking-reason-xyz"*) ok "SessionStart exit-2 -> guardrail stderr becomes the additionalContext reason";;
  *) bad "SessionStart exit-2 -> guardrail stderr becomes the additionalContext reason ($ssout)";;
esac
case "$ssout" in
  *permissionDecision*) bad "SessionStart exit-2 -> must NOT emit a permission decision ($ssout)";;
  *) ok "SessionStart exit-2 -> no bogus permissionDecision";;
esac

upout="$(printf '{"hook_event_name":"UserPromptSubmit"}\n' | bash "$T/.codex/run-hook.sh" blocker.sh)"
case "$upout" in
  *'"hookEventName":"UserPromptSubmit"'*) ok "UserPromptSubmit exit-2 -> hookEventName mirrors UserPromptSubmit";;
  *) bad "UserPromptSubmit exit-2 -> hookEventName mirrors UserPromptSubmit ($upout)";;
esac

unkout="$(printf '{"hook_event_name":"BogusEvent"}\n' | bash "$T/.codex/run-hook.sh" blocker.sh)"; unkrc=$?
if [ "$unkrc" -eq 0 ]; then ok "unknown-event exit-2 -> wrapper exits 0"; else bad "unknown-event exit-2 -> wrapper exits 0 (got $unkrc)"; fi
case "$unkout" in
  *'"hookEventName":"PostToolUse"'*) ok "unknown-event exit-2 -> normalised to PostToolUse";;
  *) bad "unknown-event exit-2 -> normalised to PostToolUse ($unkout)";;
esac
case "$unkout" in
  *'"BogusEvent"'*) bad "unknown-event exit-2 -> must NOT echo the raw event string ($unkout)";;
  *) ok "unknown-event exit-2 -> raw event string not echoed";;
esac
case "$unkout" in
  *permissionDecision*) bad "unknown-event exit-2 -> must NOT emit a permission decision ($unkout)";;
  *) ok "unknown-event exit-2 -> no bogus permissionDecision";;
esac

nout="$(printf '' | bash "$T/.codex/run-hook.sh" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$nout" '"permissionDecision":"deny"'; then
  ok "missing script name -> fail-closed deny (rc 0)"
else bad "missing script name -> fail-closed deny (rc=$rc, out=$nout)"; fi
gout="$(printf '{}' | bash "$T/.codex/run-hook.sh" nonexistent-guardrail.sh 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$gout" '"permissionDecision":"deny"'; then
  ok "missing guardrail file -> fail-closed deny (rc 0)"
else bad "missing guardrail file -> fail-closed deny (rc=$rc, out=$gout)"; fi
uout="$(printf '{}' | env -u CLAUDE_PROJECT_DIR bash "$T/.codex/codex-hook-adapter.sh" somehook.sh 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grepq "$uout" '"permissionDecision":"deny"'; then
  ok "unset CLAUDE_PROJECT_DIR -> fail-closed deny (rc 0)"
else bad "unset CLAUDE_PROJECT_DIR -> fail-closed deny (rc=$rc, out=$uout)"; fi

CHAIN_LOG="$TC/chain.log"
export CHAIN_LOG
mk_member() {
  local f="$T/scripts/hooks/$1"; shift
  {
    printf 'cat >/dev/null\n'
    # shellcheck disable=SC2016
    printf 'printf %%s%%s "%s" " " >> "$CHAIN_LOG"\n' "${f##*/}"
    printf '%s\n' "$@"
  } > "$f"
}
mk_member c1.sh 'exit 0'
mk_member c2.sh 'exit 0'
mk_member c3.sh 'exit 0'
mk_member cdeny.sh 'echo "chain-deny-reason-xyz" >&2' 'exit 2'
mk_member cdenyjson.sh 'printf %s "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\"}}"' 'exit 0'
mk_member cblanks.sh 'printf "{\"hookSpecificOutput\":{\"permissionDecision\" \t: \t\"deny\"}}\n"'
mk_member callow.sh 'printf %s "{\"hookSpecificOutput\":{\"permissionDecision\":\"allow\"}}"' 'exit 0'
mk_member cinfo.sh 'echo "informational" >&2' 'exit 7'
mk_member cctxa.sh 'echo CTX-A' 'exit 0'
mk_member cctxb.sh 'echo CTX-B' 'exit 0'

run_chain() {
    : > "$CHAIN_LOG"
    local chain="$1"; shift
    cout="$(printf '%s' "${CHAIN_STDIN:-{\}}" | bash "$T/.codex/run-hook.sh" "$@" --sandbox "$chain" 2>/dev/null)"; crc=$?
    clog="$(cat "$CHAIN_LOG")"
}

run_chain 'c1.sh+c2.sh+c3.sh'
if [ "$crc" -eq 0 ] && [ "$clog" = "c1.sh c2.sh c3.sh " ]; then
  ok "chain runs every member in declared order"
else bad "chain runs every member in declared order (rc=$crc, log='$clog')"; fi
if [ -z "$cout" ]; then ok "clean chain emits nothing on Codex stdout"
else bad "clean chain emits nothing on Codex stdout (out=$cout)"; fi

run_chain 'c1.sh+cdeny.sh+c3.sh'
if [ "$crc" -eq 0 ] && grepq "$cout" '"permissionDecision":"deny"' && grepq "$cout" 'chain-deny-reason-xyz'; then
  ok "chain exit-2 member -> deny carrying THAT member's reason"
else bad "chain exit-2 member -> deny carrying that member's reason (rc=$crc, out=$cout)"; fi
if [ "$clog" = "c1.sh cdeny.sh " ]; then ok "chain short-circuits after the first deny"
else bad "chain short-circuits after the first deny (log='$clog')"; fi

run_chain 'c1.sh+cdenyjson.sh+c3.sh'
if [ "$crc" -eq 0 ] && grepq "$cout" '"permissionDecision":"deny"' && [ "$clog" = "c1.sh cdenyjson.sh " ]; then
  ok "chain stdout-deny member short-circuits like exit 2"
else bad "chain stdout-deny member short-circuits like exit 2 (rc=$crc, log='$clog', out=$cout)"; fi

run_chain 'c1.sh+cblanks.sh+c3.sh'
if [ "$crc" -eq 0 ] && [ "$clog" = "c1.sh cblanks.sh " ] &&
   jq -e '.hookSpecificOutput | .permissionDecision == "deny" and
     .permissionDecisionReason == "{\"hookSpecificOutput\":{\"permissionDecision\" \t: \t\"deny\"}}"' <<< "$cout" >/dev/null; then
  ok "a JSON refusal with blanks on both sides of the colon keeps its text and stops the chain"
else bad "JSON refusal with blanks on both sides (rc=$crc, log='$clog', out=$cout)"; fi

run_chain 'callow.sh+c2.sh'
if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "callow.sh c2.sh " ]; then
  ok "chain allow envelope swallowed, later members still run"
else bad "chain allow envelope swallowed, later members still run (rc=$crc, log='$clog', out=$cout)"; fi

run_chain 'cinfo.sh+c2.sh'
if [ "$crc" -eq 0 ] && grepq "$cout" -F -e '"permissionDecision":"deny"' && grepq "$cout" -F -e 'no verdict from cinfo.sh (exit 7)' && [ "$clog" = "cinfo.sh c2.sh " ]; then
  ok "chain member with another exit code refuses the call, named, after the later members ran"
else bad "chain member with another exit code refuses the call, named (rc=$crc, log='$clog', out=$cout)"; fi

run_chain 'c1.sh+nonexistent-guardrail.sh+c3.sh'
if [ "$crc" -eq 0 ] && grepq "$cout" '"permissionDecision":"deny"' && [ -z "$clog" ]; then
  ok "chain with a missing member denies before running any member"
else bad "chain with a missing member denies before running any member (rc=$crc, log='$clog', out=$cout)"; fi

for badchain in 'c1.sh++c2.sh' '+c1.sh' 'c1.sh+' 'c1.sh,c2.sh'; do
  run_chain "$badchain"
  if [ "$crc" -eq 0 ] && grepq "$cout" '"permissionDecision":"deny"' && [ -z "$clog" ]; then
    ok "malformed chain '$badchain' -> fail-closed deny, nothing ran"
  else bad "malformed chain '$badchain' -> fail-closed deny (rc=$crc, log='$clog', out=$cout)"; fi
done

for badname in '' ' ' '+' '++' '.' '..'; do
  dout="$(printf '{}' | CLAUDE_PROJECT_DIR="$TC" bash "$T/.codex/codex-hook-adapter.sh" "$badname" 2>/dev/null)"; drc=$?
  if [ "$drc" -eq 0 ] && grepq "$dout" '"permissionDecision":"deny"'; then
    ok "degenerate chain name '$badname' -> fail-closed deny"
  else bad "degenerate chain name '$badname' -> fail-closed deny (rc=$drc, out=$dout)"; fi
done

mk_member cstdin1.sh 'exit 0'
mk_member cstdin2.sh 'exit 0'
cat > "$T/scripts/hooks/cstdin1.sh" <<'MEMBER'
read -r line || true
printf '%s' "S1=[$line] " >> "$CHAIN_LOG"
exit 0
MEMBER
cat > "$T/scripts/hooks/cstdin2.sh" <<'MEMBER'
read -r line || true
printf '%s' "S2=[$line] " >> "$CHAIN_LOG"
exit 0
MEMBER
CHAIN_STDIN='payload-xyz' run_chain 'cstdin1.sh+cstdin2.sh'
if grepq "$clog" -F -e 'S1=[payload-xyz]' && grepq "$clog" -F -e 'S2=[payload-xyz]'; then
  ok "chain replays the hook payload to every member"
else bad "chain replays the hook payload to every member (log='$clog')"; fi

cat > "$T/scripts/hooks/bytes.sh" <<'MEMBER'
cat >> "$CHAIN_LOG" || exit 3
printf '|' >> "$CHAIN_LOG" || exit 3
exit 1
MEMBER
check_default_event() {
  local title="$1" payload="$2" expected="$3"
  CHAIN_STDIN="$payload" run_chain 'bytes.sh+bytes.sh'
  if [ "$crc" -eq 0 ] && [ "$clog" = "$expected|$expected|" ] &&
     jq -e '.hookSpecificOutput == {hookEventName:"PreToolUse",permissionDecision:"deny",
       permissionDecisionReason:"no verdict from bytes.sh (exit 1), bytes.sh (exit 1); the call was not run. Try it once more, then tell the chief"}' <<< "$cout" >/dev/null; then
    ok "$title reaches both checks byte for byte and an exit 1 refuses the call"
  else bad "$title (rc=$crc, log='$clog', out=$cout)"; fi
}
broken=$'  unreadable\t{\n"hook_event_name":"PostToolUse"  '
check_default_event "unreadable input" "$broken" "$broken"
check_default_event "input without an event" '{ "tool_name": "Bash", "himmel_lane":"old" }' '{"tool_name":"Bash","himmel_lane":"codex"}'

: > "$CHAIN_LOG"
lcout="$(printf '%s' '{"hook_event_name":"SessionStart"}' | bash "$T/.codex/run-hook.sh" --sandbox --lifecycle 'cctxa.sh+cctxb.sh' 2>/dev/null)"; lcrc=$?
if [ "$lcrc" -eq 0 ] && grepq "$lcout" -F -e 'CTX-A\nCTX-B' && grepq "$lcout" -F -e 'additionalContext' && ! grepq "$lcout" -F -e 'permissionDecision'; then
  ok "--lifecycle chain joins every member's context in order, no deny envelope"
else bad "--lifecycle chain joins every member's context in order (rc=$lcrc, out=$lcout)"; fi

PRE_EV='{"hook_event_name":"PreToolUse"}'
mk_member cfail.sh 'echo "fail-output-xyz" >&2' 'exit 1'
mk_member ckilled.sh 'kill -KILL $$'
mk_member cmissing.sh 'no_such_program_here' 'exit $?'
mk_member auto-arm-on-cap.sh 'exit 1'
mk_member guard-worker-context-handoff.sh 'exit 1'
mk_member clong.sh 'printf "long-reason-start " >&2' 'head -c 200000 /dev/zero | tr "\000" x >&2' 'exit 2'

for row in 'cfail.sh|exit 1|ends with an error' 'ckilled.sh|exit 137|is killed' 'cmissing.sh|exit 127|calls a missing program'; do
  IFS='|' read -r member code what <<< "$row"
  for ev in PreToolUse PermissionRequest; do
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$member"
    if [ "$crc" -eq 0 ] && text="$(refusal_text "$ev" "$cout")" && grepq "$text" -F -e "no verdict from $member ($code); the call was not run."; then
      ok "no verdict, Codex: a single check that $what refuses a $ev and is named"
    else bad "no verdict, Codex: a single check that $what refuses a $ev and is named (rc=$crc, out=$cout)"; fi
  done
done

CHAIN_STDIN="$PRE_EV" run_chain 'cfail.sh+c2.sh+ckilled.sh'
if grepq "$cout" -F -e 'no verdict from cfail.sh (exit 1), ckilled.sh (exit 137)' && grepq "$cout" -F -e 'fail-output-xyz' &&
   [ "$clog" = "cfail.sh c2.sh ckilled.sh " ]; then
  ok "no verdict, Codex: every failed check is named, with what it printed, and the others still run"
else bad "no verdict, Codex: every failed check is named (log='$clog', out=$cout)"; fi

CHAIN_STDIN="$PRE_EV" run_chain 'cfail.sh+cdeny.sh+c3.sh'
if grepq "$cout" -F -e '"permissionDecisionReason":"chain-deny-reason-xyz"' && [ "$clog" = "cfail.sh cdeny.sh " ]; then
  ok "no verdict, Codex: a check that refuses after a failed one gives the answer"
else bad "no verdict, Codex: a check that refuses after a failed one gives the answer (log='$clog', out=$cout)"; fi

CHAIN_STDIN="$PRE_EV" run_chain clong.sh
if printf '%s' "$cout" | jq -e '.hookSpecificOutput | .permissionDecision == "deny"
    and (.permissionDecisionReason | startswith("long-reason-start x") and endswith("x [shortened]") and length < 8100)' >/dev/null 2>&1; then
  ok "a refusal of 200,000 characters arrives, shortened"
else bad "a refusal of 200,000 characters arrives, shortened (rc=$crc, ${#cout} characters: ${cout:0:200})"; fi

mk_member ctwolines.sh 'printf "%s\n" "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":" "\"deny\",\"permissionDecisionReason\":\"two lines\"}}"'
mk_member cescaped.sh 'printf "%s\n" "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"\\u0070ermissionDecision\":\"d\\u0065ny\",\"permissionDecisionReason\":\"escaped words\"}}"'
mk_member cmarked.sh 'printf "\357\273\277%s\n" "{\"decision\":\"block\",\"reason\":\"behind a mark\"}"'
mk_member cbehind.sh 'printf "a warning without an end" >&2' 'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"behind a warning\"}"'
for row in 'ctwolines.sh|two lines' 'cescaped.sh|escaped words' 'cmarked.sh|behind a mark' 'cbehind.sh|behind a warning'; do
  CHAIN_STDIN="$PRE_EV" run_chain "${row%%|*}+c2.sh"
  if text="$(refusal_text PreToolUse "$cout")" && grepq "$text" -F -e "${row#*|}" && [ "$clog" = "${row%%|*} " ]; then
    ok "a refusal is read as the shared runner reads it: ${row#*|}"
  else bad "a refusal is read as the shared runner reads it: ${row#*|} (rc=$crc, log='$clog', out=$cout)"; fi
done

mk_member clate.sh '(sleep 0.3; echo "late text") &' 'echo "the real reason" >&2' 'exit 2'
mk_member clatestderr.sh '(sleep 0.3; echo "late text" >&2) &' 'echo "the real reason" >&2' 'exit 2'
mk_member auto-arm-on-cap.sh '(sleep 0.3; echo "late text") &' 'echo "the real reason" >&2' 'exit 2'
for row in PreToolUse:clate.sh PreToolUse:clatestderr.sh PermissionRequest:clate.sh PostToolUse:clate.sh PostToolUse:clatestderr.sh PreToolUse:auto-arm-on-cap.sh; do
  ev="${row%%:*}" member="${row#*:}"
  CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$member"
  case "$ev" in
    PostToolUse) text="$(jq -er '.hookSpecificOutput | select(.hookEventName == "PostToolUse") | .additionalContext' <<< "$cout")" || text="" ;;
    *) text="$(refusal_text "$ev" "$cout")" || text="" ;;
  esac
  if grepq "$text" -F -x -e 'the real reason' && ! grepq "$text" -F -e 'no verdict'; then ok "$ev, $member: a child that writes after the check has ended changes no answer"
  else bad "$ev, $member: a child that writes after the check has ended changes no answer (out=$cout)"; fi
done
mk_member auto-arm-on-cap.sh 'exit 1'
mk_member clatehint.sh '(sleep 0.3; echo "helper finished") &' 'echo "{\"systemMessage\":\"a hint\"}"'
mk_member clatecut.sh '(sleep 0.3; echo "{\"decision\":") &' 'exit 0'
mk_member clatenested.sh '(sleep 0.3; echo "{\"more\":{\"decision\":") &' 'exit 0'
mk_member clatehintcut.sh '(sleep 0.3; echo "{\"decision\":") &' 'echo "{\"systemMessage\":\"a hint\"}"'
mk_member clatecut2.sh '(sleep 0.3; echo "helper finished") &' 'printf "%s" "{\"decision\":"'
mk_member clatedeny.sh '(sleep 0.3; echo "helper finished") &' 'echo "{\"decision\":\"\\u0062lock\",\"reason\":\"the real reason\"}"'
for ev in PreToolUse PermissionRequest; do
  CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain clatehint.sh+c2.sh
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "clatehint.sh c2.sh " ]; then ok "$ev: a complete answer stays complete when a child writes after it"
  else bad "$ev: a complete answer stays complete when a child writes after it (rc=$crc, log='$clog', out=$cout)"; fi
  for row in 'clatecut.sh|no verdict from clatecut.sh' 'clatecut2.sh|no verdict from clatecut2.sh' 'clatenested.sh|no verdict from clatenested.sh' 'clatehintcut.sh|no verdict from clatehintcut.sh' 'clatedeny.sh|the real reason'; do
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "${row%%|*}"
    if text="$(refusal_text "$ev" "$cout")" && grepq "$text" -F -e "${row#*|}"; then ok "$ev, ${row%%|*}: refused, also with a child that writes late"
    else bad "$ev, ${row%%|*}: refused, also with a child that writes late (rc=$crc, out=$cout)"; fi
  done
done

mk_member cbothlong.sh 'echo "the reason on stdout"' 'head -c 20000 /dev/zero | tr "\000" x >&2' 'exit 2'
mk_member cbothlong2.sh 'echo "the reason on stderr" >&2' 'head -c 20000 /dev/zero | tr "\000" x' 'exit 2'
mk_member cblanks.sh 'echo "the reason on stdout"' 'printf "%9000s\n" "" >&2' 'exit 2'
mk_member cblanks2.sh 'echo "the reason on stderr" >&2' 'printf "%9000s\n" ""' 'exit 2'
mk_member cblanks3.sh 'printf "%9000s%s\n" "" "the reason behind blanks"' 'head -c 20000 /dev/zero | tr "\000" x >&2' 'exit 2'
for ev in PreToolUse PermissionRequest; do
  for row in 'cbothlong.sh|the reason on stdout' 'cbothlong2.sh|the reason on stderr' 'cblanks.sh|the reason on stdout' 'cblanks2.sh|the reason on stderr' 'cblanks3.sh|the reason behind blanks'; do
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "${row%%|*}"
    if text="$(refusal_text "$ev" "$cout")" && grepq "$text" -F -e "${row#*|}" && [ "${#text}" -lt 8100 ]; then ok "$ev, ${row#*|}: a long other output does not push it out"
    else bad "$ev, ${row#*|}: a long other output does not push it out (${cout:0:200})"; fi
  done
done

mk_member cnan.sh 'echo "{\"systemMessage\":NaN}"'
mk_member cplus.sh 'echo "{\"flag\":+1}"'
mk_member czero.sh 'echo "{\"flag\":01}"'
mk_member cpoint.sh 'echo "{\"flag\":1.}"'
mk_member ccut.sh 'printf "%s" "{\"hookSpecificOutput\":{\"permissionDecision\":\"de"'
mk_member ccutspaced.sh 'printf "\n  %s" "{\"decision\":"' 'echo "a warning" >&2'
mk_member cextra.sh 'printf "%s\n" "{\"systemMessage\":\"one\"}" "and more"'
mk_member cnbsp.sh 'printf "%s\302\240\n" "{\"systemMessage\":\"a hint\"}"'
mk_member cquotes.sh 'printf "%s\n" "{\"systemMessage\":\"the word permissionDecision and the word deny\"}"'
mk_member ctext.sh 'echo "a text with { in it"'
mk_member clist.sh 'echo "[1, 2"'
mk_member cblank.sh 'printf "\n  \n"'
mk_member cbrace2.sh 'echo "{a,b} is a word of the shell"'
mk_member cindent.sh 'printf "%300s%s\n" "" "a text with { behind a long indent"'
mk_member ccutindent.sh 'printf "%300s%s" "" "{\"decision\":"'
for ev in PreToolUse PermissionRequest; do
  for member in ccut.sh ccutspaced.sh ccutindent.sh cextra.sh cnan.sh cplus.sh czero.sh cpoint.sh; do
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$member+c2.sh"
    if text="$(refusal_text "$ev" "$cout")" && grepq "$text" -F -e "no verdict from $member (its answer is not complete); the call was not run." && [ "$clog" = "$member c2.sh " ]; then
      ok "$ev, $member: an answer that breaks off is no answer, and the check is named"
    else bad "$ev, $member: an answer that breaks off is no answer (rc=$crc, log='$clog', out=$cout)"; fi
  done
  for member in callow.sh cnbsp.sh cquotes.sh ctext.sh clist.sh cblank.sh cbrace2.sh cindent.sh; do
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$member+c2.sh"
    if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member c2.sh " ]; then ok "$ev, $member: a complete answer and a plain text let the call run"
    else bad "$ev, $member: a complete answer and a plain text let the call run (rc=$crc, log='$clog', out=$cout)"; fi
  done
done
CHAIN_STDIN='{"hook_event_name":"PostToolUse"}' run_chain ccut.sh
if [ "$crc" -eq 0 ] && [ -z "$cout" ]; then ok "after a tool call an answer that breaks off changes nothing"
else bad "after a tool call an answer that breaks off changes nothing (rc=$crc, out=$cout)"; fi

command -v timeout >/dev/null 2>&1 || timeout() { shift; "$@"; }
big='head -c 1000000 /dev/zero | tr "\000" x'
mk_member cbigtext.sh "$big"
mk_member cbigremark.sh "$big >&2"
mk_member cbigallow.sh 'printf "%s" "{\"systemMessage\":\""' "$big" 'printf "\"}\n"'
mk_member cbigtwo.sh "$big >&2" 'exit 2'
mk_member cbigdeny.sh 'printf "%s" "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\""' "$big" 'printf "\"}}\n"'
for row in PreToolUse:cbigtext.sh: PreToolUse:cbigremark.sh: PreToolUse:cbigallow.sh: PreToolUse:cbigtwo.sh:deny PreToolUse:cbigdeny.sh:deny \
  PermissionRequest:cbigremark.sh: PermissionRequest:cbigtwo.sh:deny PermissionRequest:cbigdeny.sh:deny PostToolUse:cbigtwo.sh:context; do
  IFS=: read -r ev member want <<< "$row"
  : > "$CHAIN_LOG"
  began="$(node -p 'Date.now()')"
  cout="$(TIMEFORMAT='%U %S'; { time timeout 20 bash "$T/.codex/run-hook.sh" --sandbox "$member" 2>/dev/null <<< "{\"hook_event_name\":\"$ev\"}"; } 2> "$T/big-time")"; crc=$?
  passed_ms=$(($(node -p 'Date.now()') - began)); right=0
  took="$(awk 'NF == 2 { gsub(",", "."); printf "%d", ($1 + $2) * 1000 }' "$T/big-time")"; took="${took:-99999}"
  case "$want" in
    deny) text="$(refusal_text "$ev" "$cout")" && [ -n "$text" ] && right=1 ;;
    context) jq -e --arg ev "$ev" '.hookSpecificOutput | .hookEventName == $ev and (.additionalContext | length) == 1000000' <<< "$cout" >/dev/null 2>&1 && right=1 ;;
    *) [ -z "$cout" ] && right=1 ;;
  esac
  if [ "$right" -eq 1 ] && [ "$crc" -eq 0 ] && [ "$took" -le 5000 ]; then ok "an answer of a million characters, $ev, $member: right, $took ms of computing, $passed_ms ms in all"
  else bad "an answer of a million characters, $ev, $member (rc=$crc, $took ms of computing, $passed_ms ms in all, ${#cout} characters: ${cout:0:160})"; fi
done

RUNNER="$HOOKS/run-hook-with-bash.js"
mkdir -p "$T/home"
while IFS='|' read -r what in_codex in_claude body; do
  mk_member block-read-secrets.sh "$body"
  CHAIN_STDIN="$PRE_EV" run_chain block-read-secrets.sh
  codex=runs
  [ -z "$cout" ] || { codex=unclear; refusal_text PreToolUse "$cout" >/dev/null && codex=refused; }
  printf '%s' "$PRE_EV" | HOME="$T/home" CLAUDE_PROJECT_DIR="$TC" node "$RUNNER" --chain "$TC/scripts/hooks/block-read-secrets.sh" >/dev/null 2>&1
  crc=$?
  case "$crc" in 0) claude=runs ;; 2) claude=refused ;; *) claude="exit $crc" ;; esac
  if [ "$codex|$claude" = "$in_codex|$in_claude" ]; then ok "both runners, $what: $codex in Codex, $claude in Claude Code"
  else bad "both runners, $what: $codex in Codex, $claude in Claude Code, want $in_codex and $in_claude"; fi
done <<'EOF'
silent|runs|runs|exit 0
a text|runs|runs|echo fine
a hint as JSON|runs|runs|echo '{"systemMessage":"hint"}'
an allow|runs|runs|echo '{"hookSpecificOutput":{"permissionDecision":"allow"}}'
exit 2 with a text|refused|refused|echo no >&2; exit 2
exit 2, silent|refused|refused|exit 2
exit 2 after a hint|refused|refused|echo '{"systemMessage":"hint"}'; exit 2
the older refusal|refused|refused|echo '{"decision":"block","reason":"no"}'
the older refusal, exit 1|refused|refused|echo '{"decision":"block","reason":"no"}'; exit 1
the older refusal, killed|refused|refused|echo '{"decision":"block","reason":"no"}'; kill -KILL $$
the newer refusal|refused|refused|echo '{"hookSpecificOutput":{"permissionDecision":"deny"}}'
exit 1|refused|refused|exit 1
exit 127|refused|refused|no_such_program_here
killed|refused|refused|kill -KILL $$
an answer that breaks off|refused|runs|printf '{"decision":'
EOF

must="$(node -p '[...require(process.argv[1]).MUST_RUN_CHAIN_MEMBERS].join("+")' "$RUNNER")"
IFS=+ read -ra must_names <<< "$must"
for member in "${must_names[@]}"; do mk_member "$member" 'exit 1'; done
CHAIN_STDIN="$PRE_EV" run_chain "$must"
missing=''
for member in "${must_names[@]}"; do grepq "$cout" -F -e "$member (exit 1)" || missing="$missing $member"; done
if [ "${#must_names[@]}" -gt 10 ] && [ -z "$missing" ]; then ok "every check on the shared runner's must-run list refuses in Codex too when it fails"
else bad "every check on the shared runner's must-run list refuses in Codex too when it fails (${#must_names[@]} checks, missing:$missing)"; fi

mkdir -p "$T/badjq"
printf '#!/bin/sh\nexit 5\n' > "$T/badjq/jq"; chmod +x "$T/badjq/jq"
CHAIN_STDIN="$PRE_EV" PATH="$T/badjq:$PATH" run_chain cdeny.sh
if [ "$crc" -eq 0 ] && grepq "$cout" -F -e '"permissionDecision":"deny"'; then
  ok "a refusal arrives when jq fails"
else bad "a refusal arrives when jq fails (rc=$crc, out=$cout)"; fi

for member in auto-arm-on-cap.sh guard-worker-context-handoff.sh; do
  CHAIN_STDIN="$PRE_EV" run_chain "$member"
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member " ]; then ok "a failed $member lets the call run"
  else bad "a failed $member lets the call run (rc=$crc, log='$clog', out=$cout)"; fi
done

PERM_EV='{"hook_event_name":"PermissionRequest"}'
FIXED='blocked fail-closed (jq could not format the reason)'
real_jq="$(command -v jq)"
mkdir -p "$T/fmtjq"
cat > "$T/fmtjq/jq" <<EOF
#!/bin/sh
case "\$*" in *permissionDecisionReason*|*behavior*) exit 5 ;; esac
exec "$real_jq" "\$@"
EOF
chmod +x "$T/fmtjq/jq"

old_form='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","permissionDecision":"deny","permissionDecisionReason":"x"}}'
printf '%s' "$old_form" > "$T/old-form.json"
if ! node "$SCHEMA_CHECK" "$SCHEMAS/permission-request.command.output.schema.json" "$T/old-form.json" >/dev/null 2>&1 &&
   refusal_text PreToolUse "${old_form/PermissionRequest/PreToolUse}" >/dev/null; then
  ok "control: Codex's schema takes the form of a tool call only for a tool call"
else bad "control: Codex's schema takes the form of a tool call only for a tool call"; fi

while IFS='|' read -r member want; do
  for how in works fails-everywhere fails-at-the-text; do
    case "$how" in
      works) path="$PATH"; expect="$want" ;;
      fails-everywhere) path="$T/badjq:$PATH"; expect="$FIXED" ;;
      *) path="$T/fmtjq:$PATH"; expect="$FIXED" ;;
    esac
    CHAIN_STDIN="$PERM_EV" PATH="$path" run_chain "$member" --permission-request
    text="$(refusal_text PermissionRequest "$cout")" || text=""
    case "$text" in
      "$expect"*) ok "permission request, $member, jq $how: a refusal in Codex's form" ;;
      *) bad "permission request, $member, jq $how: a refusal in Codex's form (rc=$crc, out=$cout)" ;;
    esac
  done
done <<'EOF'
cdeny.sh|chain-deny-reason-xyz
cfail.sh|no verdict from cfail.sh (exit 1)
EOF

CHAIN_STDIN="$PERM_EV" PATH="$T/fmtjq:$PATH" run_chain cdeny.sh
if [ "$(refusal_text PermissionRequest "$cout")" = "$FIXED" ]; then ok "permission request, the start names no event, jq fails at the text: the payload's event decides"
else bad "permission request, the start names no event, jq fails at the text: the payload's event decides (out=$cout)"; fi

for payload in '' 'not json'; do
  cout="$(printf '%s' "$payload" | bash "$T/.codex/run-hook.sh" --permission-request --sandbox cdeny.sh 2>/dev/null)"
  if [ "$(refusal_text PermissionRequest "$cout")" = chain-deny-reason-xyz ]; then ok "permission request, payload '$payload': a refusal in Codex's form"
  else bad "permission request, payload '$payload': a refusal in Codex's form (out=$cout)"; fi
done

for row in '|missing script name' 'c1.sh++c2.sh|malformed guardrail chain' 'nonexistent-guardrail.sh|not found at'; do
  IFS='|' read -r chain what <<< "$row"
  for start in --permission-request --sandbox; do
    CHAIN_STDIN="$PERM_EV" run_chain "$chain" "$start"
    if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e "$what"; then ok "permission request, $start, before a check runs, $what: a refusal in Codex's form"
    else bad "permission request, $start, before a check runs, $what: a refusal in Codex's form (rc=$crc, out=$cout)"; fi
  done
  CHAIN_STDIN="$PRE_EV" run_chain "$chain" --sandbox
  if text="$(refusal_text PreToolUse "$cout")" && grepq "$text" -F -e "$what"; then ok "tool call, before a check runs, $what: the refusal keeps its form"
  else bad "tool call, before a check runs, $what: the refusal keeps its form (rc=$crc, out=$cout)"; fi
done
for row in 'guard-leg-context-handoff.sh|' 'c1.sh+guard-leg-context-handoff.sh+c3.sh|c1.sh c3.sh '; do
  IFS='|' read -r chain want <<< "$row"
  CHAIN_STDIN="$PRE_EV" run_chain "$chain" --sandbox
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$want" ]; then ok "an old hook list names a deleted check, $chain: the call goes on with the rest"
  else bad "an old hook list names a deleted check, $chain: the call goes on with the rest (rc=$crc, log='$clog', out=$cout)"; fi
done
cout="$(printf '%s' "$PERM_EV" | env -u CLAUDE_PROJECT_DIR HIMMEL_CODEX_HOOK_EVENT=PermissionRequest bash "$T/.codex/codex-hook-adapter.sh" c1.sh 2>/dev/null)"
if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e 'CLAUDE_PROJECT_DIR unset'; then ok "permission request, before a check runs, no project folder: a refusal in Codex's form"
else bad "permission request, before a check runs, no project folder: a refusal in Codex's form (out=$cout)"; fi

mk_member cpermdeny.sh 'printf %s "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\": \"deny\",\"message\":\"perm-reason-xyz\"}}}"' 'exit 0'
mk_member cpermallow.sh 'printf %s "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}"' 'exit 0'
CHAIN_STDIN="$PERM_EV" run_chain 'c1.sh+cpermdeny.sh+c3.sh' --permission-request
if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e 'perm-reason-xyz' && [ "$clog" = "c1.sh cpermdeny.sh " ]; then
  ok "permission request: a check that answers behavior deny refuses, and the later checks do not run"
else bad "permission request: a check that answers behavior deny refuses (log='$clog', out=$cout)"; fi
mk_member cpermlines.sh 'printf "%s\n" "{\"hookSpecificOutput\": {\"decision\": {" "\"behavior\":" "\"deny\"," "\"message\": \"perm-lines-xyz\"}}}"' 'exit 0'
mk_member cpermescape.sh 'printf "%s\n" "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"\\u0064eny\",\"message\":\"perm-escape-xyz\"}}}"' 'exit 0'
for row in 'cpermlines.sh|perm-lines-xyz|over several lines' 'cpermescape.sh|perm-escape-xyz|with an escaped letter'; do
  IFS='|' read -r member want how <<< "$row"
  CHAIN_STDIN="$PERM_EV" run_chain "$member" --permission-request
  if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e "$want"; then ok "permission request: a check that answers behavior deny $how refuses"
  else bad "permission request: a check that answers behavior deny $how refuses (out=$cout)"; fi
done
mk_member cpermnoise.sh 'printf "%s\n" "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"allow\"}}}"; echo "log: {\"decision\":{\"behavior\":\"deny\"}}" >&2' 'exit 0'
mk_member cpermlog.sh 'echo "log: \"behavior\": \"deny\"" >&2' 'exit 0'
mk_member cpermtrace.sh 'echo "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"deny\"}}}" >&2' 'exit 0'
for member in cpermnoise.sh cpermlog.sh cpermtrace.sh; do
  CHAIN_STDIN="$PERM_EV" run_chain "$member+c2.sh" --permission-request
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member c2.sh " ]; then ok "permission request: a remark on the error output of $member is no refusal"
  else bad "permission request: a remark on the error output of $member is no refusal (log='$clog', out=$cout)"; fi
done
mk_member cpermboth.sh 'echo perm-stdout-xyz; echo perm-stderr-xyz >&2' 'exit 2'
CHAIN_STDIN="$PERM_EV" run_chain cpermboth.sh --permission-request
if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e perm-stdout-xyz && grepq "$text" -F -e perm-stderr-xyz; then ok "permission request: a refusal carries what the check wrote to both outputs"
else bad "permission request: a refusal carries what the check wrote to both outputs (out=$cout)"; fi
mk_member cpermglued.sh 'printf "a warning"; printf "%s\n" "{\"hookSpecificOutput\":{\"decision\":{\"behavior\":\"deny\",\"message\":\"perm-glued-xyz\"}}}"' 'exit 0'
CHAIN_STDIN="$PERM_EV" run_chain cpermglued.sh --permission-request
if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e perm-glued-xyz; then ok "permission request: a refusal right behind a warning on the same line counts"
else bad "permission request: a refusal right behind a warning on the same line counts (out=$cout)"; fi
mk_member cpermoldline.sh 'echo "{\"decision\":\"block\",\"reason\":\"perm-old-xyz\"}" >&2; printf "a status"' 'exit 0'
mk_member cpermoldlines.sh 'printf "%s\n" "{" "\"decision\":" "\"block\", \"reason\": \"perm-old-xyz\"}" >&2; echo "{}"' 'exit 0'
for member in cpermoldline.sh cpermoldlines.sh; do
  CHAIN_STDIN="$PERM_EV" run_chain "$member+c2.sh" --permission-request
  if text="$(refusal_text PermissionRequest "$cout")" && grepq "$text" -F -e perm-old-xyz && [ "$clog" = "$member " ]; then ok "permission request, control: the old form of a refusal on the error output of $member still refuses"
  else bad "permission request, control: the old form of a refusal on the error output of $member still refuses (log='$clog', out=$cout)"; fi
done
CHAIN_STDIN="$PERM_EV" run_chain 'cpermallow.sh+c2.sh' --permission-request
if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "cpermallow.sh c2.sh " ]; then ok "permission request: a check that allows leaves the question to Codex"
else bad "permission request: a check that allows leaves the question to Codex (log='$clog', out=$cout)"; fi

for payload in '' 'not json' "$PRE_EV x" "$PERM_EV x"; do
  cout="$(printf '%s' "$payload" | bash "$T/.codex/run-hook.sh" --sandbox cdeny.sh 2>/dev/null)"
  if [ "$(refusal_text PreToolUse "$cout")" = chain-deny-reason-xyz ]; then ok "tool call, payload '$payload': a check that refuses still refuses the call"
  else bad "tool call, payload '$payload': a check that refuses still refuses the call (out=$cout)"; fi
done
cout="$(printf '' | bash "$T/.codex/run-hook.sh" --sandbox --lifecycle cdeny.sh 2>/dev/null)"
if grepq "$cout" -F -e '"additionalContext":"chain-deny-reason-xyz"' && ! grepq "$cout" -F -e permissionDecision; then ok "--lifecycle, empty payload: still a remark, no refusal"
else bad "--lifecycle, empty payload: still a remark, no refusal (out=$cout)"; fi

deny_call() { printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}' "$1"; }
CHAIN_STDIN="$PRE_EV" run_chain cdeny.sh
if [ "$cout" = "$(deny_call chain-deny-reason-xyz)" ]; then ok "tool call: the refusal is the same byte for byte"
else bad "tool call: the refusal is the same byte for byte (out=$cout)"; fi
quoted='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo \"hook_event_name\":\"PermissionRequest\""}}'
CHAIN_STDIN="$quoted" HIMMEL_CODEX_HOOK_EVENT=PermissionRequest PATH="$T/badjq:$PATH" run_chain cdeny.sh
if [ "$cout" = "$(deny_call "$FIXED")" ]; then ok "tool call, jq fails: neither the command's text nor an inherited variable changes the form"
else bad "tool call, jq fails: neither the command's text nor an inherited variable changes the form (out=$cout)"; fi
CHAIN_STDIN="$PRE_EV" run_chain 'cpermdeny.sh+c2.sh'
if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "cpermdeny.sh c2.sh " ]; then ok "tool call: the words of a permission answer refuse nothing"
else bad "tool call: the words of a permission answer refuse nothing (log='$clog', out=$cout)"; fi

for member in auto-arm-on-cap.sh guard-worker-context-handoff.sh; do
  for chain in "$member+c2.sh" "c2.sh+$member"; do
    CHAIN_STDIN="$PRE_EV" run_chain "$chain"
    if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "${chain/+/ } " ]; then ok "a failed $member lets the call run in the chain $chain too"
    else bad "a failed $member lets the call run in the chain $chain too (rc=$crc, log='$clog', out=$cout)"; fi
  done
  CHAIN_STDIN="$PRE_EV" run_chain "$member+cfail.sh"
  text="$(refusal_text PreToolUse "$cout")" || text=""
  case "$text" in
    "no verdict from cfail.sh (exit 1); "*) ok "beside a failed $member another failed check still refuses, and only that one is named" ;;
    *) bad "beside a failed $member another failed check still refuses, and only that one is named (out=$cout)" ;;
  esac
done
CHAIN_STDIN='{"hook_event_name":"PostToolUse"}' run_chain 'cfail.sh+c2.sh'
if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "cfail.sh c2.sh " ]; then ok "a check that fails after a call refuses nothing"
else bad "a check that fails after a call refuses nothing (rc=$crc, log='$clog', out=$cout)"; fi

mk_member csilent.sh 'exit 2'
mk_member cblank.sh 'printf "  \n\t\n" >&2' 'exit 2'
mk_member cblock.sh 'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"one-line-reason-xyz\"}"'
mk_member cwarnblock.sh 'echo "a warning first" >&2' 'printf "%s\n" "{\"decision\": \"block\", \"reason\": \"behind-text-reason-xyz\"}"'
mk_member clines.sh 'printf "%s\n" "{" "  \"decision\": \"block\"," "  \"reason\": \"four-lines-reason-xyz\"" "}"'
mk_member cwarnlines.sh 'echo "a warning first" >&2' 'printf "%s\n" "{" "  \"decision\": \"block\"," "  \"reason\": \"behind-text-lines-reason-xyz\"" "}"'
mk_member csplit.sh 'printf "%s\n" "{" "\"decision\"" ":" "\"block\"," "\"reason\": \"split-reason-xyz\"" "}"'
mk_member cescape.sh 'printf "%s\n" "{\"decision\":\"\\u0062lock\",\"reason\":\"escaped-reason-xyz\"}"'

deny_reason() { refusal_text "$1" "$cout"; }
for ev in PreToolUse PermissionRequest; do
  for row in 'csilent.sh|csilent.sh|alone' 'c1.sh+csilent.sh|csilent.sh|behind a check that passes' 'cblank.sh|cblank.sh|with blanks only'; do
    IFS='|' read -r chain member what <<< "$row"
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$chain"
    if [ "$(deny_reason "$ev")" = "$member refused this call and gave no reason. Tell the chief." ]; then
      ok "R1: exit 2 without a text, $what, refuses a $ev and names the check"
    else bad "R1: exit 2 without a text, $what, refuses a $ev and names the check (out=$cout)"; fi
  done
  for row in 'R2|cblock.sh|one-line-reason-xyz|on one line' 'R2|cwarnblock.sh|behind-text-reason-xyz|on one line behind a text' \
    'R3|clines.sh|four-lines-reason-xyz|over four lines' 'R3|cwarnlines.sh|behind-text-lines-reason-xyz|over four lines behind a text' \
    'R3|csplit.sh|split-reason-xyz|with each part on its own line' 'R3|cescape.sh|escaped-reason-xyz|with an escaped letter'; do
    IFS='|' read -r id member want what <<< "$row"
    CHAIN_STDIN="{\"hook_event_name\":\"$ev\"}" run_chain "$member"
    if grepq "$(deny_reason "$ev")" -F -e "$want"; then ok "$id: the block form $what refuses a $ev with its reason"
    else bad "$id: the block form $what refuses a $ev with its reason (out=$cout)"; fi
  done
done
CHAIN_STDIN="$PRE_EV" PATH="$T/badjq:$PATH" run_chain cblock.sh
if grepq "$cout" -F -e '"permissionDecision":"deny"'; then ok "R2: the block form on one line refuses when jq fails"
else bad "R2: the block form on one line refuses when jq fails (out=$cout)"; fi

for member in auto-arm-on-cap.sh guard-worker-context-handoff.sh; do
  for row in 'exit 2|prints nothing' 'printf "  \n\t\n" >&2; exit 2|prints blanks only'; do
    IFS='|' read -r body what <<< "$row"
    mk_member "$member" "$body"
    CHAIN_STDIN="$PRE_EV" run_chain "$member"
    if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member " ]; then ok "R4: $member that ends with 2 and $what lets the call run"
    else bad "R4: $member that ends with 2 and $what lets the call run (rc=$crc, out=$cout)"; fi
  done
  mk_member "$member" 'echo "watcher-reason-xyz" >&2' 'exit 2'
  CHAIN_STDIN="$PRE_EV" run_chain "$member"
  if [ "$(deny_reason PreToolUse)" = watcher-reason-xyz ]; then ok "R5: $member that ends with 2 and gives a reason refuses the call"
  else bad "R5: $member that ends with 2 and gives a reason refuses the call (out=$cout)"; fi
  mk_member "$member" 'kill -KILL $$'
  CHAIN_STDIN="$PRE_EV" run_chain "$member"
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member " ]; then ok "R5: a killed $member lets the call run"
  else bad "R5: a killed $member lets the call run (rc=$crc, out=$cout)"; fi
done

if [ "$(id -u)" != 0 ]; then
  mk_member cnoread.sh 'exit 0'
  chmod 000 "$T/scripts/hooks/cnoread.sh"
  CHAIN_STDIN="$PRE_EV" run_chain cnoread.sh
  if grepq "$(deny_reason PreToolUse)" -F -e 'no verdict from cnoread.sh'; then ok "R6: a check file that cannot be read refuses the call and is named"
  else bad "R6: a check file that cannot be read refuses the call and is named (out=$cout)"; fi
else printf '  left out R6: root reads every file\n'; fi

mk_member cquote.sh 'printf "%s\n" "a check may answer {\"decision\":\"block\"} as well"'
mk_member cquotejson.sh 'printf "%s\n" "{" "  \"systemMessage\": \"the older form is \\\"decision\\\":\\\"block\\\"\"," "  \"words\": {\"decision\": \"block\"}" "}"'
mk_member cbrace.sh 'printf "%s\n" "{ this is no JSON" "it quotes \"decision\": \"block\" here"'
mk_member cother.sh 'printf "%s\n" "{\"decision\":\"none\",\"words\":[\"block\",\"\\u0062lock\"]}"'
for row in 'cquote.sh|a notice that quotes the block form' 'cquotejson.sh|a JSON message over several lines that quotes it' \
  'cbrace.sh|a text that begins with a brace and quotes it later' 'callow.sh|an allow in JSON' 'cother.sh|another decision in JSON'; do
  IFS='|' read -r member what <<< "$row"
  CHAIN_STDIN="$PRE_EV" run_chain "$member"
  if [ "$crc" -eq 0 ] && [ -z "$cout" ] && [ "$clog" = "$member " ]; then ok "R7: $what refuses nothing"
  else bad "R7: $what refuses nothing (rc=$crc, out=$cout)"; fi
done

CHAIN_STDIN='{"hook_event_name":"PostToolUse"}' run_chain csilent.sh
if grepq "$cout" -F -e '"additionalContext"' && ! grepq "$cout" -F -e 'permissionDecision'; then ok "R8: exit 2 without a text after a call is a remark, no refusal"
else bad "R8: exit 2 without a text after a call is a remark, no refusal (out=$cout)"; fi
for member in cblock.sh clines.sh; do
  CHAIN_STDIN='{"hook_event_name":"PostToolUse"}' run_chain "$member"
  if [ "$crc" -eq 0 ] && [ -z "$cout" ]; then ok "R8: the block form after a call sends nothing ($member)"
  else bad "R8: the block form after a call sends nothing ($member) (rc=$crc, out=$cout)"; fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
