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
# A process gets a thread by cwd = exactly one thread's worktree, else a registry processes[].threadId, else the native id
# (--session-id/--resume, or an agy --log-file) in statev2.sqlite or a provider log. Each also covers descendants.
# Every string in the output has high-precision secret shapes replaced by [REDACTED] (scripts/lib/redact.sh); it stays valid JSON.
# Env seams: T3_SEND_BIN, T3_SEND_PROJECT (as t3-send.sh), T3_USERDATA (default $HOME/.t3/userdata), T3_PROC (default /proc),
# T3_LIST_SHOW_TIMEOUT, THREAD_LIST_SHOW_JOBS (concurrent `thread show` calls, default 6).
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
SHOW_JOBS="${THREAD_LIST_SHOW_JOBS:-6}"
case "$SHOW_JOBS" in ''|*[!0-9]*|0*) SHOW_JOBS=6 ;; esac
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
census_db() {
    python3 -I - "$@" <<'PY'
import json
import os
import sqlite3
import stat
import sys
import urllib.parse
from datetime import datetime, timezone

ACTIVE = ("preparing", "starting", "running")
SETTLED_FOR_WAIT = ("cancelled", "completed", "failed", "interrupted", "waiting")
ITEM_ACTIVE = ("pending", "running", "waiting")
BACKGROUND_ITEMS = ("command_execution", "dynamic_tool", "subagent")
EXECUTION_ITEMS = BACKGROUND_ITEMS + ("file_change", "file_search", "web_search", "compaction")
IN_IDS = "thread_id IN (SELECT value FROM json_each(?))"


def project_id(con, path):
    want = os.path.realpath(path)
    best = None
    for pid, root in con.execute(
            "SELECT project_id, workspace_root FROM projection_projects WHERE deleted_at IS NULL"):
        real = os.path.realpath(os.path.expanduser(root))
        if (want == real or want.startswith(real.rstrip(os.sep) + os.sep)) and (best is None or len(real) > best[0]):
            best = (len(real), pid)
    if best is None:
        raise ValueError("no project for the path")
    return best[1]


def later(value):
    if not value:
        return False
    return datetime.fromisoformat(value.replace("Z", "+00:00")) > datetime.now(timezone.utc)


def blocked_on_wait(active, items):
    if active is None or active["status"] != "running":
        return False
    waiting = False
    for it in items:
        p = it["payload"]
        if it["run_id"] != active["run_id"] or it["type"] not in EXECUTION_ITEMS or it["status"] == "pending":
            continue
        if it["type"] == "subagent" and p.get("origin") == "app_owned":
            continue
        if it["type"] != "dynamic_tool":
            return False
        tool = str(p.get("toolName", ""))
        blocking = isinstance(p.get("input"), dict) and p["input"].get("mode") == "wait"
        if not (tool.endswith("t3_thread_wait") or (tool.endswith("delegate_task") and blocking)):
            return False
        waiting = True
    return waiting


def background_tasks(thread, latest, runs, providers, items):
    watches = []
    for link in thread.get("pullRequests") or []:
        watch = link.get("watch")
        if watch is None or link.get("source") == "stack-dismissed":
            continue
        task = {"taskId": "pull-request-watch:%s/%s#%s" % (link.get("host"), link.get("repository"), link.get("number")),
                "kind": "monitor"}
        merged = (link.get("snapshot") or {}).get("state") == "merged"
        if watch.get("checksPending") is not False or watch.get("until") == "merged" or merged:
            task["awaited"] = True
        watches.append(task)
    if any(r["status"] in ACTIVE for r in runs):
        return []
    if latest is None or latest["status"] == "rolled_back":
        return watches
    if latest["status"] not in SETTLED_FOR_WAIT:
        return []
    tasks = {}
    active_provider = thread.get("activeProviderThreadId")
    for provider_id, payload in providers:
        if active_provider is None or provider_id == active_provider:
            for t in payload.get("pendingBackgroundTasks") or []:
                if t.get("taskId"):
                    tasks.setdefault(t["taskId"], t)
    rolled_back = {r["run_id"] for r in runs if r["status"] == "rolled_back"}
    for it in items:
        p = it["payload"]
        kind = it["type"]
        if kind not in BACKGROUND_ITEMS or it["run_id"] in rolled_back:
            continue
        if kind == "dynamic_tool" and isinstance(p.get("input"), dict) and p["input"].get("persistent") is True:
            continue
        if kind == "subagent" and p.get("origin") == "app_owned" and p.get("subagentId"):
            task_id = p["subagentId"]
        else:
            task_id = (p.get("nativeItemRef") or {}).get("nativeId") or it["id"]
        if kind == "subagent":
            task = {"taskId": task_id, "kind": "subagent"}
            if p.get("childThreadId") is not None:
                task["childThreadId"] = p["childThreadId"]
        elif kind == "command_execution":
            task = {"taskId": task_id, "kind": "monitor" if p.get("monitor") is True else "command"}
        else:
            task = {"taskId": task_id, "kind": "background_task"}
        tasks.setdefault(task_id, task)
    for task in watches:
        tasks[task["taskId"]] = task
    out, children = [], set()
    for task in tasks.values():
        child = task.get("childThreadId") if task.get("kind") == "subagent" else None
        if child is not None:
            if child in children:
                continue
            children.add(child)
        out.append({k: task[k] for k in ("taskId", "kind", "awaited", "childThreadId") if k in task})
    return out


def census(con, project, also):
    rows = con.execute(
        "SELECT thread_id, title, created_at, updated_at, payload_json FROM orchestration_v2_projection_threads "
        "WHERE deleted_at IS NULL AND archived_at IS NULL "
        "AND ((project_id = ? AND json_extract(payload_json, '$.settledOverride') IS NOT 'settled') OR " + IN_IDS + ") "
        "ORDER BY updated_at DESC, thread_id", (project_id(con, project), json.dumps(also))).fetchall()
    ids = json.dumps([r[0] for r in rows])

    runs, providers, items = {}, {}, {}
    for tid, run_id, ordinal, status, held, started in con.execute(
            "SELECT thread_id, run_id, ordinal, status, json_extract(payload_json, '$.queueHeld'), "
            "json_extract(payload_json, '$.startedAt') FROM orchestration_v2_projection_runs WHERE " + IN_IDS, (ids,)):
        runs.setdefault(tid, []).append(
            {"run_id": run_id, "ordinal": ordinal, "status": status, "held": held, "started": started})
    for tid, provider_id, payload in con.execute(
            "SELECT thread_id, provider_thread_id, payload_json FROM orchestration_v2_projection_provider_threads "
            "WHERE " + IN_IDS, (ids,)):
        providers.setdefault(tid, []).append((provider_id, json.loads(payload)))
    marks = ",".join("?" * len(ITEM_ACTIVE))
    for tid, item_id, run_id, kind, status, payload in con.execute(
            "SELECT thread_id, turn_item_id, run_id, type, status, payload_json FROM orchestration_v2_projection_turn_items "
            "WHERE " + IN_IDS + " AND status IN (" + marks + ")", (ids,) + ITEM_ACTIVE):
        if kind in EXECUTION_ITEMS:
            items.setdefault(tid, []).append(
                {"id": item_id, "run_id": run_id, "type": kind, "status": status, "payload": json.loads(payload)})

    out = []
    for tid, title, created, updated, payload in rows:
        thread = json.loads(payload)
        mine = runs.get(tid, [])
        by_ordinal = sorted(mine, key=lambda r: r["ordinal"], reverse=True)
        latest = next((r for r in by_ordinal
                       if not (r["status"] == "queued" and r["held"])
                       and not (r["status"] == "cancelled" and r["started"] is None)), None)
        activity = next((r for r in by_ordinal if r["status"] in ACTIVE + ("waiting",)), None)
        active = next((r for r in by_ordinal if r["status"] in ACTIVE), None)
        tasks = background_tasks(thread, latest, mine, providers.get(tid, []), items.get(tid, []))
        status = latest["status"] if latest else "idle"
        if activity:
            status = activity["status"]
        elif status != "failed" and any(t.get("awaited") is True or t.get("kind") in ("subagent", "background_task") for t in tasks):
            status = "waiting"
        lineage = thread.get("lineage") or {}
        selection = thread.get("modelSelection") or {}
        out.append({
            "threadId": tid, "title": title, "status": status,
            "settled": thread.get("settledOverride") == "settled",
            "blockedOnThreadWait": blocked_on_wait(active, items.get(tid, [])),
            "providerInstanceId": selection.get("instanceId"), "model": selection.get("model"),
            "createdAt": created, "updatedAt": updated,
            "openPullRequestCount": sum(
                1 for link in thread.get("pullRequests") or []
                if link.get("source") != "stack-dismissed"
                and (link.get("snapshot") or {}).get("state") not in ("merged", "closed")),
            "pendingBackgroundTasks": tasks,
            "latestRunId": latest["run_id"] if latest else None,
            "snoozed": later(thread.get("snoozedUntil")),
            "parentThreadId": lineage.get("parentThreadId"),
            "relationshipToParent": lineage.get("relationshipToParent"),
        })
    return out


def main(argv):
    db, project = argv[1], argv[2]
    also = [i for i in (argv[3] if len(argv) > 3 else "").split(",") if i]
    if not stat.S_ISREG(os.lstat(db).st_mode):
        raise ValueError("the database is not a regular file")
    con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
    try:
        con.execute("PRAGMA query_only=ON")
        con.execute("BEGIN")
        json.dump(census(con, project, also), sys.stdout)
    finally:
        con.close()


if __name__ == "__main__":
    try:
        main(sys.argv)
    except Exception as e:
        print("thread-list census database: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(1)
PY
}
if [ "$CENSUS" = 1 ]; then
    LIST="$(list_threads --unsettled --include-subagents ${ALSO:+--also "$ALSO"})"; rc=$?
    case "$rc:$LIST" in
        0:*) ;;
        *"Unrecognized flag: --unsettled"*|*"Unrecognized flag: --include-subagents"*|*"Unrecognized flag: --also"*)
            LIST="$(census_db "$USERDATA/statev2.sqlite" "$PROJECT" "$ALSO" 2>&1)" \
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
    SERVERS=" "
    for f in "$USERDATA"/provider-processes/*.json; do
        [ -f "$f" ] || continue
        owner="$(jq -r '"\(.owner.pid // "") \(.owner.startTime // "")"' "$f" 2>/dev/null)"
        case "${owner%% *}" in ""|*[!0-9]*) continue ;; esac
        same_process "${owner%% *}" "${owner#* }" || continue
        SERVERS="$SERVERS${owner%% *} "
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
    AGYPROCS=""
    for d in "$PROC"/[0-9]*; do
        [ -r "$d/stat" ] || continue
        line="$(cat "$d/stat" 2>/dev/null)" || continue
        rest="${line##*) }"
        read -r _ ppid _ <<< "$rest"
        PAIRS="$PAIRS ${d##*/}:${ppid:-}"
        case "$line" in *"(agy) "*) AGYPROCS="$AGYPROCS ${d##*/}" ;; esac
    done
    ppid_of() { local q; for q in $PAIRS; do [ "${q%%:*}" = "$1" ] && { printf '%s' "${q##*:}"; return; }; done; }
    OWNED=" "
    for r in $ROOTS; do
        case "${r%%:*}" in ""|*[!0-9]*) continue ;; esac
        same_process "${r%%:*}" "${r#*:}" && OWNED="$OWNED${r%%:*} "
    done
    AGY=" "
    for p in $AGYPROCS; do
        cur="$(ppid_of "$p")"; n=0
        while [ -n "$cur" ] && [ "$cur" != 0 ] && [ "$n" -lt 64 ]; do
            case "$SERVERS" in *" $cur "*)
                AGY="$AGY$p "
                case "$OWNED" in *" $p "*) ;; *) OWNED="$OWNED$p " ;; esac
                break ;;
            esac
            cur="$(ppid_of "$cur")"; n=$((n+1))
        done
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

    tag_of() {
        local cur="$1" n=0 rest
        while [ -n "$cur" ] && [ "$n" -lt 64 ]; do
            case "$TAGS" in *" $cur="*) rest="${TAGS#* "$cur"=}"; printf '%s' "${rest%% *}"; return ;; esac
            cur="$(ppid_of "$cur")"; n=$((n+1))
        done
    }

    flag_value() {
        { tr '\0' '\n' < "$PROC/$1/cmdline" | awk -v a="$2" -v b="${3:-}" '
            function keep(f, x) { if (!(f in v)) v[f] = x }
            p != "" { f = p; p = ""; if ($0 !~ /^-/) { keep(f, $0); next } }
            $0 == a || (b != "" && $0 == b) { p = $0; next }
            { i = index($0, "="); if (i) { f = substr($0, 1, i - 1); if (f == a || f == b) keep(f, substr($0, i + 1)) } }
            END { print (a in v) ? v[a] : v[b] }'; } 2>/dev/null
    }

    agy_thread() {
        local log one
        [ -s "$SHOWDIR/agy-ids" ] || return 0
        log="$(flag_value "$1" --log-file)"
        case "$log" in /*) [ -f "$log" ] || return 0 ;; *) return 0 ;; esac
        one="$(grep -a -o -F -f "$SHOWDIR/agy-ids" "$log" 2>/dev/null | awk -F '\t' '
            NR == FNR { t[$1] = t[$1] "\n" $2; next }
            !($0 in seen) { seen[$0] = 1; k = split(t[$0], a, "\n")
                for (i = 2; i <= k; i++) if (!(a[i] in got)) { got[a[i]] = 1; c++; one = a[i] }
                if (c > 1) exit }
            END { if (c == 1) print one }' "$SHOWDIR/native" -)"
        printf '%s' "$one"
    }

    session_thread() {
        local cur="$1" n=0 sid="" f line enc tid
        while [ -n "$cur" ] && [ "$cur" != 0 ] && [ "$n" -lt 64 ]; do
            case "$AGY" in *" $cur "*) agy_thread "$cur"; return ;; esac
            sid="$(flag_value "$cur" --session-id --resume)"
            case "$sid" in -*|*[!0-9A-Za-z-]*) sid="" ;; esac
            [ -n "$sid" ] && break
            cur="$(ppid_of "$cur")"; n=$((n+1))
        done
        [ -n "$sid" ] || return 0
        tid="$(awk -F '\t' -v s="$sid" '$1 == s { print $2 }' "$SHOWDIR/native")"
        if [ -n "$tid" ]; then
            case "$tid" in *$'\n'*) return 0 ;; esac
            grep -q -x -F -e "$tid" "$SHOWDIR/listed" && printf '%s' "$tid"
            return 0
        fi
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
    : > "$SHOWDIR/native"
    printf '%s' "$LIST" | jq -r '.[].threadId' > "$SHOWDIR/listed"
    if [ -f "$USERDATA/statev2.sqlite" ] && command -v sqlite3 >/dev/null 2>&1; then
        sqlite3 -readonly -cmd ".timeout 2000" -separator "$(printf '\t')" "$USERDATA/statev2.sqlite" \
            "SELECT DISTINCT json_extract(payload_json, '\$.nativeThreadRef.nativeId') AS native, thread_id FROM orchestration_v2_projection_provider_threads WHERE native <> ''" \
            > "$SHOWDIR/native" 2>/dev/null || : > "$SHOWDIR/native"
    fi
    awk -F '\t' 'NR == FNR { l[$0] = 1; next } $2 in l { print $1 }' "$SHOWDIR/listed" "$SHOWDIR/native" > "$SHOWDIR/agy-ids"
    WT=""
    SEEN=" "
    IDS="$(printf '%s' "$LIST" | jq -r '.[] | select(.settled != true) | .threadId')"
    if [ -n "$IDS" ] && [ -f "$USERDATA/statev2.sqlite" ] && command -v sqlite3 >/dev/null 2>&1; then
        INLIST="$(printf '%s\n' "$IDS" | sed "s/'/''/g; s/^/'/; s/\$/'/" | paste -sd, -)"
        DBROWS="$(sqlite3 -readonly -cmd ".timeout 2000" -separator "$(printf '\t')" "$USERDATA/statev2.sqlite" \
            "SELECT thread_id, coalesce(json_extract(payload_json, '\$.worktreePath'), '') FROM orchestration_v2_projection_threads WHERE thread_id IN ($INLIST)" 2>/dev/null)" || DBROWS=""
        while IFS="$(printf '\t')" read -r id p; do
            [ -n "$id" ] || continue
            SEEN="$SEEN$id "
            [ -n "$p" ] && WT="$WT$id	$p
"
        done <<EOF
$DBROWS
EOF
    fi
    n=0
    for id in $IDS; do
        case "$SEEN" in *" $id "*) continue ;; esac
        n=$((n+1))
        printf '%s\n' "$id" > "$SHOWDIR/id.$n"
        [ $(( (n - 1) % SHOW_JOBS )) -ne 0 ] || wait
        { ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$SHOW_TIMEOUT"} "${T3CMD[@]}" thread show "$id" --json 2>/dev/null \
            | jq -r '.thread.worktreePath // empty' 2>/dev/null > "$SHOWDIR/show.$n"; } &
    done
    wait
    i=1
    while [ "$i" -le "$n" ]; do
        p="$(cat "$SHOWDIR/show.$i" 2>/dev/null)"
        [ -n "$p" ] && WT="$WT$(cat "$SHOWDIR/id.$i")	$p
"
        i=$((i+1))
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
