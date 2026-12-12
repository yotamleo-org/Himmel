#!/usr/bin/env bash
# scripts/t3/thread-list.sh - read-only inventory of the T3 Code threads and the processes they own, as one JSON object.
#
# Usage: thread-list.sh [--no-procs | --project | --census [--also <id,...>]]
#   --no-procs  skip the process walk and the per-thread `thread show`: owned is [] and every pids is []; exit 3 when the CLI is not executable
#   --project   print the project path the list would use and exit 0, with no T3 call
# Prints {"threads":[...],"owned":[...]} (jq -c, one line):
#   threads[]: threadId, title, state (running | waiting | blocked | settled), waitingOn (thread | reply | null),
#              provider, model, createdAt, updatedAt, pullRequests, backgroundTasks, pids (the owned pids of that thread),
#              latestRunId (the list's id of the thread's latest run, or null), snoozed (true only when the list says so),
#              worktreePath (unsettled threads only: the `thread show` worktree path, or null when it names none, the
#              show timed out, or --no-procs skipped the show; a settled thread has no such key)
#   owned[]:   pid, thread (the thread id, or null when no thread, or several threads, have the process's cwd as their worktree)
# State: settled; else blockedOnThreadWait = waiting on a thread; else a run status of error/failed/blocked = blocked,
# running/starting/active = running, anything else (idle, completed, interrupted, cancelled) = waiting on a reply.
# Never settles, sends to or starts a thread: it only runs `thread list` and `thread show`.
# rc 0 printed; rc 2 the thread list could not be read (the CLI is missing or failed, or it printed no JSON array) or a bad argument;
# rc 3 (--no-procs, --census) the T3 CLI is not installed; rc 4: no census flags and no readable statev2.sqlite to answer from (read-only).
# A `thread show` that takes longer than T3_LIST_SHOW_TIMEOUT seconds (default 5) drops only that thread's worktree path.
# A process is attributed to a thread by its cwd matching exactly one thread's worktree, else by a provider registry record
# whose process entry names the thread (processes[].threadId), which also covers that process's descendants.
# Every string in the output has high-precision secret shapes replaced by [REDACTED] (scripts/lib/redact.sh); it stays valid JSON.
# Env seams: T3_SEND_BIN, T3_SEND_PROJECT (as t3-send.sh), T3_USERDATA (default $HOME/.t3/userdata), T3_PROC (default /proc),
# T3_LIST_SHOW_TIMEOUT.
# Platform: bash 3.2+, jq; the process half reads /proc (Linux) and is empty elsewhere.
set -u
NOPROCS=0; PRINT_PROJECT=0; CENSUS=0; ALSO=""
case "${1:-}" in
    "") ;;
    --no-procs) NOPROCS=1 ;;
    --project) PRINT_PROJECT=1 ;;
    --census) CENSUS=1; NOPROCS=1
        if [ "$#" -eq 3 ] && [ "$2" = --also ]; then ALSO="$3"; set -- --census; fi ;;
    *) echo "thread-list: usage: thread-list.sh [--no-procs|--project|--census [--also <id,...>]]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "thread-list: usage: thread-list.sh [--no-procs|--project|--census [--also <id,...>]]" >&2; exit 2; }
if [ -n "${T3_SEND_BIN:-}" ]; then
    BIN="$T3_SEND_BIN"; T3CMD=("$BIN")
elif [ -x "${T3_ACP_MCP_NODE:-}" ] && [ -r "${T3_ACP_MCP_ENTRYPOINT:-}" ]; then
    BIN="$T3_ACP_MCP_NODE"; T3CMD=(env ELECTRON_RUN_AS_NODE=1 "$BIN" "$T3_ACP_MCP_ENTRYPOINT")
else
    BIN="$HOME/.t3/bin/t3"; T3CMD=("$BIN")
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
USERDATA="${T3_USERDATA:-$HOME/.t3/userdata}"
PROC="${T3_PROC:-/proc}"
SHOW_TIMEOUT="${T3_LIST_SHOW_TIMEOUT:-5}"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || { echo "thread-list: cannot load scripts/lib/prim.sh" >&2; exit 2; }
# shellcheck source=../lib/redact.sh
. "$HERE/../lib/redact.sh" || { echo "thread-list: cannot load scripts/lib/redact.sh" >&2; exit 2; }
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
die() { echo "thread-list: $(redact_high "$2")" >&2; exit "$1"; }

if [ "$PRINT_PROJECT" = 1 ]; then printf '%s\n' "$PROJECT"; exit 0; fi
command -v jq >/dev/null 2>&1 || die 2 "jq is required"
if [ "$NOPROCS" = 1 ] && ! command -v "$BIN" >/dev/null 2>&1; then die 3 "the T3 CLI is not installed"; fi
list_threads() { "${T3CMD[@]}" thread list --json --project "$PROJECT" "$@" 2>&1; }
if [ "$CENSUS" = 1 ]; then
    LIST="$(list_threads --unsettled --include-subagents ${ALSO:+--also "$ALSO"})"; rc=$?
    case "$rc:$LIST" in
        0:*) ;;
        *"Unrecognized flag: --unsettled"*|*"Unrecognized flag: --include-subagents"*|*"Unrecognized flag: --also"*)
            LIST="$(python3 -I "$HERE/thread-list-census-sqlite.py" "$USERDATA/statev2.sqlite" "$PROJECT" "$ALSO" 2>&1)" \
                || die 4 "this T3 CLI has no census flags and the database fallback failed: $LIST" ;;
        *) die 2 "thread list failed: $LIST" ;;
    esac
else
    LIST="$(list_threads)" || die 2 "thread list failed: $LIST"
fi
printf '%s' "$LIST" | jq -e 'type == "array"' >/dev/null 2>&1 || die 2 "thread list did not print a JSON array"

if [ "$NOPROCS" != 1 ]; then
    BOOT="$(cat "$PROC/sys/kernel/random/boot_id" 2>/dev/null || true)"
    same_process() {
        local line rest st
        line="$(cat "$PROC/$1/stat" 2>/dev/null)" || return 1
        rest="${line##*) }"
        read -r _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ st _ <<< "$rest"
        [ -n "$BOOT" ] && [ "$2" = "$BOOT:${st:-}" ]
    }
    ROOTS=""
    TAGS=" "
    for f in "$USERDATA"/provider-processes/*.json; do
        [ -f "$f" ] || continue
        owner="$(jq -r '"\(.owner.pid // "") \(.owner.startTime // "")"' "$f" 2>/dev/null)"
        case "${owner%% *}" in ""|*[!0-9]*) continue ;; esac
        same_process "${owner%% *}" "${owner#* }" || continue
        ROOTS="$ROOTS $(jq -r '.processes[]? | select(.pid != null and .startTime != null) | "\(.pid):\(.startTime)"' "$f" 2>/dev/null | tr '\n' ' ')"
        while IFS="$(printf '\t')" read -r tpid tstart ttid; do
            case "$tpid" in ""|*[!0-9]*) continue ;; esac
            case "$ttid" in ""|*[[:space:]=]*) continue ;; esac
            same_process "$tpid" "$tstart" && TAGS="$TAGS$tpid=$ttid "
        done <<EOF
$(jq -r '.processes[]? | select(.pid != null and .startTime != null and ((.threadId // "") | type == "string") and (.threadId // "") != "") | [.pid, .startTime, .threadId] | @tsv' "$f" 2>/dev/null)
EOF
    done
    PAIRS=""
    for d in "$PROC"/[0-9]*; do
        [ -r "$d/stat" ] || continue
        line="$(cat "$d/stat" 2>/dev/null)" || continue
        rest="${line##*) }"
        read -r _ ppid _ <<< "$rest"
        PAIRS="$PAIRS ${d##*/}:${ppid:-}"
    done
    OWNED=" "
    for r in $ROOTS; do
        case "${r%%:*}" in ""|*[!0-9]*) continue ;; esac
        same_process "${r%%:*}" "${r#*:}" && OWNED="$OWNED${r%%:*} "
    done
    grew=1
    while [ "$grew" = 1 ]; do
        grew=0
        for p in $PAIRS; do
            pid="${p%%:*}"; ppid="${p##*:}"
            case "$OWNED" in *" $pid "*) continue ;; esac
            case "$OWNED" in *" $ppid "*) OWNED="$OWNED$pid "; grew=1 ;; esac
        done
    done

    ppid_of() { local q; for q in $PAIRS; do [ "${q%%:*}" = "$1" ] && { printf '%s' "${q##*:}"; return; }; done; }
    tag_of() {
        local cur="$1" n=0 rest
        while [ -n "$cur" ] && [ "$n" -lt 64 ]; do
            case "$TAGS" in *" $cur="*) rest="${TAGS#* "$cur"=}"; printf '%s' "${rest%% *}"; return ;; esac
            cur="$(ppid_of "$cur")"; n=$((n+1))
        done
    }

    session_thread() {
        local cur="$1" n=0 sid="" f line enc tid
        while [ -n "$cur" ] && [ "$cur" != 0 ] && [ "$n" -lt 64 ]; do
            sid="$( { tr '\0' '\n' < "$PROC/$cur/cmdline" | sed -n 's/^--session-id=\([0-9A-Za-z-]*\)$/\1/p' | head -n 1; } 2>/dev/null)"
            [ -n "$sid" ] && break
            cur="$(ppid_of "$cur")"; n=$((n+1))
        done
        [ -n "$sid" ] || return 0
        while read -r f; do
            line="$(grep -F -e "\"sessionId\":\"$sid\"" "$f" | grep -m 1 -F ':thread:')"
            [ -n "$line" ] || continue
            while IFS="$(printf '\t')" read -r enc tid; do
                case "$line" in *":thread:$enc:"*) printf '%s' "$tid"; return ;; esac
            done <<EOF
$NOWT
EOF
        done < <(grep -l -F -e "\"sessionId\":\"$sid\"" "$USERDATA"/logs/provider/events.*.log 2>/dev/null)
    }

    SHOWDIR="$(tmpdir)" || die 2 "mktemp failed"
    trap 'rm -rf "$SHOWDIR"' EXIT
    WT=""
    for id in $(printf '%s' "$LIST" | jq -r '.[] | select(.settled != true) | .threadId'); do
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$SHOW_TIMEOUT"} "${T3CMD[@]}" thread show "$id" --json > "$SHOWDIR/show" 2>/dev/null || continue
        p="$(jq -r '.thread.worktreePath // empty' "$SHOWDIR/show" 2>/dev/null)"
        [ -n "$p" ] && WT="$WT$id	$p
"
    done

    NOWT="$(printf '%s' "$LIST" | jq -r --arg wt "$WT" '
        ($wt | split("\n") | map(select(length > 0) | split("\t") | .[0])) as $with
        | .[] | select(.settled != true and (.threadId | IN($with[]) | not)) | [(.threadId | @uri), .threadId] | @tsv')"

    OWNJ="[]"
    for pid in $OWNED; do
        cwd="$(readlink "$PROC/$pid/cwd" 2>/dev/null || true)"
        tid=""; hits=0
        if [ -n "$cwd" ]; then
            while IFS="$(printf '\t')" read -r id path; do
                [ -n "$id" ] && [ "$path" = "$cwd" ] && { tid="$id"; hits=$((hits+1)); }
            done <<EOF
$WT
EOF
        fi
        [ "$hits" -eq 1 ] || tid="$(tag_of "$pid")"
        [ -n "$tid" ] || tid="$(session_thread "$pid")"
        OWNJ="$(printf '%s' "$OWNJ" | jq -c --argjson p "$pid" --arg t "$tid" '. + [{pid: $p, thread: (if $t == "" then null else $t end)}]')"
    done
else
    OWNJ="[]"
    WT=""
fi

OUT="$(printf '%s' "$LIST" | jq -c --argjson owned "$OWNJ" --arg wt "$WT" --argjson census "$CENSUS" '
    ($wt | split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: (.[1:] | join("\t"))}) | from_entries) as $paths
    | {threads: [.[] | . as $t
        | (if .settled == true then "settled"
           elif .blockedOnThreadWait == true then "waiting"
           elif ((.status // "") | test("^(error|failed|blocked)$")) then "blocked"
           elif ((.status // "") | test("^(running|starting|active)$")) then "running"
           elif $census == 1 and ((.status // "") | test("^(queued|preparing)$")) then "running"
           else "waiting" end) as $state
        | {threadId, title: (.title // ""), state: $state,
           waitingOn: (if $state != "waiting" then null elif .blockedOnThreadWait == true then "thread" else "reply" end),
           provider: (.providerInstanceId // null), model: (.model // null),
           createdAt: (.createdAt // null), updatedAt: (.updatedAt // null),
           pullRequests: (.openPullRequestCount // 0), backgroundTasks: ((.pendingBackgroundTasks // []) | length),
           pids: [$owned[] | select(.thread == $t.threadId) | .pid],
           latestRunId: (.latestRunId // null), snoozed: (.snoozed == true)}
          + (if $state == "settled" then {} else {worktreePath: ($paths[$t.threadId] // null)} end)
          + (if $census == 1 then {parentThreadId: ($t.parentThreadId // null), relationshipToParent: ($t.relationshipToParent // null),
               pendingBackgroundTasks: ($t.pendingBackgroundTasks // [])} else {} end)],
     owned: $owned}')" || die 2 "could not build the thread list"
OUT="$(redact_high "$OUT")"
printf '%s' "$OUT" | jq -e . >/dev/null 2>&1 || die 2 "redaction left invalid JSON"
printf '%s\n' "$OUT"
