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
    printf '%s' "$r" | HOME=/dev/null jq -Rsc \
      '{hookSpecificOutput:{hookEventName:"PermissionRequest",decision:{behavior:"deny",message:.}}}' 2>/dev/null ||
      printf '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"blocked fail-closed (jq could not format the reason)"}}}\n'
    exit 0
  fi
  printf '%s' "$r" | HOME=/dev/null jq -Rsc --arg ev "$ev" \
    '{hookSpecificOutput:{hookEventName:$ev,permissionDecision:"deny",permissionDecisionReason:.}}' 2>/dev/null ||
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"blocked fail-closed (jq could not format the reason)"}}\n'
  exit 0
}

emit_context() {
  local r="$1" ev="$2"
  case "$ev" in PostToolUse|SessionStart|UserPromptSubmit) ;; *) ev="PostToolUse" ;; esac
  printf '%s' "$r" | HOME=/dev/null jq -Rsc --arg ev "$ev" \
    '{hookSpecificOutput:{hookEventName:$ev,additionalContext:.}}'
  exit 0
}

fail_precondition() {
  if [ "${HIMMEL_CODEX_HOOK_LIFECYCLE:-}" = "1" ]; then
    printf '%s; advisory hook did not run\n' "$1" >&2
    exit 1
  fi
  if [ "$(HOME=/dev/null jq -rs 'select(length == 1) | .[0].hook_event_name? // empty' 2>/dev/null)" = PermissionRequest ]; then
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
  if packed="$(HOME=/dev/null exec jq -csj --arg origin "$origin" "$header"'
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

  if named="$(printf '%s' "$input" | HOME=/dev/null jq -c '. + {himmel_lane: "codex"}' 2>/dev/null)" && [ -n "$named" ]; then
    input="$named"
  fi
  ev="$(printf '%s' "$input" | HOME=/dev/null jq -r '.hook_event_name // "PreToolUse"' 2>/dev/null || echo PreToolUse)"
  run_header="$(printf '%s' "$input" | HOME=/dev/null jq -c --arg origin "$origin" "$header log_header" 2>/dev/null)"
  session="$(printf '%s' "$input" | HOME=/dev/null jq -r '.session_id | strings | select(test("\\A[A-Za-z0-9_-]+\\z"))' 2>/dev/null)"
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
  pin_rc=$rc
  pin_checked=("${scripts[@]}")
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
  [ -n "${RUN_HOOK_CHAIN_RUN_LOG:-}" ] || { [ ! -L "$home/.claude" ] && [ ! -L "$home/.claude/logs" ] && [ ! -L "$file" ]; } || return 0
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
  row="$(HOME=/dev/null exec jq -c --arg members "$run_members" --arg inv "$inv" \
    --argjson start "$run_start_ms" --argjson end "$clock_ms" --argjson code "$exit_code" '
      {
        ts: (($start / 1000 | floor | strftime("%Y-%m-%dT%H:%M:%S")) + "." + ((($start % 1000) + 1000) | tostring | .[1:]) + "Z"),
        v: 1
      } + . + {
        invocation: $inv,
        exit: $code,
        elapsed: ($end - $start),
        host: {declaredS: null, preClockMs: null},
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

log_pin_refusal() {
  local vouched
  vouched="$nl$(printf '%s\n' ${scripts[@]+"${scripts[@]}"})$nl"
  run_members=""
  start_log
  member_outcome=deny
  member_reason=INTEGRITY
  [ "$pin_rc" = 2 ] || { member_outcome=error; member_reason="EXIT=$pin_rc"; }
  for script in "${pin_checked[@]}"; do
    case "$vouched" in *"$nl$script$nl"*) ;; *) log_member ;; esac
  done
  run_log 2
}

removed_check() {
  case "$1" in
    allow-thread-resolve.sh|\
    auto-arm-on-subagent-cap.sh|\
    block-bank-lift-writes.sh|\
    block-bare-qmd-query.sh|\
    block-busy-loop.sh|\
    block-chokepoint-env-prefix.sh|\
    block-edit-live-settings.sh|\
    block-jira-compound-write.sh|\
    block-leg-askuserquestion.sh|\
    block-merged-pr-commit.sh|\
    block-new-comment-edit.sh|\
    block-rogue-claude-schedule.sh|\
    block-subagent-release-operator.sh|\
    block-t3code-unwatch-open-pr.sh|\
    block-tail-pipe-on-gates.sh|\
    block-unbounded-tmp-walk.sh|\
    block-unexpanded-file-path.sh|\
    block-worker-askuserquestion.sh|\
    block-worker-write-fence.sh|\
    bus-deliver-hook.sh|\
    bus-deliver-sessionstart.sh|\
    check-cr-marker-on-pr-create.sh|\
    chief-precompact-snapshot.sh|\
    claudex-inbox-hook.sh|\
    claudex-inbox-sessionstart.sh|\
    console-compact-reinject.sh|\
    console-precompact-snapshot.sh|\
    detect-dirty-primary.sh|\
    guard-agent-model.sh|\
    guard-bus-store.sh|\
    guard-chief-ctl-role.sh|\
    guard-chief-foreground.sh|\
    guard-decision-number.sh|\
    guard-identical-denied-retry.sh|\
    guard-implementor-dispatch.sh|\
    guard-judge-write-scope.sh|\
    guard-judge-writes.sh|\
    guard-leg-context-handoff.sh|\
    guard-leg-wakeup.sh|\
    guard-memory-capture.sh|\
    guard-merge-compound.sh|\
    guard-pr-check-literal.sh|\
    guard-retask-channel.sh|\
    guard-subagent-model.sh|\
    guard-t3-route.sh|\
    guard-worker-milestone-message.sh|\
    inject-minerva-critic.sh|\
    inject-search-tools-note.sh|\
    memory-bash-line-check.sh|\
    memory-index-state-notice.sh|\
    orchestrator-inline-guard.sh|\
    read-clamp-failure.sh|\
    read-clamp.sh|\
    record-read-clamp.sh|\
    redirect-webfetch-walled-hosts.sh|\
    require-quiet-run.sh|\
    speak-reply.sh|\
    steer-t3-tool-calls.sh|\
    stop-console-idle-guard.sh|\
    suggest-missing-path.sh|\
    trigger-cr-on-pr-create.sh|\
    trigger-cr-on-push.sh)
      [ -x "$proj/scripts/hooks" ] && [ ! -e "$proj/scripts/hooks/$1" ] ;;
    *) return 1 ;;
  esac
}

name="${1:-}"
[ -n "$name" ] || fail_precondition "codex-hook-adapter: missing script name — fail closed"
[ -n "${CLAUDE_PROJECT_DIR:-}" ] || fail_precondition "codex-hook-adapter: CLAUDE_PROJECT_DIR unset — fail closed"
proj="${CLAUDE_PROJECT_DIR//\\//}"

case "$name" in
  chain:\ *) fail_precondition "himmel: ${name#chain: }" ;;
  +*|*+|*++*|*[!A-Za-z0-9._+-]*)
    fail_precondition "codex-hook-adapter: malformed guardrail chain '$name' — fail closed" ;;
esac
scripts=()
passed_over=0
oldifs="$IFS"; IFS='+'
for n in $name; do
  IFS="$oldifs"
  if removed_check "$n"; then
    passed_over=1
    continue
  fi
  [ -f "$proj/scripts/hooks/$n" ] || fail_precondition "codex-hook-adapter: guardrail '$n' not found at $proj/scripts/hooks/$n — fail closed"
  scripts+=("$proj/scripts/hooks/$n")
  IFS='+'
done
IFS="$oldifs"
[ "${#scripts[@]}" -gt 0 ] || [ "$passed_over" = 1 ] || fail_precondition "codex-hook-adapter: guardrail chain '$name' resolved to no members — fail closed"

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
    PreToolUse|PermissionRequest)
      log_pin_refusal
      emit_deny "$pin_refusal" "$ev" ;;
    SessionStart|UserPromptSubmit|Stop|SessionEnd) printf '%s\n' "$pin_refusal" >&2 ;;
    *) emit_context "$pin_refusal" "$ev" ;;
  esac
fi
case "$ev" in
  SessionStart|UserPromptSubmit)
    cbody=""
    for script in ${scripts[@]+"${scripts[@]}"}; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      case "$one" in *$'\r') one="${one%?}" ;; esac
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && emit_context "$cbody" "$ev"
    exit 0
    ;;
  Stop|SessionEnd)
    cbody=""
    for script in ${scripts[@]+"${scripts[@]}"}; do
      one="$( printf '%s' "$input" | bash "$script" 2>&1 )"
      case "$one" in *$'\r') one="${one%?}" ;; esac
      [ -n "$one" ] && cbody="${cbody:+$cbody$nl}$one"
    done
    [ -n "$cbody" ] && printf '%s\n' "$cbody" >&2
    exit 0
    ;;
esac
[ "${#scripts[@]}" -gt 0 ] || exit 0

advisory=""
failed=""
run_members=""
deny_behavior_pattern='"decision"[[:space:]]*:[[:space:]]*\{.*"behavior"[[:space:]]*:[[:space:]]*"deny"'
permission_denied() {
  local behavior
  behavior="$(printf '%s\n' "$1" | sed -n '/^[[:space:]]*{/,$p' |
    HOME=/dev/null jq -rn 'inputs | .hookSpecificOutput?.decision?.behavior? // empty' 2>/dev/null)"
  case "$nl$behavior$nl" in
    *"${nl}deny$nl"*) return 0 ;;
    *"${nl}allow$nl"*) return 1 ;;
  esac
  [[ $1 =~ $deny_behavior_pattern ]]
}
deny_pattern='"permissionDecision"[[:space:]]*:[[:space:]]*"deny"'
block_denied() {
  case "$1" in *'"decision"'*) ;; *) return 1 ;; esac
  printf '%s\n' "$1" | grep -Eq '"decision"[[:space:]]*(:[[:space:]]*("block"|$)|$)|\\u00[67]'
  [ "$?" != 1 ] && { printf '%s\n' "$1" | grep -Eq '^[[:space:]]*\{.*"decision"[[:space:]]*:[[:space:]]*"block"' ||
    printf '%s\n' "$1" | sed -n '/^[[:space:]]*{/,$p' | HOME=/dev/null jq -en 'input | .decision == "block"' >/dev/null 2>&1; }
}
only_watches() {
  case "${script##*/}" in auto-arm-on-cap.sh|guard-worker-context-handoff.sh) return 0 ;; esac
  return 1
}
judge_answer() {
  local start="${1:0:200}" found
  verdict=pass
  case "$1" in *'{'*) ;; *) return 0 ;; esac
  if block_denied "$1" || { [ "$ev" = PermissionRequest ] && permission_denied "$1"; }; then
    verdict=deny
    return
  fi
  start="${start#$'\xef\xbb\xbf'}"
  start="${start#"${start%%[![:space:]]*}"}"
  [ -n "$start" ] || start="$(printf '%s' "$1" | tr -d '[:space:]' 2>/dev/null | head -c 200)"
  if [ -n "$start" ]; then
    [ "${start:0:1}" = '{' ] || return 0
    start="${start:1}"
    start="${start#"${start%%[![:space:]]*}"}"
    case "${start:0:1}" in '"'|'}'|'') ;; *) return 0 ;; esac
  fi
  found="$(printf '%s' "$1" | node -e '
    const answer = JSON.parse(require("node:fs").readFileSync(0, "utf8").trim());
    const isObject = answer && typeof answer === "object" && !Array.isArray(answer);
    const isDeny = isObject && (answer.decision === "block" || answer.hookSpecificOutput?.permissionDecision === "deny");
    console.log(isDeny ? "deny" : isObject ? "pass" : "unread");' 2>/dev/null)"
  case "$found" in pass|deny) verdict=$found ;; *) verdict=unread ;; esac
}
end_mark=$'\036'"$RANDOM$RANDOM$RANDOM:"
split_end() {
  local rest
  body="${1%"$end_mark"*}"; end=""; late=""
  [ "${#body}" -lt "${#1}" ] || return 0
  rest="${1:$((${#body} + ${#end_mark}))}"
  end="${rest%%$'\036'*}"
  late="${rest:$((${#end} + 1))}"
}
ask_check() {
  local said body end late
  exec 3>&1
  said="$( { printf '%s' "$input" | bash "$script" 2>&3 3>&-; printf '%s%s\036' "$end_mark" "${PIPESTATUS[1]}"; } )"
  split_end "$said"
  said="$body$late"
  verdict=pass
  case "$ev" in
    PreToolUse|PermissionRequest)
      judge_answer "$said"
      if [ "$verdict" = unread ] && [ -n "$late" ]; then
        judge_answer "$late"
        [ "$verdict" != pass ] || judge_answer "$body"
      fi ;;
  esac
  printf '%s%s%s:%s:%s\036' "$said" "$end_mark" "$end" "$verdict" "${#said}"
}
restore_nocasematch=0
shopt -q nocasematch && restore_nocasematch=1
start_log
for script in "${scripts[@]}"; do
  split_end "$(ask_check)"
  IFS=: read -r code verdict length <<< "$end"
  case "$length" in
    ''|*[!0-9]*) remarked="$body$late"; said=""; code=none; verdict=pass ;;
    *)
      remarked="${body:0:$((${#body} - length))}$late"
      said="${body:$((${#body} - length))}" ;;
  esac
  case "$said" in
    '') out="$remarked" ;;
    *) case "$remarked" in ''|*$'\n') ;; *) remarked="$remarked$nl" ;; esac
       out="$remarked$said" ;;
  esac
  case "$out" in *$'\n') out="${out%?}" ;; esac
  case "$out" in *$'\r') out="${out%?}" ;; esac

  is_deny=0
  [ "$code" = "2" ] && is_deny=1
  [ "$verdict" = deny ] && is_deny=1
  shopt -u nocasematch
  case "$out" in
    *'"permissionDecision"'*) [[ $out =~ $deny_pattern ]] && is_deny=1 ;;
  esac
  [ "$restore_nocasematch" = 0 ] || shopt -s nocasematch
  case "$ev" in
    PreToolUse|PermissionRequest)
      [ "$is_deny" = 1 ] || ! block_denied "$out" || is_deny=1
      if [ "$is_deny" = 1 ]; then
        case "$out" in
          *[![:space:]]*) ;;
          *) if only_watches; then is_deny=0
             else out="${script##*/} refused this call and gave no reason. Tell the chief."; fi ;;
        esac
      fi ;;
  esac

  member_outcome=allow; member_reason=""
  if [ "$is_deny" = "1" ]; then
    member_outcome=deny; member_reason=RULE
  elif [ "$code" != "0" ] || [ "$verdict" = unread ]; then
    why="exit ${code:-none}"
    member_outcome=error; member_reason="EXIT=$code"
    if [ "$code" = 0 ]; then
      why="its answer is not complete"
      member_reason=PROTOCOL
    fi
    only_watches || failed="${failed:+$failed, }${script##*/} ($why)"
  fi
  log_member

  if [ "$is_deny" = "1" ]; then
    run_log 2
    case "$ev" in
      PreToolUse|PermissionRequest)
        if [ "${#out}" -gt 8000 ]; then
          if [[ $remarked =~ [^[:space:]].* ]]; then remarked="${BASH_REMATCH[0]}"; else remarked=""; fi
          if [[ $said =~ [^[:space:]].* ]]; then said="${BASH_REMATCH[0]}"; else said=""; fi
          if [ -n "$remarked" ] && [ -n "$said" ]; then
            [ "${#remarked}" -le 3900 ] || remarked="${remarked:0:3900} [shortened]$nl"
            [ "${#said}" -le 3900 ] || said="${said:0:3900} [shortened]"
          fi
          out="$remarked$said"
        fi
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
