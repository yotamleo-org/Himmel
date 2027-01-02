#!/usr/bin/env bash
# .codex/hooks.json has one entry per moment; .codex/hook-chains.conf lists the checks that entry starts.
# Promise: a new check, or a check for another tool, leaves every Codex entry and so its approval as it is.
# A list that cannot be read, a tool no line covers and a check that does not finish each refuse the call.
# shellcheck disable=SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CEILING_DIRECTORIES

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HOOKS_JSON="$REPO_ROOT/.codex/hooks.json"
LIST="$REPO_ROOT/.codex/hook-chains.conf"
EXPAND="$REPO_ROOT/scripts/codex/hook-chains.mjs"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

for tool in jq git node; do
  command -v "$tool" >/dev/null 2>&1 || { echo "$tool not on PATH - required for this test" >&2; exit 1; }
done
echo "== no entry carries the name of a check =="
named="$(jq -r '.hooks[][].hooks[].command | sub(".* run-hook[.]sh"; "") | select(test("[.]sh"))' "$HOOKS_JSON")"
if [ -z "$named" ]; then ok "a new check does not change the text of an entry"; else bad "a new check changes the text of these entries:$named"; fi
[ -f "$LIST" ] || { echo "FAIL .codex/hook-chains.conf is missing: the entries of .codex/hooks.json carry the names of the checks, so a new check changes their text" >&2; exit 1; }

# shellcheck source=../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh"
TMP_ROOT="$(tmpdir)" || exit 1
TMP_ROOT="$(cd "$TMP_ROOT" && pwd -P)"
trap 'rm -rf "$TMP_ROOT"' EXIT
mkdir -p "$TMP_ROOT/home"

echo "== the exact text of every entry =="
FB='himmel: git found no checkout with .codex/run-hook.sh for this folder (not a checkout, git missing, a safe.directory refusal, or GIT_DIR set)'
LOOKUP='r=$(git rev-parse --show-toplevel 2>/dev/null) && { [ -f "$r/.codex/hook-chains.conf" ] || { m=$(git rev-parse --git-common-dir 2>/dev/null) && m=$(cd "$m/.." 2>/dev/null && pwd -P) && [ -f "$m/.codex/hook-chains.conf" ] && r=$m; }; [ -f "$r/.codex/run-hook.sh" ]; } || { '
EXEC='exec bash "$r/.codex/run-hook.sh" "$@"'
BLOCK="sh -c '$LOOKUP"'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"'"$FB"'; fail closed\"}"; exit 0; }; '"$EXEC' run-hook.sh --sandbox"
FAILURE="sh -c '$LOOKUP"'echo "'"$FB"'; hook did not run" >&2; exit 1; }; '"$EXEC' run-hook.sh --sandbox --lifecycle"
{
  printf 'PreToolUse~.*~200~%s chain:before\n' "$BLOCK"
  printf 'PostToolUse~.*~90~%s chain:after\n' "$BLOCK"
  printf 'SessionStart~-~60~%s chain:session-start\n' "$FAILURE"
  printf 'Stop~-~60~%s chain:stop\n' "$FAILURE"
  printf 'SessionEnd~-~3~%s chain:session-end\n' "$FAILURE"
} > "$TMP_ROOT/entries.want"
entries() {
  jq -r '.hooks | to_entries[] | .key as $event | .value[] | (.matcher // "-") as $matcher
    | .hooks[] | "\($event)~\($matcher)~\(.timeout)~\(.command)"' "$1"
}
entries "$HOOKS_JSON" > "$TMP_ROOT/entries.now"
if cmp -s "$TMP_ROOT/entries.want" "$TMP_ROOT/entries.now"; then ok "every entry has its pinned text and time limit"
else
  bad "an entry of .codex/hooks.json changed. Changing its text or time limit costs every user a new approval in Codex. To add or remove a check, edit .codex/hook-chains.conf instead"
  diff "$TMP_ROOT/entries.want" "$TMP_ROOT/entries.now"
fi

OLD="$TMP_ROOT/old.conf"
cat > "$OLD" <<'EOF'
before 60 Bash: auto-approve-safe-bash.sh block-read-secrets.sh block-destructive-commands.sh block-git-stash.sh block-docker-privesc.sh block-infra-destroy.sh block-whole-disk-search.sh
before 180 Bash: block-graphify-egress.sh
before 60 Read|Grep: block-read-secrets.sh
before 60 mcp__.*(delete|Delete|trash|Trash|destructive|Destructive|send_message|reply|forward|share_file).*: mcp-policy.sh
before 10 .*: peer-taint-gate.sh
before 60 mcp__.*(t3_mcp_server_update|tool_call|javascript_tool|browser_evaluate|browser_run_code_unsafe).*: mcp-policy.sh
after 60 .*: detect-token-in-output.sh
after 15 .*: peer-taint-mark.sh
after 15 .*: phi-read-mark.sh
session-start 60 -: record-hook-integrity.sh check-update-available.sh inject-initiative.sh inject-where-are-we.sh inject-doc-freshness.sh record-primary-baseline.sh peer-taint-resume.sh
stop 15 -: refresh-where-are-we-on-end.sh
stop 15 -: jira-nudge-on-end.sh
stop 30 -: end-session-wiki.sh
session-end 3 -: telegram-session-end.sh
EOF
echo "== no check was lost when the entries became one per moment =="
while IFS= read -r row; do
  start=${row%%: *}; kept=""
  while IFS= read -r line; do
    case "$line" in "$start: "*) ;; *) continue ;; esac
    for check in ${line#"$start: "}; do
      case " ${row#"$start: "} " in *" $check "*) kept="${kept:+$kept }$check" ;; esac
    done
  done < "$LIST"
  if [ "$kept" = "${row#"$start: "}" ]; then ok "$start: still starts what it started before, in that order"
  else bad "$start: started ${row#"$start: "} before, of these now: $kept"; fi
done < "$OLD"

over=""
while IFS='~' read -r _ _ limit command; do
  moment=${command##*chain:}
  room=5
  [ "$moment" != session-end ] || room=0
  while read -r line_moment seconds _; do
    [ "$line_moment" = "$moment" ] || continue
    [ "$((seconds + room))" -le "$limit" ] || [ "$moment" = session-start ] || over="$over $moment:$seconds"
  done < "$LIST"
done < "$TMP_ROOT/entries.now"
if [ -z "$over" ]; then ok "the time limit of every entry covers its lines"; else bad "these lines may run longer than their entry:$over"; fi

echo "== the entries start the checks that fit the tool =="
FX="$TMP_ROOT/fx"
CONF="$FX/.codex/hook-chains.conf"
export CHAIN_LOG="$TMP_ROOT/ran.log"
mkdir -p "$FX/.codex" "$FX/scripts/hooks" "$FX/sub" "$TMP_ROOT/outside"
cp "$HOOKS_JSON" "$LIST" "$REPO_ROOT/.codex/run-hook.sh" "$REPO_ROOT/.codex/codex-hook-adapter.sh" "$FX/.codex/"
stub() { printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "%%s\\n" "${0##*/}" >> "$CHAIN_LOG"\n%s\n' "${2:-}" > "$FX/scripts/hooks/$1"; }
for check in $(sed -n 's/^[a-z-]* [0-9]* [^ ]*: //p' "$OLD") one.sh two.sh three.sh; do stub "$check"; done
fixture() {
  git init -q "$FX" && git -C "$FX" add -A &&
  git -C "$FX" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm fixture &&
  git -C "$FX" worktree add -q --detach "$TMP_ROOT/linked" HEAD
}
fixture || { echo "precondition: could not build the git fixture" >&2; exit 1; }

run_in() {
  local dir="$1" payload="$2"; shift 2
  : > "$CHAIN_LOG"
  OUT="$(cd "$dir" && printf '%s' "$payload" | env -u CLAUDE_PROJECT_DIR -u HIMMEL_CONSOLE_LEG -u HIMMEL_HOOK_INTEGRITY_DIR \
    HOME="$TMP_ROOT/home" RUN_HOOK_CHAIN_SKIP_LOG=1 "$@" 2>"$TMP_ROOT/err")"
  RC=$?
  ERR="$(cat "$TMP_ROOT/err")"
  RAN="$(tr '\n' ' ' < "$CHAIN_LOG")"
  RAN="${RAN% }"
}
payload() { jq -cn --arg event "$1" --arg tool "${2-Bash}" '{hook_event_name: $event, tool_input: {command: "git status"}} + if $tool == "" then {} else {tool_name: $tool} end'; }
entry() { jq -r --arg event "$1" '.hooks[$event][0].hooks[0].command' "$HOOKS_JSON"; }
ask() { run_in "${3:-$FX}" "$(payload "$1" "${2-Bash}")" sh -c "$(entry "$1")"; }
words() { tr ' ' '\n' <<< "$1" | sort | tr '\n' ' '; }
starts() {
  ask "$2" "$3"
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$(words "$RAN")" = "$(words "$4")" ]; then ok "$1"
  else bad "$1 (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
}
SHELL_CHECKS="auto-approve-safe-bash.sh block-read-secrets.sh block-destructive-commands.sh block-git-stash.sh block-docker-privesc.sh block-infra-destroy.sh block-whole-disk-search.sh block-graphify-egress.sh"
cp "$OLD" "$CONF"
starts "a shell command starts the shell checks and the check for every tool" PreToolUse Bash "$SHELL_CHECKS peer-taint-gate.sh"
starts "a file read starts the secret check" PreToolUse Read "block-read-secrets.sh peer-taint-gate.sh"
starts "a search starts the secret check" PreToolUse Grep "block-read-secrets.sh peer-taint-gate.sh"
starts "a tool name that only begins like a listed one does not count as it" PreToolUse Readme "peer-taint-gate.sh"
starts "an edit starts the check for every tool" PreToolUse apply_patch "peer-taint-gate.sh"
starts "a deleting MCP tool starts the policy" PreToolUse mcp__x__delete_page "mcp-policy.sh peer-taint-gate.sh"
starts "an MCP tool that runs code starts the policy" PreToolUse mcp__x__tool_call "mcp-policy.sh peer-taint-gate.sh"
starts "a call without a tool name starts every check" PreToolUse "" "$SHELL_CHECKS block-read-secrets.sh mcp-policy.sh mcp-policy.sh peer-taint-gate.sh"
starts "after a call all three checks run" PostToolUse Bash "detect-token-in-output.sh peer-taint-mark.sh phi-read-mark.sh"
starts "at the end of a turn all three checks run" Stop "" "refresh-where-are-we-on-end.sh jira-nudge-on-end.sh end-session-wiki.sh"
starts "at the end of a session its check runs" SessionEnd "" "telegram-session-end.sh"
starts "at the start of a session its checks run" SessionStart "" "record-hook-integrity.sh check-update-available.sh inject-initiative.sh inject-where-are-we.sh inject-doc-freshness.sh record-primary-baseline.sh peer-taint-resume.sh"

echo "== after a call the program is asked first =="
AFTER="detect-token-in-output.sh peer-taint-mark.sh phi-read-mark.sh"
mkdir -p "$FX/scripts/himmel/phase" "$FX/scripts/hooks/lib" "$TMP_ROOT/home/.himmel/phase"
pins() { printf "export PHASE_PIN_ENTRY='%s 0 0'\n" "$@" > "$FX/scripts/hooks/lib/phase-pin.sh"; }
pins shell-chain codex-after
program="$TMP_ROOT/home/.himmel/phase/himmel"
tr ' ' '\n' <<< "$AFTER" > "$FX/scripts/himmel/phase/codex-after.checks"
program_says() { printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "asked %%s\\n" "$*" >> "$CHAIN_LOG"\n%s\n' "$1" > "$FX/scripts/himmel/phase-entry.sh"; }
program_says 'exit 90'
starts "no program is placed: the three checks run" PostToolUse Bash "$AFTER"
: > "$program"
pins shell-chain codex-before
starts "the program is from before this list: the three checks run" PostToolUse Bash "$AFTER"
pins shell-chain codex-after codex-before
starts "the program has nothing to say: no check runs" PostToolUse Bash "asked PostToolUse codex-after 90 exit 75"
for answer in 'exit 75' 'exit 2' 'exit 0' 'echo "{}"; exit 90'; do
  program_says "$answer"
  starts "the program ends with '$answer': the three checks run" PostToolUse Bash "asked PostToolUse codex-after 90 exit 75 $AFTER"
done
program_says 'exit 90'
starts "a tool name with a line break at its end: the three checks run" PostToolUse $'Read\n' "$AFTER"
echo 'after 20 .*: one.sh' >> "$CONF"
starts "a check added to the list only: every check runs" PostToolUse Bash "$AFTER one.sh"
cp "$OLD" "$CONF"

echo "== before a shell command the program is asked first =="
tr ' ' '\n' <<< "$SHELL_CHECKS peer-taint-gate.sh" > "$FX/scripts/himmel/phase/codex-before.checks"
asked='asked PreToolUse codex-before 60 exec bash "$CLAUDE_PROJECT_DIR/.codex/run-hook.sh" --asked chain:before >&4'
program_says 'echo "{}"; exit 90'
pins shell-chain codex-after
starts "the program is from before the list for a command: every check runs" PreToolUse Bash "$SHELL_CHECKS peer-taint-gate.sh"
pins shell-chain codex-after codex-before
starts "the program allows: no check runs" PreToolUse Bash "$asked"
starts "another tool than the shell: the program is not asked" PreToolUse apply_patch "peer-taint-gate.sh"
starts "a tool name with a line break at its end: every check runs" PreToolUse $'Bash\n' "$SHELL_CHECKS block-read-secrets.sh mcp-policy.sh mcp-policy.sh peer-taint-gate.sh"
run_in "$FX" "$(payload PermissionRequest Bash)" bash "$FX/.codex/run-hook.sh" --permission-request chain:before
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$(words "$RAN")" = "$(words "$SHELL_CHECKS peer-taint-gate.sh")" ]; then ok "a question for a permission: the program is not asked"
else bad "a question for a permission (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
for answer in 'exit 0' 'exit 1' 'sh -c "$4" <<< "{\"tool_name\":\"Bash\"}"; exit 90'; do
  program_says "$answer"
  starts "the program ends with '$answer': every check runs" PreToolUse Bash "$asked $SHELL_CHECKS peer-taint-gate.sh"
done
program_says 'echo "{}"; echo "why not" >&2; exit 2'
ask PreToolUse Bash
if [ "$RC" -eq 0 ] && [ "$(words "$RAN")" = "$(words "$asked")" ] && [ "$(jq -r '.hookSpecificOutput | .hookEventName + " " + .permissionDecision + " " + .permissionDecisionReason' <<< "$OUT")" = "PreToolUse deny why not" ]; then ok "a refusal of the program reaches Codex with its reason, and no check runs"
else bad "a refusal of the program (rc=$RC out=$OUT ran=$RAN)"; fi
program_says 'exit 90'
echo 'before 20 Bash: one.sh' >> "$CONF"
starts "a check added to the list only: every check runs before a command" PreToolUse Bash "$SHELL_CHECKS peer-taint-gate.sh one.sh"
cp "$OLD" "$CONF"
rm "$program"

echo "== a changed list changes no entry =="
{ cat "$OLD"; echo 'before 20 NewTool|Other: one.sh two.sh three.sh'; } > "$CONF"
starts "a line added for another tool runs" PreToolUse NewTool "one.sh two.sh three.sh peer-taint-gate.sh"
printf 'before 20 Bash: three.sh one.sh two.sh' > "$CONF"
ask PreToolUse
if [ "$RAN" = "three.sh one.sh two.sh" ]; then ok "a line runs its checks in order, also without a line end"; else bad "the order of a line (ran=$RAN err=$ERR)"; fi
if cmp -s "$HOOKS_JSON" "$FX/.codex/hooks.json"; then ok "the changed lists leave hooks.json byte-identical"; else bad "hooks.json changed"; fi

echo "== a refusal always wins =="
denied() { jq -e --arg why "$1" '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "deny" and (.permissionDecisionReason | contains($why))' >/dev/null 2>&1 <<< "$OUT"; }
ALLOW='printf "%s\n" "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"allow\"}}"'
stub one.sh "$ALLOW"
stub two.sh 'echo "two says no" >&2; exit 2'
for lines in 'before 20 Bash: one.sh two.sh' $'before 20 Bash: one.sh\nbefore 20 .*: two.sh' $'before 20 .*: two.sh\nbefore 20 Bash: one.sh'; do
  printf '%s\n' "$lines" > "$CONF"
  ask PreToolUse
  if [ "$RC" -eq 0 ] && denied "two says no"; then ok "an approval does not hide a refusal (${lines//$'\n'/ / })"; else bad "an approval hides a refusal (${lines//$'\n'/ / }: rc=$RC out=$OUT)"; fi
done
printf 'before 20 Bash: one.sh\n' > "$CONF"
ask PreToolUse
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "an approval alone lets the call run"; else bad "an approval alone (rc=$RC out=$OUT)"; fi
stub one.sh 'exit 7'
printf 'before 20 Bash: one.sh\nbefore 20 .*: three.sh\n' > "$CONF"
ask PreToolUse
if denied "no verdict from one.sh"; then ok "a check that breaks refuses the call"; else bad "a check that breaks (rc=$RC out=$OUT)"; fi

echo "== one check does not stop the others =="
stub one.sh 'echo "one says no" >&2; exit 2'
stub two.sh 'exit 7'
printf 'after 20 .*: one.sh\nafter 20 .*: two.sh\nafter 20 .*: three.sh\nstop 20 -: one.sh\nstop 20 -: two.sh\nstop 20 -: three.sh\n' > "$CONF"
ask PostToolUse
if [ "$(words "$RAN")" = "$(words "one.sh two.sh three.sh")" ] && jq -e '.hookSpecificOutput.additionalContext | contains("one says no")' >/dev/null 2>&1 <<< "$OUT"
then ok "after a call the others run beside one that refuses and one that breaks"; else bad "after a call (rc=$RC out=$OUT ran=$RAN)"; fi
ask Stop ""
if [ "$(words "$RAN")" = "$(words "one.sh two.sh three.sh")" ]; then ok "at the end of a turn too"; else bad "at the end of a turn (rc=$RC out=$OUT ran=$RAN)"; fi
stub three.sh 'echo "three says no" >&2; exit 2'
ask PostToolUse
if jq -e '.hookSpecificOutput | .hookEventName == "PostToolUse" and (.additionalContext | contains("one says no") and contains("three says no"))' >/dev/null 2>&1 <<< "$OUT"
then ok "what two of them say reaches the model in one answer"; else bad "two answers after a call (rc=$RC out=$OUT)"; fi

MEET='touch "$CHAIN_LOG.%s"; for _ in 1 2 3 4 5 6 7 8 9 10; do [ ! -e "$CHAIN_LOG.%s" ] || exit 0; sleep 1; done; exit 2'
# shellcheck disable=SC2059
stub one.sh "$(printf "$MEET" one two)"
# shellcheck disable=SC2059
stub two.sh "$(printf "$MEET" two one)"
printf 'before 20 Bash: one.sh\nbefore 20 Bash: two.sh\n' > "$CONF"
ask PreToolUse
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "the lines that fit run side by side"; else bad "the lines wait for each other (rc=$RC out=$OUT)"; fi

echo "== each line keeps its own time limit =="
limits_hold() {
  stub one.sh 'exec sleep 30'
  stub two.sh 'echo "two says no" >&2; exit 2'
  stub three.sh
  printf 'before 1 Bash: one.sh\nbefore 20 .*: three.sh\nafter 1 .*: one.sh\nafter 20 .*: two.sh\nstop 1 -: one.sh\n' > "$CONF"
  ask PreToolUse
  if [ "$RC" -eq 0 ] && denied "no verdict from one.sh (limit 1 s"; then ok "$1: a check that is cut off refuses the call"; else bad "$1: a check that is cut off (rc=$RC out=$OUT err=$ERR)"; fi
  ask PostToolUse
  case "$ERR" in *"did not finish: one.sh (limit 1 s"*) said=1 ;; *) said=0 ;; esac
  if [ "$RC" -eq 1 ] && [ "$said" -eq 1 ] && [[ $OUT == *"two says no"* ]]; then ok "$1: after a call it is named, and the others are heard"; else bad "$1: a cut-off after a call (rc=$RC out=$OUT err=$ERR)"; fi
  ask Stop ""
  case "$ERR" in *"did not finish: one.sh (limit 1 s"*) said=1 ;; *) said=0 ;; esac
  if [ "$RC" -eq 1 ] && [ "$said" -eq 1 ]; then ok "$1: the only line of a moment keeps its limit too"; else bad "$1: the only line of a moment (rc=$RC out=$OUT err=$ERR)"; fi
  stub one.sh 'echo "one says no" >&2; exit 2'
  stub two.sh 'exec sleep 30'
  printf 'before 20 Bash: one.sh\nbefore 1 .*: two.sh\n' > "$CONF"
  ask PreToolUse
  if denied "one says no"; then ok "$1: a refusal is heard beside a check that hangs"; else bad "$1: a refusal beside a check that hangs (rc=$RC out=$OUT err=$ERR)"; fi
}
! command -v timeout >/dev/null 2>&1 || limits_hold "with the timeout program"
if command -v perl >/dev/null 2>&1; then
  mkdir "$TMP_ROOT/plain"
  for tool in bash sh cat git jq node perl sleep touch env dirname sed grep tr head date od mkdir tee rm; do
    ! command -v "$tool" >/dev/null 2>&1 || ln -s "$(command -v "$tool")" "$TMP_ROOT/plain/$tool"
  done
  full="$PATH"
  export PATH="$TMP_ROOT/plain"
  limits_hold "without the timeout program"
  rm "$TMP_ROOT/plain/perl"
  stub one.sh
  printf 'before 20 Bash: one.sh\nafter 20 .*: one.sh\n' > "$CONF"
  ask PreToolUse
  if [ "$RC" -eq 0 ] && denied "no verdict from one.sh (limit 20 s, end 127)"; then ok "with neither program the call is refused at once"; else bad "with neither program (rc=$RC out=$OUT err=$ERR)"; fi
  ask PostToolUse
  case "$ERR" in *"neither timeout nor perl is here"*) said=1 ;; *) said=0 ;; esac
  if [ "$RC" -eq 1 ] && [ "$said" -eq 1 ]; then ok "with neither program the reason is said after a call"; else bad "with neither program after a call (rc=$RC out=$OUT err=$ERR)"; fi
  export PATH="$full"
fi

echo "== no check is skipped without a word =="
stub one.sh; stub two.sh; stub three.sh
reader_fails() {
  if node "$EXPAND" "$HOOKS_JSON" "$2" > "$TMP_ROOT/reader.out" 2>/dev/null; then bad "the reader accepts $1"
  elif [ -s "$TMP_ROOT/reader.out" ]; then bad "the reader prints entries for $1"
  else ok "the reader fails on $1"; fi
}
refuses() {
  local label="$1" why="$2" said
  ask PreToolUse
  if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && denied "$why"; then ok "$label refuses the tool call"; else bad "$label before a tool call (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
  run_in "$FX" "$(payload PermissionRequest)" bash "$FX/.codex/run-hook.sh" --sandbox --permission-request chain:before
  if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && jq -e --arg why "$why" \
    '.hookSpecificOutput | .hookEventName == "PermissionRequest" and .decision.behavior == "deny" and (.decision.message | contains($why))' >/dev/null 2>&1 <<< "$OUT"
  then ok "$label refuses the permission request"; else bad "$label on a permission request (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
  [ "${3:-}" != tools ] || return 0
  ask Stop ""
  case "$ERR" in *"$why"*"did not run"*) said=1 ;; *) said=0 ;; esac
  if [ "$RC" -eq 1 ] && [ -z "$OUT$RAN" ] && [ "$said" -eq 1 ]
  then ok "$label fails a lifecycle entry with the reason"; else bad "$label on a lifecycle entry (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
  reader_fails "$label" "$CONF"
}
GOOD=$'before 20 Bash: one.sh\nstop 20 -: one.sh'
for odd in 'before 20 Bash:' 'before 20 Bash: ' 'before 20 Bash:one.sh' 'before 20 Bash:  one.sh' $'before 20 Bash:\tone.sh' 'before 20 Bash: one.sh ' \
  'before 20 Bash: one.sh+two.sh' 'before 20 Bash: one.sh  two.sh' 'before 0 Bash: one.sh' 'before Bash: one.sh' 'before 20 Bash one.sh' \
  'befor 20 Bash: one.sh' ' before 20 Bash: one.sh' $'before 20 Bash: one.sh\r' 'shell: one.sh'; do
  printf '%s\n%s\n' "$GOOD" "$odd" > "$CONF"
  refuses "the line '$(printf '%s' "$odd" | tr '\t\r' '><')'" "this line of .codex/hook-chains.conf cannot be read"
done
printf '# only this\n' > "$CONF"
refuses "a list without lines" "is not in .codex/hook-chains.conf"
rm "$CONF"
refuses "a missing list" "cannot read .codex/hook-chains.conf"
mkdir "$CONF"
refuses "a list that is a folder" "cannot read .codex/hook-chains.conf"
rmdir "$CONF"
printf 'before 20 mcp__(: one.sh\nbefore 20 .*: two.sh\n' > "$CONF"
refuses "a tool pattern that is broken" "the tool pattern mcp__( in .codex/hook-chains.conf cannot be read" tools
printf 'before 20 Read|Grep: one.sh\nbefore 20 mcp__.*: one.sh\n' > "$CONF"
refuses "a tool that no line covers" "no line of .codex/hook-chains.conf covers the tool Bash" tools
printf 'before 20 Bash: one.sh no-such-check.sh\n' > "$CONF"
refuses "a check that is not there" "'no-such-check.sh' not found" tools
cp "$LIST" "$CONF"
run_in "$FX" "$(payload PreToolUse)" bash "$FX/.codex/run-hook.sh" --sandbox chain:befor
if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && denied "befor is not in .codex/hook-chains.conf"; then ok "an unknown moment refuses the tool call"; else bad "an unknown moment (rc=$RC out=$OUT ran=$RAN)"; fi
run_in "$FX" "$(payload PreToolUse)" bash "$FX/.codex/run-hook.sh" --sandbox one.sh+two.sh
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$RAN" = "one.sh two.sh" ]; then ok "the form with file names works without the list"; else bad "the form with file names (rc=$RC out=$OUT ran=$RAN)"; fi

echo "== where the entries find the checkout =="
printf 'before 20 Bash: one.sh\n' > "$CONF"
cp "$CONF" "$TMP_ROOT/linked/.codex/hook-chains.conf"
for place in "$FX" "$FX/sub" "$TMP_ROOT/linked"; do
  ask PreToolUse Bash "$place"
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$RAN" = one.sh ]; then ok "it starts from ${place#"$TMP_ROOT/"}"; else bad "it does not start from ${place#"$TMP_ROOT/"} (rc=$RC out=$OUT ran=$RAN)"; fi
done
mkdir "$TMP_ROOT/bin"
printf '#!/bin/sh\nexit 128\n' > "$TMP_ROOT/bin/git"
chmod +x "$TMP_ROOT/bin/git"
run_in "$FX" "$(payload PreToolUse)" env PATH="$TMP_ROOT/bin:$PATH" sh -c "$(entry PreToolUse)"
if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && jq -e '.decision == "block"' >/dev/null 2>&1 <<< "$OUT"; then ok "a checkout that git refuses is refused"; else bad "a checkout that git refuses (rc=$RC out=$OUT ran=$RAN)"; fi

echo "== a worktree from before the list keeps working, with the checks of the main folder =="
LINKED="$TMP_ROOT/linked"
rm "$LINKED/.codex/hook-chains.conf"
printf '#!/bin/sh\necho "the old starter does not know $*" >&2\nexit 2\n' > "$LINKED/.codex/run-hook.sh"
rm -rf "$LINKED/scripts/hooks"
stub one.sh
mkdir -p "$LINKED/sub"
for place in "$LINKED" "$LINKED/sub"; do
  ask PreToolUse Bash "$place"
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$RAN" = one.sh ]; then ok "an ordinary call passes in ${place#"$TMP_ROOT/"}"; else bad "an ordinary call in ${place#"$TMP_ROOT/"} (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
done
stub one.sh 'echo "one says no" >&2; exit 2'
ask PreToolUse Bash "$LINKED"
if denied "one says no"; then ok "a forbidden call is refused there"; else bad "a forbidden call there (rc=$RC out=$OUT err=$ERR)"; fi
rm "$CONF"
ask PreToolUse Bash "$LINKED"
if [ "$RC" -eq 2 ] && [ -z "$OUT$RAN" ] && [[ $ERR == *"the old starter does not know"* ]]; then ok "without any list its own starter is asked, and its refusal stands"; else bad "without any list (rc=$RC out=$OUT ran=$RAN)"; fi
cp "$FX/.codex/run-hook.sh" "$LINKED/.codex/run-hook.sh"
ask PreToolUse Bash "$LINKED"
if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && denied "cannot read .codex/hook-chains.conf"; then ok "without any list Himmel's own starter refuses"; else bad "without any list, Himmel's own starter (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
ask PreToolUse Bash "$TMP_ROOT/outside"
if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && jq -e '.decision == "block"' >/dev/null 2>&1 <<< "$OUT"; then ok "outside a checkout the call is refused"; else bad "outside a checkout (rc=$RC out=$OUT)"; fi

echo "== the real checks =="
ask PreToolUse Bash "$REPO_ROOT"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "an ordinary command passes"; else bad "an ordinary command (rc=$RC out=$OUT err=$ERR)"; fi
run_in "$REPO_ROOT" '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git stash"}}' sh -c "$(entry PreToolUse)"
if [ "$RC" -eq 0 ] && denied block-git-stash; then ok "a forbidden command is refused"; else bad "a forbidden command (rc=$RC out=$OUT err=$ERR)"; fi

echo "== the shared reader =="
event_of() {
  case "$1" in before) echo PreToolUse ;; after) echo PostToolUse ;; session-start) echo SessionStart ;; stop) echo Stop ;; session-end) echo SessionEnd ;; esac
}
grep '^[a-z]' "$LIST" | while read -r moment seconds tools checks; do
  case "$moment" in before|after) text=$BLOCK ;; *) text=$FAILURE ;; esac
  printf '%s~%s~%s~%s %s\n' "$(event_of "$moment")" "${tools%:}" "$seconds" "$text" "$(tr ' ' '+' <<< "$checks")"
done > "$TMP_ROOT/full.want"
node "$EXPAND" "$HOOKS_JSON" > "$TMP_ROOT/full.json"
entries "$TMP_ROOT/full.json" > "$TMP_ROOT/full.now"
if [ -s "$TMP_ROOT/full.want" ] && cmp -s "$TMP_ROOT/full.want" "$TMP_ROOT/full.now"; then ok "the reader shows each line of the list as an entry of its own"
else bad "the reader shows other entries"; diff "$TMP_ROOT/full.want" "$TMP_ROOT/full.now"; fi

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
