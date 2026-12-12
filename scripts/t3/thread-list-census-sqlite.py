"""thread-list-census-sqlite.py <statev2.sqlite> <project path> [<id,...>]

Read-only stand-in for `t3 thread list --unsettled --include-subagents [--also]` on a
T3 CLI without those flags. Prints a JSON array with the fields
thread-list.sh --census reads: the project's unsettled threads, subagents included,
plus the --also threads even when settled. Deleted and archived threads are left out.
Status follows T3's OrchestratorMcpService/ProjectionStore rules, minus idle-compaction
and usage-limit run presentation; both differences count a thread as more occupied or
waiting, never as free. Any failure exits 1 with a reason on stderr. Stdlib only.
"""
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
        print("thread-list-census-sqlite: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        sys.exit(1)
