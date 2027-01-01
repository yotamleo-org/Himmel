#!/usr/bin/env bash
# Promise: a command check gives one answer, whichever blank of PowerShell stands in the command and whatever language is set.
set -uo pipefail
HOOKS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
T="$(mktemp -d "${TMPDIR:-/tmp}/guard-unwrap-blanks.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir "$T/home"
pass=0 fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

ask() {
  local hook=$1 tool=$2 text=$3 lang=$4 rc=0
  jq -n --arg t "$tool" --arg c "$text" --arg d "$T/home" '{hook_event_name:"PreToolUse",tool_name:$t,cwd:$d,tool_input:{command:$c}}' |
    (cd "$T/home" && env -u LC_ALL -u LANG -u LC_CTYPE ${lang:+"$lang"} HOME="$T/home" CLAUDE_PROJECT_DIR="$T/home" \
      bash "$HOOKS/$hook.sh") >/dev/null 2>"$T/err.$5" || rc=$?
  printf '%s\n' "$rc" > "$T/rc.$5"
}

blanks=(09 0B 0C 'C2 85' 'C2 A0' 'E1 9A 80' 'E2 80 80' 'E2 80 81' 'E2 80 82' 'E2 80 83' 'E2 80 84' 'E2 80 85' 'E2 80 86' 'E2 80 87'
  'E2 80 88' 'E2 80 89' 'E2 80 8A' 'E2 80 A8' 'E2 80 A9' 'E2 80 AF' 'E2 81 9F' 'E3 80 80')
blank() { printf '%b' "\\x${1// /\\x}"; }

n=0
names=() wants=()
row() {
  n=$((n + 1)) names[n]=$1 wants[n]=$2
  ask "$3" "$4" "$5" "$6" "$n" &
  [ $((n % 8)) -ne 0 ] || wait
}

while IFS='|' read -r hook tool text; do
  row "$hook, $tool, ordinary spaces" 2 "$hook" "$tool" "${text//@/ }" LANG=en_US.UTF-8
  for lang in '' LC_ALL=C LANG=en_US.UTF-8; do
    for hex in "${blanks[@]}"; do
      row "$hook, $tool, blank $hex, ${lang:-no language}" 2 "$hook" "$tool" "${text//@/$(blank "$hex")}" "$lang"
    done
  done
  for hex in 'C2 A0' 'E2 80 83'; do
    row "$hook, $tool, a harmless command with blank $hex" 0 "$hook" "$tool" "Write-Output$(blank "$hex")made-up" LANG=en_US.UTF-8
  done
  row "$hook, $tool, letters and a dash outside ASCII" 0 "$hook" "$tool" 'echo "Größe — fertig"' LANG=en_US.UTF-8
done <<'CASES'
block-destructive-commands|PowerShell|Get-Date;@Stop-Process@-Name@made-up
block-destructive-commands|Bash|pwsh -c "git@reset@--hard"
block-read-secrets|PowerShell|Get-Content@.env
block-git-stash|PowerShell|git@stash@drop
block-docker-privesc|PowerShell|docker@run@--privileged@made-up
block-infra-destroy|PowerShell|terraform@destroy
CASES
wait
second='    (denied with its special blanks read as ordinary spaces)'
for ((i = 1; i <= n; i++)); do
  got="$(cat "$T/rc.$i")"
  case "$got:${names[i]}" in
    2:*ordinary\ spaces*) cp "$T/err.$i" "$T/plain" ;;
    2:*'blank 09'* | 0:*) ;;
    *) { cat "$T/plain"; echo "$second"; } | cmp -s - "$T/err.$i" || got="$got for another reason" ;;
  esac
  if [ "$got" = "${wants[i]}" ]; then ok "${names[i]}"
  else bad "${names[i]} (want ${wants[i]}, got $got: $(head -c 200 "$T/err.$i"))"; fi
done

call() { jq -nc --arg c "$1" '{tool_name:"PowerShell",tool_input:{command:$c}}'; }
rc=0
{ echo null; call "Write-Output$(blank 'C2 A0')made-up"; } | HOME="$T/home" bash "$HOOKS/block-docker-privesc.sh" >/dev/null 2>&1 || rc=$?
if [ "$rc" = 0 ]; then ok "a harmless command behind another JSON text runs"; else bad "a harmless command behind another JSON text runs (got $rc)"; fi
rc=0
call "git$(blank 'C2 A0')stash$(blank 'C2 A0')drop" | HOME="$T/home" bash -c 'sed() { cat; }; export -f sed; exec bash "$1"' _ "$HOOKS/block-git-stash.sh" >/dev/null 2>&1 || rc=$?
if [ "$rc" = 2 ]; then ok "an inherited sed function does not stop the second reading"; else bad "an inherited sed function does not stop the second reading (got $rc)"; fi

mkdir -p "$T/hooks/lib"
cp "$HOOKS/block-git-stash.sh" "$T/hooks/" && cp "$HOOKS/lib/hook-jq.sh" "$T/hooks/lib/"
HOOKS="$T/hooks"
ask block-git-stash PowerShell "git$(blank 'C2 A0')status" LANG=en_US.UTF-8 lost
if [ "$(cat "$T/rc.lost")" = 2 ] && grep -q 'cannot load' "$T/err.lost"; then ok "without the helper a command with such a blank is refused"
else bad "without the helper a command with such a blank is refused (got $(cat "$T/rc.lost"))"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
