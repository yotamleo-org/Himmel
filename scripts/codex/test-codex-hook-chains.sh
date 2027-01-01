#!/usr/bin/env bash
# An entry of .codex/hooks.json names a chain; .codex/hook-chains.conf lists its checks.
# Promise: an update that adds a check leaves every Codex entry, and so its approval, as it is, and a chain that cannot be read refuses the call.
# A new check must not change an entry, because Codex approves an entry by its text and time limit.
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
LOOKUP='r=$(git rev-parse --show-toplevel 2>/dev/null) && [ -f "$r/.codex/run-hook.sh" ] || { '
EXEC='exec bash "$r/.codex/run-hook.sh" "$@"'
BLOCK="sh -c '$LOOKUP"'printf "%s\n" "{\"decision\":\"block\",\"reason\":\"'"$FB"'; fail closed\"}"; exit 0; }; '"$EXEC' run-hook.sh --sandbox"
FAILURE="sh -c '$LOOKUP"'echo "'"$FB"'; hook did not run" >&2; exit 1; }; '"$EXEC' run-hook.sh --sandbox --lifecycle"

while IFS='~' read -r event matcher limit form chain; do
  case "$form" in block) text=$BLOCK ;; *) text=$FAILURE ;; esac
  printf '%s~%s~%s~%s %s\n' "$event" "$matcher" "$limit" "$text" "$chain"
done > "$TMP_ROOT/entries.want" <<'EOF'
PreToolUse~Bash~60~block~chain:shell
PreToolUse~Bash~180~block~chain:shell-egress
PreToolUse~Read|Grep~60~block~chain:read
PreToolUse~mcp__.*(delete|Delete|trash|Trash|destructive|Destructive|send_message|reply|forward|share_file).*~60~block~chain:mcp-write
PreToolUse~.*~10~block~chain:any-tool
PreToolUse~mcp__.*(t3_mcp_server_update|tool_call|javascript_tool|browser_evaluate|browser_run_code_unsafe).*~60~block~chain:mcp-run
PostToolUse~.*~60~block~chain:output
PostToolUse~.*~15~block~chain:output-peer
PostToolUse~.*~15~block~chain:output-phi
SessionStart~-~60~failure~chain:session-start
Stop~-~15~failure~chain:stop-status
Stop~-~15~failure~chain:stop-ticket
Stop~-~30~failure~chain:stop-wiki
SessionEnd~-~3~failure~chain:session-end
EOF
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

echo "== no check was lost when the entries got a chain =="
while IFS=: read -r name old; do
  kept=""
  while IFS= read -r check; do
    case "$old " in *" $check "*) kept="$kept $check" ;; esac
  done < <(sed -n "s/^$name: //p" "$LIST" | tr ' ' '\n')
  if [ "$kept" = "$old" ]; then ok "$name still starts what it started before, in that order"
  else bad "$name started$old before, of these now$kept"; fi
done <<'EOF'
shell: auto-approve-safe-bash.sh block-read-secrets.sh block-destructive-commands.sh block-git-stash.sh block-docker-privesc.sh block-infra-destroy.sh block-whole-disk-search.sh
shell-egress: block-graphify-egress.sh
read: block-read-secrets.sh
mcp-write: mcp-policy.sh
any-tool: peer-taint-gate.sh
mcp-run: mcp-policy.sh
output: detect-token-in-output.sh
output-peer: peer-taint-mark.sh
output-phi: phi-read-mark.sh
session-start: record-hook-integrity.sh check-update-available.sh inject-initiative.sh inject-where-are-we.sh inject-doc-freshness.sh record-primary-baseline.sh peer-taint-resume.sh
stop-status: refresh-where-are-we-on-end.sh
stop-ticket: jira-nudge-on-end.sh
stop-wiki: end-session-wiki.sh
session-end: telegram-session-end.sh
EOF

echo "== the entries start the checks of the list =="
FX="$TMP_ROOT/fx"
export CHAIN_LOG="$TMP_ROOT/ran.log"
mkdir -p "$FX/.codex" "$FX/scripts/hooks"
cp "$HOOKS_JSON" "$LIST" "$REPO_ROOT/.codex/run-hook.sh" "$REPO_ROOT/.codex/codex-hook-adapter.sh" "$FX/.codex/"
for check in $(sed -n 's/^[a-z][a-z0-9-]*: //p' "$LIST") chain-probe.sh; do
  printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "%%s " "${0##*/}" >> "$CHAIN_LOG"\n' > "$FX/scripts/hooks/$check"
done
git init -q "$FX" || { echo "precondition: could not build the git fixture" >&2; exit 1; }

run_in() {
  local dir="$1" payload="$2"; shift 2
  : > "$CHAIN_LOG"
  OUT="$(cd "$dir" && printf '%s' "$payload" | env -u CLAUDE_PROJECT_DIR -u HIMMEL_CONSOLE_LEG -u HIMMEL_HOOK_INTEGRITY_DIR \
    HOME="$TMP_ROOT/home" RUN_HOOK_CHAIN_SKIP_LOG=1 "$@" 2>"$TMP_ROOT/err")"
  RC=$?
  ERR="$(cat "$TMP_ROOT/err")"
  RAN="$(cat "$CHAIN_LOG")"
  RAN="${RAN% }"
}
payload() { jq -cn --arg event "$1" '{hook_event_name: $event, tool_name: "Bash", tool_input: {command: "git status"}}'; }
started() {
  local event command
  entries "$FX/.codex/hooks.json" | while IFS= read -r line; do
    event=${line%%~*}
    command="sh -c ${line#*~sh -c }"
    run_in "$FX" "$(payload "$event")" sh -c "$command"
    printf '%s rc=%s out=%s %s\n' "${command##*chain:}" "$RC" "$OUT" "$RAN"
  done
}
listed() {
  local name
  entries "$FX/.codex/hooks.json" | while IFS= read -r line; do
    name=${line##*chain:}
    printf '%s rc=0 out= %s\n' "$name" "$(sed -n "s/^$name: //p" "$1")"
  done
}
same() {
  if [ -s "$2" ] && cmp -s "$2" "$3"; then ok "$1"; else bad "$1"; diff "$2" "$3"; fi
}
listed "$LIST" > "$TMP_ROOT/before.want"
started > "$TMP_ROOT/before.now"
same "each entry starts the checks of its chain, in order" "$TMP_ROOT/before.want" "$TMP_ROOT/before.now"

sed 's/^shell: .*/& chain-probe.sh/' "$LIST" > "$FX/.codex/hook-chains.conf"
sed 's/^shell rc=.*/& chain-probe.sh/' "$TMP_ROOT/before.now" > "$TMP_ROOT/after.want"
started > "$TMP_ROOT/after.now"
same "a check added to the shell chain runs last there, and every other entry starts what it did" "$TMP_ROOT/after.want" "$TMP_ROOT/after.now"
if grep -q '^shell rc=.* chain-probe\.sh$' "$TMP_ROOT/after.now"; then ok "the added check ran"; else bad "the added check did not run"; fi
entries "$FX/.codex/hooks.json" > "$TMP_ROOT/entries.after"
same "the added check leaves the text of every entry as it was" "$TMP_ROOT/entries.now" "$TMP_ROOT/entries.after"
if cmp -s "$HOOKS_JSON" "$FX/.codex/hooks.json"; then ok "the added check leaves hooks.json byte-identical"; else bad "hooks.json changed"; fi

printf 'shell: block-git-stash.sh\nread: chain-probe.sh' > "$FX/.codex/hook-chains.conf"
run_in "$FX" "$(payload PreToolUse)" bash "$FX/.codex/run-hook.sh" --sandbox chain:read
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$RAN" = chain-probe.sh ]; then ok "a last line without a line end counts"
else bad "a last line without a line end (rc=$RC out=$OUT ran=$RAN)"; fi

echo "== a chain without checks refuses =="
refuses() {
  local label="$1" chain="$2" why="$3"
  run_in "$FX" "$(payload PreToolUse)" bash "$FX/.codex/run-hook.sh" --sandbox "$chain"
  if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && printf '%s' "$OUT" | jq -e --arg why "$why" \
    '.hookSpecificOutput | .hookEventName == "PreToolUse" and .permissionDecision == "deny" and (.permissionDecisionReason | contains($why))' >/dev/null 2>&1
  then ok "$label refuses the tool call"; else bad "$label before a tool call (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi

  run_in "$FX" "$(payload PermissionRequest)" bash "$FX/.codex/run-hook.sh" --sandbox --permission-request "$chain"
  if [ "$RC" -eq 0 ] && [ -z "$RAN" ] && printf '%s' "$OUT" | jq -e --arg why "$why" \
    '.hookSpecificOutput | .hookEventName == "PermissionRequest" and .decision.behavior == "deny" and (.decision.message | contains($why))' >/dev/null 2>&1
  then ok "$label refuses the permission request"; else bad "$label on a permission request (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi

  run_in "$FX" "$(payload Stop)" bash "$FX/.codex/run-hook.sh" --sandbox --lifecycle "$chain"
  case "$ERR" in *"$why"*"did not run"*) said=1 ;; *) said=0 ;; esac
  if [ "$RC" -eq 1 ] && [ -z "$OUT$RAN" ] && [ "$said" -eq 1 ]
  then ok "$label fails a lifecycle entry with the reason"; else bad "$label on a lifecycle entry (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi
}
cp "$LIST" "$FX/.codex/hook-chains.conf"
refuses "an unknown chain" chain:no-such-chain "not in .codex/hook-chains.conf"
refuses "the start of a chain name" chain:shel "not in .codex/hook-chains.conf"
refuses "a chain without a name" chain: "not in .codex/hook-chains.conf"
refuses "a chain name without its mark" shell "'shell' not found"
sed 's/^shell: .*/shell:/' "$LIST" > "$FX/.codex/hook-chains.conf"
refuses "an empty chain" chain:shell "no checks in .codex/hook-chains.conf"
printf 'shell: block-git-stash.sh\nshell: block-git-stash.sh chain-probe.sh\n' > "$FX/.codex/hook-chains.conf"
refuses "a chain that is listed twice" chain:shell "twice in .codex/hook-chains.conf"
printf 'shell: block-git-stash.sh+chain-probe.sh\n' > "$FX/.codex/hook-chains.conf"
refuses "a chain with another mark between its checks" chain:shell "is not a list of file names"
for gap in '' '  ' $'\t'; do
  printf 'shell:%schain-probe.sh\n' "$gap" > "$FX/.codex/hook-chains.conf"
  refuses "a chain with '$gap' after its name" chain:shell "is not a list of file names"
done
printf 'shell: chain-probe.sh \n' > "$FX/.codex/hook-chains.conf"
refuses "a chain with a blank at its end" chain:shell "is not a list of file names"
printf 'shell: block-git-stash.sh no-such-check.sh\n' > "$FX/.codex/hook-chains.conf"
refuses "a chain with a check that is not there" chain:shell "'no-such-check.sh' not found"
: > "$FX/.codex/hook-chains.conf"
refuses "an empty list" chain:shell "not in .codex/hook-chains.conf"
rm "$FX/.codex/hook-chains.conf"
refuses "a missing list" chain:shell "cannot read .codex/hook-chains.conf"
mkdir "$FX/.codex/hook-chains.conf"
refuses "a list that is a folder" chain:shell "cannot read .codex/hook-chains.conf"
rmdir "$FX/.codex/hook-chains.conf"

run_in "$FX" "$(payload PreToolUse)" bash "$FX/.codex/run-hook.sh" --sandbox block-git-stash.sh+chain-probe.sh
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ "$RAN" = "block-git-stash.sh chain-probe.sh" ]; then ok "the form with file names works without a list"
else bad "the form with file names (rc=$RC out=$OUT err=$ERR ran=$RAN)"; fi

echo "== the real shell chain =="
SHELL_CMD="$BLOCK chain:shell"
denied() { printf '%s' "$OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny" or .decision == "block"' >/dev/null 2>&1; }
run_in "$REPO_ROOT" "$(payload PreToolUse)" sh -c "$SHELL_CMD"
if [ "$RC" -eq 0 ] && ! denied; then ok "an ordinary command passes"; else bad "an ordinary command (rc=$RC out=$OUT err=$ERR)"; fi
run_in "$REPO_ROOT" '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git stash"}}' sh -c "$SHELL_CMD"
if [ "$RC" -eq 0 ] && denied; then ok "a command the chain forbids is refused"; else bad "a forbidden command (rc=$RC out=$OUT err=$ERR)"; fi

echo "== the shared reader =="
sed -n 's/^\([a-z][a-z0-9-]*\): .*/\1/p' "$LIST" | sort > "$TMP_ROOT/names.list"
sed 's/.* chain://' "$TMP_ROOT/entries.now" | sort > "$TMP_ROOT/names.entries"
same "the list and the entries name the same chains" "$TMP_ROOT/names.list" "$TMP_ROOT/names.entries"

while IFS= read -r line; do
  name=${line##*chain:}
  printf '%s%s\n' "${line%chain:*}" "$(sed -n "s/^$name: //p" "$LIST" | tr ' ' '+')"
done < "$TMP_ROOT/entries.now" > "$TMP_ROOT/full.want"
node "$EXPAND" "$HOOKS_JSON" > "$TMP_ROOT/full.json"
entries "$TMP_ROOT/full.json" > "$TMP_ROOT/full.now"
same "the reader puts the checks of the list into the entries" "$TMP_ROOT/full.want" "$TMP_ROOT/full.now"

reader_fails() {
  if node "$EXPAND" "$HOOKS_JSON" "$2" > "$TMP_ROOT/reader.out" 2>/dev/null; then bad "the reader accepts $1"
  elif [ -s "$TMP_ROOT/reader.out" ]; then bad "the reader prints entries for $1"
  else ok "the reader fails on $1"; fi
}
sed '/^read: /d' "$LIST" > "$TMP_ROOT/unknown.conf"
reader_fails "an unknown chain" "$TMP_ROOT/unknown.conf"
sed 's/^read: .*/read:/' "$LIST" > "$TMP_ROOT/empty.conf"
reader_fails "an empty chain" "$TMP_ROOT/empty.conf"
{ cat "$LIST"; echo 'read: chain-probe.sh'; } > "$TMP_ROOT/twice.conf"
reader_fails "a chain that is listed twice" "$TMP_ROOT/twice.conf"
sed 's/^shell: \([^ ]*\) /shell: \1+/' "$LIST" > "$TMP_ROOT/mark.conf"
reader_fails "another mark between two checks" "$TMP_ROOT/mark.conf"
sed 's/^read: /read:  /' "$LIST" > "$TMP_ROOT/gap.conf"
reader_fails "two blanks after a chain name" "$TMP_ROOT/gap.conf"
reader_fails "a missing list" "$TMP_ROOT/none.conf"

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
