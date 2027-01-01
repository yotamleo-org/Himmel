#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
command -v python3 >/dev/null 2>&1 || { echo "lost-runs: python3 is required" >&2; exit 2; }
exec python3 -I - "$HERE" "$@" <<'PY'
import argparse
import fcntl
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote

HELP = """\
Lists the open T3 threads of this project that stand still because a run or a session died,
or because a child thread waits for an approval.
Without --wake it sends nothing and changes nothing in T3.
With --wake and --chief-thread, a finding that no other message reaches is also told to that thread, once.
--report writes the threads that stand still, or why they cannot be read, as JSON for the Status page.

One tab row per finding, then a line of counts:
  <kind> <verdict> <threadId> <parentThreadId|-> <ids> <since>
kind:
  lost-run    a background run that an earlier look saw is gone, and no newer turn has started
  cut-off     the last turn failed because its session was closed or its process was killed
  past-limit  a run still stands in the list of a live session after the limit; never a Monitor
  failed      the last turn failed for another reason; never woken
  approval    a child thread has waited for an approval for five minutes or longer. <ids> is the request, and the
              message goes to the parent, once per request
  person      (only for a thread with a chief) a run that only a person can end, such as a sign-in, still waiting or
              lost with its session. The message goes to the thread in the fourth column, its chief: the open parent
              thread that delegated it, or --chief-thread for a thread without such a parent: a fork, or one whose parent
              is closed. The waiting thread gets nothing, and the same wait is told once
verdict:
  wake        a message is due
  wait        first seen less than 90 seconds ago, T3 may still act; for an approval, the parent's own finding is
  next-time   over 10 recipients in this run, or another message to the same recipient goes first or waits
  after --wake: woken, could-not-wake, unknown-if-woken (never sent again)
  already-woken: this script told the thread, or for an approval the parent, about it before
  told-queued: the parent of an approval was told, but the message waits until the parent's running turn ends. If that
             turn waits for the child, both stand still
  chief-waits: the chief of a person row waits for a person itself, so it is told at a later run
  not woken: snoozed, open-question, lost-question, waits-for-person, queued-message, t3-has-it, stopped,
             waits-for-pr, open-child, parent-told, usage-limit, other-failure, no-lead, session-unclear, changed
  only for approval, the parent is not told: parent-settled, parent-archived (or deleted), parent-snoozed,
             parent-stopped (its last turn was stopped), parent-asks (it has an open or lost question or
             approval itself, or is a thread that waits-for-person)
  waits-for-person: a run of the last turn waits for a person, or did at an earlier look. That stops every kind of
             wake until a newer turn starts, whoever starts it, or the thread is settled
  no-lead: nobody declared the run, and the thread has no open parent and no row in a manifest of --bucket
  t3-has-it: T3 wakes the thread itself. It does so only when a declared run is among the lost ones
  session-unclear: the run left the list while its session was still live, so it most likely ended by itself;
             or it is still listed although its session ended
A lost run that T3 did not note and no longer lists is found by comparing two looks, and a wake comes 90 seconds after the first sight at the earliest.
So a wake by hand takes two or three runs. For an approval one run is enough, unless the parent's own loss or
cut-off is still within its 90 seconds: the approval message waits for it and names both. Prints and sends ids and times only,
and in the message about an approval also its kind.
"""
EXITS = """\
Exit: 0 done; 1 a message could not be sent, or its fate is not known; 2 usage, or python3 is missing;
3 T3's state or this script's record cannot be read, T3 stores a thread, a turn or a run in a form this script does
not know, or another look is running: nobody was woken after that.
Record: ${XDG_STATE_HOME:-~/.local/state}/himmel/t3-lost-runs/seen.json and ledger.jsonl.
Environment: T3_SEND_DB, T3CODE_HOME and T3_SEND_PROJECT, as for t3-send.sh.
"""
HOLD_SECONDS = 90
APPROVAL_SECONDS = 300
MAX_WAKES = 10
UNHEARD = ("no-lead", "told-queued", "could-not-wake", "unknown-if-woken",
           "parent-archived", "parent-settled", "parent-snoozed", "parent-stopped", "parent-asks", "lost-question")
SHOWN = (*UNHEARD, "wake", "wait", "next-time", "woken", "already-woken", "chief-waits")
MAX_TRIES = 3
RECORD_MAX, RECORD_KEPT = 4000, 2000
SEND_SECONDS = 180
ACTIVE = ("preparing", "starting", "running", "waiting")
LIVE_SESSION = ("starting", "ready", "running", "waiting")
DEAD_SESSION = ("stopped", "error")
STOP_REQUEST = "run_interrupt_request"
ASKS = ("secret_request", "link_request", "handoff_request", "feedback_request", "user_input_request", "approval_request")
NOT_ASKED_OF_A_PERSON = ("dynamic_tool_call", "auth_refresh")
NO_APPROVAL = ("user_input", *NOT_ASKED_OF_A_PERSON)
APPROVALS = ("command", "file-read", "file-change", "mcp-elicitation", "permission")
ALSO = {"lost-run": " Also, your own background run {} has ended or was lost. Look at what it left.",
        "cut-off": " Also, your turn {} was cut off. Check what you had begun."}
CLOSED_STREAM = "The provider event stream closed unexpectedly"
NEEDED = ("activeProviderThreadId", "lineage", "snoozedUntil", "pullRequests")
TASK = {"taskId", "kind", "runId", "awaited", "needsUserAction", "needsUserActionAt", "command", "description", "itemId", "nativeItemId",
        "sourceThreadId", "parentTaskId", "providerInstanceId", "childThreadId"}
LOSS = {"kind", "label", "id", "awaited", "runId"}
LINK = {"host", "repository", "number", "url", "source", "linkedAt", "snapshot", "stack", "watch", "endedWatch"}
FIELD = re.compile(r"[A-Za-z0-9:%_.+-]{1,512}")
THREAD = re.compile(r"[A-Za-z0-9:%_.][A-Za-z0-9:%_.-]{0,511}")

P = "orchestration_v2_projection_"
ITEMS = f"{P}turn_items INDEXED BY {P}turn_items_thread_type_idx"
OVERRIDE, SETTLED_AT = (f"CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.{name}') END"
                        for name in ("settledOverride", "settledAt"))
SQL = {
    "open": f"SELECT thread_id FROM {P}threads INDEXED BY {P}threads_project_settled_idx WHERE project_id = ? "
            f"AND deleted_at IS NULL AND archived_at IS NULL AND {OVERRIDE} IS NOT 'settled' "
            f"AND ({OVERRIDE} IS NOT NULL OR {SETTLED_AT} IS NULL)",
    "thread": f"SELECT payload_json FROM {P}threads WHERE thread_id = ? AND deleted_at IS NULL AND archived_at IS NULL",
    "runs": "SELECT run_id, ordinal, status, requested_at, completed_at, payload_json "
            f"FROM {P}runs INDEXED BY {P}runs_thread_ordinal_idx WHERE thread_id = ?",
    "lists": "SELECT provider_thread_id, provider_session_id, json_extract(payload_json, '$.pendingBackgroundTasks'), driver "
             f"FROM {P}provider_threads INDEXED BY {P}provider_threads_thread_idx WHERE thread_id = ?",
    "session": f"SELECT status FROM {P}provider_sessions WHERE provider_session_id = ?",
    "questions": f"SELECT status, kind, created_at FROM {P}runtime_requests INDEXED BY {P}runtime_requests_thread_status_idx "
                 "WHERE thread_id = ? AND status IN ('pending', 'expired', 'cancelled')",
    "requests": f"SELECT runtime_request_id, kind, created_at FROM {P}runtime_requests INDEXED BY {P}runtime_requests_thread_status_idx "
                "WHERE thread_id = ? AND status = 'pending'",
    "task": f"SELECT subagent_id FROM {P}subagents INDEXED BY {P}subagents_child_thread_idx WHERE child_thread_id = ? AND thread_id = ? "
            "AND origin = 'app_owned' AND status IN ('pending', 'running', 'waiting') LIMIT 1",
    "items": "SELECT type, status, run_id, COALESCE(json_extract(payload_json, '$.secretStatus'), "
             "json_extract(payload_json, '$.linkStatus'), json_extract(payload_json, '$.handoffStatus')) "
             f"FROM {ITEMS} WHERE thread_id = ? AND type IN ({', '.join(repr(name) for name in (STOP_REQUEST, *ASKS))})",
    "error": "SELECT json_extract(payload_json, '$.failure.class'), json_extract(payload_json, '$.failure.code'), "
             "json_extract(payload_json, '$.failure.message') "
             f"FROM {ITEMS} WHERE thread_id = ? AND type = 'error' AND run_id = ? ORDER BY ordinal DESC LIMIT 1",
    "usage limit": "SELECT 1 "
                   f"FROM {ITEMS} WHERE thread_id = ? AND type = 'error' AND run_id = ? AND status = 'failed' "
                   "AND CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.failure.class') = 'usage_limit' "
                   "ELSE 0 END LIMIT 1",
    "children": f"SELECT 1 FROM {P}subagents INDEXED BY {P}subagents_thread_idx WHERE thread_id = ? AND origin = 'app_owned' "
                "AND (status IN ('pending', 'running', 'waiting') OR completion_delivery_state IN ('pending', 'claimed')) LIMIT 1",
    "told": f"SELECT 1 FROM {P}subagents INDEXED BY {P}subagents_child_thread_idx WHERE child_thread_id = ? "
            "AND status IN ('failed', 'cancelled', 'interrupted') AND COALESCE(completed_at, updated_at) >= ? LIMIT 1",
    "own wake": "SELECT status FROM orchestration_v2_effect_outbox WHERE effect_id = ?",
}


class Unreadable(Exception):
    pass


BROKEN = (Unreadable, sqlite3.Error, OSError, ValueError, KeyError, TypeError, AttributeError)


def stamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def seconds_of(text):
    moment = datetime.fromisoformat(re.sub(r"Z$", "+00:00", text))
    if moment.tzinfo is None:
        raise Unreadable("T3 stores a time without its zone")
    return moment.timestamp()


def shaped(thing, needed, known=None):
    if set(needed) - set(thing) or (known is not None and set(thing) - known):
        raise Unreadable("T3 stores a thread, a turn or a run in a form this script does not know")
    return thing


def is_closed(body):
    shaped(body, ("settledOverride", "settledAt"))
    override = body.get("settledOverride")
    return override == "settled" or (override is None and bool(body.get("settledAt")))


def is_snoozed(body):
    return bool(body.get("snoozedUntil")) and seconds_of(body["snoozedUntil"]) > time.time()


def parent_of(body):
    lineage = body.get("lineage") or {}
    return lineage.get("parentThreadId") if lineage.get("relationshipToParent") == "subagent" else None


class T3:
    def __init__(self, path, project):
        self.path, self.project = path, project
        if not os.path.isfile(path):
            raise Unreadable("no T3 database at the configured place")
        self.db = sqlite3.connect("file:" + quote(os.path.abspath(path)) + "?mode=ro", uri=True, timeout=5.0, isolation_level=None)
        self.db.execute("PRAGMA query_only = ON")
        for name, sql in SQL.items():
            for row in self.db.execute("EXPLAIN QUERY PLAN " + sql, ("x",) * sql.count("?")):
                if not row[3].startswith(("SEARCH ", "USE TEMP B-TREE")):
                    raise Unreadable(f"the query [{name}] would read a whole table")

    def __enter__(self):
        self.db.execute("BEGIN")
        return self

    def __exit__(self, *_):
        self.db.execute("ROLLBACK")

    def rows(self, name, *values):
        return self.db.execute(SQL[name], values).fetchall()

    def project_id(self):
        want, best = os.path.realpath(self.project), None
        for project_id, root in self.db.execute("SELECT project_id, workspace_root FROM projection_projects WHERE deleted_at IS NULL"):
            real = os.path.realpath(os.path.expanduser(root))
            if (want == real or want.startswith(real.rstrip(os.sep) + os.sep)) and (best is None or len(real) > best[0]):
                best = (len(real), project_id)
        if best is None:
            raise Unreadable("T3 knows no project for this checkout")
        return best[1]

    def open_threads(self, project_id):
        return [row[0] for row in self.rows("open", project_id)]

    def body(self, thread_id):
        row = self.rows("thread", thread_id)
        return json.loads(row[0][0]) if row else None

    def session(self, session_id):
        row = self.rows("session", session_id) if session_id else []
        return row[0][0] if row else None

    def thread(self, thread_id):
        body = self.body(thread_id)
        if body is None or is_closed(body):
            return None
        shaped(shaped(body, NEEDED)["lineage"], ("parentThreadId", "relationshipToParent"))
        for link in body["pullRequests"]:
            shaped(link, (), LINK)
        runs = []
        for rid, ordinal, status, asked, ended, payload in self.db.execute(SQL["runs"], (thread_id,)):
            turn = shaped(json.loads(payload), ("startedAt",))
            note = turn.pop("restartCancelledBackgroundWork", None) or []
            for work in note:
                shaped(work, (), LOSS)
            # Absence is normal, but a list of the same loss records under another key is ambiguous.
            for value in turn.values():
                if isinstance(value, list) and value and all(
                        isinstance(item, dict) and "id" in item and item.keys() <= LOSS for item in value):
                    raise Unreadable("T3 may have renamed the background work loss note")
            runs.append({"id": rid, "ordinal": ordinal, "status": status, "asked": asked, "ended": ended,
                         "started": turn["startedAt"], "note": note})
        begun = [r for r in runs if r["status"] != "queued" and not (r["status"] == "cancelled" and r["started"] is None)]
        tasks, active_list = {}, body.get("activeProviderThreadId")
        latest = max(begun, key=lambda r: (r["ended"] or r["started"] or r["asked"], r["ordinal"]), default=None)
        for list_id, session_id, pending, driver in self.rows("lists", thread_id):
            if active_list in (None, list_id):
                if pending is None and driver == "claudeAgent" and latest and latest["status"] == "completed" and self.session(session_id):
                    shaped((), ("pendingBackgroundTasks",))
                for task in json.loads(pending or "[]"):
                    shaped(task, ("taskId", "kind"), TASK)
                    tasks.setdefault(task["taskId"], {
                        "kind": task.get("kind"), "awaited": task.get("awaited") is True, "person": task.get("needsUserAction") is True,
                        "run": task.get("runId") or "-", "session": session_id})
        return {
            "id": thread_id, "body": body, "tasks": tasks,
            "active": any(r["status"] in ACTIVE for r in runs), "queued": any(r["status"] == "queued" for r in runs), "latest": latest,
        }

    def was_cut_off(self, thread):
        latest = thread["latest"]
        if latest is None or latest["status"] != "failed":
            return False
        for kind, code, message in self.rows("error", thread["id"], latest["id"]):
            return ((kind == "unknown" and str(message).startswith(CLOSED_STREAM))
                    or (kind == "transport_error" and code == "process_killed_by_signal"))
        return False

    def usage_limited(self, thread):
        latest = thread["latest"]
        if latest is None or latest["status"] != "failed":
            return False
        return bool(self.rows("usage limit", thread["id"], latest["id"]))


def loss_note(thread):
    return (thread["latest"] or {}).get("note", [])


def remember(t3, thread, old, now):
    run = thread["latest"]["id"] if thread["latest"] else None
    same_turn = old.get("run") == run and not thread["active"]
    seen = old.get("tasks", {})
    tasks = {i: {**task, "first": seen.get(i, {}).get("first", now)} for i, task in thread["tasks"].items()}
    lost = {}
    if same_turn and old.get("idle"):
        lost = {i: task for i, task in old["lost"].items() if i not in tasks}
        lost.update({i: {**task, "gone": now, "ended": t3.session(task["session"]) not in DEAD_SESSION} for i, task in seen.items() if i not in tasks})
    cut = None
    if not thread["active"] and t3.was_cut_off(thread):
        cut = old["cut"] if same_turn and old.get("cut") else now
    person = any(task["person"] for task in tasks.values()) or (old.get("run") == run and old.get("person", False))
    held = {}
    if old.get("run") == run:
        named = {work.get("id") for work in loss_note(thread)}
        held = {i: task for i, task in old.get("held", {}).items() if i not in tasks}
        held.update({i: {**task, "gone": now} for i, task in seen.items() if task["person"] and i not in tasks
                     and (i in named or t3.session(task["session"]) in DEAD_SESSION)})
    noted = (same_turn and old.get("noted")) or now
    return {"run": run, "idle": not thread["active"], "tasks": tasks, "lost": lost, "cut": cut, "person": person,
            "held": held, "noted": noted if loss_note(thread) else None}


def findings(t3, thread, memory, limit, now):
    latest = thread["latest"]
    if thread["active"] or latest is None:
        return []
    ended = latest["ended"] or latest["asked"]
    if latest["status"] == "failed":
        return [{"kind": "cut-off" if memory["cut"] else "failed", "seen": memory["cut"] or now, "since": ended,
                 "tasks": {latest["id"]: {"awaited": True, "run": latest["id"]}}}]
    found = []
    note, lost = loss_note(thread), memory["lost"]
    if note:
        found.append({"kind": "lost-run", "seen": memory["noted"], "since": ended, "noted": True,
                      "tasks": {work.get("id") or "-": {"run": work.get("runId") or "-", "awaited": work.get("awaited") is True} for work in note}})
    else:
        sure = {i: task for i, task in lost.items() if not task["ended"] and t3.session(task["session"]) in DEAD_SESSION}
        for tasks in ({i: task for i, task in lost.items() if i not in sure}, sure):
            if tasks:
                found.append({"kind": "lost-run", "tasks": tasks, "unclear": tasks is not sure, "seen": max(task["gone"] for task in tasks.values()),
                              "since": stamp(min(task["gone"] for task in tasks.values()))})
    live = {i: task for i, task in memory["tasks"].items() if t3.session(task["session"]) in LIVE_SESSION}
    stale = {i: task for i, task in memory["tasks"].items() if i not in live}
    if stale:
        found.append({"kind": "lost-run", "tasks": stale, "unclear": True, "stale": True, "seen": now,
                      "since": stamp(min(task["first"] for task in stale.values()))})
    endless = {i: task for i, task in live.items() if task["kind"] != "monitor" and not task["person"] and now - task["first"] >= limit}
    if endless:
        found.append({"kind": "past-limit", "tasks": endless, "seen": max(task["first"] for task in endless.values()),
                      "since": stamp(min(task["first"] for task in endless.values()))})
    return found


class Leads:
    def __init__(self, bucket):
        self.named = set()
        for path in sorted(Path(bucket).glob("*.fleet.json")) if bucket else ():
            fleet = json.loads(path.read_text(encoding="utf-8"))
            gone = {row.get("thread") for row in fleet.get("t3_tombstones") or []}
            self.named |= {row.get("t3_thread") for row in fleet.get("workers") or fleet.get("legs") or []} - gone - {None, "pending"}

    def has(self, t3, thread):
        parent_id = parent_of(thread["body"])
        parent = t3.body(parent_id) if parent_id else None
        return thread["id"] in self.named or (parent is not None and not is_closed(parent))


def has_open_question(t3, thread_id):
    return (any(status == "pending" and kind not in NOT_ASKED_OF_A_PERSON
                for status, kind, _ in t3.rows("questions", thread_id))
            or any(kind != STOP_REQUEST and (status in ("pending", "running", "waiting") or answer == "pending")
                   for kind, status, _, answer in t3.rows("items", thread_id)))


def asks_a_person(t3, thread):
    if has_open_question(t3, thread["id"]):
        return "open-question"
    latest, verdict = thread["latest"], None
    if latest is None:
        return None
    for _, kind, created in t3.rows("questions", thread["id"]):
        if kind not in NOT_ASKED_OF_A_PERSON and created >= (latest["started"] or latest["asked"]):
            verdict = "lost-question"
    for kind, status, run, answer in t3.rows("items", thread["id"]):
        if kind != STOP_REQUEST and run == latest["id"] and (status in ("cancelled", "interrupted", "failed") or answer == "cancelled"):
            verdict = "lost-question"
    return verdict


def was_stopped(t3, thread):
    latest = thread["latest"]
    return latest is not None and (latest["status"] not in ("completed", "failed", *ACTIVE) or any(
        row[0] == STOP_REQUEST and row[2] == latest["id"] for row in t3.rows("items", thread["id"])))


def person_finding(thread, memory):
    if thread["active"] or thread["latest"] is None:
        return None
    waits = {**memory["held"], **{i: task for i, task in memory["tasks"].items() if task["person"]}}
    if not waits:
        return None
    return {"tasks": waits, "seen": max(task.get("gone") or task["first"] for task in waits.values()),
            "since": stamp(min(task["first"] for task in waits.values()))}


def chief_of(t3, thread, options):
    parent = parent_of(thread["body"])
    if parent and parent != thread["id"] and t3.thread(parent) is not None:
        return parent
    return options.chief if options.chief != thread["id"] else None


def cannot_hear(t3, chief, kept):
    target = t3.thread(chief)
    if target is None:
        return "no-lead"
    saw = kept.get("person") and target["latest"] and kept.get("run") == target["latest"]["id"]
    if saw or any(task["person"] for task in target["tasks"].values()) or (target["latest"] and asks_a_person(t3, target)):
        return "chief-waits"
    return None


def why_not(t3, thread, finding, person, leads, telling=False):
    body, latest, tasks = thread["body"], thread["latest"], finding["tasks"].values()
    if is_snoozed(body):
        return "snoozed"
    asked = asks_a_person(t3, thread)
    if asked:
        return asked
    if person:
        return "waits-for-person"
    if thread["queued"]:
        return "queued-message"
    own_wake = t3.rows("own wake", "effect:restart-continuation:" + latest["id"])
    if any(work.get("awaited") for work in loss_note(thread)) or (own_wake and own_wake[0][0] in ("pending", "running")):
        return "t3-has-it"
    if was_stopped(t3, thread):
        return "stopped"
    if any(link.get("watch") and link.get("source") != "stack-dismissed" for link in body.get("pullRequests") or []):
        return "waits-for-pr"
    # A parent that is being told about an approval is not held back by open children: the waiting child is one.
    if not telling and t3.rows("children", thread["id"]):
        return "open-child"
    if t3.rows("told", thread["id"], latest["asked"]):
        return "parent-told"
    if latest["status"] == "failed" and t3.usage_limited(thread):
        return "usage-limit"
    if finding["kind"] == "failed":
        return "other-failure"
    if finding.get("unclear"):
        return "session-unclear"
    if not any(task["awaited"] for task in tasks) and not leads.has(t3, thread):
        return "no-lead"
    return None


class Ledger:
    def __init__(self, path):
        self.path, self.last, self.failed = path, {}, {}
        lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
        rows = [json.loads(line) for line in lines]
        for row in rows:
            self.note(row["state"], row["keys"])
        if len(lines) > RECORD_MAX:
            unsure = [line for line, row in zip(lines[:-RECORD_KEPT], rows) if any(self.last[key] == "claimed" for key in row["keys"])]
            draft = path.with_suffix(".new")
            with open(draft, "w", encoding="utf-8") as out:
                out.write("\n".join(unsure + lines[-RECORD_KEPT:]) + "\n")
                out.flush()
                os.fsync(out.fileno())
            os.replace(draft, path)

    def note(self, state, keys):
        for key in keys:
            self.last[key] = state
            self.failed[key] = self.failed.get(key, 0) + (state == "not-sent")

    def write(self, state, keys):
        with open(self.path, "a", encoding="utf-8") as out:
            out.write(json.dumps({"at": stamp(time.time()), "state": state, "keys": keys}) + "\n")
            out.flush()
            os.fsync(out.fileno())
        self.note(state, keys)

    def verdict(self, key):
        state = self.last.get(key)
        if state == "not-sent":
            return "could-not-wake" if self.failed[key] >= MAX_TRIES else None
        return {"claimed": "unknown-if-woken", "sent": "already-woken"}.get(state)


def judge(t3, thread, memory, options, now, telling=False):
    rows = []
    for finding in findings(t3, thread, memory, options.limit_minutes * 60, now):
        keys = {f"{finding['kind']}|{thread['id']}|{task['run']}|{i}": i for i, task in finding["tasks"].items()}
        told = {key: options.ledger.verdict(key) for key in keys}
        due = sorted(key for key in keys if told[key] is None)
        verdict = why_not(t3, thread, {**finding, "tasks": {keys[key]: finding["tasks"][keys[key]] for key in due or keys}},
                          memory["person"], options.leads, telling)
        if verdict in (None, "open-child") and not due:
            verdict = min(told.values(), key=("unknown-if-woken", "could-not-wake", "already-woken").index)
        if verdict is None:
            verdict = "wait" if now - finding["seen"] < HOLD_SECONDS else "wake"
        shown = due if verdict in ("wait", "wake") else sorted(keys)
        shown_tasks = [finding["tasks"][keys[key]] for key in shown]
        if shown_tasks and all("gone" in task for task in shown_tasks):
            since = stamp(min(task["gone"] for task in shown_tasks))
        elif shown_tasks and all("first" in task for task in shown_tasks):
            since = stamp(min(task["first"] for task in shown_tasks))
        else:
            since = finding["since"]
        rows.append({"kind": finding["kind"], "verdict": verdict, "thread": thread["id"], "to": thread["id"], "since": since, "keys": due,
                     "noted": finding.get("noted", False), "stale": finding.get("stale", False),
                     "parent": (thread["body"].get("lineage") or {}).get("parentThreadId") or "-",
                     "ids": [named(keys[key]) for key in shown], "names": shown})
    wait = person_finding(thread, memory)
    chief = chief_of(t3, thread, options) if wait else None
    if chief:
        keys = {f"person|{thread['id']}|{i}": i for i in wait["tasks"]}
        told = {key: options.ledger.verdict(key) for key in keys}
        due = sorted(key for key in keys if told[key] is None)
        if not due:
            verdict = min(told.values(), key=("unknown-if-woken", "could-not-wake", "already-woken").index)
        else:
            verdict = cannot_hear(t3, chief, options.kept.get(chief, {})) or ("wait" if now - wait["seen"] < HOLD_SECONDS else "wake")
        shown = due if verdict in ("wait", "wake") else sorted(keys)
        since = stamp(min(wait["tasks"][keys[key]]["first"] for key in shown))
        rows.append({"kind": "person", "verdict": verdict, "thread": thread["id"], "since": since, "keys": due,
                     "noted": False, "to": chief, "parent": chief,
                     "ids": [named(keys[key]) for key in shown], "names": shown})
    rows += open_approvals(t3, thread, options, now)
    return rows


def named(text):
    return text if FIELD.fullmatch(text) else "(unnamed)"


def why_parent_is_not_told(t3, parent_id, waited):
    body = t3.body(parent_id)
    if body is None:
        return "parent-archived"
    if is_closed(body):
        return "parent-settled"
    if is_snoozed(body):
        return "parent-snoozed"
    parent = t3.thread(parent_id)
    if parent_id in waited or any(task["person"] for task in parent["tasks"].values()) or asks_a_person(t3, parent):
        return "parent-asks"
    return "parent-stopped" if was_stopped(t3, parent) else None


def is_unread(parent):
    return parent is not None and parent["active"] and parent["queued"]


def open_approvals(t3, thread, options, now):
    rows, parent = [], parent_of(thread["body"])
    for request, kind, created in t3.rows("requests", thread["id"]) if parent else ():
        if kind not in (*APPROVALS, *NO_APPROVAL):
            raise Unreadable("T3 stores a request of a kind this script does not know")
        since = seconds_of(created)
        if kind in NO_APPROVAL or now - since < APPROVAL_SECONDS:
            continue
        key = f"approval|{thread['id']}|-|{request}"
        told = options.ledger.verdict(key)
        if told == "already-woken" and is_unread(t3.thread(parent)):
            told = "told-queued"
        rows.append({"kind": "approval", "verdict": told or why_parent_is_not_told(t3, parent, options.waited) or "wake", "thread": thread["id"],
                     "to": parent, "parent": parent, "since": stamp(since), "keys": [] if told else [key], "ids": [named(request)], "names": [key], "asks": named(kind),
                     "task": "".join(f" (task {named(row[0])})" for row in t3.rows("task", thread["id"], parent))})
    return rows


def text_for(row):
    ids = ", ".join(row["ids"])
    if row["kind"] == "approval":
        return (f"Automatic note: your child thread {row['thread']}{row['task']} has been waiting for an approval ({row['asks']}) since {row['since']}. "
                "Look at it first. If it still waits and nobody will answer, task_cancel ends it, and you can give the work out again.")
    if row["kind"] == "person":
        return (f"Automatic note: thread {row['thread']} waits for a person since {row['since']}, at background run {ids}, "
                "such as a sign-in. Its watch does not wake it. Get the person it needs, or settle the thread. "
                "Do not send it a message while the run is open: T3 may take it as the answer.")
    if row["kind"] == "cut-off":
        return (f"Automatic note: your turn {ids} was cut off at {row['since']}, because its session was closed or its process was ended. "
                "Go on where you stopped. Look first at what you had begun and check what is really there. "
                "Its background runs may be gone.")
    if row["kind"] == "past-limit":
        return f"Automatic note: background run {ids} is still running since {row['since']} or longer. Look at it or stop it."
    gone = f"your turn ended at {row['since']} and T3 noted the loss" if row["noted"] else f"missing since {row['since']}"
    return (f"Automatic note: background run {ids} is gone, {gone}: its session was closed and it will not report back. "
            "Read what it left. If you still need it, start it again and declare the wait with t3_background_wait. "
            "If nothing is open, end your turn with your last result unchanged.")


def switched_off(options):
    return options.off is not None and os.path.exists(options.off)


def send(recipient, keys, message, options):
    key = "lost-runs:" + hashlib.sha256("\n".join(keys).encode()).hexdigest()
    try:
        halt = ["--halt-if-exists", options.off] if options.off else []
        done = subprocess.run(["env", "T3_SEND_PROJECT=" + options.project, "bash", HERE + "/t3-send.sh", "--idempotency-key", key, *halt, "--exact-id", "--refuse-settled", recipient, "-"],
                              input=message, capture_output=True, text=True, timeout=SEND_SECONDS)
    except subprocess.TimeoutExpired:
        print(f"lost-runs: the message to {recipient} took longer than {SEND_SECONDS} seconds", file=sys.stderr)
        return "unknown"
    if done.returncode == 0:
        return "sent"
    print(f"lost-runs: no message to {recipient}: the send ended with {done.returncode}", file=sys.stderr)
    if done.returncode == 9:
        return "halted"
    said = any(line.startswith("t3-send: ") and "WARNING" not in line for line in done.stderr.splitlines())
    never_tried = done.returncode == 1 and said and "WRITE_STATE" not in done.stderr
    if done.returncode in (2, 3, 4, 5, 6, 96) or never_tried or "WRITE_STATE: none" in done.stderr:
        return "not-sent"
    return "unknown"


def wake(t3, recipient, rows, memory, options, seen):
    fresh, ready, options.leads = {}, [], Leads(options.bucket)
    with t3:
        now = time.time()
        telling = any(row["kind"] == "approval" for row in rows)
        for tid in {row["thread"] for row in rows} | ({recipient} if telling and recipient in memory else set()):
            thread = t3.thread(tid)
            if thread is not None:
                fresh[tid] = judge(t3, thread, remember(t3, thread, memory[tid], now), options, now, telling and tid == recipient)
        for row in rows:
            matches = [r for r in fresh.get(row["thread"], []) if r["kind"] == row["kind"] and r["to"] == recipient]
            current = next((r for r in matches if r["verdict"] == "wake" and r["keys"] == row["keys"]), None)
            if current:
                row.update(current)
                ready.append(row)
            else:
                row["verdict"] = next((r["verdict"] for r in matches if r["verdict"] != "wake" and set(r["keys"]) & set(row["keys"])), "changed")
    if not ready:
        return
    approvals = [r for r in ready if r["kind"] == "approval"]
    own = [r for r in fresh.get(recipient, []) if r["kind"] in ALSO and r["keys"]] if approvals else []
    if any(r["verdict"] == "wait" for r in own):
        # The message starts a turn, and a newer turn drops what the recipient's own finding rests on.
        for row in ready:
            row["verdict"] = "wait" if row["kind"] == "approval" else "next-time"
        return
    if approvals:
        also = [r for r in ready if r["kind"] in ALSO]
        listed = {key for r in also for key in r["keys"]}
        also += [r for r in own if r["verdict"] == "wake" and not listed & set(r["keys"])]
        message = "\n".join(map(text_for, approvals))
        message += "".join(ALSO[r["kind"]].format(", ".join(r["ids"])) for r in also)
        included = approvals + also
    else:
        included = ready[:1]
        message = text_for(included[0])
    for row in ready:
        row["verdict"] = "next-time"
    if switched_off(options):
        return
    keys = sorted(key for row in included for key in row["keys"])
    options.ledger.write("claimed", keys)
    result = send(recipient, keys, message, options)
    if result != "unknown":
        options.ledger.write(result, keys)
    for row in seen:
        if row["keys"] and set(row["keys"]) <= set(keys):
            row["verdict"] = {"unknown": "unknown-if-woken", "sent": "woken", "not-sent": "could-not-wake", "halted": "next-time"}[result]


def nobody_hears(row):
    return row["verdict"] in UNHEARD or (row["verdict"] == "session-unclear" and row.get("stale", False))


def still_unheard(t3, row, memory, options, now):
    thread, tried = t3.thread(row["thread"]), row["verdict"] in ("could-not-wake", "unknown-if-woken")
    return thread is not None and any(r["kind"] == row["kind"] and set(r["names"]) & set(row["names"]) and (nobody_hears(r) or tried and r["verdict"] in ("wake", "wait"))
                                      for r in judge(t3, thread, remember(t3, thread, memory[row["thread"]], now), options, now))


def tell_chief(t3, rows, memory, options):
    chief, due = options.chief, {}
    for row in rows:
        if row["kind"] == "person" or not nobody_hears(row) or chief in (row["thread"], row["to"]):
            continue
        fresh = [f"chief|{name}" for name in row["names"] if options.ledger.verdict(f"chief|{name}") is None]
        if fresh:
            due[fresh[0]] = (row, fresh)
    if not due:
        return None
    with t3:
        if cannot_hear(t3, chief, memory.get(chief, {})):
            return None
        now = time.time()
        due = {key: (row, fresh) for key, (row, fresh) in due.items() if still_unheard(t3, row, memory, options, now)}
    if not due or switched_off(options):
        return None
    picked = [due[key] for key in sorted(due)[:MAX_WAKES]]
    keys = sorted(key for _, fresh in picked for key in fresh)
    message = "Automatic note: these threads stand still and need a look.\n" + "\n".join(
        f"{row['thread']}: {row['kind']} ({row['verdict']}) since {row['since']}" for row, _ in picked)
    options.ledger.write("claimed", keys)
    result = send(chief, keys, message, options)
    if result != "unknown":
        options.ledger.write(result, keys)
    return result


def report(path, **data):
    save(Path(path), {"complete": int(time.time()), **data})


def save(path, data):
    draft = path.with_suffix(".new")
    with open(draft, "w", encoding="utf-8") as out:
        json.dump(data, out)
        out.flush()
        os.fsync(out.fileno())
    os.replace(draft, path)


def look(options, home, t3):
    options.ledger, options.leads = Ledger(home / "ledger.jsonl"), Leads(options.bucket)
    seen = home / "seen.json"
    projects = json.loads(seen.read_text(encoding="utf-8")).get("projects", {}) if seen.exists() else {}
    now, rows, threads, memory, newest, failure = time.time(), [], {}, {}, "-", None
    with t3:
        options.project = project = t3.project_id()
        before = projects.get(project, {"at": None, "threads": {}})
        options.kept = before["threads"]
        for thread_id in t3.open_threads(project):
            threads[thread_id] = thread = t3.thread(thread_id)
            if thread["latest"]:
                newest = max(newest, thread["latest"]["asked"])
            memory[thread_id] = remember(t3, thread, before["threads"].get(thread_id, {}), now)
        options.kept = memory
        options.waited = {thread_id for thread_id in memory if memory[thread_id]["person"]}
        for thread_id, thread in threads.items():
            rows += judge(t3, thread, memory[thread_id], options, now)
        parents = {row["to"] for row in rows if row["kind"] == "approval" and row["verdict"] == "wake"} & set(threads)
        held = {tid for tid in parents if any(row["kind"] in ALSO and row["verdict"] == "wait"
                                              for row in judge(t3, threads[tid], memory[tid], options, now, True))}
        for row in rows:
            if row["to"] in held and row["verdict"] == "wake":
                row["verdict"] = "wait" if row["kind"] == "approval" else "next-time"
    if not all(THREAD.fullmatch(row["thread"]) and THREAD.fullmatch(row["to"]) for row in rows):
        raise Unreadable("a thread id has an unexpected form")
    save(seen, {"projects": {**projects, project: {"at": now, "threads": memory}}})
    rows.sort(key=lambda row: (row["since"], row["thread"]))
    if options.report:
        report(options.report, rows=[{"kind": row["kind"], "verdict": row["verdict"], "thread": row["thread"],
                                      "lead": None if row["parent"] == "-" else row["parent"], "since": row["since"], "ids": row["ids"]}
                                     for row in rows if row["kind"] in ("approval", "person") or row["verdict"] in SHOWN or nobody_hears(row)])
        options.reported = True
    due = {}
    for row in rows if options.wake else ():
        if row["verdict"] == "wake":
            if row["to"] not in due and len(due) == MAX_WAKES:
                row["verdict"] = "next-time"
            else:
                due.setdefault(row["to"], []).append(row)
    for recipient, group in due.items():
        try:
            wake(t3, recipient, group, memory, options, rows)
        except BROKEN as err:
            failure = err
            break
    told = None
    if options.wake and options.chief and failure is None and options.chief not in due and len(due) < MAX_WAKES:
        try:
            told = tell_chief(t3, rows, memory, options)
        except BROKEN as err:
            failure = err
    for row in rows:
        print("\t".join((row["kind"], row["verdict"], row["thread"], row["parent"], ",".join(row["ids"]), row["since"])))
    verdicts = [row["verdict"] for row in rows]
    print(f"rows={len(rows)} wake={verdicts.count('wake')} wait={verdicts.count('wait')} woken={verdicts.count('woken')} "
          f"threads={len(memory)} previous_look={stamp(before['at']) if before['at'] else '-'} newest_run={newest}")
    if failure is not None:
        raise failure
    return 1 if told in ("not-sent", "unknown") or (options.wake and {"could-not-wake", "unknown-if-woken"} & set(verdicts)) else 0


def minutes(text):
    if not re.fullmatch(r"[1-9][0-9]{0,4}", text):
        raise argparse.ArgumentTypeError("a whole number of minutes from 1 to 99999")
    return int(text)


def main():
    parser = argparse.ArgumentParser(prog="lost-runs.sh", allow_abbrev=False, description=HELP, epilog=EXITS,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--wake", action="store_true", help="also send up to one message per recipient")
    parser.add_argument("--bucket", metavar="DIR", help="a thread named in a *.fleet.json of this folder has a lead")
    parser.add_argument("--chief-thread", dest="chief", metavar="ID", default=os.environ.get("HIMMEL_CHIEF_THREAD_ID"),
                        help="who is told about a thread of a --bucket manifest that waits for a person")
    parser.add_argument("--limit-minutes", type=minutes, default=130, metavar="N", help="when a run counts as endless (default 130)")
    parser.add_argument("--off-file", dest="off", metavar="FILE", help="no message is begun while this file exists")
    parser.add_argument("--report", metavar="FILE", help="write the standing threads as JSON for the Status page")
    options = parser.parse_args(sys.argv[2:])
    if options.chief and not THREAD.fullmatch(options.chief):
        parser.error("--chief-thread is not a thread id")
    if options.bucket is not None and not os.path.isdir(options.bucket):
        parser.error("--bucket is not a folder")
    home = Path(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")) / "himmel" / "t3-lost-runs"
    base = os.environ.get("T3CODE_HOME") or os.path.expanduser("~/.t3")
    path = os.environ.get("T3_SEND_DB") or base + "/userdata/statev2.sqlite"
    try:
        home.mkdir(mode=0o700, parents=True, exist_ok=True)
        with open(home / "lock", "a", encoding="utf-8") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Unreadable("another look is running") from None
            project = subprocess.run(["bash", HERE + "/thread-list.sh", "--project"], stdin=subprocess.DEVNULL, capture_output=True, text=True)
            if project.returncode != 0 or not project.stdout.strip():
                raise Unreadable("thread-list.sh names no project")
            return look(options, home, T3(path, project.stdout.strip()))
    except BROKEN as err:
        reason = str(err) if isinstance(err, Unreadable) else f"T3's state or this script's record cannot be read ({type(err).__name__})"
    print(f"lost-runs: {reason}; nobody was woken after this", file=sys.stderr)
    if options.report and reason != "another look is running" and not getattr(options, "reported", False):
        try:
            report(options.report, error=True)
        except OSError:
            print("lost-runs: the report was not written", file=sys.stderr)
    return 3


HERE = sys.argv[1]
sys.exit(main())
PY
