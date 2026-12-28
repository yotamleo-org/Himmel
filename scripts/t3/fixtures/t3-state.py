import json
import os
import sqlite3
import sys
import time

WHEN = "2026-12-12T00:00:00.000Z"
SCHEMA = """
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
"""
IDLE = [{"id": "done", "runs": ["completed"]}, {"id": "failed", "runs": ["failed"]}, {"id": "new"}]
CASES = {
    "idle": IDLE,
    "working": IDLE + [{"id": "run", "runs": ["completed", "running"]}],
    "two": IDLE + [{"id": "run", "runs": ["running"]}, {"id": "far", "project": "other", "runs": ["queued"]}],
    "background": IDLE + [{"id": "bg", "runs": ["completed"], "tasks": [{"taskId": "b", "kind": "command"}]}],
    "child": IDLE + [{"id": "par", "runs": ["completed"], "items": [
        {"type": "subagent", "status": "running", "childThreadId": "kid", "origin": "app_owned", "subagentId": "s"}]}],
    "settled-run": IDLE + [{"id": "set", "settled": True, "runs": ["running"]}],
    "watch": IDLE + [{"id": "pr", "runs": ["completed"], "prs": [
        {"host": "h", "repository": "r", "number": 1, "watch": {"until": "merged"}, "snapshot": {"state": "open"}}]}],
    "child-beta": IDLE + [
        {"id": "par", "runs": ["completed"], "items": [
            {"type": "subagent", "status": "running", "childThreadId": "kid", "origin": "app_owned", "subagentId": "s",
             "providerInstanceId": "claudeAgent_beta"}]},
        {"id": "kid", "on": "claudeAgent_beta", "runs": ["running"]}],
    "native-child": IDLE + [{"id": "par", "runs": ["running"], "items": [
        {"type": "subagent", "status": "running", "childThreadId": None, "origin": "provider_native", "subagentId": "s",
         "providerInstanceId": "claudeAgent_alpha"}]}],
    "remote-child": IDLE + [{"id": "par", "runs": ["completed"], "items": [
        {"type": "subagent", "status": "running", "childThreadId": None, "origin": "app_owned", "subagentId": "s",
         "providerInstanceId": "claudeAgent_beta", "remoteChild": {"environmentId": "e"}}]}],
    "switched": IDLE + [{"id": "sw", "on": "claudeAgent_beta", "uses": "claudeAgent_alpha", "runs": ["running"]}],
    "switched-background": IDLE + [{"id": "sw", "on": "claudeAgent_beta", "uses": "claudeAgent_alpha", "runs": ["completed"],
                                    "tasks": [{"taskId": "b", "kind": "command"}]}],
    "nameless": IDLE + [{"id": "run", "on": None, "runs": ["running"]}],
    "nameless-run": IDLE + [{"id": "run", "uses": None, "runs": ["running"]}],
    "nameless-background": IDLE + [{"id": "bg", "uses": None, "runs": ["completed"], "tasks": [{"taskId": "b", "kind": "command"}]}],
}


def named(instance):
    return {"providerInstanceId": instance, "modelSelection": {"instanceId": instance, "model": "m"}} if instance else {}


def make(folder, case):
    case, _, default = case.partition("@")
    default = default or "claudeAgent_alpha"
    db = os.path.join(folder, "statev2.sqlite")
    if os.path.exists(db):
        os.remove(db)
    if case == "broken":
        with open(db, "w") as f:
            f.write("this is not a database\n" * 200)
        return
    con = sqlite3.connect(db)
    con.executescript(SCHEMA)
    con.executemany("INSERT INTO projection_projects VALUES (?, ?, NULL)", [("p", "/p"), ("other", "/other")])
    for t in CASES[case]:
        tid = t["id"]
        on = t.get("on", default)
        uses = t.get("uses", on)
        payload = {"settledOverride": "settled" if t.get("settled") else None,
                   "pullRequests": t.get("prs", []), "activeProviderThreadId": None, **named(on)}
        con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL,?)",
                    (tid, t.get("project", "p"), tid, WHEN, WHEN, json.dumps(payload)))
        for n, status in enumerate(t.get("runs", [])):
            con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
                        ("r-%s-%d" % (tid, n), tid, n, status, json.dumps({"startedAt": WHEN, **named(uses)})))
        for n, item in enumerate(t.get("items", [])):
            con.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)",
                        ("i-%s-%d" % (tid, n), tid, "r-%s-0" % tid, item["type"], item["status"], json.dumps(item)))
        if t.get("tasks"):
            con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)",
                        ("pt-" + tid, tid, json.dumps({"pendingBackgroundTasks": t["tasks"], **named(uses)})))
    con.commit()
    con.close()


def hold(folder, ready):
    con = sqlite3.connect(os.path.join(folder, "server-owner.sqlite"), isolation_level=None)
    con.execute("BEGIN EXCLUSIVE")
    with open(ready, "w") as f:
        f.write("ready\n")
    time.sleep(600)


if sys.argv[1] == "make":
    make(sys.argv[2], sys.argv[3])
else:
    hold(sys.argv[2], sys.argv[3])
