#!/usr/bin/env bash
# Codex hook adapter. Bridges himmel's exit-code block convention to
# Codex's JSON decision convention.
#
# himmel guardrails signal a BLOCK by exiting 2 (Claude Code's convention: exit 2
# = deny, stderr shown to the model). Codex's hook engine does NOT act on exit 2
# — it blocks a tool call ONLY when a hook prints a JSON
#   {"hookSpecificOutput":{"hookEventName":"<ev>","permissionDecision":"deny",...}}
# on stdout. A guardrail (or this adapter) that merely exits 2/non-zero is
# reported by Codex as a failed (non-blocking) hook and the tool call PROCEEDS.
# (Verified against codex-cli 0.141.0: `exit 2` -> "PreToolUse Failed", command
# runs; deny-JSON -> "PreToolUse Blocked".)
#
# CONSEQUENCE: every path that must block has to speak the deny JSON, not an exit
# code. So the adapter translates a guardrail's exit-2 block into the JSON deny,
# AND fails CLOSED (same JSON deny) on its OWN precondition errors (missing script
# name, unset CLAUDE_PROJECT_DIR, missing guardrail file) — a bare `exit 2` there
# would fail OPEN under Codex. Exception: a hook the wrapper marked --lifecycle
# (SessionStart/Stop) has no permission gate to fail closed ON, so those
# preconditions report honestly instead — see fail_precondition.
# Every other guardrail outcome passes through
# unchanged, so the guardrails stay single-sourced and keep working verbatim under
# Claude Code (which never invokes this adapter — only .codex/hooks.json does).
set -u
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C

emit_deny() {
  local r="$1" ev="${2:-PreToolUse}"
  case "$ev" in PreToolUse|PermissionRequest) ;; *) ev="PreToolUse" ;; esac
  [ "${#r}" -le 8000 ] || r="${r:0:8000} [shortened]"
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
  emit_deny "$1"
}

now_ms() {
  local t="${EPOCHREALTIME:-}"
  if [ "${BASH_VERSINFO[0]}" -ge 5 ] && [ -n "$t" ]; then
    t="${t//[!0123456789]/}"
    clock_ms="${t%???}"
    return
  fi
  t="$(date +%s%3N 2>/dev/null)"
  case "$t" in ''|*[!0-9]*) t="$(printf '%s' "$(( $(date +%s) * 1000 ))")" ;; esac
  clock_ms="$t"
}

log_run() {
  case "$ev" in PreToolUse|PermissionRequest) ;; *) return 0 ;; esac
  [ -n "${RUN_HOOK_CHAIN_RUN_LOG:-}" ] || [ -z "${RUN_HOOK_CHAIN_SKIP_LOG:-}" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  local exit_code="$1" file origin=production end_ms inv
  file="${RUN_HOOK_CHAIN_RUN_LOG:-$proj/.claude/logs/hook-runs.jsonl}"
  [ -z "${RUN_HOOK_CHAIN_RUN_LOG:-}" ] || origin="test"
  now_ms
  end_ms="$clock_ms"
  inv="$(od -An -N6 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
  [ -n "$inv" ] || return 0
  mkdir -p "$(dirname "$file")" || return 0
  local row
  row="$(printf '%s' "$input" | jq -c --arg members "$run_members" --arg origin "$origin" \
    --arg inv "$inv" --argjson start "$run_start_ms" --argjson end "$end_ms" \
    --argjson code "$exit_code" '
    def ident($re): if type == "string" and test($re) then . else null end;
    (.tool_use_id | ident("\\A[A-Za-z0-9_.:-]{1,128}\\z")) as $call
    | if $call == null and $origin == "production" then empty else
      {
        ts: (($start / 1000 | floor | strftime("%Y-%m-%dT%H:%M:%S")) + "." + ((($start % 1000) + 1000) | tostring | .[1:]) + "Z"),
        v: 1,
        origin: $origin,
        event: (.hook_event_name | ident("\\A[A-Za-z]{1,40}\\z")),
        session: ((.session_id | ident("\\A[A-Za-z0-9_.:-]{1,128}\\z")) // "unknown"),
        callId: $call,
        tool: (.tool_name | ident("\\A[A-Za-z0-9_.:-]{1,160}\\z")),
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
      } end')"
  [ -n "$row" ] || return 0
  if command -v timeout >/dev/null 2>&1; then
    printf '%s\n' "$row" | timeout 2 tee -a "$file" >/dev/null
  else
    printf '%s\n' "$row" >> "$file"
  fi
}

run_log() { ( log_run "$1" ) >/dev/null 2>&1 || :; }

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

input="$(cat)"
nl='
'
if named="$(printf '%s' "$input" | jq -c '. + {himmel_lane: "codex"}' 2>/dev/null)" && [ -n "$named" ]; then
  input="$named"
fi

ev="$(printf '%s' "$input" | jq -r '.hook_event_name // "PreToolUse"' 2>/dev/null || echo PreToolUse)"
case "$ev" in
  SessionStart|UserPromptSubmit)
    cbody=""
    for script in "${scripts[@]}"; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      one="${one%$'\r'}"
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && emit_context "$cbody" "$ev"
    exit 0
    ;;
  Stop|SessionEnd)
    cbody=""
    for script in "${scripts[@]}"; do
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
deny_pattern='"permissionDecision"[[:space:]]*:[[:space:]]*"deny"'
restore_nocasematch=0
shopt -q nocasematch && restore_nocasematch=1
now_ms
run_start_ms="$clock_ms"
for script in "${scripts[@]}"; do
  now_ms
  member_start_ms="$clock_ms"
  captured="$( { printf '%s' "$input" | bash "$script" 2>&1; printf 'EXIT:%s' "${PIPESTATUS[1]}"; } )"
  code="${captured##*EXIT:}"
  out="${captured%EXIT:*}"
  out="${out%$'\n'}"; out="${out%$'\r'}"

  is_deny=0
  [ "$code" = "2" ] && is_deny=1
  shopt -u nocasematch
  if [[ ${out//$'\n'/X} =~ $deny_pattern ]]; then
    is_deny=1
  fi
  [ "$restore_nocasematch" = 0 ] || shopt -s nocasematch
  case "$ev" in
    PreToolUse|PermissionRequest)
      case "$out" in
        *'"decision"'*)
          printf '%s\n' "$out" | grep -Eq '"decision"[[:space:]]*(:[[:space:]]*("block"|$)|$)|\\u00[67]'
          if [ "$?" != 1 ] && { printf '%s\n' "$out" | grep -Eq '^[[:space:]]*\{.*"decision"[[:space:]]*:[[:space:]]*"block"' ||
             printf '%s\n' "$out" | sed -n '/^[[:space:]]*{/,$p' | jq -en 'input | .decision == "block"' >/dev/null 2>&1; }; then
            is_deny=1
          fi ;;
      esac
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
    failed="${failed:+$failed, }${script##*/} (exit ${code:-none})"
  fi
  now_ms
  run_members="${run_members}${script##*/}	${member_outcome}	${member_reason}	$(( clock_ms - member_start_ms ))${nl}"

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
  case "$ev:$name" in
    *:auto-arm-on-cap.sh|*:guard-worker-context-handoff.sh) ;;
    PreToolUse:*|PermissionRequest:*)
      run_log 2
      emit_deny "no verdict from $failed; the call was not run. Try it once more, then tell the chief${advisory:+$nl$advisory}" "$ev" ;;
  esac
fi
run_log 0
[ -n "$advisory" ] && printf '%s' "$advisory" >&2
exit 0
