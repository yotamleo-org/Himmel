#!/usr/bin/env bash
# Codex reads refusals and context as JSON on stdout. Checks may also refuse with exit 2.
set -u
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
unset RS_GLOB_MEMO

started_for=PreToolUse
[ "${HIMMEL_CODEX_HOOK_EVENT:-}" != PermissionRequest ] || started_for=PermissionRequest

emit_deny() {
  local r="$1" ev="${2:-$started_for}"
  case "$ev" in PreToolUse|PermissionRequest) ;; *) ev="PreToolUse" ;; esac
  [ "${#r}" -le 8000 ] || r="${r:0:8000} [shortened]"
  if [ "$ev" = PermissionRequest ]; then
    printf '%s' "$r" | jq -Rsc \
      '{hookSpecificOutput:{hookEventName:"PermissionRequest",decision:{behavior:"deny",message:.}}}' 2>/dev/null ||
      printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"blocked fail-closed (jq could not format the reason)"}}}\n'
    exit 0
  fi
  printf '%s' "$r" | jq -Rsc --arg ev "$ev" \
    '{hookSpecificOutput:{hookEventName:$ev,permissionDecision:"deny",permissionDecisionReason:.}}' 2>/dev/null ||
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"blocked fail-closed (jq could not format the reason)"}}\n'
  exit 0
}

emit_context() {
  local r="$1" ev="$2"
  case "$ev" in PostToolUse|SessionStart|UserPromptSubmit) ;; *) ev="PostToolUse" ;; esac
  jq -cn --arg ev "$ev" --arg r "$r" \
    '{hookSpecificOutput:{hookEventName:$ev,additionalContext:$r}}'
  exit 0
}

fail_precondition() {
  if [ "${HIMMEL_CODEX_HOOK_LIFECYCLE:-}" = "1" ]; then
    printf '%s; advisory hook did not run\n' "$1" >&2
    exit 1
  fi
  if [ "$(jq -rs 'select(length == 1) | .[0].hook_event_name? // empty' 2>/dev/null)" = PermissionRequest ]; then
    started_for=PermissionRequest
  fi
  emit_deny "$1"
}

read_payload() {
  local origin=production packed named header
  if [ -n "${RUN_HOOK_CHAIN_RUN_LOG:-}" ]; then
    origin="test"
  elif [ -n "${RUN_HOOK_CHAIN_SKIP_LOG:-}" ]; then
    origin=skip
  fi
  # shellcheck disable=SC2016
  header='
    def ident($re): if type == "string" and test($re) then . else null end;
    def event_name: ident("\\A[A-Za-z]{1,40}\\z");
    def log_header:
      select($origin != "skip")
      | (.tool_use_id | ident("\\A[A-Za-z0-9_.:-]{1,128}\\z")) as $call
      | select($origin == "test" or $call != null)
      | {
          origin: (if ((.session_id | type == "string" and length > 0 and (test("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\\A[0-9]{8}_[0-9]{6}_[0-9a-f]+\\z"; "i") | not))
            or ($call != null and ($call | length) < 4)) then "test" else $origin end),
          event: (.hook_event_name | event_name),
          session: ((.session_id | ident("\\A[A-Za-z0-9_.:-]{1,128}\\z")) // "unknown"),
          callId: $call,
          tool: (.tool_name | ident("\\A[A-Za-z0-9_.:-]{1,160}\\z"))
        };'
  if packed="$(exec jq -csj --arg origin "$origin" "$header"'
      select(length == 1) | .[0] + {himmel_lane: "codex"}
      | ((.hook_event_name // "PreToolUse") | event_name) as $event
      | select($event != null)
      | $event, "\t", (log_header // ""), "\t",
        ((.session_id | ident("\\A[A-Za-z0-9_-]+\\z")) // ""), "\t", .
    ' 2>/dev/null <<< "$input")" && [[ $packed == *$'\t'*$'\t'*$'\t'* ]]; then
    ev=${packed%%$'\t'*}
    packed=${packed#*$'\t'}
    run_header=${packed%%$'\t'*}
    packed=${packed#*$'\t'}
    session=${packed%%$'\t'*}
    input=${packed#*$'\t'}
    return 0
  fi

  if named="$(printf '%s' "$input" | jq -c '. + {himmel_lane: "codex"}' 2>/dev/null)" && [ -n "$named" ]; then
    input="$named"
  fi
  ev="$(printf '%s' "$input" | jq -r '.hook_event_name // "PreToolUse"' 2>/dev/null || echo PreToolUse)"
  run_header="$(printf '%s' "$input" | jq -c --arg origin "$origin" "$header log_header" 2>/dev/null)"
  session="$(printf '%s' "$input" | jq -r '.session_id | strings | select(test("\\A[A-Za-z0-9_-]+\\z"))' 2>/dev/null)"
  return 0
}

check_pins() {
  local dir out line rc
  pin_refusal=""
  dir="${HIMMEL_HOOK_INTEGRITY_DIR:-${HOME:-}/.claude/himmel/hook-integrity}"
  [ -n "$session" ] || return 0
  [ -e "$dir/$session.json" ] || [ -e "$dir/$session.recorder" ] || return 0
  [ "${#scripts[@]}" -gt 0 ] || return 0
  out="$(node "$proj/.codex/verify-hooks.js" "${scripts[@]}" 2>&1 <<< "$input")"
  rc=$?
  scripts=()
  while IFS= read -r line; do
    case "$line" in
      'pinned-ok '*) scripts+=("${line#pinned-ok }") ;;
      ?*) pin_refusal="${pin_refusal:+$pin_refusal$nl}$line" ;;
    esac
  done <<< "$out"
  case "$rc" in
    0) [ -z "$pin_refusal" ] || printf '%s\n' "$pin_refusal" >&2
       pin_refusal="" ;;
    2) ;;
    *) scripts=()
       pin_refusal="himmel hook-integrity: the pin check did not run (exit $rc); fail closed$nl$pin_refusal" ;;
  esac
}

read_clock() {
  local t
  if [ "${BASH_VERSINFO[0]}" -ge 5 ]; then
    t=${EPOCHREALTIME:-}
    t=${t//[!0123456789]/}
    if [ -n "$t" ]; then
      clock_ms="${t%???}"
      return
    fi
  fi
  if [ "$date_seconds" = 0 ]; then
    t="$(exec date +%s%3N 2>/dev/null)"
    case "$t" in
      ''|*[!0-9]*) date_seconds=1 ;;
      *) clock_ms=$((10#$t)); return 0 ;;
    esac
  fi
  t="$(exec date +%s)" || return 1
  case "$t" in ''|*[!0-9]*) return 1 ;; esac
  clock_ms=$((10#$t * 1000))
}

start_log() {
  run_start_ms=
  case "$ev" in PreToolUse|PermissionRequest) ;; *) return 0 ;; esac
  [ -n "$run_header" ] || return 0
  date_seconds=0
  if read_clock; then
    run_start_ms=$clock_ms
    member_start_ms=$clock_ms
  fi
}

log_member() {
  [ -n "$run_start_ms" ] || return 0
  if ! read_clock; then
    run_start_ms=
    return 0
  fi
  [ "$clock_ms" -ge "$member_start_ms" ] || clock_ms=$member_start_ms
  run_members="${run_members}${script##*/}	${member_outcome}	${member_reason}	$((clock_ms - member_start_ms))${nl}"
  member_start_ms=$clock_ms
}

log_run() {
  local exit_code="$1" file dir inv row home="$proj" link=
  if [ -f "$proj/.git" ]; then
    IFS= read -r link < "$proj/.git" || true
    link=${link#gitdir: }
    link=${link%$'\r'}
    case "$link" in /*|[A-Za-z]:*) ;; *) link="$proj/$link" ;; esac
    case "$link" in
      */.git/worktrees/*)
        [ ! -f "${link%/.git/worktrees/*}/scripts/hooks/run-hook-with-bash.js" ] || home=${link%/.git/worktrees/*} ;;
    esac
  fi
  file="${RUN_HOOK_CHAIN_RUN_LOG:-$home/.claude/logs/hook-runs.jsonl}"
  inv="$(exec od -An -N6 -tx1 /dev/urandom)"
  inv=${inv// /}
  inv=${inv//$'\n'/}
  [ -n "$inv" ] || return 0
  case "$file" in
    -*|*/|*$'\n'*) dir="$(dirname "$file")" ;;
    */*) dir=${file%/*}; dir=${dir:-/} ;;
    *) dir=. ;;
  esac
  [ -d "$dir" ] || mkdir -p "$dir" || return 0
  row="$(exec jq -c --arg members "$run_members" --arg inv "$inv" \
    --argjson start "$run_start_ms" --argjson end "$clock_ms" --argjson code "$exit_code" '
      {
        ts: (($start / 1000 | floor | strftime("%Y-%m-%dT%H:%M:%S")) + "." + ((($start % 1000) + 1000) | tostring | .[1:]) + "Z"),
        v: 1
      } + . + {
        invocation: $inv,
        exit: $code,
        elapsed: ($end - $start),
        host: {declaredS: null, loadRatio: null, pace: null, stretched: false, preClockMs: null},
        members: ([$members | split("\n")[] | select(length > 0) | split("\t")]
          | reduce .[] as $m ({n: {}, out: []};
              ((.n[$m[0]] // 0) + 1) as $occ
              | .n[$m[0]] = $occ
              | .out += [{member: $m[0], occurrence: $occ, outcome: $m[1], elapsed: ($m[3] | tonumber)}
                         + (if $m[2] == "" then {} else {reason: $m[2]} end)])
          | .out),
        harness: "codex"
      }' <<< "$run_header")"
  [ -n "$row" ] || return 0
  if command -v timeout >/dev/null 2>&1; then
    timeout 2 tee -a "$file" <<< "$row" >/dev/null
  else
    ( printf '%s\n' "$row" >> "$file" )
  fi
}

run_log() {
  [ -n "$run_start_ms" ] || return 0
  log_run "$1" >/dev/null 2>&1 || :
}

name="${1:-}"
[ -n "$name" ] || fail_precondition "codex-hook-adapter: missing script name — fail closed"
[ -n "${CLAUDE_PROJECT_DIR:-}" ] || fail_precondition "codex-hook-adapter: CLAUDE_PROJECT_DIR unset — fail closed"
proj="${CLAUDE_PROJECT_DIR//\\//}"

case "$name" in
  +*|*+|*++*|*[!A-Za-z0-9._+-]*)
    fail_precondition "codex-hook-adapter: malformed guardrail chain '$name' — fail closed" ;;
esac
scripts=()
oldifs="$IFS"; IFS='+'
for n in $name; do
  IFS="$oldifs"
  [ -f "$proj/scripts/hooks/$n" ] || fail_precondition "codex-hook-adapter: guardrail '$n' not found at $proj/scripts/hooks/$n — fail closed"
  scripts+=("$proj/scripts/hooks/$n")
  IFS='+'
done
IFS="$oldifs"
[ "${#scripts[@]}" -gt 0 ] || fail_precondition "codex-hook-adapter: guardrail chain '$name' resolved to no members — fail closed"

input="$(exec cat)"
nl='
'
session=""
read_payload
[ "$started_for" != PermissionRequest ] || ev=PermissionRequest
case "$ev" in ''|*"$nl"*) [ "${HIMMEL_CODEX_HOOK_LIFECYCLE:-}" = "1" ] || ev=PreToolUse ;; esac
check_pins
if [ "$ev" = SessionStart ] && [ "${scripts[0]:+${scripts[0]##*/}}" = record-hook-integrity.sh ]; then
  [ -z "$pin_refusal" ] || printf '%s\n' "$pin_refusal" >&2
  printf '%s' "$input" | bash "${scripts[0]}" >/dev/null 2>&1
  scripts=("${scripts[@]:1}")
  check_pins
fi
if [ -n "$pin_refusal" ]; then
  case "$ev" in
    PreToolUse|PermissionRequest) emit_deny "$pin_refusal" "$ev" ;;
    SessionStart|UserPromptSubmit|Stop|SessionEnd) printf '%s\n' "$pin_refusal" >&2 ;;
    *) emit_context "$pin_refusal" "$ev" ;;
  esac
fi
case "$ev" in
  SessionStart|UserPromptSubmit)
    cbody=""
    for script in ${scripts[@]+"${scripts[@]}"}; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      one="${one%$'\r'}"
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && emit_context "$cbody" "$ev"
    exit 0
    ;;
  Stop|SessionEnd)
    cbody=""
    for script in ${scripts[@]+"${scripts[@]}"}; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      one="${one%$'\r'}"
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && printf '%s\n' "$cbody" >&2
    exit 0
    ;;
esac

advisory=""
failed=""
run_members=""
deny_behavior_pattern='"decision"[[:space:]]*:[[:space:]]*\{.*"behavior"[[:space:]]*:[[:space:]]*"deny"'
permission_denied() {
  local behavior
  behavior="$(printf '%s\n' "$1" | sed -n '/^[[:space:]]*{/,$p' |
    jq -rn 'inputs | .hookSpecificOutput?.decision?.behavior? // empty' 2>/dev/null)"
  case "$nl$behavior$nl" in
    *"${nl}deny$nl"*) return 0 ;;
    *"${nl}allow$nl"*) return 1 ;;
  esac
  [[ $1 =~ $deny_behavior_pattern ]]
}
deny_pattern='"permissionDecision"[[:space:]]*:[[:space:]]*"deny"'
restore_nocasematch=0
shopt -q nocasematch && restore_nocasematch=1
start_log
for script in "${scripts[@]}"; do
  said=""; remarked=""
  if [ "$ev" = PermissionRequest ]; then
    captured="$( exec 3>&1
      errors="$( { printf '%s' "$input" | bash "$script" 2>&1 >&3 3>&-; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
      printf '\036%s' "${errors//$'\036'/}" )"
    said="${captured%$'\036'*}"
    remarked="${captured##*$'\036'}"
    captured="$said$remarked"
    remarked="${remarked%EXIT:*}"
  else
    captured="$( { printf '%s' "$input" | bash "$script" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
  fi
  code="${captured##*EXIT:}"
  out="${captured%EXIT:*}"
  out="${out%$'\n'}"; out="${out%$'\r'}"

  is_deny=0
  [ "$code" = "2" ] && is_deny=1
  shopt -u nocasematch
  if [[ ${out//$'\n'/X} =~ $deny_pattern ]]; then
    is_deny=1
  fi
  if [ "$ev" = PermissionRequest ] && permission_denied "$said"; then
    is_deny=1
  fi
  [ "$restore_nocasematch" = 0 ] || shopt -s nocasematch
  case "$ev" in
    PreToolUse|PermissionRequest)
      for answer in "$out" "$remarked"; do
        case "$answer" in
          *'"decision"'*)
            printf '%s\n' "$answer" | grep -Eq '"decision"[[:space:]]*(:[[:space:]]*("block"|$)|$)|\\u00[67]'
            if [ "$?" != 1 ] && { printf '%s\n' "$answer" | grep -Eq '^[[:space:]]*\{.*"decision"[[:space:]]*:[[:space:]]*"block"' ||
               printf '%s\n' "$answer" | sed -n '/^[[:space:]]*{/,$p' | jq -en 'input | .decision == "block"' >/dev/null 2>&1; }; then
              is_deny=1
            fi ;;
        esac
      done
      if [ "$is_deny" = 1 ]; then
        case "$out" in
          *[![:space:]]*) ;;
          *)
            case "${script##*/}" in
              auto-arm-on-cap.sh|guard-worker-context-handoff.sh) is_deny=0 ;;
              *) out="${script##*/} refused this call and gave no reason. Tell the chief." ;;
            esac ;;
        esac
      fi ;;
  esac

  member_outcome=allow; member_reason=""
  if [ "$is_deny" = "1" ]; then
    member_outcome=deny; member_reason=RULE
  elif [ "$code" != "0" ]; then
    member_outcome=error; member_reason="EXIT=$code"
    case "${script##*/}" in
      auto-arm-on-cap.sh|guard-worker-context-handoff.sh) ;;
      *) failed="${failed:+$failed, }${script##*/} (exit ${code:-none})" ;;
    esac
  fi
  log_member

  if [ "$is_deny" = "1" ]; then
    run_log 2
    case "$ev" in
      PreToolUse|PermissionRequest)
        emit_deny "$out" "$ev"
        ;;
      *)
        emit_context "$out" "$ev"
        ;;
    esac
  fi

  [ -n "$out" ] && advisory="${advisory:+$advisory$nl}$out"
done

if [ -n "$failed" ]; then
  case "$ev" in
    PreToolUse|PermissionRequest)
      run_log 2
      emit_deny "no verdict from $failed; the call was not run. Try it once more, then tell the chief${advisory:+$nl$advisory}" "$ev" ;;
  esac
fi
run_log 0
[ -n "$advisory" ] && printf '%s' "$advisory" >&2
exit 0
