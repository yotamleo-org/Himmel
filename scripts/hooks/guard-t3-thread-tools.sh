#!/usr/bin/env bash
# guard-t3-thread-tools.sh: PreToolUse check on the T3 Code tools; JSON on stdin, exit 0 allows, exit 2 refuses with the reason on stderr.
# The rules stand in docs/internals/enforcement.md, section guard-t3-thread-tools.sh.
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "guard-t3-thread-tools.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

CONFIG="${HOME:-/nonexistent}/.himmel/config.json"
T3_SETTINGS="${T3CODE_HOME:-${HOME:-/nonexistent}/.t3}/userdata/settings.json"
REGISTRY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../himmelctl/lib/bypass-flags.json"
HARNESSES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../harnesses"

REFUSALS="${HIMMEL_GUARD_REFUSALS_LOG:-${HOME:-/nonexistent}/.himmel/state/guard-refusals.jsonl}"

record_refusal() {
    (
        umask 077
        here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 0
        { [ -r "$here/../lib/redact.sh" ] && . "$here/../lib/redact.sh"; } 2>/dev/null || exit 0
        command -v jq >/dev/null 2>&1 || exit 0
        title="$3"
        if [ -z "$title" ]; then
            title=$(jq -r '[.tool_input // {} | .. | objects | .title? | strings] | first // ""' <<<"$input" 2>/dev/null) || title="" # swallow-ok: a title that cannot be read is an empty field
        fi
        cap() { printf '%s' "$(redact "$1")" | tr '\n\r' '  ' | cut -c1-200; }
        mkdir -p "$(dirname "$REFUSALS")" || exit 0
        [ ! -e "$REFUSALS" ] || [ -f "$REFUSALS" ] || exit 0
        host=$(hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown) # swallow-ok: the host is a label, unknown stands in
        jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "$host" \
            --arg rule "$1" --arg instance "$(cap "$2")" --arg title "$(cap "$title")" \
            '{v:1, ts:$ts, host:$host, source:"guard-t3-thread-tools", kind:"refusal", guard:"guard-t3-thread-tools", rule:$rule, instance:$instance, title:$title}' >>"$REFUSALS"
    ) >/dev/null 2>&1 || true
}

record_old_send() {
    (
        umask 077
        here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 0
        { [ -r "$here/../lib/redact.sh" ] && . "$here/../lib/redact.sh"; } 2>/dev/null || exit 0
        cap() { printf '%s' "$(redact "$1")" | tr '\n\r' '  ' | cut -c1-200; }
        mkdir -p "$(dirname "$REFUSALS")" || exit 0
        [ ! -e "$REFUSALS" ] || [ -f "$REFUSALS" ] || exit 0
        host=$(hostname 2>/dev/null || uname -n 2>/dev/null || echo unknown) # swallow-ok: the host is a label, unknown stands in
        jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "$host" \
            --arg rule "$1" --arg answer "$2" --arg title "$(cap "$3")" --arg reason "$(cap "$4")" \
            '{v:1, ts:$ts, host:$host, source:"guard-t3-thread-tools", kind:"old-thread", guard:"guard-t3-thread-tools", rule:$rule, answer:$answer, title:$title, reason:$reason}' >>"$REFUSALS"
    ) >/dev/null 2>&1 || true
}

old_send=""
judge_old_send() {
    local rule title reason say
    case "$old_send" in '{"rule": "'*) ;; *) return 0 ;; esac
    rule="${old_send#*: \"}"
    rule="old-thread-${rule%%\"*}"
    title=$(jq -r '.title' <<<"$old_send" 2>/dev/null) || title="" # swallow-ok: a title that cannot be read is an empty field
    reason=$(jq -r '.reason // ""' <<<"$old_send" 2>/dev/null) || reason="" # swallow-ok: no readable reason counts as none
    if [ -n "$reason" ]; then
        record_old_send "$rule" passed "$title" "$reason"
        return 0
    fi
    if [ "${T3_THREAD_TOOLS_OK:-0}" = "1" ]; then
        echo "guard-t3-thread-tools: override: allowed $tool (rule $rule) (T3_THREAD_TOOLS_OK=1)" >&2
        return 0
    fi
    say=$(jq -er '
        def span: if . < 120 then "\(.) minutes" elif . < 2880 then "\(. / 60 | floor) hours" else "\(. / 1440 | floor) days" end;
        (.title[0:120] | tojson) as $t
        | (if .to then "Write to \(.to.title[0:120] | tojson), \(.to.id). " else "" end) as $to
        | "Not sent: "
          + if .rule == "queue-full" then "\($t) has \(.waiting) waiting messages already. Send it with mode \"steer\", then it is read in the turn that runs now. "
            elif .rule == "archived" then "\($t) is archived. " + (if .now == null then "Who holds the role can\u0027t be told. " else $to end)
            elif .rule == "epoch" then "\($t) belongs to epoch \(.epoch), and it is epoch \(.now) now. " + $to
            else "\($t) has been silent for \(.silent_minutes | span) and holds no role. " + $to end
          + "If you mean this thread, add a line \"REASON: <why>\" to the message, before any code block."' <<<"$old_send" 2>/dev/null) || return 0
    record_old_send "$rule" refused "$title" ""
    printf 'BLOCKED: guard-t3-thread-tools refused %s (rule %s).\n%s\n' "$tool" "$rule" "$say" >&2
    exit 2
}

refuse() {
    if [ "${T3_THREAD_TOOLS_OK:-0}" = "1" ]; then
        echo "guard-t3-thread-tools: override: allowed $1 (T3_THREAD_TOOLS_OK=1)" >&2
        exit 0
    fi
    record_refusal "$3" "${4:-}" "${5:-}"
    printf 'BLOCKED: guard-t3-thread-tools refused %s.\n%s\nBypass (operator only): relaunch from a shell with T3_THREAD_TOOLS_OK=1 (the allow is printed to stderr).\n' "$1" "$2" >&2
    exit 2
}

input=""
IFS= read -r -d '' input 2>/dev/null || true  # swallow-ok: read -d '' returns 1 at EOF by design

command -v jq >/dev/null 2>&1 \
    || refuse "a T3 tool call" "jq is not on PATH, so the tool input cannot be checked for a provider instance or a chief title." no-jq

# swallow-ok: a failed parse refuses on the next line
tool=$(jq -er '.tool_name | strings' <<<"$input" 2>/dev/null) \
    || refuse "a T3 tool call" "The hook input is not JSON with a string tool_name, so it cannot be checked." bad-payload
T3_TOOL_PREFIXES="mcp__t3-code__ mcp__t3_code__ mcp__t3_code_direct__"
judged=0
for p in $T3_TOOL_PREFIXES; do
    case "$tool" in "$p"*) judged=1; break ;; esac
done
[ "$judged" = 1 ] || exit 0

if [ "${tool#"$p"}" = tool_call ]; then
    if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/t3-tool-call.sh"; } 2>/dev/null; then
        refuse "$tool (rule t3-tool-call-lib-missing)" "scripts/hooks/lib/t3-tool-call.sh is missing or unreadable, so the call it wraps cannot be judged." t3-tool-call-lib-missing
    fi
    t3_tool_call_unwrap "$p" || refuse "$tool (rule bad-tool-call)" "$T3_UNWRAP_WHY" bad-tool-call
fi

if [ "${tool#"$p"}" = request_secret ] && [ -n "${T3CODE_THREAD_ID:-}" ] \
    && ! jq -e '.tool_input | type == "object" and (.value | type == "string" and length > 0)' <<<"$input" >/dev/null 2>&1; then
    lib="${BASH_SOURCE[0]%/*}/t3-maintainer-lib.sh"
    # shellcheck source=scripts/hooks/t3-maintainer-lib.sh
    # shellcheck disable=SC1091
    if { [ -r "$lib" ] && . "$lib"; } 2>/dev/null; then
        parent=$(t3m_child_parent "$T3CODE_THREAD_ID")
        case $? in
            0) refuse "$tool (rule child-secret-card)" "This is a child thread: nobody watches it, so a secret card waits unseen. Send your parent thread $parent one message with t3_thread_send saying what is needed and for what; the chief opens the card. Then end the turn; the answer wakes you." child-secret-card ;;
            2) t3m_log_unknown guard-t3-thread-tools ;;
        esac
    else
        echo "guard-t3-thread-tools: t3-maintainer-lib.sh missing; the child secret-card check did not run" >&2
    fi
fi

case "${tool#"$p"}" in
    pull_request_create)
        refuse "$tool (rule t3-pr-route)" "T3's pull_request_create pushes this thread's branch and opens its PR in one call, so himmel's
review gate (the marker a push writes, checked before a PR opens) never runs.
Open the PR on the shell route: push the branch, then /pr-check, then, from the worktree root,
  bash scripts/lanes/worker-pr-open.sh <title-file> <body-file>   (a chief's worker)
  gh pr create ...                                                (any other session)
Then link it here: link_pull_request with the PR's URL." t3-pr-route "" "${tool#"$p"}" ;;
    pull_request_review)
        refuse "$tool (rule t3-pr-route)" "T3's pull_request_review submits a review outside himmel's routes. Review on the shell route:
  gh pr review <pr> ..." t3-pr-route "" "${tool#"$p"}" ;;
    pull_request_merge)
        refuse "$tool (rule t3-pr-route)" "T3's pull_request_merge merges without himmel's merge gates (review threads, green CI, the chief's
GO for a worker, a trust-reviewed GO for a CI trust path); auto and stack merge at a later head
or merge other PRs. Merge on the shell route:
  a chief's worker:  do not merge; send READY to your chief, who merges your PR
  a chief:           from the worktree root, bash scripts/handover/merge-on-green.sh <pr> --go <GO file>
  any other session: the operator merges (merge-on-green.sh needs ARMAUTOMERGE=1 and the chief profile's allow rule)" t3-pr-route "" "${tool#"$p"}" ;;
esac

findings=$(jq -r '
    def key_is($names): ascii_downcase | gsub("_"; "") as $k | any($names[]; . == $k);
    def walk_pairs($df):
        if type == "object" then
            to_entries[] | (.key | ascii_downcase == "delegatedfrom") as $d
            | {key, value, df: $df}, (.value | walk_pairs($df or $d))
        elif type == "array" then .[] | walk_pairs($df)
        else empty end;
    [.tool_input // {} | walk_pairs(false)] as $pairs
    | ($pairs[] | select(.key | key_is(["instanceid", "providerinstanceid"])) | .df as $df | .value
        | select(. != null) | (if $df then "source\t" else "instance\t" end) + (if type == "string" then tojson else "non-string " + tojson end)),
      ($pairs[] | select((.df | not) and (.key | ascii_downcase == "title")) | .value | strings
        | select(gsub("^\\s+|\\s+$"; "") | ascii_downcase | test("-(chief|console)$")) | "title\t" + tojson)
' <<<"$input" 2>/dev/null) \
    || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed

if [ "${tool#"$p"}" = schedule_task ] && jq -e '
    .tool_input
    | type == "object"
      and .scheduledTaskId == null
      and (.schedule | if type == "string" then (try fromjson catch null) else . end
           | type == "object" and .type == "interval")
      and (.bindToCurrentThread == null or .bindToCurrentThread == true)
      and (.freshSession == null or .freshSession == false)
' <<<"$input" >/dev/null 2>&1; then
    refuse "$tool creating a bound interval schedule without a fresh session" "Rule non-fresh-bound-interval: an interval schedule bound to this thread (bindToCurrentThread true or omitted)
with freshSession false or omitted wakes the thread with its whole context on every run. Start each run as a
fresh session that reads its state file, acts, checkpoints and ends:
{\"prompt\":\"Read <absolute coordinator state file>. Use coordinator owner generation <generation>, act, checkpoint, then end.\",\"schedule\":{\"type\":\"interval\",\"everyMs\":1800000},\"bindToCurrentThread\":true,\"freshSession\":true}
A schedule meant to run unbound passes bindToCurrentThread: false." non-fresh-bound-interval
fi
t3_tool="${tool#"$p"}"
agy_role=""
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; guard_dir="$here"
lib_ok=0
# shellcheck source=scripts/hooks/t3-maintainer-lib.sh
# shellcheck disable=SC1091
if { [ -r "$here/t3-maintainer-lib.sh" ] && . "$here/t3-maintainer-lib.sh"; } 2>/dev/null && declare -F t3m_instance_ok >/dev/null 2>&1; then lib_ok=1; fi

load_go_gate() {
    unset -f agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok go_gate chief_worker go_mac go_key_file go_resolve_root _go_in_harness 2>/dev/null || true
    # shellcheck source=scripts/lib/go-gate.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$here/../lib/go-gate.sh" ] && . "$here/../lib/go-gate.sh"; } 2>/dev/null || ! declare -F agy_lane_role >/dev/null 2>&1; then
        refuse "$tool" "scripts/lib/go-gate.sh cannot be loaded, so whether this caller is the Antigravity chief cannot be told; a call that could inherit the chief's instance is refused from every caller." chief-go-gate-missing
    fi
}
case "$t3_tool" in
    t3_thread_launch | create_threads | delegate_task | schedule_task)
        load_go_gate
        # shellcheck disable=SC2218  # defined by the go-gate.sh sourced above
        agy_role=$(agy_lane_role)
        ;;
esac

if [ "$t3_tool" = t3_thread_transfer ] && jq -e '.tool_input | type == "object" and ((.action // "") | tostring | ascii_downcase) == "fork"' <<<"$input" >/dev/null 2>&1; then
    refuse "$tool (rule chief-fork)" "forks copy the source thread's instance; fork in the T3 UI. A fork keeps the source thread's setup, instance included, and the tool has no instance field to override it." chief-fork
fi

chief_named=$(jq -r '
    def walk_pairs($df):
        if type == "object" then
            to_entries[] | (.key | ascii_downcase == "delegatedfrom") as $d
            | {key, value, df: $df}, (.value | walk_pairs($df or $d))
        elif type == "array" then .[] | walk_pairs($df)
        else empty end;
    [.tool_input // {} | walk_pairs(false)][] | select((.df | not) and (.key | ascii_downcase | gsub("_"; "") | IN("instanceid", "providerinstanceid")))
    | .value | strings | select(test("^antigravity_chief(_|$)"; "i"))' <<<"$input" 2>/dev/null | head -n 1) \
    || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed
if [ -n "$chief_named" ]; then
    refuse "$tool naming the Antigravity chief instance (rule chief-instance)" "the operator starts the Antigravity chief thread in T3. An agent never names antigravity_chief, or an antigravity_chief_ id, as the instance of a thread it launches, configures, forks or delegates to." chief-instance "$chief_named"
fi

if [ "$agy_role" = chief ] && jq -e --arg t "$t3_tool" '
    def named: type == "object" and ((.instanceId // .providerInstanceId) | type == "string" and length > 0);
    .tool_input as $in
    | if $t == "schedule_task" then true
      elif $t == "t3_thread_launch" then (($in | named) or ($in.modelSelection | named)) | not
      elif $t == "delegate_task" then (($in | named) or ($in.target | named)) | not
      elif $t == "create_threads" then ([$in.threads[]? | (named or (.target | named))] | all | not)
      else false end' <<<"$input" >/dev/null 2>&1; then
    refuse "$tool from the Antigravity chief (rule chief-inherit)" "name a non-chief instance, such as antigravity_worker; a child of the chief must not inherit antigravity_chief. Every thread the chief creates carries an explicit instance id, and the chief keeps no bound schedule." chief-inherit
fi

LANES_JSON="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lanes/lanes.json"
agy_models=$(jq -c '[.lanes[]? | select(.id | startswith("antigravity-t3")) | .models[]?.id] as $a | [.lanes[]? | select(.id | startswith("antigravity-t3") | not) | .models[]?.id] as $o | $a - $o' "$LANES_JSON" 2>/dev/null) || agy_models='[]' # swallow-ok: an unreadable lane table leaves only the gemini- prefix test
driver_only=$(jq -r --arg t "$t3_tool" --arg role "$agy_role" --argjson models "$agy_models" '
    def named: ((.instanceId // .providerInstanceId) | type == "string" and length > 0);
    .tool_input as $in
    | (if $t == "t3_thread_launch" or $t == "t3_thread_configure" then ($in.modelSelection? // empty)
       elif $t == "create_threads" then ($in.threads[]?.target? // empty)
       elif $t == "delegate_task" then ($in.target? // empty)
       else empty end)
    | select(type == "object" and (named | not))
    | select($t == "t3_thread_configure" or ($role != "" and $role != "none")
        or ([.driver, .driverKind, .provider] | map(strings | ascii_downcase) | index("antigravity")) != null
        or ((.model // .modelId // "") | tostring | ascii_downcase | (startswith("gemini-") or IN($models[]))))
    | "x"' <<<"$input" 2>/dev/null | head -n 1) \
    || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed
if [ -n "$driver_only" ]; then
    refuse "$tool with a model selection that names no instance (rule driver-only)" "name the instance. A target or modelSelection with no instanceId or providerInstanceId can resolve to the first instance that fits the driver or model, which could be antigravity_chief, so it is refused when it names the Antigravity driver or a Gemini model, from an Antigravity caller, and always on t3_thread_configure." driver-only
fi

MAINT_ID=claudeAgent_maintainer-hooks
RETASK_MARKER='> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread'
chief_maint_ok=0
maint_route="" maint_checked=0 caller_sid=""

chief_nearest_ok() {
    local pid="${BASHPID:-$$}" n=0 count=0 below="" st ppid kind exe comm
    [ -d /proc/self ] || { printf 0; return 0; }
    while :; do
        n=$((n + 1))
        [ "$n" -le 64 ] || { printf 0; return 0; }
        { st=$(<"/proc/$pid/status"); } 2>/dev/null || { printf 0; return 0; }
        ppid=""
        case "$st" in
            *$'\n'PPid:*) ppid="${st#*$'\n'PPid:}"; ppid="${ppid%%$'\n'*}"; ppid="${ppid//[[:space:]]/}" ;;
        esac
        case "$ppid" in '' | *[!0-9]*) printf 0; return 0 ;; esac
        # shellcheck disable=SC2218  # defined by the go-gate.sh load_go_gate sourced
        kind=$(_go_agy_kind /proc "$pid")
        if [ "$below" = claude ] && [ "$kind" != t3code ]; then printf 0; return 0; fi
        below="$kind"
        case "$kind" in
            agy | claude) count=$((count + 1)) ;;
            other)
                exe=$(_go_agy_exe /proc "$pid") || exe=""
                IFS= read -r comm < "/proc/$pid/comm" 2>/dev/null || comm=""
                if [ "${exe##*/}" = codex ] || [ "$comm" = codex ]; then count=$((count + 1)); fi ;;
        esac
        if [ "$pid" = 1 ] || [ "$ppid" = 0 ]; then break; fi
        pid="$ppid"
    done
    if [ "$count" = 1 ] && [ "$below" != claude ]; then printf 1; else printf 0; fi
}

caller_session() {
    local inst rc vr
    [ "$maint_checked" = 0 ] || return 0
    maint_checked=1
    if [ -n "${HIMMEL_MAINTAINER_ACTION:-}" ]; then maint_route="env"; return 0; fi
    caller_sid=$(jq -r '.session_id | strings' <<<"$input" 2>/dev/null) || caller_sid="" # swallow-ok: no session id means not a maintainer session by the DB route
    t3m_id_wellformed "$caller_sid" || return 0
    inst=$(t3m_session_instance "$caller_sid"); rc=$?
    if [ "$rc" = 3 ]; then return 0; fi
    if [ "$rc" = 0 ]; then
        t3m_instance_is_maintainer "$inst"; vr=$?
        case "$vr" in 0) maint_route="session-db"; return 0 ;; 1) return 0 ;; esac
    fi
    t3m_any_maintainer; vr=$?
    [ "$vr" = 1 ] || maint_route="session-db"
    return 0
}

chief_gate() {
    local rc
    t3m_require_telegram; rc=$?
    case "$rc" in
        0) refuse "$tool by the chief (rule maintainer-chief-escalation)" "the operator closed the chief's direct route to claudeAgent_maintainer-hooks (.t3.maintainer_hooks_require_telegram is true). Escalate through the bypass queue: file kind=t3-maintainer-$1 in the bypass queue after bash scripts/station-ops/bypass-launchd.sh --check --request <f>." maintainer-chief-escalation ;;
        1) ;;
        *) refuse "$tool by the chief (rule maintainer-chief-config-unreadable)" "\$HOME/.himmel/config.json cannot be read as one JSON document with an optional boolean .t3.maintainer_hooks_require_telegram, so the chief's direct route is closed. Escalate through the bypass queue: file kind=t3-maintainer-$1 in the bypass queue after bash scripts/station-ops/bypass-launchd.sh --check --request <f>." maintainer-chief-config-unreadable ;;
    esac
    t3m_instance_ok "$MAINT_ID" \
        || refuse "$tool by the chief (rule maintainer-chief-instance)" "claudeAgent_maintainer-hooks is not present, enabled and verified (its settings files must hash to their resolved names)." maintainer-chief-instance
}

chief_verified() {
    caller_session
    [ -z "$maint_route" ] || return 1
    jq -e 'has("agent_id") | not' <<<"$input" >/dev/null 2>&1 || return 1
    declare -F agy_lane_role >/dev/null 2>&1 || load_go_gate
    t3m_caller_is_chief "$(chief_nearest_ok)" "$caller_sid" "$guard_dir/../.."
}

linked_gate() {
    local env shown said why head="a thread whose instance cannot be told" rule=thread-instance-unknown
    env=$(jq -r '.tool_input.environmentId | strings | select(test("\\A[!-~]*\\z"))' <<<"$input" 2>/dev/null) || env="" # swallow-ok: an undecodable id has no entry
    shown=$(jq -ac '.tool_input.environmentId' <<<"$input" 2>/dev/null | cut -c1-200) # swallow-ok: only shown in the refusal
    if [ "$t3_tool" != t3_thread_send ]; then said=local
    elif ! chief_verified; then said=not-chief
    else said=$(t3m_ask_linked "$env" "$@"); fi
    case "$said" in
        worker) return 0 ;;
        not-chief) head="a thread on another computer" rule=linked-chief-only why="only the registered chief may write to a thread there" ;;
        maintainer) head="a thread on a maintainer instance" rule=maintainer-thread why="the thread runs on a maintainer instance there" ;;
        unknown) why="that computer does not know the thread or its profile" ;;
        unreadable) why="its answer cannot be read" ;;
        other-data) why="its SSH session reads a T3 data folder that is not that environment's. Set T3CODE_HOME there for SSH sessions as for the T3 service, or correct the entry under .t3.linked_computers" ;;
        no-entry) why="\$HOME/.himmel/config.json has no usable entry for it under .t3.linked_computers" ;;
        local) why="$t3_tool is judged on this computer only" ;;
        *) why="it cannot be reached: no answer in time, or ssh ended with an error" ;;
    esac
    refuse "$tool naming $head (rule $rule)" "environmentId $shown names another computer, and $why. To give that computer work, start a new task there: delegate_task with its id as target.environmentId." "$rule"
}

thread_exempt=0 inherit_tool=0 self_tool=0 sched_raw=""
case "$t3_tool" in
    t3_thread_read | t3_thread_wait | t3_thread_list | t3_thread_search | t3_worktree_status | t3_worktree_list | task_status | list_thread_pull_requests | list_thread_issues | t3_thread_interrupt | task_cancel) thread_exempt=1 ;;
    t3_thread_launch | delegate_task | create_threads | schedule_task | run_scheduled_task_now | t3_worktree_handoff) inherit_tool=1 ;;
    t3_queue | t3_pending_request | t3_thread_configure | t3_thread_transfer | t3_thread_update | t3_thread_send_attachments) self_tool=1 ;;
    t3_thread_organize)
        if jq -e '.tool_input | type == "object" and ((.action // "") | tostring | ascii_downcase | IN("settle", "archive"))' <<<"$input" >/dev/null 2>&1; then thread_exempt=1; else self_tool=1; fi ;;
esac
if [ "$self_tool" = 1 ] && ! jq -e '.tool_input | type == "object" and .threadId == null' <<<"$input" >/dev/null 2>&1; then self_tool=0; fi
case "$t3_tool" in
    schedule_task) sched_raw=$(jq -c '.tool_input | objects | .scheduledTaskId | select(. != null and . != "")' <<<"$input" 2>/dev/null) || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed ;; # swallow-ok: a failed walk refuses
    run_scheduled_task_now) sched_raw=$(jq -c '.tool_input | objects | .taskId // empty' <<<"$input" 2>/dev/null) || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed ;; # swallow-ok: a failed walk refuses
esac
thread_ids="" own_env="" linked_ids=()
if [ "$thread_exempt" = 0 ]; then
    [ "$lib_ok" = 0 ] || own_env=$(t3m_own_environment)
    thread_ids=$(jq -r --arg own "$own_env" --arg t "$t3_tool" '
        def walk_pairs($top): if type == "object" then to_entries[] | {key, value, top: $top}, (.value | walk_pairs(false)) elif type == "array" then .[] | walk_pairs(false) else empty end;
        (.tool_input | if type == "object" then .environmentId else null end) as $env
        | ($env != null and ($env == "" or $env != $own) and ($t | IN("t3_thread_send", "t3_queue", "t3_pending_request", "t3_thread_update", "t3_thread_organize", "t3_thread_transfer", "t3_thread_configure", "link_pull_request"))) as $linked
        | [.tool_input // {} | walk_pairs(true)][] | select(.key | ascii_downcase | gsub("_"; "") | IN("threadid", "targetthreadid")) | select(.value != null)
        | (if $linked and .top then "linked\t" elif (.value | type) == "string" then "s\t" else "n\t" end) + (.value | tojson)' <<<"$input" 2>/dev/null) \
        || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed
fi
needs_lib=0
{ [ "$inherit_tool" = 1 ] || [ "$self_tool" = 1 ] || [ -n "$thread_ids" ] || [ -n "$sched_raw" ]; } && needs_lib=1
case "$findings" in instance$'\t'* | *$'\n'instance$'\t'* | source$'\t'* | *$'\n'source$'\t'*) needs_lib=1 ;; esac
if [ "$needs_lib" = 1 ] && [ "$lib_ok" = 0 ]; then
    refuse "$tool" "scripts/hooks/t3-maintainer-lib.sh cannot be loaded, so whether this call reaches a maintainer instance, thread or schedule cannot be told; it is refused from every caller." t3-maintainer-lib-missing
fi

if [ "$needs_lib" = 1 ]; then
    if [ "$inherit_tool" = 1 ] || [ "$self_tool" = 1 ]; then
        caller_session
        if [ -n "$maint_route" ]; then
            inherit_refused=0
            case "$t3_tool" in
                t3_thread_launch | delegate_task | create_threads)
                    jq -e --arg t "$t3_tool" '
                        def named: type == "object" and ((.instanceId // .providerInstanceId) | type == "string" and length > 0 and (test("^claudeAgent_maintainer-(hooks|billed)(_relay)?$") | not));
                        .tool_input as $in
                        | if $t == "t3_thread_launch" then (($in | named) or ($in.modelSelection | named))
                          elif $t == "delegate_task" then (($in | named) or ($in.target | named))
                          else ($in.threads | type == "array" and length > 0 and all(.[]; named or (.target | named))) end' <<<"$input" >/dev/null 2>&1 || inherit_refused=1 ;;
                *) inherit_refused=1 ;;
            esac
            if [ "$inherit_refused" = 1 ]; then
                refuse "$tool from a maintainer session (rule maintainer-inherit ($maint_route))" "a maintainer-hooks session never starts a thread without naming a non-maintainer instance, never schedules, and never acts on its own thread with a T3 tool (a child or continuation would keep the maintainer instance and its hook-integrity bypass). Name a non-maintainer instance, or report over himmel-bus." "maintainer-inherit ($maint_route)"
            fi
        fi
    fi

    if [ "$t3_tool" = t3_thread_launch ] || [ "$t3_tool" = delegate_task ]; then
        inst_vals=$(printf '%s\n' "$findings" | grep -a "^instance$(printf '\t')" | sort -u)
        if [ "$inst_vals" = "instance$(printf '\t')\"$MAINT_ID\"" ] && chief_verified; then
            chief_gate launch
            shape=$(jq -r --arg t "$t3_tool" --arg marker "$RETASK_MARKER" '
                .tool_input as $in
                | (if $t == "t3_thread_launch" then ($in.message) else ($in.task) end) as $prompt
                | if $t == "t3_thread_launch" and ((($in.workspaceStrategy | objects | .type) // "") != "worktree") then "workspaceStrategy.type must be \"worktree\""
                  elif $t == "t3_thread_launch" and $in.environmentId != null then "a remote environmentId is not allowed"
                  elif $t == "delegate_task" and $in.isolation != "worktree" then "isolation must be \"worktree\""
                  elif $t == "delegate_task" and ((($in.target | objects | .environmentId) // null) != null) then "a remote target.environmentId is not allowed"
                  elif ($prompt | type) != "string" then "the prompt must be a string"
                  elif ($prompt | split("\n") | any(test("^> \\*\\*Maintainer:\\*\\* hook-edit — .+")) | not) then "the prompt lacks the \"> **Maintainer:** hook-edit — <reason>\" line"
                  elif ($prompt | split("\n") | any(. == $marker) | not) then "the prompt lacks the exact RETASK (maintainer) marker line"
                  else empty end' <<<"$input" 2>/dev/null) \
                || refuse "$tool" "Its tool_input could not be walked, so it cannot be checked." walk-failed
            if [ -n "$shape" ]; then
                refuse "$tool by the chief (rule maintainer-chief-shape)" "a chief launch on claudeAgent_maintainer-hooks needs a new worktree, no remote environment, the Maintainer line and the RETASK marker line: $shape." maintainer-chief-shape
            fi
            work=$(jq -r --arg t "$t3_tool" '
                (if $t == "t3_thread_launch" then .tool_input.message else .tool_input.task end)
                | [split("\n")[] | select(startswith("> **Signed work:**"))]
                | if length == 1 then .[0] else "" end
                | capture("^> \\*\\*Signed work:\\*\\* (?<w>O-v[0-9][0-9.]*-[0-9]+|decision [0-9]+) (?<k>[A-Z][A-Z0-9]+-[0-9]+)$")
                | .w + "\t" + .k' <<<"$input" 2>/dev/null) || work=""  # swallow-ok: an empty line refuses below
            # shellcheck source=scripts/lib/handover-path.sh
            # shellcheck disable=SC1091
            work_root=$(. "$guard_dir/../lib/handover-path.sh" 2>/dev/null && go_resolve_root "$guard_dir/../.." 2>/dev/null) || work_root=""  # swallow-ok: an empty root refuses below
            work_scope=$(go_verdict_scope "$guard_dir/../.." 2>/dev/null) || work_scope=""  # swallow-ok: an empty scope refuses below
            held=""
            if [ -z "$work" ] || [ -z "$work_root" ] || [ -z "$work_scope" ] \
                || ! held=$(t3m_signed_work "$work_root/$work_scope" "${work%%$'\t'*}" "${work#*$'\t'}"); then
                [ -z "$held" ] || refuse "$tool by the chief (rule maintainer-chief-unsigned)" "the chief signed this paper, and only the operator signs for $held. The operator can start this thread themselves in T3." maintainer-chief-unsigned
                refuse "$tool by the chief (rule maintainer-chief-unsigned)" "a chief launch on claudeAgent_maintainer-hooks names its work and ticket in exactly one line, \"> **Signed work:** O-v<version>-<number> <KEY>\" or \"> **Signed work:** decision <number> <KEY>\". The paper must be signed for that ticket and not superseded in the release ledger, or the decision in force for it in rulings-in-force.jsonl." maintainer-chief-unsigned
            fi
            chief_maint_ok=1
        fi
    fi

    if [ -n "$thread_ids" ]; then
        while IFS=$'\t' read -r tkind tval; do
            [ -n "$tkind" ] || continue
            if [ "$tkind" = linked ]; then
                tid=$(jq -rn --argjson v "$tval" '$v | strings | select(test("\\A[!-~]*\\z"))' 2>/dev/null) || tid="" # swallow-ok: an undecodable id is malformed
                linked_ids+=("$tid")
                continue
            fi
            verdict=uncertain tinst="" found=""
            if [ "$tkind" = s ]; then
                tid=$(jq -rn --argjson v "$tval" '$v' 2>/dev/null) || tid="" # swallow-ok: an undecodable id stays uncertain
                case "$t3_tool" in
                    t3_thread_send | t3_thread_send_attachments)
                        if found=$(t3m_send_lookup "$tid" <<<"$input"); then
                            tinst="${found%%$'\n'*}"
                            case "$found" in *$'\n'*) old_send="${found#*$'\n'}" ;; esac
                        fi ;;
                    *) tinst=$(t3m_thread_instance "$tid") || tinst="" ;;
                esac
                if [ -n "$tinst" ]; then
                    t3m_instance_is_maintainer "$tinst"; vr=$?
                    case "$vr" in 0) verdict=maintainer ;; 1) verdict=pass ;; esac
                fi
            fi
            case "$verdict" in
                pass) ;;
                maintainer)
                    if [ "$t3_tool" = t3_thread_send ] && [ "$tinst" = "$MAINT_ID" ] && chief_verified; then
                        chief_gate send
                    else
                        refuse "$tool naming a thread on a maintainer instance (rule maintainer-thread)" "a maintainer-hooks thread takes no T3 tool call from an agent: the thread id resolves to a maintainer instance. Its operator types in the T3 UI." maintainer-thread "$tinst"
                    fi ;;
                *)
                    t3m_any_maintainer; vr=$?
                    if [ "$vr" != 1 ]; then
                        refuse "$tool naming a thread whose instance cannot be told (rule thread-instance-unknown)" "the thread id is malformed, unknown, has no instance, or T3's settings cannot be read, while a maintainer instance exists. It is refused until the id resolves." thread-instance-unknown
                    fi ;;
            esac
        done <<<"$thread_ids"
        if [ "${#linked_ids[@]}" != 0 ]; then
            t3m_any_maintainer; vr=$?
            [ "$vr" = 1 ] || linked_gate "${linked_ids[@]}"
        fi
    fi

    if [ -n "$sched_raw" ]; then
        sverdict=uncertain sinst=""
        if [ "$(jq -r 'type' <<<"$sched_raw" 2>/dev/null)" = string ]; then # swallow-ok: a non-string id stays uncertain
            sid_val=$(jq -r '.' <<<"$sched_raw" 2>/dev/null) || sid_val="" # swallow-ok: an undecodable id stays uncertain
            if t3m_id_wellformed "$sid_val" && sinst=$(t3m_schedule_instance "$sid_val"); then
                t3m_instance_is_maintainer "$sinst"; vr=$?
                case "$vr" in 0) sverdict=maintainer ;; 1) sverdict=pass ;; esac
            fi
        fi
        case "$sverdict" in
            pass) ;;
            maintainer) refuse "$tool naming a schedule that runs on a maintainer instance (rule maintainer-schedule)" "a schedule bound to, or set to run on, a maintainer-hooks instance is not edited or fired by an agent." maintainer-schedule "$sinst" ;;
            *)
                t3m_any_maintainer; vr=$?
                if [ "$vr" != 1 ]; then
                    refuse "$tool naming a schedule whose instance cannot be told (rule thread-instance-unknown)" "the schedule id is malformed, unknown, or has no instance, while a maintainer instance exists." thread-instance-unknown
                fi ;;
        esac
    fi
fi

[ -n "$findings" ] || { judge_old_send; exit 0; }

narrow="" narrow_err="" bypass='{}' settings_err="" drivers='{}' harnesses='[]' harness_err=""
case "$findings" in
    instance$'\t'* | *$'\n'instance$'\t'* | source$'\t'* | *$'\n'source$'\t'*)
        harness_args=()
        for f in "$HARNESSES"/*.json; do harness_args+=(--rawfile "${f##*/}" "$f"); done
        if ! harnesses=$(jq -nc "${harness_args[@]}" --arg out registry -f "$HARNESSES/registry.jq" 2>&1) \
            || ! jq -e 'type == "array" and length > 0' <<<"$harnesses" >/dev/null 2>&1; then
            harness_err="the harness registry cannot be read: ${harnesses:-the loader returned nothing}" harnesses='[]'
        fi
        if [ -L "${HOME:-/nonexistent}/.himmel" ] || [ -L "$CONFIG" ]; then
            narrow_err="$CONFIG is a symlink"
        elif [ -e "$CONFIG" ]; then
            if ! narrow=$(jq -cs 'if length != 1 then error("not one JSON document") else .[0] end | if .t3 == null or (.t3 | has("instance_narrow") | not) then empty else .t3.instance_narrow end' "$CONFIG" 2>&1); then
                narrow_err="$CONFIG is not JSON with an optional .t3.instance_narrow: $narrow" narrow=""
            elif [ -z "$narrow" ]; then
                :
            elif ! jq -e 'type == "array" and all(.[]; type == "string")' <<<"$narrow" >/dev/null 2>&1; then
                narrow="" narrow_err=".t3.instance_narrow in $CONFIG is not an array of strings"
            fi
        fi
        if [ -n "${HIMMEL_PROFILE_SETTINGS_DIR:-}" ]; then profile_dir="$HIMMEL_PROFILE_SETTINGS_DIR"
        elif [ -n "${HOME:-}" ]; then profile_dir="$HOME/.himmel/launch-profiles"
        else profile_dir=""; fi
        # swallow-ok: jq's error text can quote T3's settings values, which agents may not read; a failure refuses every instance id
        bypass=$(jq -c --slurpfile reg "$REGISTRY" --arg D "$profile_dir" '
            def shown: if test("\\A(/|~/|\\.)") and test("\\A[A-Za-z0-9._/~-]{1,200}\\z") then . else "a value that is not a path" end;
            def own($text): {rule: "own-settings-instance", text: ("carries settings of its own in its launchArgs (" + $text + ")")};
            ($D | test("\\A/[A-Za-z0-9._/-]*\\z") and (test("//|/\\z|/\\.\\.?(/|\\z)") | not)) as $dok
            | ($D + "/") as $Dp
            | def under($re): type == "string" and startswith($Dp) and (.[($Dp | length):] | test($re));
              def rfile: under("\\At3/[A-Za-z0-9._-]+\\.json\\z") and ((endswith(".mcp.json") or endswith("/approved.json")) | not);
              def pfile: under("\\A[0-9a-f]{12}/[A-Za-z0-9._-]+\\.json\\z") or rfile;
              def mfile: under("\\Amcp-[0-9a-f]{12}/[A-Za-z0-9._-]+\\.mcp\\.json\\z") or under("\\At3/[A-Za-z0-9._-]+\\.mcp\\.json\\z");
              def classify:
                if . == "" then {own: [], files: []}
                elif test("--settings") and contains("{") then {own: [own("inline settings JSON")], files: []}
                elif ($dok | not) and test("--settings") then
                    {own: [{rule: "own-settings-unverifiable", text: "whether its settings files are resolved profile files is unknown (the profile settings directory is not a canonical absolute path)"}], files: []}
                else split(" ") as $t
                | if (($t | length) == 2 and $t[0] == "--settings" and ($t[1] | pfile))
                     or (($t | length) == 5 and $t[0] == "--settings" and ($t[1] | pfile) and $t[2] == "--mcp-config"
                         and ($t[3] | mfile) and $t[4] == "--strict-mcp-config") then
                    {own: [], files: ([{flag: "--settings", path: $t[1], shown: ($t[1] | shown), hash: (if ($t[1] | rfile) then "record" else $t[1][($Dp | length):][0:12] end),
                                        name: ($t[1] | split("/")[-1] | rtrimstr(".json"))}]
                                      + (if ($t | length) == 5 then [{flag: "--mcp-config", path: $t[3], shown: ($t[3] | shown),
                                          hash: (if ($t[3] | under("\\At3/")) then "record" else $t[3][($Dp | length) + 4:][0:12] end), name: ""}] else [] end))}
                  else
                    ([range(0; $t | length) as $i
                      | if $t[$i] == "--settings" then ($t[$i + 1] // "")
                        elif ($t[$i] | startswith("--settings=")) then $t[$i][11:]
                        else empty end
                      | select(pfile | not)] | first) as $bad
                    | if $bad != null then
                        {own: [own("--settings " + ($bad | shown) + ": not a resolved profile file under " + ($D | shown))], files: []}
                      else
                        ([$t[] | select(startswith("--") and (IN("--settings", "--mcp-config", "--strict-mcp-config") | not))
                           | ((capture("\\A(?<f>--[A-Za-z0-9-]+)").f) // "an extra argument")]
                         + ([range(0; $t | length) as $i | select($t[$i] == "--mcp-config") | ($t[$i + 1] // "") | select(mfile | not)]
                            | if length > 0 then ["--mcp-config"] else [] end)
                         | unique | if length == 0 then ["an extra argument"] else . end) as $out
                        | {own: [own("launchArgs not in the resolved-profile shape: " + ($out | join(", ")))], files: []}
                      end
                  end
                end;
            ([$reg[0].flags | if type == "array" then .[] else error("the bypass flag registry flags is not an array") end
              | if (.name | type) == "string" then .name
                else error("a bypass flag registry entry has no string name") end]) as $names
            | if type == "object" then . else error("the settings file is not an object") end
            | (if has("providerInstances") then .providerInstances else {} end)
            | if type == "object" then . else error("providerInstances is not an object") end
            | with_entries(
                .value as $o | .key as $id
                | .value = (if ($o | type) != "object" then {flags: ["a malformed instance entry"]}
                  elif ($o.config != null and ($o.config | type) != "object") then {flags: ["a malformed instance config"]}
                  else ($o.config // {}) as $c
                  | (if (if $o | has("driver") then $o.driver == "claudeAgent" else ($id == "claudeAgent" or ($id | startswith("claudeAgent_"))) end)
                     then [($o.launchArgs, $c.launchArgs) | strings | classify] else [] end) as $cls
                  | {own: ([$cls[].own[]] | unique), files: ([$cls[].files[]] | unique), flags: (
                    [
                    (($o.env, $o.environment, $c.env, $c.environment) | select(. != null)
                        | if type == "object" then keys[]
                          elif type == "array" then .[]
                            | if type == "object" then
                                (if (.name | type) == "string" then .name
                                 elif .name == null and (.key | type) == "string" then .key
                                 else "a malformed environment entry" end)
                              elif type == "string" then split("=")[0]
                              else "a malformed environment entry" end
                          else "a malformed environment entry" end
                        | select(. == "a malformed environment entry"
                            or (ascii_upcase | test("_OK$|BYPASS"))
                            or (. as $n | any($names[]; . == $n)))),
                    (($o.launchArgs, $c.launchArgs) | select(. != null)
                        | if type == "string" then
                            (match("dangerously-skip-permissions|bypassPermissions"; "gi").string | "launchArgs " + .)
                          else "malformed launchArgs" end)
                  ] | unique)} end))
            | with_entries(select(.value | (.flags // []) + (.own // []) + (.files // []) | length > 0))' "$T3_SETTINGS" 2>/dev/null) \
            || { bypass='{}' settings_err="T3's settings file $T3_SETTINGS or the bypass flag registry $REGISTRY could not be read"; }
        # swallow-ok: jq's error text can quote T3's settings values; a failure refuses every instance id
        if ! drivers=$(jq -c '(.providerInstances // {}) | with_entries(.value |= (if type == "object" then .driver else null end))' "$T3_SETTINGS" 2>/dev/null) \
            || [ -z "$drivers" ]; then
            drivers='{}'
            [ -n "$settings_err" ] || [ -z "$bypass" ] || settings_err="the drivers in T3's settings file $T3_SETTINGS could not be read"
        fi
        ;;
esac

sha256_12() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-12; }
sha256_64() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -c1-64; }
record_read=0 record_json="" record_why=""
load_record() {
    local rec="$profile_dir/t3/approved.json"
    [ "$record_read" = 0 ] || return 0
    record_read=1
    if [ -L "$profile_dir/t3" ]; then record_why="the folder of the file is a link"
    elif [ -L "$rec" ]; then record_why="the record of approved sums is a link"
    elif [ ! -e "$rec" ]; then record_why="there is no record of approved sums"
    elif [ ! -f "$rec" ] || [ ! -r "$rec" ]; then record_why="the record of approved sums cannot be read"
    elif ! { [ -r "$guard_dir/../lib/result.sh" ] && . "$guard_dir/../lib/result.sh"; }; then
        record_why="the record reader is unavailable"
    elif ! run_or_unknown jq -cs 'if length == 1 and (.[0] | type == "object" and .v == 1 and (.files | type) == "object") then .[0] else error("shape") end' "$rec" 2>/dev/null; then
        record_why="the record of approved sums is not one JSON document of version 1"
    elif ! jq -e --arg s "$T3_SETTINGS" '.settings_file == $s' <<<"$RESULT_OUT" >/dev/null 2>&1; then
        record_why="the record of approved sums is for another T3 settings file"
    else
        record_json=$RESULT_OUT
    fi
}
check_record() {
    local file="$1" base="${1##*/}" want got
    file_why=""
    case "$base" in [mM][aA][iI][nN][tT][aA][iI][nN][eE][rR]-*) file_why="a maintainer profile is not named by a fixed path"; return ;; esac
    load_record
    if [ -n "$record_why" ]; then file_why="$record_why"; return; fi
    if ! run_or_unknown jq -r --arg n "$base" ".files[\$n] | strings" <<<"$record_json" 2>/dev/null; then
        file_why="the sum cannot be read"
        return
    fi
    want=$RESULT_OUT
    case "$file" in "$profile_dir"/t3/*) ;; *) file_why="the file is not in the profile folder"; return ;; esac
    if ! [[ "$want" =~ ^[0-9a-f]{64}$ ]]; then file_why="the record holds no sum for this file"
    elif [ -L "$file" ]; then file_why="the file is a link"
    elif [ ! -f "$file" ] || [ ! -r "$file" ] || ! got=$(sha256_64 <"$file") || [ -z "$got" ]; then file_why="the file cannot be read"
    elif [ "$got" != "$want" ]; then file_why="its content does not match the approved sum"
    fi
}
bad_instances="" bad_titles="" bad_rules="" bad_ids="" bad_title_vals=""
note_rule() { bad_rules="$bad_rules$1"$'\n'; }
note_id() {
    local d
    d=$(jq -rn --argjson v "$1" '$v | if type == "string" then . else tojson end' 2>/dev/null) || d="" # swallow-ok: an id that cannot be decoded is left out of the row only
    bad_ids="$bad_ids${bad_ids:+,}$d"
}
while IFS= read -r line; do
    case "$line" in
        instance$'\t'* | source$'\t'*)
            val=${line#*$'\t'}
            case "$val" in
                'non-string '*) bad_instances="$bad_instances  ${val}: not a string instance id"$'\n'; note_rule non-string-instance; note_id "${val#non-string }"; continue ;;
            esac
            chief_skip=0
            [ "$chief_maint_ok" = 1 ] && [ "$line" = "instance$(printf '\t')\"$MAINT_ID\"" ] && chief_skip=1
            if [ "$chief_skip" = 0 ] && jq -en --argjson v "$val" '$v | test("^claudeAgent_maintainer-(hooks|billed)(_relay)?$")' >/dev/null 2>&1; then
                bad_instances="$bad_instances  ${val}: is a maintainer-profile instance (its hook bypass rides the profile's settings file)"$'\n'
                note_rule maintainer-instance; note_id "$val"
                continue
            fi
            if [ -n "$settings_err" ]; then
                bad_instances="$bad_instances  ${val}: whether it carries a bypass flag is unknown ($settings_err)"$'\n'
                note_rule settings-unreadable; note_id "$val"
                continue
            fi
            if ! entry=$(jq -cn --argjson m "$bypass" --argjson v "$val" '$m[$v] // {} | {flags: (.flags // []), own: (.own // []), files: (.files // [])}' 2>&1); then
                bad_instances="$bad_instances  ${val}: whether it carries a bypass flag is unknown (the bypass lookup failed: ${entry%%$'\n'*})"$'\n'
                note_rule bypass-lookup-failed; note_id "$val"
                continue
            fi
            maint=$(jq -r '[.files[].name | ascii_downcase | select(. == "maintainer-hooks" or . == "maintainer-billed")] | first // ""' <<<"$entry")
            if [ "$chief_skip" = 0 ] && [ -n "$maint" ]; then
                bad_instances="$bad_instances  ${val}: is a maintainer-profile instance (its launchArgs point at the $maint resolved file)"$'\n'
                note_rule maintainer-instance; note_id "$val"
                continue
            fi
            if [ "$chief_skip" = 1 ]; then
                flags=$(jq -r '.flags | map(select(. != "HIMMEL_HOOK_INTEGRITY_BYPASS_OK" and . != "HIMMEL_MAINTAINER_ACTION")) | join(", ")' <<<"$entry")
            else
                flags=$(jq -r '.flags | join(", ")' <<<"$entry")
            fi
            own_lines=""
            while IFS=$'\t' read -r o_rule o_text; do
                [ -n "$o_rule" ] || continue
                own_lines="$own_lines  ${val}: $o_text"$'\n'
                note_rule "$o_rule"
            done <<<"$(jq -r '.own[] | [.rule, .text] | @tsv' <<<"$entry")"
            while IFS=$'\t' read -r f_flag f_path f_shown f_hash; do
                [ -n "$f_flag" ] || continue
                if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
                    own_lines="$own_lines  ${val}: whether its settings files are resolved profile files is unknown (no sha256 tool)"$'\n'
                    note_rule own-settings-unverifiable
                    break
                fi
                if [ "$f_hash" = record ]; then
                    check_record "$f_path"
                    if [ -n "$file_why" ]; then
                        own_lines="$own_lines  ${val}: carries settings of its own in its launchArgs ($f_flag $f_shown: $file_why)"$'\n'
                        note_rule own-settings-instance
                    fi
                elif [ ! -f "$f_path" ] || [ ! -r "$f_path" ] || ! f_got=$(sha256_12 <"$f_path") || [ -z "$f_got" ]; then
                    own_lines="$own_lines  ${val}: carries settings of its own in its launchArgs ($f_flag $f_shown: the file cannot be read)"$'\n'
                    note_rule own-settings-instance
                elif [ "$f_got" != "$f_hash" ]; then
                    own_lines="$own_lines  ${val}: carries settings of its own in its launchArgs ($f_flag $f_shown: its content does not match its resolved hash)"$'\n'
                    note_rule own-settings-instance
                fi
            done <<<"$(jq -r '.files[] | [.flag, .path, .shown, .hash] | @tsv' <<<"$entry")"
            if [ -n "$flags" ] || [ -n "$own_lines" ]; then
                [ -z "$flags" ] || { bad_instances="$bad_instances  ${val}: carries a himmel bypass flag (${flags})"$'\n'; note_rule bypass-instance; }
                bad_instances="$bad_instances$own_lines"
                note_id "$val"
            elif [ -n "$narrow_err" ]; then
                bad_instances="$bad_instances  ${val}: the narrowing list cannot be read ($narrow_err)"$'\n'
                note_rule narrow-config-unreadable; note_id "$val"
            elif [ -n "$narrow" ] && ! jq -en --argjson allow "$narrow" --argjson v "$val" '$allow | index([$v]) != null' >/dev/null 2>&1; then
                bad_instances="$bad_instances  ${val}: off .t3.instance_narrow in $CONFIG ($(jq -r 'map(tojson) | join(", ")' <<<"$narrow"))"$'\n'
                note_rule off-narrow; note_id "$val"
            elif [ -n "$harness_err" ]; then
                bad_instances="$bad_instances  ${val}: $harness_err"$'\n'
                note_rule harness-registry-unreadable; note_id "$val"
            fi
            ;;
        title$'\t'*)
            bad_titles="$bad_titles  ${line#title$'\t'}"$'\n'
            t=$(jq -rn --argjson v "${line#title$'\t'}" '$v' 2>/dev/null) || t="" # swallow-ok: a title that cannot be decoded is left out of the row only
            bad_title_vals="$bad_title_vals${bad_title_vals:+, }$t"
            ;;
    esac
done <<<"$findings"

if [ -n "$bad_instances" ]; then
    refuse "$tool on a provider instance an agent may not pick" "Refused instance id(s):
${bad_instances}A bypass instance (a T3 instance whose environment or launchArgs carry a himmel bypass flag) is never
picked by an agent: a hook bypass is granted per session, by the operator choosing that instance in the T3 UI,
never to every thread T3 starts. A Claude instance whose launch line carries settings that are not a resolved profile file
is refused the same way, and the operator still picks it in the T3 UI. Every other instance is allowed, from any provider to any provider, unless
the operator narrows the list with .t3.instance_narrow in \$HOME/.himmel/config.json, an operator-owned file.
Omit the instance id to keep the thread's instance, or name an instance without a bypass flag." \
        "$(printf '%s' "$bad_rules" | sort -u | tr '\n' ',' | sed 's/,$//')" "$bad_ids"
fi
if [ -n "$bad_titles" ]; then
    refuse "$tool with a chief-shaped thread title" "Refused title(s):
${bad_titles}A T3 thread is named as a chief (a -chief or -console suffix) only by the operator in the T3 UI,
because the chief guards trust that name as the session's identity. Pick a title without that suffix." chief-title "" "$bad_title_vals"
fi
judge_old_send
exit 0
