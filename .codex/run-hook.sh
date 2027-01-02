#!/usr/bin/env bash
# Codex project hooks export the checkout root and pass the checks of a chain to the adapter.
case "$0" in
  -*|*$'\n'*) HOOK_DIR="$(dirname "$0")" ;;
  */*) HOOK_DIR=${0%/*}; HOOK_DIR=${HOOK_DIR:-/} ;;
  *) HOOK_DIR=. ;;
esac
if [[ $HOOK_DIR == /*/.codex && $HOOK_DIR != *//* && $HOOK_DIR != */./* &&
      $HOOK_DIR != */../* && $HOOK_DIR != *$'\n'* && ! -o physical ]]; then
  CLAUDE_PROJECT_DIR=${HOOK_DIR%/*}
else
  HOOK_DIR="$(cd "$HOOK_DIR" && pwd)"
  CLAUDE_PROJECT_DIR="$(cd "$HOOK_DIR/.." && pwd)"
fi
export CLAUDE_PROJECT_DIR
HIMMEL_CODEX_HOOK_LIFECYCLE=""
export HIMMEL_CODEX_HOOK_LIFECYCLE
HIMMEL_CODEX_HOOK_EVENT=""
export HIMMEL_CODEX_HOOK_EVENT
asked=""
while :; do
  case "${1:-}" in
    --asked) asked=1; shift ;;
    --lifecycle) HIMMEL_CODEX_HOOK_LIFECYCLE=1; shift ;;
    --permission-request) HIMMEL_CODEX_HOOK_EVENT=PermissionRequest; shift ;;
    --sandbox|--no-sandbox) shift ;;
    *) break ;;
  esac
done
hook=${1:-}
adapter="$CLAUDE_PROJECT_DIR/.codex/codex-hook-adapter.sh"
case "$hook" in chain:*) ;; *) exec bash "$adapter" "$hook" ;; esac

moment=${hook#chain:}
list="$CLAUDE_PROJECT_DIR/.codex/hook-chains.conf"
row='^(before|after|session-start|stop|session-end) ([1-9][0-9]*) ([^ ]+): ([A-Za-z0-9_.-]+( [A-Za-z0-9_.-]+)*)$'
why="cannot read .codex/hook-chains.conf"
limits=(); patterns=(); chains=()
if [ -f "$list" ] && [ -r "$list" ]; then
  why="$moment is not in .codex/hook-chains.conf"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    if ! [[ $line =~ $row ]]; then
      why="this line of .codex/hook-chains.conf cannot be read: ${line:0:200}"
      break
    fi
    [ "${BASH_REMATCH[1]}" = "$moment" ] || continue
    why=""
    limits+=("${BASH_REMATCH[2]}"); patterns+=("${BASH_REMATCH[3]}"); chains+=("${BASH_REMATCH[4]// /+}")
  done < "$list"
fi
[ -z "$why" ] || exec bash "$adapter" "chain: $why"

input="$(cat)"
stop_with() { bash "$adapter" "chain: $1" <<< "$input"; exit; }
tool=""
case "$moment ${patterns[*]} " in after*|*\ *[!-.*\ ]*)
  tool="$(jq -r '.tool_name | strings | select(test("[[:cntrl:]]") | not)' 2>/dev/null <<< "$input")"
  case "$tool" in *$'\n'*) tool="" ;; esac ;;
esac
applies() {
  case "$1" in -|'.*') return 0 ;; esac
  [ -n "$tool" ] || return 0
  case "$1" in
    *[!A-Za-z0-9_\|]*) [[ $tool =~ $1 ]] ;;
    *) case "|$1|" in *"|$tool|"*) return 0 ;; *) return 1 ;; esac ;;
  esac
}
within() {
  if command -v timeout >/dev/null 2>&1; then timeout -k 2 "$@"
  elif command -v perl >/dev/null 2>&1; then
    perl -e '
      my $seconds = shift;
      my $pid = fork;
      exit 125 unless defined $pid;
      if (!$pid) { setpgrp(0, 0); exec { $ARGV[0] } @ARGV; exit 127 }
      $SIG{ALRM} = sub { kill "TERM", -$pid; sleep 2; kill "KILL", -$pid; exit 124 };
      alarm $seconds;
      waitpid $pid, 0;
      exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' "$@"
  else
    echo "himmel: neither timeout nor perl is here, so no check can keep its time limit" >&2
    return 127
  fi
}
ask_chains() {
  local i="$1"
  shift
  [ "$#" -eq 0 ] || exec 3< <(ask_chains "$@")
  printf '%s' "$input" | within "${limits[i]}" bash "$adapter" "${chains[i]}" 3<&-
  printf '\036%s\036' "$?"
  [ "$#" -eq 0 ] || cat <&3
}

fitting=()
for i in "${!chains[@]}"; do
  applies "${patterns[i]}"
  case $? in
    0) fitting+=("$i") ;;
    1) ;;
    *) stop_with "the tool pattern ${patterns[i]} in .codex/hook-chains.conf cannot be read" ;;
  esac
done
[ "${#fitting[@]}" -gt 0 ] || stop_with "no line of .codex/hook-chains.conf covers the tool ${tool:0:80}"

phase="$CLAUDE_PROJECT_DIR/scripts/himmel/phase/codex-$moment.checks"
entry="${phase%/*}-entry.sh"
pin="$CLAUDE_PROJECT_DIR/scripts/hooks/lib/phase-pin.sh"
if [ -n "$tool" ] && [ -z "$asked$HIMMEL_CODEX_HOOK_EVENT" ] && [ -e "${HOME:-}/.himmel/phase/himmel" ] && [ -f "$phase" ] && [ -f "$entry" ] && [ -f "$pin" ]; then
  listed=""
  for i in "${fitting[@]}"; do listed="$listed${listed:++}${chains[i]}"; done
  if [ "${listed//+/$'\n'}" != "$(<"$phase")" ] || [[ "$(<"$pin")" != *"export PHASE_PIN_ENTRY='codex-$moment "* ]]; then :
  elif [ "$moment" = after ]; then
    said="$(HIMMEL_ENTRY_VERDICT=1 bash -p "$entry" PostToolUse codex-after 90 'exit 75' <<< "$input")"
    if [ "$?" = 90 ] && [ -z "$said" ]; then exit 0; fi
  else
    exec 4>&1
    said="$(HIMMEL_ENTRY_VERDICT=1 bash -p "$entry" PreToolUse codex-before 60 'exec bash "$CLAUDE_PROJECT_DIR/.codex/run-hook.sh" --asked chain:before >&4' <<< "$input" 2>&1 >/dev/null)"
    case $? in
      90) [ -z "$said" ] || printf '%s\n' "$said" >&2; exit 0 ;;
      2)
        [ "${#said}" -le 8000 ] || said="${said:0:8000} [shortened]"
        HOME=/dev/null jq -Rsc '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:rtrimstr("\n")}}' <<< "$said" || stop_with "$said"
        exit 0 ;;
    esac
    exec 4>&-
  fi
fi
answers="$(ask_chains "${fitting[@]}")"
said=""; unfinished=""
for i in "${fitting[@]}"; do
  answer=${answers%%$'\036'*}; answers=${answers#*$'\036'}
  code=${answers%%$'\036'*}; answers=${answers#*$'\036'}
  if [ "$code" != 0 ]; then unfinished="${unfinished:+$unfinished, }${chains[i]} (limit ${limits[i]} s, end ${code:-none})"
  elif [ -n "$answer" ]; then said="$said${answer%$'\n'}"$'\n'; fi
done
if [ "$moment" = before ]; then
  if [ -n "$said" ]; then printf '%s\n' "${said%%$'\n'*}"; exit 0; fi
  [ -z "$unfinished" ] || stop_with "no verdict from $unfinished; the call was not run. Try it once more, then tell the chief"
  exit 0
fi
[ "${#fitting[@]}" -gt 1 ] || { printf '%s' "$said"; said=""; }
case "$said" in
  *$'\n'?*)
    jq -cs '(map(.hookSpecificOutput.additionalContext // empty) | join("\n")) as $all
      | .[0] | .hookSpecificOutput.additionalContext = $all' <<< "$said" || printf '%s' "$said" ;;
  *) printf '%s' "$said" ;;
esac
[ -z "$unfinished" ] || { echo "himmel: did not finish: $unfinished" >&2; exit 1; }
