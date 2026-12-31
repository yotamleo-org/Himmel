#!/usr/bin/env bash
# scripts/t3/thread-list.sh - read-only inventory of the T3 Code threads and the processes they own, as one JSON object.
#
# Usage: thread-list.sh [--no-procs | --project | --census [--also <id,...>] | --working <userdata folder> | --guard <userdata folder> | --open <userdata folder> | --record <threadId>] (--working prints {"working":n,"unnamed":n,"instances":{"<provider instance>":n}}: how many sessions of any project a change of T3's settings would cut off, how many of them do not name their provider instance, and how many use each instance, one that uses two counted for both; all 0 when T3 does not run; rc 4: that cannot be told; --guard is --working for a step that waits on the answer: all 0 too when the folder holds no statev2.sqlite; --open prints {"instances":{"<provider instance>":["<title> (<threadId>)"]}}, the threads of any project that are not settled)
#   --no-procs  skip the process walk and the per-thread `thread show`: owned is [] and every pids is []; exit 3 when the CLI is not executable
#   --project   print the project path the list would use and exit 0, with no T3 call
# Prints {"threads":[...],"owned":[...]} (jq -c, one line):
#   threads[]: threadId, title, state (running | waiting | blocked | settled), waitingOn (thread | reply | null),
#              provider, model, createdAt, updatedAt, pullRequests, backgroundTasks, pids (the owned pids of that thread),
#              latestRunId (the list's id of the thread's latest run, or null), snoozed (true only when the list says so),
#              worktreePath (unsettled threads only: the `thread show` worktree path, or null when it names none, the
#              show timed out, or --no-procs skipped the show; a settled thread has no such key); --census takes T3's record
#   owned[]:   pid, thread (the thread id, or null when none of the matches below finds exactly one)
# State: settled; else blockedOnThreadWait = waiting on a thread; else a run status of error/failed/blocked = blocked,
# running/starting/active = running, anything else (idle, completed, interrupted, cancelled) = waiting on a reply.
# Never settles, sends to or starts a thread. The default and --no-procs lists are read from statev2.sqlite (read-only, python3), with the threads, order and values this script prints from `thread list`, whatever the T3 version; `thread list` answers instead (one stderr line says why) when server-runtime.json names no owner or no live pid, no lock on server-owner.sqlite is held, the database, a table, a column or a payload field the list is decided from is missing, T3's newest event is not of version 2, a status, task kind, pull request state, settle mark or parent relation is one this script does not know, no project holds the path or its place in the primary checkout, or the database lists no thread. A payload field T3 may leave out (pull requests, a provider's background tasks) counts as empty, so a new name for one of those is not noticed. A statev2.sqlite that is a link is read through the link here; --census, --working, --guard, --open and --record refuse it. A T3_SEND_BIN given without T3_USERDATA names a T3 whose data folder is not known: its `thread list` answers, --census asks no database, and no process is listed (one stderr line).
# rc 0 printed; rc 2 the thread list could not be read (no database answer, and the CLI is missing, failed or printed no JSON array) or a bad argument;
# rc 3 (--no-procs, --census) the T3 CLI is not installed; rc 4: no census flags and no readable statev2.sqlite to answer from (read-only).
# A `thread show` that takes longer than T3_LIST_SHOW_TIMEOUT seconds (default 5) drops only that thread's worktree path.
# A process gets a thread by its own cwd = exactly one thread's worktree, else a registry processes[].threadId, else the native id
# (--session-id/--resume, passing a non-UUID that names none, or an agy --log-file) in statev2.sqlite or a provider log. The registry and native-id matches also cover descendants.
# Every string in the output has high-precision secret shapes replaced by [REDACTED] (scripts/lib/redact.sh); it stays valid JSON.
# Env seams: T3_SEND_BIN, T3_SEND_PROJECT (as t3-send.sh), T3_USERDATA (default ${T3CODE_HOME:-$HOME/.t3}/userdata), T3_PROC (default /proc),
# T3_LIST_SHOW_TIMEOUT, THREAD_LIST_SHOW_JOBS (concurrent `thread show` calls, default 6).
# Platform: bash 3.2+, jq, python3 for the database (sqlite3 also works for process matches). The process half reads /proc (Linux) and is empty elsewhere.
set -u
NOPROCS=0; PRINT_PROJECT=0; CENSUS=0; ALSO=""; WORKING=""; GUARD=0; OPEN=0; RECORD=""
case "${1:-}" in
    "") ;;
    --record) if [ "$#" -eq 2 ]; then RECORD="$2"; fi
        [ -n "$RECORD" ] || { echo "thread-list: --record needs a thread id" >&2; exit 2; }
        set -- --record ;;
    --no-procs) NOPROCS=1 ;;
    --project) PRINT_PROJECT=1 ;;
    --census) CENSUS=1; NOPROCS=1
        if [ "$#" -eq 3 ] && [ "$2" = --also ]; then ALSO="$3"; set -- --census; fi ;;
    --open) OPEN=1; GUARD=1
        if [ "$#" -eq 2 ]; then WORKING="$2"; fi
        [ -n "$WORKING" ] || { echo "thread-list: --open needs T3's userdata folder" >&2; exit 2; }
        set -- --open ;;
    --working|--guard) [ "$1" != --guard ] || GUARD=1
        if [ "$#" -eq 2 ]; then WORKING="$2"; fi
        [ -n "$WORKING" ] || { echo "thread-list: --working needs T3's userdata folder" >&2; exit 2; }
        set -- --working ;;
    *) echo "thread-list: usage: thread-list.sh [--no-procs|--project|--census [--also <id,...>]|--working <userdata folder>|--guard <userdata folder>|--open <userdata folder>|--record <threadId>]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "thread-list: usage: thread-list.sh [--no-procs|--project|--census [--also <id,...>]|--working <userdata folder>|--guard <userdata folder>|--open <userdata folder>|--record <threadId>]" >&2; exit 2; }
if [ -n "${T3_SEND_BIN:-}" ]; then
    BIN="$T3_SEND_BIN"; T3CMD=("$BIN")
elif [ -x "${T3_ACP_MCP_NODE:-}" ] && [ -r "${T3_ACP_MCP_ENTRYPOINT:-}" ]; then
    BIN="$T3_ACP_MCP_NODE"; T3CMD=(env ELECTRON_RUN_AS_NODE=1 "$BIN" "$T3_ACP_MCP_ENTRYPOINT")
else
    BIN="$HOME/.t3/bin/t3"; T3CMD=("$BIN")
fi
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT="${T3_SEND_PROJECT:-$(cd "$HERE/../.." && pwd -P)}"
USERDATA="${T3_USERDATA:-${T3CODE_HOME:-$HOME/.t3}/userdata}"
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
if [ "$GUARD" = 1 ] && [ -d "$WORKING" ] && [ ! -x "$WORKING" ]; then die 4 "cannot open $WORKING"; fi
if [ "$GUARD" = 1 ] && [ ! -e "$WORKING/statev2.sqlite" ] && [ ! -L "$WORKING/statev2.sqlite" ]; then
    if [ "$OPEN" = 1 ]; then echo '{"instances":{}}'; else echo '{"working":0,"unnamed":0,"instances":{}}'; fi
    exit 0
fi
[ -n "$WORKING" ] || command -v jq >/dev/null 2>&1 || die 2 "jq is required"
if [ "$NOPROCS" = 1 ] && ! command -v "$BIN" >/dev/null 2>&1; then die 3 "the T3 CLI is not installed"; fi
list_threads() { "${T3CMD[@]}" thread list --json --project "$PROJECT" "$@" 2>&1; }
census_db() {
    python3 -I - "$@" <<'PY'
import json
import os
import sqlite3
import stat
import subprocess
import sys
import urllib.parse
from datetime import datetime, timedelta, timezone

ACTIVE = ("preparing", "starting", "running")
LIVE_SESSION = ("starting", "ready", "running", "waiting")
SETTLED_FOR_WAIT = ("cancelled", "completed", "failed", "interrupted", "rolled_back", "waiting")
ITEM_ACTIVE = ("pending", "running", "waiting")
BACKGROUND_ITEMS = ("command_execution", "dynamic_tool", "subagent")
EXECUTION_ITEMS = BACKGROUND_ITEMS + ("file_change", "file_search", "web_search", "compaction")
IN_IDS = "thread_id IN (SELECT value FROM json_each(?))"
THREADS = "SELECT thread_id, title, created_at, updated_at, payload_json FROM orchestration_v2_projection_threads "
UNSETTLED = (
    "(json_extract(payload_json, '$.settledOverride') IS NOT 'settled' "
    "AND (json_extract(payload_json, '$.settledOverride') IS NOT NULL "
    "OR coalesce(json_extract(payload_json, '$.settledAt'), '') = ''))"
)
PR_WATCH = "pull-request-watch:"
RUNS = "SELECT run_id, ordinal, status, completed_at, payload_json FROM orchestration_v2_projection_runs WHERE "
PENDING_INDEX = "orchestration_v2_projection_turn_items_shell_pending_idx"
RUN_STATES = ACTIVE + SETTLED_FOR_WAIT + ("queued",)
ITEM_STATES = ITEM_ACTIVE + ("idle", "completed", "interrupted", "failed", "cancelled", "rolled_back")


def need(what, payload, *fields):
    missing = [f for f in fields if f not in payload]
    if missing:
        raise ValueError("a %s has no %s" % (what, ", ".join(missing)))


def known(what, found, names):
    strange = sorted({str(v) for v in found if v not in names})
    if strange:
        raise ValueError("unknown %s: %s" % (what, ", ".join(strange)))


def is_closed(thread):
    override = thread.get("settledOverride")
    return override == "settled" or (override is None and bool(thread.get("settledAt")))


def owning_project(con, path):
    want, asked = os.path.realpath(path), os.path.abspath(path)
    held = []
    for pid, root in con.execute(
            "SELECT project_id, workspace_root FROM projection_projects WHERE deleted_at IS NULL"):
        stored = os.path.expanduser(root)
        real = os.path.realpath(stored)
        if want == real or want.startswith(real.rstrip(os.sep) + os.sep):
            spelled = (asked + os.sep).startswith(stored.rstrip(os.sep) + os.sep)
            held.append(((len(real), len(stored) if spelled else 0), pid, os.path.normpath(stored) == real))
    if not held:
        return None
    held.sort(key=lambda h: h[0], reverse=True)
    tied = [h for h in held if h[0][0] == held[0][0][0]]
    if len(tied) > 1 and not held[0][0][1]:
        tied = [h for h in tied if h[2]]
        if not tied:
            raise ValueError("several projects registered under other names hold the path")
        return tied[0][1]
    return held[0][1]


def primary_path(path):
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR")}
    got = subprocess.run(
        ["git", "-C", path, "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, env=env).stdout.split("\n")
    if len(got) < 2 or os.path.basename(got[1]) != ".git":
        return None
    return os.path.join(os.path.dirname(got[1]), os.path.relpath(os.path.realpath(path), os.path.realpath(got[0])))


def project_id(con, path):
    found = owning_project(con, path)
    if found is None:
        other = primary_path(path)
        found = other and owning_project(con, other)
    if found is None:
        raise ValueError("no project for the path")
    return found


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
        task = {"taskId": PR_WATCH + "%s/%s#%s" % (link.get("host"), link.get("repository"), link.get("number")),
                "kind": "monitor"}
        merged = (link.get("snapshot") or {}).get("state") == "merged"
        if watch.get("checksPending") is not False or watch.get("until") == "merged" or merged:
            task["awaited"] = True
        watches.append(task)
    if any(r["status"] in ACTIVE for r in runs):
        return []
    if latest is None or (latest["status"] == "rolled_back" and not any(
            pid == thread.get("activeProviderThreadId") and p.get("rollbackKeptBackgroundWork") is True
            for pid, p, _ in providers)):
        return watches
    if latest["status"] not in SETTLED_FOR_WAIT:
        return []
    tasks, remote_keys = {}, {}
    active_provider = thread.get("activeProviderThreadId")
    for provider_id, payload, live in providers:
        if live and (active_provider is None or provider_id == active_provider):
            for t in payload.get("pendingBackgroundTasks") or []:
                if not t.get("taskId"):
                    continue
                held = tasks.setdefault(t["taskId"], dict(t))
                if (held.get("kind") == "subagent" and t.get("kind") == "subagent"
                        and held.get("childThreadId") is None and t.get("childThreadId") is not None):
                    held["childThreadId"] = t["childThreadId"]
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
        child, remote = p.get("childThreadId"), p.get("remoteChild")
        remote_key = None
        if kind == "subagent" and child is None and remote is not None:
            remote_key = "%s:%s" % (remote.get("environmentId"), remote.get("threadId"))
        held = tasks.get(task_id)
        if held is not None:
            if (kind == "subagent" and held.get("kind") == "subagent"
                    and held.get("childThreadId") is None and task_id not in remote_keys):
                if child is not None:
                    held["childThreadId"] = child
                elif remote_key is not None:
                    remote_keys[task_id] = remote_key
            continue
        if remote_key is not None:
            remote_keys[task_id] = remote_key
        if kind == "subagent":
            task = {"taskId": task_id, "kind": "subagent"}
            if child is not None:
                task["childThreadId"] = child
        elif kind == "command_execution":
            task = {"taskId": task_id, "kind": "monitor" if p.get("monitor") is True else "command"}
        else:
            task = {"taskId": task_id, "kind": "background_task"}
        tasks[task_id] = task
    for task in watches:
        tasks[task["taskId"]] = task
    out, children = [], set()
    for task in tasks.values():
        child = None
        if task.get("kind") == "subagent":
            child = task.get("childThreadId")
            if child is None:
                child = remote_keys.get(task["taskId"])
        if child is not None:
            if child in children:
                continue
            children.add(child)
        out.append({k: task[k] for k in ("taskId", "kind", "awaited", "childThreadId") if k in task})
    return out


TRIMMED ="trim(json_extract(payload_json, '$.text'), char(%s))" % ",".join(map(str, (
    9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202,
    8232, 8233, 8239, 8287, 12288, 65279)))


def instant(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


def iso(value):
    at = instant(value).astimezone(timezone.utc)
    return at.strftime("%Y-%m-%dT%H:%M:%S.") + "%03dZ" % (at.microsecond // 1000)


def collation_key(value):
    punctuation = "_-,;:!?."
    primary = [(0, punctuation.index(c)) if c in punctuation else (1, ord(c.lower())) for c in value]
    return primary, [c.isupper() for c in value]


def open_pull_requests(links):
    return sum(1 for link in links
               if link.get("source") != "stack-dismissed"
               and (link.get("snapshot") or {}).get("state") not in ("merged", "closed"))


def run_of(row):
    run_id, ordinal, status, completed, payload = row
    p = json.loads(payload)
    need("run", p, "startedAt", "userMessageId", "rootNodeId")
    return {"run_id": run_id, "ordinal": ordinal, "status": status, "held": p.get("queueHeld"),
            "started": p["startedAt"], "completed": completed, "prompt": p["userMessageId"], "root": p["rootNodeId"]}


def silent(con, tid, run):
    return run["status"] != "failed" and con.execute(
        "SELECT 1 FROM orchestration_v2_projection_messages "
        "WHERE message_id = ? AND role = 'user' AND lower(" + TRIMMED + ") = '/compact' "
        "AND coalesce(json_array_length(payload_json, '$.attachments'), 0) = 0 "
        "AND (json_extract(payload_json, '$.idleCompaction') IS NOT NULL "
        "OR (json_extract(payload_json, '$.createdBy') = 'agent' "
        "AND json_extract(payload_json, '$.creationSource') = 'server'))", (run["prompt"],)).fetchone() is not None and con.execute(
        "SELECT 1 FROM orchestration_v2_projection_turn_items WHERE thread_id = ? AND run_id = ? "
        "AND type = 'compaction' AND status = 'failed'", (tid, run["run_id"])).fetchone() is None


def presented(con, tid, run):
    if (run["status"] == "queued" and run["held"] == 1) or silent(con, tid, run):
        return False
    if run["status"] != "cancelled" or run["started"] is not None or run["completed"] is None:
        return True
    earlier = map(run_of, con.execute(
        RUNS + "thread_id = ? AND ordinal < ? AND status <> 'queued' ORDER BY ordinal DESC", (tid, run["ordinal"])))
    return not any((e["completed"] is None or instant(e["completed"]) >= instant(run["completed"]))
                   and not silent(con, tid, e) for e in earlier)


def snoozed(con, tid, thread, status, completed):
    until = instant(thread.get("snoozedUntil"))
    if until is None or until <= datetime.now(timezone.utc):
        return False
    share = thread.get("guestShare") or {}
    if any(m.get("status") == "pending" for m in share.get("messages") or []):
        return False
    at = instant(thread.get("snoozedAt"))
    row = con.execute(
        "SELECT kind, payload_json FROM orchestration_v2_projection_runtime_requests WHERE thread_id = ? "
        "AND status = 'pending' ORDER BY (kind = 'user_input'), created_at DESC, runtime_request_id DESC LIMIT 1",
        (tid,)).fetchone()
    request = None if row is None else (row[0], instant(json.loads(row[1])["createdAt"]))
    if request is None or request[0] == "user_input":
        cards = [json.loads(r[0]) for r in con.execute(
            "SELECT payload_json FROM orchestration_v2_projection_turn_items WHERE thread_id = ? AND status = 'waiting' "
            "AND (type = 'link_request' OR (type = 'secret_request' AND run_id IN (SELECT run_id "
            "FROM orchestration_v2_projection_runs WHERE thread_id = ? "
            "AND status IN ('preparing', 'starting', 'running', 'waiting'))))", (tid, tid))]
        if cards:
            authored = [instant(r[0]) for r in con.execute(
                "SELECT updated_at FROM orchestration_v2_projection_messages WHERE thread_id = ? AND role = 'user' "
                "AND json_extract(payload_json, '$.createdBy') = 'user' "
                "AND json_extract(payload_json, '$.scheduledTaskId') IS NULL "
                "AND NOT (coalesce(lower(" + TRIMMED + "), '') = '/compact' "
                "AND coalesce(json_array_length(payload_json, '$.attachments'), 0) = 0 "
                "AND json_extract(payload_json, '$.idleCompaction') IS NOT NULL)", (tid,))]
            finished = [instant(r[0]) for r in con.execute(
                RUNS.replace("SELECT ", "SELECT requested_at, ") + "thread_id = ? AND status = 'completed'", (tid,))
                if not silent(con, tid, run_of(r[1:]))]
            asking = []
            for card in cards:
                since = instant(card.get("startedAt") or card.get("updatedAt"))
                if card.get("type") == "link_request" and any(t > since for t in authored + finished):
                    continue
                if card.get("nodeId") is not None:
                    asking.append((instant(card.get("updatedAt")), since))
            if asking:
                since = max(asking)[1]
                if request is None or since >= request[1]:
                    request = ("user_input", since)
    if request is not None and (request[0] != "user_input" or at is None or request[1] > at):
        return False
    return not (status == "failed" and (at is None or (completed is not None and instant(completed) > at)))


def listing(con, project):
    event = con.execute("SELECT application_event_version FROM orchestration_events ORDER BY sequence DESC LIMIT 1").fetchone()
    known("event version", event or (None,), (2,))
    rows = [(tid, updated, json.loads(payload)) for tid, updated, payload in con.execute(
        "SELECT thread_id, updated_at, payload_json FROM orchestration_v2_projection_threads "
        "WHERE deleted_at IS NULL AND archived_at IS NULL AND project_id = ?", (project_id(con, project),))]
    for _, _, thread in rows:
        need("thread", thread, "title", "createdAt", "settledOverride", "snoozedUntil", "activeProviderThreadId", "lineage", "modelSelection")
        need("thread's lineage", thread["lineage"], "relationshipToParent")
        need("thread's model selection", thread["modelSelection"], "instanceId", "model")
    known("settle mark", {r[2]["settledOverride"] for r in rows}, (None, "active", "settled"))
    known("parent relation", {r[2]["lineage"]["relationshipToParent"] for r in rows}, (None, "fork", "subagent"))
    rows = [r for r in rows
            if r[2]["lineage"]["relationshipToParent"] != "subagent"
            and r[2]["lineage"].get("sideChat") is not True
            and r[2]["lineage"].get("workflowStep") is not True]
    known("pull request state", {(link.get("snapshot") or {}).get("state") for r in rows for link in r[2].get("pullRequests") or []},
          (None, "open", "closed", "merged"))
    rows.sort(key=lambda r: (instant(r[1]), collation_key(r[0])), reverse=True)
    ids = json.dumps([r[0] for r in rows])

    providers, items, unfinished = {}, {}, {}
    known("run status", {r[0] for r in con.execute(
        "SELECT DISTINCT status FROM orchestration_v2_projection_runs WHERE " + IN_IDS, (ids,))}, RUN_STATES)
    for tid, *row in con.execute(
            RUNS.replace("SELECT ", "SELECT thread_id, ") + IN_IDS +
            " AND status IN ('preparing', 'starting', 'running', 'waiting', 'rolled_back') ORDER BY ordinal DESC, run_id DESC", (ids,)):
        run = run_of(row)
        if not silent(con, tid, run):
            unfinished.setdefault(tid, []).append(run)
    for tid, provider_id, payload in con.execute(
            "SELECT thread_id, provider_thread_id, payload_json FROM orchestration_v2_projection_provider_threads "
            "WHERE " + IN_IDS, (ids,)):
        p = json.loads(payload)
        for task in p.get("pendingBackgroundTasks") or []:
            need("background task", task, "taskId", "kind")
            known("background task kind", (task["kind"],), ("subagent", "command", "monitor", "background_task"))
        providers.setdefault(tid, []).append((provider_id, p, True))
    pinned = con.execute("SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ?", (PENDING_INDEX,)).fetchone()
    known("turn item status", {r[0] for r in con.execute(
        "SELECT status FROM orchestration_v2_projection_turn_items " + ("INDEXED BY " + PENDING_INDEX + " " if pinned else "") +
        "WHERE " + IN_IDS + " AND type IN ('command_execution', 'dynamic_tool', 'subagent') "
        "AND status NOT IN ('completed', 'interrupted', 'failed', 'cancelled')", (ids,))}, ITEM_STATES)
    for tid, item_id, run_id, kind, status, payload in con.execute(
            "SELECT thread_id, turn_item_id, run_id, type, status, payload_json FROM orchestration_v2_projection_turn_items "
            "WHERE " + IN_IDS + " AND status IN ('pending', 'running', 'waiting')", (ids,)):
        if kind in EXECUTION_ITEMS:
            p = json.loads(payload)
            need(kind + " item", p, *{"dynamic_tool": ("toolName",), "subagent": ("origin",)}.get(kind, ()))
            items.setdefault(tid, []).append({"id": item_id, "run_id": run_id, "type": kind, "status": status, "payload": p})
    subagents = con.execute(
        "SELECT DISTINCT status, completion_delivery_state FROM orchestration_v2_projection_subagents WHERE " + IN_IDS, (ids,)).fetchall()
    known("subagent status", {r[0] for r in subagents}, ITEM_STATES)
    known("subagent delivery state", {r[1] for r in subagents}, (None, "pending", "claimed", "acknowledged", "delivered", "disposed"))
    for tid, item_id, run_id, payload in con.execute(
            "SELECT i.thread_id, i.turn_item_id, i.run_id, i.payload_json "
            "FROM orchestration_v2_projection_subagents task "
            "JOIN orchestration_v2_projection_runs r ON r.run_id = task.run_id "
            "JOIN orchestration_v2_projection_turn_items i "
            "ON i.node_id = task.subagent_id AND i.thread_id = task.thread_id AND i.type = 'subagent' "
            "WHERE task.thread_id IN (SELECT value FROM json_each(?)) AND task.origin = 'app_owned' "
            "AND task.status IN ('completed', 'interrupted', 'failed', 'cancelled') AND r.status <> 'rolled_back' "
            "AND task.completion_delivery_state IN ('claimed', 'pending') "
            "AND i.status IN ('completed', 'interrupted', 'failed', 'cancelled') "
            "AND json_extract(r.payload_json, '$.delegatedCompletion.disposition') = 'open' "
            "AND json_extract(r.payload_json, '$.delegatedCompletion.delivery.messageId') IS NOT NULL", (ids,)):
        items.setdefault(tid, []).append(
            {"id": item_id, "run_id": run_id, "type": "subagent", "status": "waiting", "payload": json.loads(payload)})

    out = []
    for tid, updated, thread in rows:
        latest = next((r for r in map(run_of, con.execute(RUNS + "thread_id = ? ORDER BY ordinal DESC, run_id DESC", (tid,)))
                       if presented(con, tid, r)), None)
        last = con.execute(
            RUNS + "thread_id = ? AND status <> 'queued' "
            "AND NOT (status = 'cancelled' AND json_extract(payload_json, '$.startedAt') IS NULL) "
            "ORDER BY completed_at IS NULL DESC, completed_at DESC, ordinal DESC, run_id DESC LIMIT 1", (tid,)).fetchone()
        last = last and run_of(last)
        if last is not None and last["status"] == "failed":
            error = con.execute(
                "SELECT payload_json FROM orchestration_v2_projection_turn_items WHERE thread_id = ? AND run_id = ? "
                "AND type = 'error' AND status = 'failed' AND node_id IS ? "
                "ORDER BY updated_at DESC, ordinal DESC, turn_item_id DESC LIMIT 1",
                (tid, last["run_id"], last["root"])).fetchone()
            failure = (json.loads(error[0]).get("failure") or {}) if error else {}
            if failure.get("class") == "usage_limit":
                session = con.execute(
                    "SELECT json_extract(s.payload_json, '$.lastError') "
                    "FROM orchestration_v2_projection_provider_session_bindings b "
                    "JOIN orchestration_v2_projection_provider_sessions s ON s.provider_session_id = b.provider_session_id "
                    "JOIN orchestration_v2_projection_threads t ON t.thread_id = b.thread_id "
                    "WHERE b.thread_id = ? AND s.provider_instance_id = t.provider_instance_id "
                    "ORDER BY s.updated_at DESC, s.provider_session_id DESC LIMIT 1", (tid,)).fetchone()
                if session is None or session[0] is None or session[0] == failure.get("message"):
                    latest = dict(last, status="failed")
        mine = unfinished.get(tid, [])
        activity = next((r for r in mine if r["status"] != "rolled_back"), None)
        active = next((r for r in mine if r["status"] in ACTIVE), None)
        tasks = background_tasks(thread, latest, mine, providers.get(tid, []), items.get(tid, []))
        status = latest["status"] if latest else "idle"
        if activity:
            status = activity["status"]
        elif status != "failed" and any(t.get("awaited") is True or t.get("kind") in ("subagent", "background_task") for t in tasks):
            status = "waiting"
        links = thread.get("pullRequests")
        if links is None:
            links = [{}] if thread.get("linkedPullRequest") else []
        out.append({
            "threadId": tid, "title": thread["title"], "status": status,
            "settled": thread["settledOverride"] == "settled",
            "blockedOnThreadWait": blocked_on_wait(active, items.get(tid, [])),
            "providerInstanceId": thread["modelSelection"]["instanceId"], "model": thread["modelSelection"]["model"],
            "createdAt": iso(thread["createdAt"]), "updatedAt": iso(updated),
            "openPullRequestCount": open_pull_requests(links),
            "pendingBackgroundTasks": tasks,
            "latestRunId": latest["run_id"] if latest else None,
            "snoozed": snoozed(con, tid, thread, latest["status"] if latest else "idle",
                               latest["completed"] if latest else None),
        })
    return out


def used_instances(tid, thread, runs, providers, items):
    selection = thread.get("modelSelection") or {}
    used = {(name, tid) for name in (thread.get("providerInstanceId"), selection.get("instanceId") or selection.get("provider")) if name}
    by_id = {pid: (payload, live) for pid, payload, live in providers}
    unnamed = False
    active_rec = by_id.get(thread.get("activeProviderThreadId"))
    native = [active_rec[0]] if active_rec is not None and active_rec[1] else []
    native += [payload for payload, live in by_id.values() if live and payload.get("pendingBackgroundTasks")]
    for r in runs:
        if r["status"] not in ACTIVE + ("waiting", "queued") or (r["status"] == "queued" and r["held"]):
            continue
        names = {n for n in (r["instance"], r["chosen"]) if n}
        unnamed = unnamed or not names
        used |= {(n, tid) for n in names}
        rec = by_id.get(r["provider_thread"])
        native.append(rec[0] if rec is not None else None)
    for p in native:
        if p is not None:
            unnamed = unnamed or not p.get("providerInstanceId")
            used.add((p.get("providerInstanceId"), tid))
    for it in items:
        p = it["payload"]
        if it["type"] == "subagent" and not p.get("remoteChild"):
            used.add((p.get("providerInstanceId"), p.get("childThreadId") or tid))
    used = sorted(u for u in used if u[0])
    return used, unnamed or not used


def project_threads(con, project, also):
    return con.execute(
        THREADS + "WHERE deleted_at IS NULL AND archived_at IS NULL "
        "AND ((project_id = ? AND " + UNSETTLED + ") OR " + IN_IDS + ") "
        "ORDER BY updated_at DESC, thread_id", (project_id(con, project), json.dumps(also))).fetchall()


def every_thread(con):
    unfinished = ACTIVE + ("queued", "waiting")
    return con.execute(
        THREADS + "WHERE deleted_at IS NULL AND ((archived_at IS NULL AND " + UNSETTLED + ") OR thread_id IN "
        "(SELECT thread_id FROM orchestration_v2_projection_runs WHERE status IN (" + ",".join("?" * len(unfinished)) + ")))",
        unfinished).fetchall()


def census(con, rows):
    ids = json.dumps([r[0] for r in rows])

    runs, providers, items = {}, {}, {}
    for tid, run_id, ordinal, status, held, started, instance, chosen, provider_thread in con.execute(
            "SELECT thread_id, run_id, ordinal, status, json_extract(payload_json, '$.queueHeld'), "
            "json_extract(payload_json, '$.startedAt'), json_extract(payload_json, '$.providerInstanceId'), "
            "json_extract(payload_json, '$.modelSelection.instanceId'), json_extract(payload_json, '$.providerThreadId') "
            "FROM orchestration_v2_projection_runs WHERE " + IN_IDS, (ids,)):
        runs.setdefault(tid, []).append(
            {"run_id": run_id, "ordinal": ordinal, "status": status, "held": held, "started": started,
             "instance": instance, "chosen": chosen, "provider_thread": provider_thread})
    pt_cols = {row[1] for row in con.execute("PRAGMA table_info(orchestration_v2_projection_provider_threads)")}
    has_sessions = con.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'orchestration_v2_projection_provider_sessions'"
    ).fetchone() is not None
    if "provider_session_id" in pt_cols and has_sessions:
        for tid, provider_id, payload, session_status in con.execute(
                "SELECT pt.thread_id, pt.provider_thread_id, pt.payload_json, ps.status "
                "FROM orchestration_v2_projection_provider_threads pt "
                "LEFT JOIN orchestration_v2_projection_provider_sessions ps "
                "ON ps.provider_session_id = pt.provider_session_id "
                "WHERE pt.thread_id IN (SELECT value FROM json_each(?))", (ids,)):
            providers.setdefault(tid, []).append((provider_id, json.loads(payload), session_status is None or session_status in LIVE_SESSION))
    else:
        for tid, provider_id, payload in con.execute(
                "SELECT thread_id, provider_thread_id, payload_json FROM orchestration_v2_projection_provider_threads "
                "WHERE " + IN_IDS, (ids,)):
            providers.setdefault(tid, []).append((provider_id, json.loads(payload), True))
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
        used, unnamed = used_instances(tid, thread, mine, providers.get(tid, []), items.get(tid, []))
        out.append({
            "usedInstances": used, "unnamedInstance": unnamed,
            "threadId": tid, "title": title, "status": status, "openRun": activity is not None,
            "settled": is_closed(thread),
            "blockedOnThreadWait": blocked_on_wait(active, items.get(tid, [])),
            "providerInstanceId": selection.get("instanceId"), "model": selection.get("model"),
            "createdAt": created, "updatedAt": updated,
            "openPullRequestCount": open_pull_requests(thread.get("pullRequests") or []),
            "pendingBackgroundTasks": tasks,
            "latestRunId": latest["run_id"] if latest else None,
            "snoozed": later(thread.get("snoozedUntil")),
            "parentThreadId": lineage.get("parentThreadId"),
            "relationshipToParent": lineage.get("relationshipToParent"),
            "worktreePath": thread.get("worktreePath"),
            "linkedPullRequests": [{"repository": link.get("repository"), "number": link.get("number")}
                                   for link in thread.get("pullRequests") or []
                                   if link.get("source") != "stack-dismissed"],
        })
    return out


def pairs(con, mode, ids_file):
    if mode == "native":
        return con.execute(
            "SELECT DISTINCT json_extract(payload_json, '$.nativeThreadRef.nativeId') AS native, thread_id "
            "FROM orchestration_v2_projection_provider_threads WHERE native <> ''")
    with open(ids_file, encoding="utf-8") as handle:
        ids = json.dumps(handle.read().split())
    return con.execute(
        "SELECT thread_id, coalesce(json_extract(payload_json, '$.worktreePath'), '') "
        "FROM orchestration_v2_projection_threads WHERE " + IN_IDS, (ids,))


def is_working(thread):
    return thread["openRun"] or thread["status"] == "queued" or any(
        not t["taskId"].startswith(PR_WATCH) for t in thread["pendingBackgroundTasks"])


def working_sessions(threads):
    working = [t for t in threads if is_working(t)]
    sessions = {}
    for t in working:
        for name, session in t["usedInstances"]:
            sessions.setdefault(name, set()).add(session)
    return {"working": len(working), "unnamed": sum(1 for t in working if t["unnamedInstance"]),
            "instances": {name: len(who) for name, who in sorted(sessions.items())}}


def holds_owner_lock(userdata):
    lock = os.path.abspath(os.path.join(userdata, "server-owner.sqlite"))
    if not os.path.exists(lock):
        return False
    con = None
    try:
        con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(lock), uri=True, timeout=1)
        con.execute("SELECT 1 FROM sqlite_master").fetchall()
    except sqlite3.Error as e:
        return True if "locked" in str(e) else None
    finally:
        if con is not None:
            con.close()
    return False


def server_runs(userdata):
    held = holds_owner_lock(userdata)
    if held:
        return True
    try:
        with open(os.path.join(userdata, "server-runtime.json"), encoding="utf-8") as f:
            record = json.load(f)
    except FileNotFoundError:
        if held is None:
            raise OSError("server-owner.sqlite cannot be read, so it is not known whether T3 runs") from None
        return False
    pid = int(record["pid"])
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    try:
        shown = subprocess.run(["ps", "-p", str(pid), "-o", "stat=", "-o", "lstart="], capture_output=True, text=True, timeout=5,
                               env={"PATH": os.environ.get("PATH", os.defpath), "LC_ALL": "C", "TZ": "UTC"}).stdout
        state, _, since = shown.strip().partition(" ")
        if state.startswith("Z"):
            return False
        born = datetime.strptime(since.strip(), "%a %b %d %H:%M:%S %Y").replace(tzinfo=timezone.utc)
        recorded = datetime.fromisoformat(record["startedAt"].replace("Z", "+00:00"))
    except (OSError, subprocess.SubprocessError, KeyError, ValueError):
        return True
    return born <= recorded + timedelta(seconds=1)


def record(con, tid):
    row = con.execute("SELECT payload_json, project_id FROM orchestration_v2_projection_threads "
                      "WHERE thread_id = ? AND deleted_at IS NULL AND archived_at IS NULL", (tid,)).fetchone()
    if row is None:
        return []
    thread = json.loads(row[0])
    runs = con.execute(
        "SELECT status, json_extract(payload_json, '$.startedAt') "
        "FROM orchestration_v2_projection_runs WHERE thread_id = ? ORDER BY ordinal DESC", (tid,)).fetchall()
    latest = next((s for s, started in runs
                   if s != "queued" and not (s == "cancelled" and started is None)), None)
    out = {"threadId": tid, "launchedFrom": (thread.get("launchedFrom") or {}).get("threadId"),
           "turnRan": any(started is not None and s in ACTIVE + ("waiting", "completed") for s, started in runs),
           "queued": any(s == "queued" for s, _ in runs),
           "projectId": row[1],
           "createdBy": thread.get("createdBy"), "creationSource": thread.get("creationSource")}
    if "settledOverride" in thread and thread["settledOverride"] in (None, "active", "settled"):
        out["settled"] = thread["settledOverride"] == "settled"
    out["closed"] = is_closed(thread)
    lineage = thread.get("lineage")
    if isinstance(lineage, dict) and "parentThreadId" in lineage:
        out["parentThreadId"] = lineage["parentThreadId"]
        out["delegated"] = lineage.get("relationshipToParent") == "subagent" or thread.get("delegatedFrom") is not None
    if out.get("settled"):
        out["state"] = "settled"
    elif latest in ("error", "failed", "blocked"):
        out["state"] = "blocked"
    elif latest in ACTIVE:
        out["state"] = "running"
    elif latest in (None, "waiting", "completed", "interrupted", "cancelled", "rolled_back"):
        out["state"] = "waiting"
    else:
        out["state"] = "unknown"
    return [out]


def open_threads(con):
    out = {}
    for tid, title, _, _, payload in con.execute(
            THREADS + "WHERE deleted_at IS NULL AND archived_at IS NULL AND " + UNSETTLED + " ORDER BY updated_at DESC, thread_id"):
        thread = json.loads(payload)
        selection = thread.get("modelSelection") or {}
        for name in {thread.get("providerInstanceId"), selection.get("instanceId") or selection.get("provider")} - {None, ""}:
            out.setdefault(name, []).append("%s (%s)" % (title, tid))
    return {"instances": out}


def main(argv):
    everywhere = argv[1] == "--working"
    if everywhere and not server_runs(argv[2]):
        json.dump(working_sessions([]), sys.stdout)
        return
    one = argv[1] == "--record"
    unsettled = argv[1] == "--open"
    db, project = (os.path.join(argv[2], "statev2.sqlite"), None) if everywhere or one or unsettled else (argv[1], argv[2])
    also = [i for i in (argv[3] if len(argv) > 3 else "").split(",") if i]
    mode = argv[4] if len(argv) > 4 else "census"
    look = os.stat if mode in ("list", "native", "worktrees") else os.lstat
    if not stat.S_ISREG(look(db).st_mode):
        raise ValueError("the database is not a regular file")
    con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
    try:
        con.execute("PRAGMA query_only=ON")
        con.execute("BEGIN")
        if unsettled:
            json.dump(open_threads(con), sys.stdout)
            return
        elif one:
            json.dump({"threads": record(con, argv[3])}, sys.stdout)
            return
        elif everywhere:
            json.dump(working_sessions(census(con, every_thread(con))), sys.stdout)
            return
        if mode in ("native", "worktrees"):
            for row in pairs(con, mode, argv[3]):
                sys.stdout.buffer.write(("%s\t%s\n" % row).encode("utf-8"))
            return
        found = listing(con, project) if mode == "list" else census(con, project_threads(con, project, also))
        if mode == "list" and not found:
            raise ValueError("the database lists no thread")
        json.dump(found, sys.stdout)
    finally:
        con.close()


if __name__ == "__main__":
    try:
        main(sys.argv)
    except Exception as e:
        mode = sys.argv[4] if len(sys.argv) > 4 else "census"
        print("thread-list %s database: %s: %s" % (mode, type(e).__name__, e), file=sys.stderr)
        sys.exit(1)
PY
}
if [ -n "$RECORD" ]; then
    LIST="$(census_db --record "$USERDATA" "$RECORD" 2>&1)" || die 4 "$LIST"
    printf '%s\n' "$(redact_high "$LIST")"
    exit 0
fi
if [ "$OPEN" = 1 ]; then
    LIST="$(census_db --open "$WORKING" 2>&1)" || die 4 "$LIST"
    printf '%s\n' "$(redact_high "$LIST")"
    exit 0
fi
if [ -n "$WORKING" ]; then
    LIST="$(census_db --working "$WORKING" 2>&1)" || die 4 "$LIST"
    printf '%s\n' "$LIST"
    exit 0
fi
owner_lock_held() {
    python3 -I - "$USERDATA/server-owner.sqlite" 2>/dev/null <<'PY'
import sqlite3
import sys
from urllib.parse import quote

try:
    con = sqlite3.connect("file:%s?mode=ro" % quote(sys.argv[1]), uri=True, timeout=0)
    con.execute("SELECT 1 FROM sqlite_master").fetchall()
except sqlite3.Error as e:
    sys.exit(0 if "database is locked" in str(e) else 1)
sys.exit(1)
PY
}
server_alive() {
    local pid owner
    pid="$(jq -r '.pid | numbers' "$USERDATA/server-runtime.json" 2>/dev/null)" || pid=""
    owner="$(jq -r '.ownerId | strings' "$USERDATA/server-runtime.json" 2>/dev/null)" || owner=""
    case "$pid" in
        ''|*[!0-9]*|0*) ;;
        *) if [ -n "$owner" ] && kill -0 "$pid" 2>/dev/null && owner_lock_held; then return 0; fi ;;
    esac
    echo "thread-list list database: server-runtime.json names no live T3 server that owns server-owner.sqlite"
    return 1
}
FOLDER_KNOWN=1
[ -z "${T3_SEND_BIN:-}" ] || [ -n "${T3_USERDATA:-}" ] || FOLDER_KNOWN=0
if [ "$CENSUS" = 1 ]; then
    LIST="$(list_threads --unsettled --include-subagents ${ALSO:+--also "$ALSO"})"; rc=$?
    case "$rc:$LIST" in
        0:*) ;;
        *"Unrecognized flag: --unsettled"*|*"Unrecognized flag: --include-subagents"*|*"Unrecognized flag: --also"*)
            [ "$FOLDER_KNOWN" = 1 ] || die 4 "this T3 CLI has no census flags, and T3_USERDATA does not name its data folder"
            LIST="$(census_db "$USERDATA/statev2.sqlite" "$PROJECT" "$ALSO" census 2>&1)" \
                || die 4 "this T3 CLI has no census flags and the database fallback failed: $LIST" ;;
        *) die 2 "thread list failed: $LIST" ;;
    esac
elif [ "$FOLDER_KNOWN" = 0 ]; then
    LIST="$(list_threads)" || die 2 "thread list failed: $LIST"
elif ! LIST="$(server_alive && census_db "$USERDATA/statev2.sqlite" "$PROJECT" "" list 2>&1)"; then
    echo "thread-list: $(redact_high "${LIST//$'\n'/ }"); using the T3 CLI list" >&2
    LIST="$(list_threads)" || die 2 "thread list failed: $LIST"
fi
printf '%s' "$LIST" | jq -e 'type == "array"' >/dev/null 2>&1 || die 2 "thread list did not print a JSON array"
WTFILE=/dev/null

if [ "$NOPROCS" != 1 ]; then
    SHOWDIR="$(tmpdir)" || die 2 "mktemp failed"
    trap 'rm -rf "$SHOWDIR"' EXIT
    WTFILE="$SHOWDIR/wt"
    if [ "$FOLDER_KNOWN" = 0 ]; then
        USERDATA="$SHOWDIR/unknown"
        echo "thread-list: T3_SEND_BIN is given without T3_USERDATA, so its data folder is not known and no process is listed" >&2
    fi
    BOOT="$(cat "$PROC/sys/kernel/random/boot_id" 2>/dev/null || true)"
    same_process() {
        local line rest st
        line="$(cat "$PROC/$1/stat" 2>/dev/null)" || return 1
        rest="${line##*) }"
        read -r _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ st _ <<< "$rest"
        [ -n "$BOOT" ] && [ "$2" = "$BOOT:${st:-}" ]
    }
    runtime_server_pid() {
        local pid since line rest state st btime hz
        read -r pid since <<< "$(jq -r 'select(.pid | type == "number" and . > 0 and . == floor) | "\(.pid) \(.startedAt | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601)"' "$USERDATA/server-runtime.json" 2>/dev/null)"
        [[ "$pid" =~ ^[1-9][0-9]*$ && "$since" =~ ^[0-9]+$ ]] || return 1
        line="$(cat "$PROC/$pid/stat" 2>/dev/null)" || return 1
        rest="${line##*) }"
        read -r state _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ st _ <<< "$rest"
        btime="$(sed -n 's/^btime //p' "$PROC/stat" 2>/dev/null)"
        hz="$(getconf CLK_TCK 2>/dev/null)"
        [[ -n "$state" && "$state" != Z && "$state" != X && "$st" =~ ^[0-9]+$ &&
            "$btime" =~ ^[0-9]+$ && "$hz" =~ ^[1-9][0-9]*$ ]] || return 1
        [ $((btime + st / hz)) -le "$since" ] || return 1
        printf '%s\n' "$pid"
    }
    ROOTS=""
    TAGS=" "
    SERVERS=" "
    registry_gap="has no provider registry record"
    [ -n "$BOOT" ] || registry_gap="has no verifiable provider registry record"
    for f in "$USERDATA"/provider-processes/*.json; do
        [ -f "$f" ] || continue
        owner="$(jq -r '"\(.owner.pid // "") \(.owner.startTime // "")"' "$f" 2>/dev/null)" || owner=""
        case "${owner%% *}" in ""|*[!0-9]*) registry_gap="has no verifiable provider registry record"; continue ;; esac
        [ -n "${owner#* }" ] || registry_gap="has no verifiable provider registry record"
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
    registered_servers="$SERVERS"
    live_pid="$(runtime_server_pid)" || live_pid=""
    if [ -n "$live_pid" ] && server_alive >/dev/null; then SERVERS="$SERVERS$live_pid "; fi
    if [ -n "$live_pid" ] && [ -r "$PROC/$live_pid/stat" ]; then
        case "$registered_servers" in
            *" $live_pid "*) ;;
            *) echo "thread-list: a T3 server (pid $live_pid) $registry_gap; its provider process list may be incomplete" >&2 ;;
        esac
    fi
    PAIRS=""
    PARENT=()
    AGYPROCS=""
    for d in "$PROC"/[0-9]*; do
        [ -r "$d/stat" ] || continue
        line=""
        { IFS= read -r -d '' line < "$d/stat"; } 2>/dev/null
        [ -n "$line" ] || continue
        rest="${line##*) }"
        read -r _ ppid _ <<< "$rest"
        PAIRS="$PAIRS ${d##*/}:${ppid:-}"
        PARENT[${d##*/}]="${ppid:-}"
        case "$line" in *"(agy) "*) AGYPROCS="$AGYPROCS ${d##*/}" ;; esac
    done
    ppid_of() { printf '%s' "${PARENT[$1]:-}"; }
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
        FOUND=""
        while [ -n "$cur" ] && [ "$n" -lt 64 ]; do
            case "$TAGS" in *" $cur="*) rest="${TAGS#* "$cur"=}"; FOUND="${rest%% *}"; return ;; esac
            cur="${PARENT[$cur]:-}"; n=$((n+1))
        done
    }

    flag_value() {
        local a p="" one two
        unset one two
        while IFS= read -r -d '' a || [ -n "$a" ]; do
            if [ -n "$p" ]; then
                case "$a" in
                    -*) p="" ;;
                    *) if [ "$p" = "$2" ]; then : "${one=$a}"; else : "${two=$a}"; fi; p=""; continue ;;
                esac
            fi
            case "$a" in
                "$2"|"${3:-$2}") p="$a" ;;
                "$2="*) : "${one=${a#*=}}" ;;
                "${3:-$2}="*) : "${two=${a#*=}}" ;;
            esac
        done 2>/dev/null < "$PROC/$1/cmdline"
        FLAG="${one-${two-}}"
    }

    agy_thread() {
        local log one
        [ -s "$SHOWDIR/agy-ids" ] || return 0
        flag_value "$1" --log-file
        log="$FLAG"
        case "$log" in /*) [ -f "$log" ] || return 0 ;; *) return 0 ;; esac
        one="$(grep -a -o -F -f "$SHOWDIR/agy-ids" "$log" 2>/dev/null | awk -F '\t' '
            NR == FNR { t[$1] = t[$1] "\n" $2; next }
            !($0 in seen) { seen[$0] = 1; k = split(t[$0], a, "\n")
                for (i = 2; i <= k; i++) if (!(a[i] in got)) { got[a[i]] = 1; c++; one = a[i] }
                if (c > 1) exit }
            END { if (c == 1) print one }' "$SHOWDIR/native" -)"
        [ -n "$one" ] && grep -q -x -F -e "$one" "$SHOWDIR/listed" && printf '%s' "$one"
    }

    log_thread() {
        local sid="$1" f line enc tid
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

    SESSION_OF=()
    session_thread() {
        local cur="$1" n=0 sid tid walked=""
        FOUND=""
        while [ -n "$cur" ] && [ "$cur" != 0 ]; do
            [ "$n" -lt 64 ] || return 0
            if [ -n "${SESSION_OF[$cur]+set}" ]; then FOUND="${SESSION_OF[$cur]}"; break; fi
            walked="$walked $cur"
            case "$AGY" in *" $cur "*) FOUND="$(agy_thread "$cur")"; break ;; esac
            sid=""
            flag_value "$cur" --session-id --resume
            sid="$FLAG"
            case "$sid" in -*|*[!0-9A-Za-z-]*) sid="" ;; esac
            if [ -n "$sid" ]; then
                tid="$(awk -F '\t' -v s="$sid" '$1 == s { print $2 }' "$SHOWDIR/native")"
                if [ -n "$tid" ]; then
                    case "$tid" in *$'\n'*) break ;; esac
                    grep -q -x -F -e "$tid" "$SHOWDIR/listed" && FOUND="$tid"
                    break
                fi
                FOUND="$(log_thread "$sid")"
                [ -z "$FOUND" ] || break
                [[ "$sid" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] && break
            fi
            cur="${PARENT[$cur]:-}"; n=$((n+1))
        done
        for cur in $walked; do SESSION_OF[cur]="$FOUND"; done
    }

    process_pairs() {
        local db="$USERDATA/statev2.sqlite" out="$SHOWDIR/$1" query ids
        [ -f "$db" ] || return 1
        census_db "$db" "" "$2" "$1" > "$out" && return 0
        command -v sqlite3 >/dev/null 2>&1 || return 1
        if [ "$1" = native ]; then
            query="SELECT DISTINCT json_extract(payload_json, '$.nativeThreadRef.nativeId') AS native, thread_id FROM orchestration_v2_projection_provider_threads WHERE native <> ''"
        else
            ids="$(sed "s/'/''/g; s/^/'/; s/\$/'/" "$2" | paste -sd, -)"
            query="SELECT thread_id, coalesce(json_extract(payload_json, '$.worktreePath'), '') FROM orchestration_v2_projection_threads WHERE thread_id IN ($ids)"
        fi
        sqlite3 -readonly -init /dev/null -cmd ".timeout 2000" -separator $'\t' "$db" "$query" > "$out"
    }

    printf '%s' "$LIST" | jq -r '.[].threadId' > "$SHOWDIR/listed"
    process_pairs native "" 2>/dev/null || : > "$SHOWDIR/native"
    cut -f1 "$SHOWDIR/native" > "$SHOWDIR/agy-ids"
    WT=""
    SEEN=" "
    IDS="$(printf '%s' "$LIST" | jq -r '.[] | select(.settled != true) | .threadId')"
    if [ -n "$IDS" ]; then
        printf '%s\n' "$IDS" > "$SHOWDIR/open"
        process_pairs worktrees "$SHOWDIR/open" 2>/dev/null || : > "$SHOWDIR/worktrees"
        while IFS="$(printf '\t')" read -r id p; do
            [ -n "$id" ] || continue
            SEEN="$SEEN$id "
            [ -n "$p" ] && WT="$WT$id	$p
"
        done < "$SHOWDIR/worktrees"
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

    printf '%s' "$WT" > "$SHOWDIR/wt"
    NOWT="$(printf '%s' "$LIST" | jq -r --rawfile wt "$SHOWDIR/wt" '
        ($wt | split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: true}) | from_entries) as $with
        | .[] | select(.settled != true and ($with[.threadId] | not)) | [(.threadId | @uri), .threadId] | @tsv')"

    CWDS=""
    for pid in $OWNED; do
        cwd="$(readlink "$PROC/$pid/cwd" 2>/dev/null || true)"
        case "$cwd" in *$'\n'*) cwd="" ;; esac
        CWDS="$CWDS$pid	$cwd
"
    done
    OWNT=""
    while IFS="$(printf '\t')" read -r pid tid; do
        [ -n "$pid" ] || continue
        [ -n "$tid" ] || { tag_of "$pid"; tid="$FOUND"; }
        [ -n "$tid" ] || { session_thread "$pid"; tid="$FOUND"; }
        OWNT="$OWNT$pid	$tid
"
    done < <(printf '%s' "$CWDS" | awk '
        { i = index($0, "\t") }
        FILENAME != "-" { if (i) { p = substr($0, i + 1); n[p]++; t[p] = substr($0, 1, i - 1) }; next }
        { c = substr($0, i + 1); printf "%s\t%s\n", substr($0, 1, i - 1), (c != "" && n[c] == 1) ? t[c] : "" }' "$SHOWDIR/wt" -)
    OWNJ="$(printf '%s' "$OWNT" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t")
        | {pid: (.[0] | tonumber), thread: (if (.[1] // "") == "" then null else .[1] end)})')"
else
    OWNJ="[]"
fi

OUT="$(printf '%s' "$LIST" | jq -c --argjson owned "$OWNJ" --rawfile wt "$WTFILE" --argjson census "$CENSUS" '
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
          + (if $census == 1 then {status: ($t.status // null), parentThreadId: ($t.parentThreadId // null), relationshipToParent: ($t.relationshipToParent // null),
               pendingBackgroundTasks: ($t.pendingBackgroundTasks // []), linkedPullRequests: ($t.linkedPullRequests // [])} else {} end)
          + (if $census == 1 and $state != "settled" then {worktreePath: ($t.worktreePath // null)} else {} end)],
     owned: $owned}')" || die 2 "could not build the thread list"
OUT="$(redact_high "$OUT")"
printf '%s' "$OUT" | jq -e . >/dev/null 2>&1 || die 2 "redaction left invalid JSON"
printf '%s\n' "$OUT"
