#!/usr/bin/env bash
# Promise: a T3 thread whose run or session died is found and woken once, the parent of a child that waits for an approval is told once, and a message never lands in a thread that waits for a person.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd -P)"
command -v python3 >/dev/null 2>&1 || { echo "skip - test-lost-runs.sh: needs python3"; exit 0; }
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo/scripts/t3" "$T/repo/scripts/lib" "$T/home"
cp "$HERE/lost-runs.sh" "$HERE/thread-list.sh" "$HERE/limit-stopped.sh" "$T/repo/scripts/t3/" || { echo "FAIL: scripts/t3/lost-runs.sh is missing"; exit 1; }
cp "$HERE/../lib/prim.sh" "$HERE/../lib/redact.sh" "$HERE/../lib/timeout-bin.sh" "$T/repo/scripts/lib/" || exit 1
cat > "$T/repo/scripts/t3/t3-send.sh" <<'SH'
#!/usr/bin/env bash
box="$(cd "$(dirname "$0")/../../../box" && pwd)"
n="$(find "$box" -name 'message.*' | wc -l | tr -d ' ')"
cat > "$box/message.$n"
printf '%s\n' "$*" >> "$box/calls"
printf '%s\n' "${T3_SEND_PROJECT:-}" >> "$box/projects"
recipient="${@: -2:1}"
[ ! -f "$box/act" ] || . "$box/act"
exit 0
SH
unset T3_SEND_DB T3CODE_HOME T3_SEND_PROJECT T3_CTX_DB T3_USERDATA

python3 -I - "$T" "${1:-}" "$HERE/../../docs/internals/t3-watch-thread-status.md" <<'PY'
import json
import os
import shutil
import sqlite3
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

TOP, ONLY, PAGE = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
P = "orchestration_v2_projection_"
CASE = "CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.%s') END"
SCHEMA = f"""
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, title TEXT NOT NULL, workspace_root TEXT NOT NULL, deleted_at TEXT);
CREATE TABLE {P}threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, updated_at TEXT NOT NULL,
  archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL);
CREATE INDEX {P}threads_project_updated_idx ON {P}threads(project_id, updated_at);
CREATE INDEX {P}threads_project_settled_idx ON {P}threads(project_id, deleted_at, archived_at, thread_id,
  {CASE % 'lineage.relationshipToParent'}, {CASE % 'lineage.rootThreadId'}, {CASE % 'lineage.sideChat'},
  {CASE % 'delegatedFrom.environmentId'}, {CASE % 'delegatedFrom.threadId'}, {CASE % 'settledOverride'}, {CASE % 'settledAt'});
CREATE TABLE {P}runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL, provider TEXT NOT NULL,
  provider_thread_id TEXT, status TEXT NOT NULL, requested_at TEXT NOT NULL, completed_at TEXT, payload_json TEXT NOT NULL);
CREATE UNIQUE INDEX {P}runs_thread_ordinal_idx ON {P}runs(thread_id, ordinal);
CREATE INDEX {P}runs_thread_status_idx ON {P}runs(thread_id, status);
CREATE TABLE {P}provider_sessions (provider_session_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT NOT NULL);
CREATE TABLE {P}provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT NOT NULL, driver TEXT,
  provider_session_id TEXT, payload_json TEXT NOT NULL);
CREATE INDEX {P}provider_threads_thread_idx ON {P}provider_threads(thread_id);
CREATE TABLE {P}runtime_requests (runtime_request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, kind TEXT NOT NULL,
  status TEXT NOT NULL, created_at TEXT NOT NULL);
CREATE INDEX {P}runtime_requests_thread_status_idx ON {P}runtime_requests(thread_id, status);
CREATE TABLE {P}turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT, ordinal INTEGER NOT NULL,
  type TEXT NOT NULL, status TEXT NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
CREATE INDEX {P}turn_items_thread_type_idx ON {P}turn_items(thread_id, type, status);
CREATE TABLE {P}subagents (subagent_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, child_thread_id TEXT, origin TEXT NOT NULL,
  status TEXT NOT NULL, started_at TEXT, completed_at TEXT, updated_at TEXT NOT NULL, completion_delivery_state TEXT);
CREATE INDEX {P}subagents_thread_idx ON {P}subagents(thread_id, started_at, subagent_id);
CREATE INDEX {P}subagents_child_thread_idx ON {P}subagents(child_thread_id);
CREATE TABLE orchestration_v2_effect_outbox (effect_id TEXT PRIMARY KEY, status TEXT NOT NULL);
"""
CLOSED = {"class": "unknown", "code": None, "message": "The provider event stream closed unexpectedly. Retry the turn; SECRET-TEXT"}
KILLED = {"class": "transport_error", "code": "process_killed_by_signal", "message": "SECRET-TEXT"}
LIMIT = {"class": "usage_limit", "code": None, "message": "SECRET-TEXT"}
fails, box, number = 0, TOP / "box", 0


def check(name, want, got):
    global fails
    print(f"ok - {name}" if want == got else f"FAIL - {name}: want [{want}] got [{got}]")
    fails += want != got


def ago(minutes):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


class World:
    """One made-up T3 with one state folder and an empty message box."""

    def __init__(self):
        global number
        number += 1
        self.home = TOP / f"world{number}"
        self.home.mkdir()
        shutil.rmtree(box, ignore_errors=True)
        box.mkdir()
        self.path = self.home / "SECRET-state.sqlite"
        self.db = sqlite3.connect(self.path, isolation_level=None)
        self.db.execute("PRAGMA journal_mode = WAL")
        self.db.executescript(SCHEMA)
        self.db.execute("INSERT INTO projection_projects VALUES ('p', 'SECRET', ?, NULL)", (str(TOP / "repo"),))
        self.items = 0

    def put(self, table, **row):
        marks = ",".join("?" * len(row))
        self.db.execute(f"INSERT OR REPLACE INTO {table} ({','.join(row)}) VALUES ({marks})", tuple(row.values()))

    def thread(self, tid, parent=None, relation="subagent", archived=None, project="p", **body):
        body = {"settledOverride": None, "settledAt": None, "snoozedUntil": None, "pullRequests": [], **body}
        body["lineage"] = {"parentThreadId": parent, "relationshipToParent": relation if parent else None}
        body["activeProviderThreadId"] = f"list-{tid}"
        self.put(P + "threads", thread_id=tid, project_id=project, title="SECRET-TITLE", updated_at=ago(1), archived_at=archived,
                 payload_json=json.dumps(body))

    def change(self, tid, **more):
        body = json.loads(self.db.execute(f"SELECT payload_json FROM {P}threads WHERE thread_id = ?", (tid,)).fetchone()[0])
        self.db.execute(f"UPDATE {P}threads SET payload_json = ? WHERE thread_id = ?", (json.dumps({**body, **more}), tid))

    def turn(self, tid, n=1, status="completed", start=20, end=10, error=None, note=None, held=False):
        body = {"startedAt": None if status == "queued" else ago(start), "queueHeld": held}
        if note:
            body["restartCancelledBackgroundWork"] = note
        self.put(P + "runs", run_id=f"run-{tid}-{n}", thread_id=tid, ordinal=n, provider="claudeAgent", provider_thread_id=f"list-{tid}",
                 status=status, requested_at=ago(start), completed_at=None if status in ("queued", "running") else ago(end),
                 payload_json=json.dumps(body))
        if error:
            self.item(tid, "error", "failed", n, failure=error)

    def item(self, tid, kind, status, n=1, **body):
        self.items += 1
        self.put(P + "turn_items", turn_item_id=f"item{self.items}", thread_id=tid, run_id=f"run-{tid}-{n}", ordinal=self.items,
                 type=kind, status=status, updated_at=ago(1), payload_json=json.dumps(body))

    def list(self, tid, *tasks, session="ready"):
        self.put(P + "provider_sessions", provider_session_id=f"session-{tid}", thread_id=tid, status=session)
        entries = [{"kind": "command", "runId": f"run-{tid}-1", "command": "SECRET-COMMAND", **task} for task in tasks]
        self.put(P + "provider_threads", provider_thread_id=f"list-{tid}", thread_id=tid, provider="claudeAgent", driver="claudeAgent",
                 provider_session_id=f"session-{tid}", payload_json=json.dumps({"pendingBackgroundTasks": entries}))

    def child(self, parent, child, status, delivery=None, minutes=9):
        self.put(P + "subagents", subagent_id=f"{parent}-{child}", thread_id=parent, child_thread_id=child, origin="app_owned",
                 status=status, started_at=ago(20), completed_at=ago(minutes), updated_at=ago(minutes), completion_delivery_state=delivery)

    def question(self, tid, status="pending", kind="user_input", minutes=15):
        self.put(P + "runtime_requests", runtime_request_id=f"q-{tid}", thread_id=tid, kind=kind, status=status, created_at=ago(minutes))

    def approval(self, tid, request="request-1", minutes=6, status="pending", kind="command"):
        self.put(P + "runtime_requests", runtime_request_id=request, thread_id=tid, kind=kind, status=status, created_at=ago(minutes))

    def family(self, *kids, parent="lead", **more):
        """A parent that gave out work and ended its turn, and its children in their turns."""
        self.thread(parent, **more)
        self.turn(parent)
        for kid in kids:
            self.thread(kid, parent=parent)
            self.turn(kid, status="running")
            self.child(parent, kid, "running")

    def look(self, *options, project=None):
        env = {**({"T3_SEND_PROJECT": str(project)} if project else {}), "PATH": os.environ["PATH"], "HOME": str(TOP / "home"), "XDG_STATE_HOME": str(self.home), "T3_SEND_DB": str(self.path)}
        done = subprocess.run(["bash", str(TOP / "repo/scripts/t3/lost-runs.sh"), *options], env=env, capture_output=True, text=True,
                              stdin=subprocess.DEVNULL)
        self.rc, self.out, self.err = done.returncode, done.stdout, done.stderr
        if "SECRET" in self.out + self.err + "".join(self.messages()):
            check("no title, command, error text or path leaves the script", "", self.out + self.err)
        self.rows = [line.split("\t") for line in self.out.splitlines()[:-1]]
        return " ".join(f"{row[0]}:{row[1]}" for row in self.rows)

    def record(self):
        return self.home / "himmel/t3-lost-runs"

    def later(self, seconds):
        path = self.record() / "seen.json"
        data = json.loads(path.read_text())
        for thread in [t for part in data["projects"].values() for t in part["threads"].values()]:
            for name in ("cut", "noted"):
                if thread.get(name):
                    thread[name] -= seconds
            for task in [*thread["tasks"].values(), *thread["lost"].values(), *thread.get("held", {}).values()]:
                for name in ("first", "gone"):
                    if name in task:
                        task[name] -= seconds
        path.write_text(json.dumps(data))

    def calls(self):
        return (box / "calls").read_text().splitlines() if (box / "calls").exists() else []

    def messages(self):
        return [path.read_text() for path in sorted(box.glob("message.*"))]

    def lost(self, awaited=True, **threads):
        """Threads that waited for run `job`, seen by one look; then T3 closed their sessions. Two looks and 100 seconds have passed."""
        threads = threads or {"t": {}}
        for tid, more in threads.items():
            self.thread(tid, **more)
            self.turn(tid)
            self.list(tid, {"taskId": "job", **({"awaited": True} if awaited else {})})
        self.look()
        for tid in threads:
            self.list(tid, session="stopped")
        self.look()
        self.later(100)

    def cut(self, *tids):
        for tid in tids or ("t",):
            self.thread(tid)
            self.turn(tid, status="failed", error=CLOSED)
        self.look()
        self.later(100)

    def verdicts(self):
        return {row[2]: f"{row[0]}:{row[1]}" for row in self.rows}


ran = 0


def case(name):
    def keep(body):
        global ran
        if ONLY in name:
            ran += 1
            body(World())
    return keep


@case("lost run")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "job", "awaited": True})
    check("a live run gives no row", ("", 0), (w.look(), w.rc))
    before = "\n".join(w.db.iterdump())
    w.list("t", session="stopped")
    w.db.execute("DELETE FROM " + P + "turn_items")
    after = "\n".join(w.db.iterdump())
    check("a declared run that is gone is listed, not woken at once", "lost-run:wait", w.look("--wake"))
    check("no message in the first 90 seconds", [], w.calls())
    w.later(80)
    check("still waiting after 80 seconds", "lost-run:wait", w.look("--wake"))
    w.later(15)
    check("listing alone sends nothing", ("lost-run:wake", []), (w.look(), w.calls()))
    check("the wake", ("lost-run:woken", 0), (w.look("--wake"), w.rc))
    check("one call, by thread id, that refuses a settled thread", (1, True, True),
          (len(w.calls()), w.calls()[0].startswith("--idempotency-key lost-runs:"), w.calls()[0].endswith(" --refuse-settled t -")))
    check("the message names the run and the way to wait", (True, True), ("job" in w.messages()[0], "t3_background_wait" in w.messages()[0]))
    check("a later run does not wake it again", ("lost-run:already-woken", 1), (w.look("--wake"), len(w.calls())))
    check("T3's data is unchanged", (True, True), (before != after, after == "\n".join(w.db.iterdump())))
    w.turn("t", 2, "completed", start=0, end=0)
    check("a newer turn ends the matter", "", w.look("--wake"))


@case("cut off")
def _(w):
    for tid, error in (("closed", CLOSED), ("killed", KILLED)):
        w.thread(tid)
        w.turn(tid, status="failed", error=error)
    check("both ways to be cut off are listed first", "cut-off:wait cut-off:wait", w.look("--wake"))
    w.later(100)
    check("both are woken", ("cut-off:woken cut-off:woken", 2), (w.look("--wake"), len(w.calls())))
    check("the message says so", True, all("was cut off at 20" in text and "Go on where you stopped" in text for text in w.messages()))
    check("once", ("cut-off:already-woken cut-off:already-woken", 2), (w.look("--wake"), len(w.calls())))


@case("other failures")
def _(w):
    errors = {"provider": {"class": "provider_error"}, "strange": {"class": "unknown", "message": "something else"}, "limit": LIMIT,
              "exit": {"class": "transport_error", "code": "process_exited_nonzero"}, "silent": None}
    for tid, error in errors.items():
        w.thread(tid)
        w.turn(tid, status="failed", error=error)
    w.look()
    w.later(100)
    w.look("--wake")
    check("another failure is listed and never woken", {**{tid: "other-failure" for tid in errors}, "limit": "usage-limit"},
          {row[2]: row[1] for row in w.rows})
    w.thread("both")
    w.turn("both", status="failed", error=LIMIT)
    w.item("both", "error", "failed", failure=CLOSED)
    w.thread("codex-limit")
    w.turn("codex-limit", status="failed", error=LIMIT)
    w.db.execute(f"UPDATE {P}runs SET provider = 'codex' WHERE thread_id = 'codex-limit'")
    w.put(P + "provider_threads", provider_thread_id="list-codex-limit", thread_id="codex-limit", provider="codex", driver="codex",
          provider_session_id="session-codex-limit", payload_json=json.dumps({"pendingBackgroundTasks": []}))
    w.thread("stopped-par")
    w.turn("stopped-par", status="cancelled")
    w.thread("kid-limit", parent="stopped-par")
    w.turn("kid-limit", status="failed", error=LIMIT)
    w.look()
    w.later(100)
    w.look("--wake")
    check("a usage limit that ends in a closed stream is no cut-off turn", ["cut-off", "usage-limit"], [r[:2] for r in w.rows if r[2] == "both"][0])
    check("a non-Claude thread hitting usage_limit gets usage-limit", ["failed", "usage-limit"], [r[:2] for r in w.rows if r[2] == "codex-limit"][0])
    check("a usage-limited child under a stopped parent gets usage-limit", ["failed", "usage-limit"], [r[:2] for r in w.rows if r[2] == "kid-limit"][0])
    check("no message for any of them", [], w.calls())


@case("past the limit")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "endless", "awaited": True}, {"taskId": "watcher", "kind": "monitor", "awaited": True})
    for tid, task in (("watches", {"kind": "monitor"}), ("signs-in", {"needsUserAction": True})):
        w.thread(tid)
        w.turn(tid)
        w.list(tid, {"taskId": "other", "awaited": True, **task})
    w.look()
    w.later(129 * 60)
    check("nothing before two hours and ten minutes", "", w.look("--wake"))
    w.later(61)
    check("the option moves the limit", "", w.look("--wake", "--limit-minutes", "200"))
    check("then one message; a Monitor alone and a run that waits for a person give no row", ("past-limit:woken", 1), (w.look("--wake"), len(w.calls())))
    check("it names the run, not the Monitor", (True, False), ("endless is still running since" in w.messages()[0], "watcher" in w.messages()[0]))
    w.turn("t", 2, "completed", start=0, end=0)
    check("a turn later the same run gives no second message", ("past-limit:already-woken", 1), (w.look("--wake"), len(w.calls())))


@case("second wake carries new task time")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "first-run", "awaited": True}, {"taskId": "second-run", "awaited": True})
    w.look()
    w.later(135 * 60)
    check("first-run and second-run: first wake wakes both or first", "past-limit:woken", w.look("--wake"))
    first_since = w.rows[0][5]
    w.list("t", {"taskId": "first-run", "awaited": True}, {"taskId": "second-run", "awaited": True}, {"taskId": "third-run", "awaited": True})
    w.look()
    w.later(131 * 60)
    check("a later task added to the same turn wakes with its own time, not the earlier task's", "past-limit:woken", w.look("--wake"))
    second_since = w.rows[0][5]
    check("the second wake names only third-run and advances since", (["third-run"], True, True, True),
          (w.rows[0][4].split(","), second_since > first_since, second_since in w.messages()[-1], first_since not in w.messages()[-1]))


@case("person: the chief hears once")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.thread("kid", parent="boss")
    w.thread("leg")
    w.thread("stray")
    for tid in ("kid", "leg", "stray"):
        w.turn(tid)
        w.list(tid, {"taskId": "login", "awaited": True, "needsUserAction": True})
    bucket = w.home / "bucket"
    bucket.mkdir()
    (bucket / "chief.fleet.json").write_text(json.dumps({"workers": [{"t3_thread": "leg"}]}))
    options = ("--wake", "--bucket", str(bucket), "--chief-thread", "boss")
    w.look(*options)
    check("first it waits", ("person:wait", []), (w.verdicts().get("kid"), w.calls()))
    w.later(100)
    w.look(*options)
    check("one look sends the chief one message", (["person:next-time", "person:next-time", "person:woken"], 1),
          (sorted(w.verdicts().get(tid) for tid in ("kid", "leg", "stray")), len(w.calls())))
    w.look(*options)
    w.look(*options)
    check("a child's parent is told, and the chief about a manifest row and about a thread without a parent", ["boss", "boss", "boss"],
          [call.split()[-2] for call in w.calls()])
    check("each message names its own thread and the run", True,
          all(any(f"thread {tid} waits for a person since" in m and "login" in m for m in w.messages()) for tid in ("kid", "leg", "stray")))
    w.later(100)
    w.look(*options)
    check("the same wait is not told again", ("person:already-woken", 3), (w.verdicts().get("kid"), len(w.calls())))
    w.turn("kid", 2, "completed", start=0, end=0)
    w.list("kid")
    w.look(*options)
    check("once a person answered, nothing more", (None, 3), (w.verdicts().get("kid"), len(w.calls())))


@case("person: a fork's origin is not its chief")
def _(w):
    for tid in ("origin", "boss"):
        w.thread(tid)
        w.turn(tid)
    w.thread("fork", parent="origin", relation="fork")
    w.turn("fork")
    w.list("fork", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.look("--wake", "--chief-thread", "boss")
    w.later(100)
    w.look("--wake", "--chief-thread", "boss")
    check("a fork's message goes to the chief option", ["boss"], [call.split()[-2] for call in w.calls()])


@case("person: a parent that is closed")
def _(w):
    for tid in ("parent", "boss"):
        w.thread(tid)
        w.turn(tid)
    w.thread("kid", parent="parent")
    w.turn("kid")
    w.list("kid", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.change("parent", settledOverride="settled")
    w.look("--wake", "--chief-thread", "boss")
    w.later(100)
    w.look("--wake", "--chief-thread", "boss")
    check("the chief option hears of it, also without a manifest", ["boss"], [call.split()[-2] for call in w.calls()])


@case("person: a sign-in that ended well")
def _(w):
    w.thread("boss")
    w.turn("boss")
    for tid in ("done", "answered"):
        w.thread(tid, parent="boss")
    w.turn("done", status="running")
    w.turn("answered")
    login = {"taskId": "login", "awaited": True, "needsUserAction": True}
    w.list("done", login)
    w.list("answered", login)
    w.look("--wake")
    w.turn("done", end=0)
    w.list("done")
    w.later(100)
    w.look("--wake")
    check("a run that ended by itself inside its turn gives no message", (None, 1), (w.verdicts().get("done"), len(w.calls())))
    w.list("answered", {**login, "needsUserAction": False})
    w.later(100)
    w.look("--wake")
    check("a listed run that no longer waits is not told a second time", (None, 1), (w.verdicts().get("answered"), len(w.calls())))


@case("person: a sign-in whose run got lost")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.thread("kid", parent="boss")
    w.turn("kid", status="running")
    w.list("kid", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.look("--wake")
    w.turn("kid", end=0)
    w.list("kid", session="stopped")
    w.look("--wake")
    w.later(100)
    w.look("--wake")
    check("the chief is told, with the run's own name", (1, True), (len(w.calls()), any("background run login," in m for m in w.messages())))


@case("person: the chief settled while another message is sent")
def _(w):
    for tid in ("boss", "parent", "other"):
        w.thread(tid)
        w.turn(tid)
    w.thread("early", parent="other")
    w.thread("kid", parent="parent")
    for tid in ("early", "kid"):
        w.turn(tid)
        w.list(tid, {"taskId": "login", "awaited": True, "needsUserAction": True})
    bucket = w.home / "bucket"
    bucket.mkdir()
    (bucket / "chief.fleet.json").write_text(json.dumps({"workers": [{"t3_thread": "kid"}]}))
    options = ("--wake", "--bucket", str(bucket), "--chief-thread", "boss")
    w.look(*options)
    w.later(100)
    settle = f"UPDATE {P}threads SET payload_json = json_set(payload_json, '\\$.settledOverride', 'settled') WHERE thread_id = 'parent'"
    (box / "act").write_text(f"sqlite3 '{w.path}' \"{settle}\"\n")
    w.look(*options)
    check("a row whose chief changed is not sent", ("person:changed", 1), (w.verdicts().get("kid"), len(w.calls())))


@case("person: a parent with a malformed id")
def _(w):
    w.thread("-bad")
    w.turn("-bad")
    w.thread("kid", parent="-bad")
    w.turn("kid")
    w.list("kid", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.look("--wake")
    check("it stops the look and nothing is sent", (3, []), (w.rc, w.calls()))


@case("person: a chief that waits, and an approval")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.question("boss", kind="user_input")
    w.thread("kid", parent="boss")
    w.turn("kid")
    w.list("kid", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.thread("asks", parent="boss")
    w.turn("asks")
    w.approval("asks", kind="command")
    w.look("--wake")
    w.later(100)
    w.look("--wake")
    check("a chief with an open question gets nothing yet", ("person:chief-waits", []), (w.verdicts().get("kid"), w.calls()))
    check("an approval alone gives only an approval row and waits for the parent",
          ["approval:parent-asks"], [f"{row[0]}:{row[1]}" for row in w.rows if row[2] == "asks"])


@case("person: a chief whose own sign-in run is gone")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.list("boss", {"taskId": "own-login", "awaited": True, "needsUserAction": True})
    w.thread("kid", parent="boss")
    w.turn("kid")
    w.list("kid", {"taskId": "login", "awaited": True, "needsUserAction": True})
    w.look("--wake")
    w.list("boss")
    w.later(100)
    w.look("--wake")
    check("the chief is still held, as it is for every other kind of message", ("person:chief-waits", []), (w.verdicts().get("kid"), w.calls()))


@case("person: a second waiting run carries its own time")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.thread("kid", parent="boss")
    w.turn("kid")
    older = {"taskId": "older-login", "awaited": True, "needsUserAction": True}
    newer = {"taskId": "newer-login", "awaited": True, "needsUserAction": True}
    w.list("kid", older)
    w.look("--wake")
    w.later(200)
    w.look("--wake")
    w.list("kid", older, newer)
    w.look("--wake")
    w.later(100)
    tasks = json.loads((w.record() / "seen.json").read_text())["projects"]["p"]["threads"]["kid"]["tasks"]
    older_ts = datetime.fromtimestamp(tasks["older-login"]["first"], timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    newer_ts = datetime.fromtimestamp(tasks["newer-login"]["first"], timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    w.look("--wake")
    check("the second message names only the newer run and its own time",
          ("person:woken", 2, ["newer-login"], newer_ts, True, True),
          (w.verdicts().get("kid"), len(w.calls()), w.rows[0][4].split(","), w.rows[0][5],
           f"since {newer_ts}, at background run newer-login," in w.messages()[-1],
           older_ts not in w.messages()[-1]))


@case("no loss")
def _(w):
    for tid in ("finished", "in-turn"):
        w.thread(tid)
    w.turn("finished")
    w.list("finished", session="stopped")
    w.turn("in-turn", status="running")
    w.list("in-turn", {"taskId": "job", "awaited": True})
    w.look()
    w.turn("in-turn", status="completed", end=0)
    w.list("in-turn", session="stopped")
    w.look()
    w.later(100)
    check("a finished thread, and one whose run ended inside its turn, give no row", "", w.look("--wake"))
    w.turn("in-turn", 2, "running")
    w.list("in-turn", {"taskId": "job2", "awaited": True})
    w.look()
    check("a working thread gives no row", "", w.look("--wake"))
    check("no message", [], w.calls())


STOPS = {
    "snoozed": lambda w, t: w.change(t, snoozedUntil=ago(-60)),
    "open-question": lambda w, t: w.question(t),
    "open-question, a secret": lambda w, t: w.item(t, "secret_request", "waiting", secretStatus="pending"),
    "open-question, a secret marked done": lambda w, t: w.item(t, "secret_request", "completed", secretStatus="pending"),
    "lost-question": lambda w, t: w.question(t, "expired"),
    "lost-question, a secret": lambda w, t: w.item(t, "secret_request", "completed", secretStatus="cancelled"),
    "queued-message": lambda w, t: w.turn(t, 2, "queued"),
    "queued-message, held": lambda w, t: w.turn(t, 2, "queued", held=True),
    "t3-has-it": lambda w, t: w.put("orchestration_v2_effect_outbox", effect_id=f"effect:restart-continuation:run-{t}-1", status="pending"),
    "stopped": lambda w, t: w.item(t, "run_interrupt_request", "completed"),
    "waits-for-pr": lambda w, t: w.change(t, pullRequests=[{"number": 1, "watch": {"until": "merged"}}]),
    "open-child": lambda w, t: w.child(t, "kid", "running"),
    "open-child, result not delivered": lambda w, t: w.child(t, "kid", "completed", "pending"),
    "parent-told": lambda w, t: w.child("lead", t, "failed", "delivered"),
}


@case("never")
def _(w):
    names = {f"t{n}": reason for n, reason in enumerate(STOPS)}
    w.lost(**{tid: {} for tid in names}, control={})
    for tid, reason in names.items():
        STOPS[reason](w, tid)
    w.look("--wake")
    for tid, reason in names.items():
        check(f"{reason}: a lost run is listed and not woken", "lost-run:" + reason.split(",")[0], w.verdicts().get(tid))
    check("only the thread without such a reason gets a message", ("lost-run:woken", 1, True),
          (w.verdicts()["control"], len(w.calls()), "control" in w.calls()[0]))


@case("never, cut off")
def _(w):
    names = {f"t{n}": reason for n, reason in enumerate(STOPS)}
    w.cut(*names, "control")
    for tid, reason in names.items():
        STOPS[reason](w, tid)
    w.look("--wake")
    for tid, reason in names.items():
        check(f"{reason}: a cut-off turn is listed and not woken", "cut-off:" + reason.split(",")[0], w.verdicts().get(tid))
    check("only the thread without such a reason gets a message", ("cut-off:woken", 1, True),
          (w.verdicts()["control"], len(w.calls()), "control" in w.calls()[0]))


@case("never: waits for a person")
def _(w):
    w.lost()
    w.list("t", {"taskId": "login", "awaited": True, "needsUserAction": True})
    check("another run of the thread waits for a person", ("lost-run:waits-for-person", []), (w.look("--wake"), w.calls()))


@case("never: closed threads")
def _(w):
    w.lost(a={}, b={}, c={}, d={})
    w.change("a", settledOverride="settled")
    w.change("b", settledAt=ago(1))
    w.db.execute(f"UPDATE {P}threads SET archived_at = 'x' WHERE thread_id = 'c'")
    w.db.execute(f"UPDATE {P}threads SET project_id = 'other' WHERE thread_id = 'd'")
    check("settled, archived and foreign threads give no row", ("", []), (w.look("--wake"), w.calls()))
    w.thread("boss")
    w.turn("boss")
    check("and the chief is told nothing about them", ("", []), (w.look("--wake", "--chief-thread", "boss"), w.calls()))


@case("a loss note")
def _(w):
    w.lost()
    w.turn("t", note=[{"kind": "shell", "label": "SECRET-LABEL", "id": "job", "awaited": True}])
    check("a loss note on a declared run means T3 has it", ("lost-run:t3-has-it", []), (w.look("--wake"), w.calls()))


@case("the loss note itself was renamed")
def _(w):
    w.lost()
    w.turn("t", note=[{"kind": "shell", "id": "job", "awaited": True}])
    w.db.execute(f"UPDATE {P}runs SET payload_json = replace(payload_json, 'restartCancelledBackgroundWork', 'renamed')")
    w.look("--wake")
    check("exit 3 before a missing run can be woken", (3, "", []), (w.rc, w.out, w.calls()))


@case("a loss note on an undeclared run")
def _(w):
    w.thread("t")
    w.turn("t", note=[{"kind": "shell", "label": "SECRET-LABEL", "id": "job"}])
    check("T3 wakes nobody for it; without a lead it is only listed", ("lost-run:no-lead", []), (w.look("--wake"), w.calls()))
    bucket = w.home / "bucket"
    bucket.mkdir()
    (bucket / "chief.fleet.json").write_text(json.dumps({"workers": [{"t3_thread": "t"}]}))
    check("with a lead it waits first", ("lost-run:wait", []), (w.look("--wake", "--bucket", str(bucket)), w.calls()))
    w.later(100)
    check("then the thread is woken", ("lost-run:woken", 1), (w.look("--wake", "--bucket", str(bucket)), len(w.calls())))
    check("the message gives the end of the turn, not a time of the loss", (True, False), ("T3 noted the loss" in w.messages()[0], "missing since" in w.messages()[0]))
    ended = w.db.execute(f"SELECT completed_at FROM {P}runs WHERE thread_id = 't'").fetchone()[0]
    check("and that end is the turn's own", True, f"your turn ended at {ended} and" in w.messages()[0])
    check("and only once", ("lost-run:already-woken", 1), (w.look("--wake", "--bucket", str(bucket)), len(w.calls())))
    w.turn("t", note=[{"id": "job"}, {"id": "declared", "awaited": True}])
    check("one declared run in the note is enough for T3", "lost-run:t3-has-it", w.look("--wake", "--bucket", str(bucket)))


@case("a session that still lives")
def _(w):
    w.lost()
    w.list("t")
    check("a run that left the list of a live session is only listed", ("lost-run:session-unclear", []), (w.look("--wake"), w.calls()))
    w.list("t", {"taskId": "job", "awaited": True}, session="error")
    check("a list that outlived its session is only listed", ("lost-run:session-unclear", []), (w.look("--wake"), w.calls()))


@case("undeclared runs")
def _(w):
    w.lost(awaited=False, alone={})
    check("without a lead it is only listed", ("lost-run:no-lead", []), (w.look("--wake"), w.calls()))
    bucket = w.home / "bucket"
    bucket.mkdir()
    fleet = {"workers": [{"t3_thread": "alone"}, {"t3_thread": "pending"}], "t3_tombstones": [{"thread": "alone"}]}
    (bucket / "chief.fleet.json").write_text(json.dumps(fleet))
    check("a retired row is no lead", "lost-run:no-lead", w.look("--wake", "--bucket", str(bucket)))
    (bucket / "chief.fleet.json").write_text(json.dumps({**fleet, "t3_tombstones": []}))
    check("a row in a chief's manifest is a lead", ("lost-run:woken", 1), (w.look("--wake", "--bucket", str(bucket)), len(w.calls())))


@case("a second project between two looks")
def _(w):
    other = TOP / "other"
    other.mkdir(exist_ok=True)
    w.db.execute("INSERT INTO projection_projects VALUES ('q', 'SECRET', ?, NULL)", (str(other),))
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "job", "awaited": True})
    w.look()
    check("the other project has no row", ("", 0), (w.look(project=other), w.rc))
    w.list("t", session="stopped")
    w.look()
    w.look(project=other)
    w.later(100)
    check("the loss is still found and woken", ("lost-run:woken", 1), (w.look("--wake"), len(w.calls())))


@case("a run that ended in a live session")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "ended", "awaited": True}, {"taskId": "job", "awaited": True})
    w.look()
    w.list("t", {"taskId": "job", "awaited": True})
    check("it left the list of a live session: only listed", "lost-run:session-unclear", w.look("--wake"))
    w.list("t", session="stopped")
    w.look()
    w.later(100)
    check("the session's later end makes no loss of it; the run that was still there is woken", (["session-unclear ended", "woken job"], 1),
          (w.look("--wake") and sorted(f"{row[1]} {row[4]}" for row in w.rows), len(w.calls())))


@case("a run for a person ended in a live session")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "login", "awaited": True, "needsUserAction": True}, {"taskId": "job", "awaited": True})
    w.look()
    w.list("t", {"taskId": "job", "awaited": True})
    w.look()
    w.list("t", session="stopped")
    w.look()
    w.later(100)
    check("the other run's loss wakes nobody", ("lost-run:waits-for-person lost-run:waits-for-person", []), (w.look("--wake"), w.calls()))


LOGIN, JOB = {"taskId": "login", "awaited": True, "needsUserAction": True}, {"taskId": "job", "awaited": True}


@case("a login gone, the other run past the limit")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", LOGIN, JOB)
    w.look()
    w.list("t", JOB)
    w.look()
    w.later(131 * 60)
    check("no wake while the thread waited for a person", (["lost-run:waits-for-person", "past-limit:waits-for-person"], []), (sorted(w.look("--wake").split()), w.calls()))
    w.list("t", JOB, session="stopped")
    check("nor when the session ends with the run still listed", (True, []), (w.look("--wake") and all(row[1] == "waits-for-person" for row in w.rows), w.calls()))
    w.turn("t", 2, "completed", start=0, end=0)
    w.list("t", {"taskId": "next", "awaited": True})
    w.look()
    w.later(131 * 60)
    check("a newer turn lifts it", ("past-limit:woken", 1), (w.look("--wake"), len(w.calls())))


@case("a login gone, the turn cut off")
def _(w):
    w.thread("t")
    w.turn("t", status="running")
    w.list("t", LOGIN)
    w.look()
    w.turn("t", status="failed", error=CLOSED)
    w.list("t", session="stopped")
    w.look()
    w.later(100)
    check("a turn that died with its login is only listed", ("cut-off:waits-for-person", []), (w.look("--wake"), w.calls()))


@case("a login gone inside the turn")
def _(w):
    w.thread("t")
    w.turn("t", status="running")
    w.list("t", LOGIN)
    w.look()
    w.list("t")
    w.look()
    w.turn("t", status="failed", error=CLOSED)
    w.look()
    w.later(100)
    check("nobody knows how it ended, so the thread is only listed", ("cut-off:waits-for-person", []), (w.look("--wake"), w.calls()))


@case("a renamed field")
def _(w):
    def unreadable(name):
        w.look("--wake")
        check(f"{name}: exit 3, no list, a reason, no message", (3, "", 1, []), (w.rc, w.out, w.err.count("lost-runs: "), w.calls()))
    w.lost()
    good = w.db.execute(f"SELECT payload_json FROM {P}threads").fetchone()[0]
    for name in ("activeProviderThreadId", "lineage", "parentThreadId", "relationshipToParent", "settledOverride", "settledAt", "snoozedUntil", "pullRequests"):
        w.db.execute(f"UPDATE {P}threads SET payload_json = ?", (good.replace(f'"{name}"', '"renamed"'),))
        unreadable("thread, " + name)
    w.db.execute(f"UPDATE {P}threads SET payload_json = ?", (good,))
    good = w.db.execute(f"SELECT payload_json FROM {P}runs").fetchone()[0]
    w.db.execute(f"UPDATE {P}runs SET payload_json = ?", (good.replace("startedAt", "renamed"),))
    unreadable("turn, startedAt")
    w.db.execute(f"UPDATE {P}runs SET payload_json = ?", (good,))
    for name in ("taskId", "kind", "runId", "awaited", "needsUserAction"):
        full = {"kind": "command", "runId": "run-t-1", **LOGIN}
        full["renamed"] = full.pop(name)
        w.db.execute(f"UPDATE {P}provider_threads SET payload_json = ?", (json.dumps({"pendingBackgroundTasks": [full]}),))
        unreadable("background run, " + name)
    w.list("t", session="stopped")
    w.turn("t", note=[{"kind": "shell", "id": "job", "renamed": True}])
    unreadable("loss note, awaited")
    w.change("t", pullRequests=[{"number": 1, "renamed": {"until": "merged"}}])
    w.turn("t")
    unreadable("pull request, watch")
    w.change("t", pullRequests=[])
    w.thread("u")
    w.turn("u")
    w.list("u", JOB)
    good = w.db.execute(f"SELECT payload_json FROM {P}provider_threads WHERE thread_id = 'u'").fetchone()[0]
    renamed = f"UPDATE {P}provider_threads SET payload_json = ?, driver = ?, provider_session_id = ? WHERE thread_id = 'u'"
    w.db.execute(renamed, (good.replace("pendingBackgroundTasks", "renamed"), "claudeAgent", "session-u"))
    unreadable("list of runs, in one of two threads")
    for text, driver, session in (("no list is normal for Codex", "codex", "session-u"), ("and for a thread that never had a session", "claudeAgent", None)):
        w.db.execute(renamed, ("{}", driver, session))
        w.look()
        check(text, 0, w.rc)
    w.turn("u", status="failed", error=CLOSED)
    w.db.execute(renamed, ("{}", "claudeAgent", "session-u"))
    check("T3 writes the list when a turn completes, so a thread cut off in its first turn has none", ("lost-run:wake cut-off:wait", 0),
          (" ".join(sorted(w.look().split(), reverse=True)), w.rc))
    w.db.execute(f"DELETE FROM {P}threads WHERE thread_id = 'u'")
    w.turn("t")
    check("the same state whole again: the thread is woken", "lost-run:woken", w.look("--wake"))


@case("a record of another form")
def _(w):
    w.cut()
    (w.record() / "seen.json").write_text(json.dumps({"at": 1, "threads": {}}))
    check("it counts as no earlier look", ("cut-off:wait", 0), (w.look("--wake"), w.rc))
    w.later(100)
    check("and the next look goes on from there", ("cut-off:woken", 1), (w.look("--wake"), len(w.calls())))


@case("a second loss during the sends")
def _(w):
    w.thread("a")
    w.turn("a", status="failed", error=CLOSED)
    w.thread("t")
    w.turn("t")
    ended, job, last = ({"taskId": name, "awaited": True} for name in ("ended", "job", "last"))
    w.list("t", ended, job, last)
    w.look()
    w.list("t", job, last)
    w.look()
    w.list("t", last, session="stopped")
    w.look()
    w.later(100)
    (box / "act").write_text(f"""python3 -I -c 'import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE {P}provider_threads SET payload_json = ? WHERE thread_id = ?", ("{{\\"pendingBackgroundTasks\\": []}}", "t"))
db.commit()' '{w.path}'
""")
    w.look("--wake")
    check("the row gives the verdict on its own run", ({"a turn": "woken", "ended": "session-unclear", "job": "wait", "last": "session-unclear"}, 1),
          ({"a turn" if row[2] == "a" else row[4]: row[1] for row in w.rows}, len(w.calls())))


@case("a declared run told, an undeclared one due")
def _(w):
    w.thread("t")
    w.turn("t")
    declared, undeclared = {"taskId": "declared", "awaited": True}, {"taskId": "undeclared"}
    w.list("t", declared)
    w.look()
    w.later(60 * 60)
    w.list("t", declared, undeclared)
    w.look()
    w.later(75 * 60)
    check("the declared run is told", ("past-limit:woken", 1), (w.look("--wake"), len(w.calls())))
    w.later(60 * 60)
    check("it is no lead for the undeclared one", ("past-limit:no-lead", 1), (w.look("--wake"), len(w.calls())))


@case("retired during the sends")
def _(w):
    w.lost(awaited=False, a={}, b={})
    bucket = w.home / "bucket"
    bucket.mkdir()
    fleet = {"workers": [{"t3_thread": "a"}, {"t3_thread": "b"}]}
    (bucket / "chief.fleet.json").write_text(json.dumps(fleet))
    (w.home / "after.json").write_text(json.dumps({**fleet, "t3_tombstones": [{"thread": "b"}]}))
    (box / "act").write_text(f"cp '{w.home}/after.json' '{bucket}/chief.fleet.json'\n")
    w.look("--wake", "--bucket", str(bucket))
    check("the manifest is read again before each message", ({"a": "woken", "b": "no-lead"}, 1), ({row[2]: row[1] for row in w.rows}, len(w.calls())))


@case("two findings on one thread")
def _(w):
    w.thread("t")
    w.turn("t", note=[{"id": "old"}])
    w.list("t", {"taskId": "endless", "awaited": True})
    bucket = w.home / "bucket"
    bucket.mkdir()
    (bucket / "chief.fleet.json").write_text(json.dumps({"workers": [{"t3_thread": "t"}]}))
    w.look()
    w.later(131 * 60)
    w.look("--wake", "--bucket", str(bucket))
    check("one message in one run, for the older one", (["lost-run:next-time", "past-limit:woken"], 1), (sorted(f"{row[0]}:{row[1]}" for row in w.rows), len(w.calls())))


@case("the shortest limit")
def _(w):
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "job", "awaited": True})
    w.look()
    w.later(61)
    check("90 seconds pass before any message", ("past-limit:wait", []), (w.look("--wake", "--limit-minutes", "1"), w.calls()))
    w.later(30)
    check("then it is sent", ("past-limit:woken", 1), (w.look("--wake", "--limit-minutes", "1"), len(w.calls())))


@case("state that breaks during the sends")
def _(w):
    w.cut("a", "b")
    (box / "act").write_text(f"""python3 -I -c 'import sqlite3, sys
sqlite3.connect(sys.argv[1]).execute("DROP TABLE {P}subagents")' '{w.path}'
""")
    w.look("--wake")
    check("exit 3, and the list still says who got a message", (3, {"a": "woken", "b": "wake"}, 1), (w.rc, {row[2]: row[1] for row in w.rows}, len(w.calls())))


@case("a parent as lead")
def _(w):
    w.thread("lead")
    w.turn("lead", status="running")
    w.thread("done", settledOverride="settled")
    w.lost(awaited=False, child={"parent": "lead"}, fork={"parent": "lead", "relation": "fork"}, orphan={"parent": "done"})
    w.child("lead", "child", "completed", "delivered")
    w.look("--wake")
    check("an open parent is a lead; a fork's origin and a settled parent are not", {"child": "woken", "fork": "no-lead", "orphan": "no-lead"},
          {row[2]: row[1] for row in w.rows})


@case("a question between look and send")
def _(w):
    w.cut("a", "b", "c")
    (box / "act").write_text(f"""python3 -I -c 'import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("INSERT OR REPLACE INTO {P}runtime_requests VALUES (?, ?, ?, ?, ?)", ("q", "b", "user_input", "pending", "2099"))
db.execute("UPDATE {P}threads SET payload_json = json_set(payload_json, ?, ?) WHERE thread_id = ?", ("$.settledOverride", "settled", "c"))
db.commit()' '{w.path}'
""")
    w.look("--wake")
    check("each thread is read again right before its message", ({"a": "woken", "b": "open-question", "c": "changed"}, 1),
          ({row[2]: row[1] for row in w.rows}, len(w.calls())))


@case("killed between claim and send")
def _(w):
    w.cut()
    (box / "act").write_text("kill -9 $PPID\n")
    w.look("--wake")
    check("the script was killed", (-9, 1), (w.rc, len(w.calls())))
    (box / "act").unlink()
    check("its message is never sent a second time, and the row says so", ("cut-off:unknown-if-woken", 1, 1),
          (w.look("--wake"), w.rc, len(w.calls())))


@case("a send that fails")
def _(w):
    w.cut()
    (box / "act").write_text("echo 'WRITE_STATE: none' >&2; exit 1\n")
    check("a send that surely failed", ("cut-off:could-not-wake", 1), (w.look("--wake"), w.rc))
    check("is tried again", ("cut-off:wake", 0), (w.look(), w.rc))
    (box / "act").write_text("echo 't3-send: thread show failed' >&2; exit 1\n")
    w.look("--wake")
    w.look("--wake")
    check("three times at most", ("cut-off:could-not-wake", 3), (w.look("--wake"), len(w.calls())))


@case("a send of unknown fate")
def _(w):
    w.cut()
    (box / "act").write_text("echo 't3-send: x' >&2; echo 'WRITE_STATE: unknown' >&2; exit 1\n")
    check("is not repeated", ("cut-off:unknown-if-woken", 1, "cut-off:unknown-if-woken", 1), (w.look("--wake"), w.rc, w.look("--wake"), len(w.calls())))


@case("many at once")
def _(w):
    w.cut(*(f"t{n:02}" for n in range(23)))
    sent = []
    for _ in range(3):
        w.look("--wake")
        sent.append((len(w.calls()), w.out.count("next-time")))
    check("ten per run, every thread once", ([(10, 13), (20, 3), (23, 0)], 23), (sent, len({call.split()[-2] for call in w.calls()})))


@case("state that cannot be read")
def _(w):
    def unreadable(name):
        w.look("--wake")
        check(f"{name}: exit 3, no list, a reason, no message", (3, "", 1, []), (w.rc, w.out, w.err.count("lost-runs: "), w.calls()))
    w.cut()
    good = w.path.read_bytes() if not w.db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0] else b""
    w.db.close()
    for sql in [f"DROP INDEX {P}{name}" for name in ("threads_project_settled_idx", "runs_thread_ordinal_idx", "provider_threads_thread_idx",
                                                      "runtime_requests_thread_status_idx", "turn_items_thread_type_idx",
                                                      "subagents_thread_idx", "subagents_child_thread_idx")] + [
            f"DROP TABLE {P}provider_sessions", "DROP TABLE orchestration_v2_effect_outbox", f"UPDATE {P}threads SET payload_json = 'x'",
            "DELETE FROM projection_projects"]:
        w.path.write_bytes(good)
        db = sqlite3.connect(w.path)
        db.execute(sql)
        db.commit()
        db.close()
        unreadable(sql.replace(P, ""))
    w.path.write_text("not a database")
    unreadable("a damaged file")
    w.path.unlink()
    unreadable("no file")
    w.path.write_bytes(good)
    check("the same state whole again: the thread is woken", "cut-off:woken", w.look("--wake"))
    (w.record() / "ledger.jsonl").write_text("{")
    (box / "calls").unlink()
    unreadable("a damaged ledger")


@case("one look at a time")
def _(w):
    w.cut()
    holder = subprocess.Popen([sys.executable, "-I", "-c", "import fcntl, sys; f = open(sys.argv[1], 'a'); fcntl.flock(f, fcntl.LOCK_EX); print(flush=True); sys.stdin.read()",
                               str(w.record() / "lock")], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    holder.stdout.readline()
    w.look("--wake")
    check("a second look at the same time stops", (3, "", []), (w.rc, w.out, w.calls()))
    holder.communicate()
    check("and goes on once the first has ended", "cut-off:woken", w.look("--wake"))


@case("approval: found")
def _(w):
    w.family("kid")
    w.approval("kid", minutes=4)
    check("no row before five minutes", ("", 0), (w.look("--wake"), w.rc))
    w.approval("kid", minutes=6)
    asked = w.db.execute(f"SELECT created_at FROM {P}runtime_requests").fetchone()[0]
    check("from five minutes on a row, and listing alone sends nothing", ("approval:wake", 0, []), (w.look(), w.rc, w.calls()))
    check("it names the child, its parent, the request and since when", [["approval", "wake", "kid", "lead", "request-1", asked[:19] + "Z"]], w.rows)


@case("approval: the parent is told")
def _(w):
    w.family("kid")
    w.approval("kid", kind="file-change")
    asked = w.db.execute(f"SELECT created_at FROM {P}runtime_requests").fetchone()[0]
    before = "\n".join(w.db.iterdump())
    check("one look is enough", ("approval:woken", 0), (w.look("--wake"), w.rc))
    check("one message, to the parent, refused when it is settled", (1, True, True),
          (len(w.calls()), w.calls()[:1] != [] and w.calls()[0].startswith("--idempotency-key lost-runs:"), "".join(w.calls()).endswith(" --refuse-settled lead -")))
    said = "".join(w.messages())
    check("it names the child, its task, the kind, since when and the way to end it", [True] * 5,
          [word in said for word in ("thread kid ", "(task lead-kid)", "file-change", f"since {asked[:19]}Z", "task_cancel")])
    check("T3's data is unchanged", True, before == "\n".join(w.db.iterdump()))


@case("approval: once per request")
def _(w):
    w.family("kid")
    w.approval("kid")
    w.look("--wake")
    check("a later run does not tell it again", ("approval:already-woken", 1), (w.look("--wake"), len(w.calls())))
    w.approval("kid", status="resolved")
    w.approval("kid", "request-2")
    check("a second request of the same child is a new one", ("approval:woken", "request-2", 2),
          (w.look("--wake"), "".join(row[4] for row in w.rows), len(w.calls())))
    w.approval("kid", "request-3", minutes=7)
    check("two open requests are two rows, and only the new one is told", ({"request-2": "already-woken", "request-3": "woken"}, 3),
          (w.look("--wake") and {row[4]: row[1] for row in w.rows}, len(w.calls())))


@case("approval: not reported")
def _(w):
    w.family("works", "answered", "asks", "control")
    w.turn("works", status="running", start=600)
    w.approval("answered", "a", minutes=30, status="resolved")
    w.approval("asks", "b", minutes=30, kind="user_input")
    w.thread("person")
    w.thread("fork", parent="lead", relation="fork")
    for tid in ("person", "fork"):
        w.turn(tid, status="running")
        w.approval(tid, "for-" + tid, minutes=30)
    w.approval("control", "c")
    w.look("--wake")
    check("a working child, an answered request, a question, a person's thread and a fork give no row", ({"control": "approval:woken"}, 1), (w.verdicts(), len(w.calls())))


NO_ACT = {
    "parent-settled": lambda w, t: w.change(t, settledOverride="settled"),
    "parent-settled, by T3": lambda w, t: w.change(t, settledAt=ago(1)),
    "parent-archived": lambda w, t: w.db.execute(f"UPDATE {P}threads SET archived_at = 'x' WHERE thread_id = ?", (t,)),
    "parent-snoozed": lambda w, t: w.change(t, snoozedUntil=ago(-60)),
    "parent-asks": lambda w, t: w.question(t),
    "parent-asks, for an approval": lambda w, t: w.question(t, kind="command"),
    "parent-asks, expired question this turn": lambda w, t: w.question(t, "expired"),
    "parent-asks, cancelled input this turn": lambda w, t: w.item(t, "user_input_request", "cancelled"),
    "parent-stopped": lambda w, t: w.turn(t, status="interrupted"),
    "parent-stopped, by a request": lambda w, t: w.item(t, "run_interrupt_request", "completed"),
    "parent-asks, for a sign-in": lambda w, t: w.list(t, LOGIN),
    "parent-asks, for a secret": lambda w, t: w.item(t, "secret_request", "waiting", secretStatus="pending"),
}


@case("approval: a parent that cannot act")
def _(w):
    for n, reason in enumerate(NO_ACT):
        w.family(f"kid{n}", parent=f"lead{n}")
        w.approval(f"kid{n}", f"request-{n}")
        NO_ACT[reason](w, f"lead{n}")
    w.family("control")
    w.question("lead", "expired", minutes=30)
    w.approval("control", "c")
    w.look("--wake")
    for n, reason in enumerate(NO_ACT):
        check(f"{reason}: only listed, with the reason", "approval:" + reason.split(",")[0], w.verdicts().get(f"kid{n}"))
    check("only the parent that can act is told", ("approval:woken", 1, True),
          (w.verdicts().get("control"), len(w.calls()), "".join(w.calls()).endswith(" lead -")))


@case("approval: the parent has a pending request that asks no person")
def _(w):
    w.family("kid")
    w.approval("kid")
    for kind in ("dynamic_tool_call", "auth_refresh"):
        w.question("lead", kind=kind)
        check(f"a pending {kind} lets the parent hear about the child", "approval:wake", w.look())


@case("approval: the parent waited for a person")
def _(w):
    w.family("kid")
    w.list("lead", LOGIN)
    w.look()
    w.list("lead")
    w.approval("kid")
    check("its sign-in is gone and nobody knows how it ended, so it is not told", (["approval:parent-asks", "lost-run:waits-for-person"], []),
          (sorted(w.look("--wake").split()), w.calls()))
    w.turn("lead", 2, start=0, end=0)
    check("a newer turn lifts it", ("approval:woken", 1), (w.look("--wake"), len(w.calls())))


@case("approval: the child itself gets nothing")
def _(w):
    w.thread("lead")
    w.turn("lead")
    w.lost(kid={"parent": "lead"})
    w.approval("kid")
    w.look("--wake")
    check("its own lost run is held back by the open request, and the message goes to the parent", (["approval:woken", "lost-run:open-question"], ["lead"]),
          (sorted(f"{row[0]}:{row[1]}" for row in w.rows), [call.split()[-2] for call in w.calls()]))


@case("approval: a parent in its turn")
def _(w):
    w.family("kid")
    w.turn("lead", status="running")
    w.approval("kid")
    check("it is told as well", ("approval:woken", 1), (w.look("--wake"), len(w.calls())))
    w.turn("lead", 2, status="queued", start=1)
    check("while the message waits for the end of that turn, the row says so", ("approval:told-queued", 0, 1), (w.look("--wake"), w.rc, len(w.calls())))
    w.turn("lead", end=0)
    w.turn("lead", 2, status="running", start=0)
    check("once the parent reads it, it counts as told", ("approval:already-woken", 1), (w.look("--wake"), len(w.calls())))


@case("approval: the parent still has an open child")
def _(w):
    w.lost(lead={})
    w.family("kid")
    w.approval("kid", minutes=30)
    w.look("--wake")
    check("the approval message names the parent's loss despite the open child", (1, True),
          (len(w.calls()), "your own background run job" in "".join(w.messages())))
    check("both rows say so", {"lead": "lost-run:woken", "kid": "approval:woken"}, w.verdicts())
    w.turn("lead", 2, start=0, end=0)
    w.child("lead", "kid", "completed")
    w.approval("kid", status="resolved")
    w.look("--wake")
    check("the loss is told once", 1, len(w.calls()))


@case("approval: the parent's loss is not yet due")
def _(w):
    w.thread("chief")
    w.family("kid")
    w.thread("lead", parent="chief")
    w.turn("lead", note=[{"id": "job", "runId": "run-lead-1"}])
    w.approval("kid")
    w.look("--wake")
    check("the approval message is held, so no turn starts", [], w.calls())
    w.later(100)
    w.look("--wake")
    check("one message names the approval and the loss", (1, True, True),
          (len(w.calls()), "task_cancel" in "".join(w.messages()), "your own background run job" in "".join(w.messages())))
    w.look("--wake")
    check("nothing is sent again while the turn is not yet visible", 1, len(w.calls()))
    w.turn("lead", 2, status="running", start=0)
    w.look("--wake")
    check("nor once it shows up late", 1, len(w.calls()))


@case("approval: the parent's session is unclear")
def _(w):
    w.thread("lead")
    w.turn("lead")
    w.list("lead", {"taskId": "job", "awaited": True}, session="stopped")
    w.thread("kid", parent="lead")
    w.turn("kid", status="running")
    w.approval("kid")
    check("only the approval is mentioned", (["approval:woken", "lost-run:session-unclear"], 1, False),
          (sorted(w.look("--wake").split()), len(w.calls()), "Also" in "".join(w.messages())))
    entries = [json.loads(line) for line in (w.record() / "ledger.jsonl").read_text().splitlines()]
    check("only the approval was claimed and sent", [(state, ["approval|kid|-|request-1"]) for state in ("claimed", "sent")],
          [(entry["state"], entry["keys"]) for entry in entries])


@case("approval: beside a cut-off turn of the parent")
def _(w):
    w.thread("lead")
    w.turn("lead", status="failed", error=CLOSED)
    w.thread("kid", parent="lead")
    w.turn("kid", status="running")
    w.child("lead", "kid", "running")
    w.approval("kid", minutes=30)
    for option in ((), ("--wake",)):
        check("the approval waits for the cut-off turn", (["approval:wait", "cut-off:open-child"], []),
              (sorted(w.look(*option).split()), w.calls()))
    w.later(100)
    w.look("--wake")
    check("then one message names both", (1, True, True),
          (len(w.calls()), "task_cancel" in w.messages()[-1], "your turn run-lead-1 was cut off" in w.messages()[-1]))
    w.look()
    check("the turn counts as delivered", "cut-off:already-woken", w.verdicts().get("lead"))


@case("approval: a parent that has to wait takes no place of another")
def _(w):
    w.family("kid")
    w.turn("lead", status="failed", error=CLOSED)
    w.approval("kid", minutes=30)
    for n in range(10):
        w.family(f"kid{n}", parent=f"lead{n}")
        w.approval(f"kid{n}", f"other-{n}")
    w.look("--wake")
    check("the ten others are told in this run", (10, "approval:wait", 0), (len(w.calls()), w.verdicts()["kid"], w.out.count("next-time")))


@case("approval: nothing else is open")
def _(w):
    w.family("kid", "kid2")
    w.approval("kid")
    w.lost(other={})
    w.look("--wake")
    check("another thread's lost run is not named", (True, False), ("task_cancel" in "".join(w.messages()), "Also" in "".join(w.messages())))


@case("approval: a parent that was told and then left")
def _(w):
    w.family("kid")
    w.approval("kid")
    w.look("--wake")
    w.change("lead", settledOverride="settled")
    check("the row still says that it was told", ("approval:already-woken", 1), (w.look("--wake"), len(w.calls())))


@case("approval: a form this script does not know")
def _(w):
    for kind, asked in (("renamed_kind", None), ("command", "2026-12-24T10:00:00"), ("command", "soon")):
        w.family("kid")
        w.approval("kid", kind=kind)
        if asked:
            w.db.execute(f"UPDATE {P}runtime_requests SET created_at = ?", (asked,))
        check(f"{kind} asked at {asked or 'a good time'}: exit 3 and no message", ("", 3, []), (w.look("--wake"), w.rc, w.calls()))
    for kind in ("command", "file-read", "file-change", "mcp-elicitation", "permission"):
        w.approval("kid", kind=kind)
        check(f"{kind} is an approval", "approval:wake", w.look())
    for kind in ("user_input", "dynamic_tool_call", "auth_refresh"):
        w.approval("kid", kind=kind)
        check(f"{kind} is none", ("", 0), (w.look(), w.rc))


@case("approval: two children of one parent")
def _(w):
    w.family("kid1", "kid2")
    w.approval("kid1", "a", minutes=8)
    w.approval("kid2", "b")
    check("both requests reach the parent in one message", ("approval:woken approval:woken", ["lead"], True),
          (w.look("--wake"), [call.split()[-2] for call in w.calls()], all(kid in w.messages()[0] for kid in ("kid1", "kid2"))))
    check("each request counts as delivered", ("approval:already-woken approval:already-woken", 1), (w.look("--wake"), len(w.calls())))


@case("approval: the parent also has a wake due")
def _(w):
    w.lost(lead={})
    w.thread("kid", parent="lead")
    w.turn("kid", status="running")
    w.child("lead", "kid", "running")
    w.approval("kid")
    w.look("--wake")
    check("one message covers the child and the parent's own loss", (1, 1, 1),
          (len(w.calls()), "".join(w.messages()).count("thread kid "), "".join(w.messages()).count("job")))
    w.look("--wake")
    check("neither wake is repeated", ({"lead": "lost-run:already-woken", "kid": "approval:already-woken"}, 1),
          (w.verdicts(), len(w.calls())))


@case("approval: the parent recovers before the send")
def _(w):
    w.family("first", parent="other")
    w.approval("first", "a", minutes=12)
    w.cut("lead")
    w.thread("kid", parent="lead")
    w.turn("kid", status="running")
    w.approval("kid", "b")
    (box / "act").write_text(f"""python3 -I -c 'import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE {P}runs SET status = ? WHERE thread_id = ?", ("completed", "lead"))
db.commit()' '{w.path}'
""")
    w.look("--wake")
    check("a recovered turn is left out of the approval message", (2, True, False),
          (len(w.calls()), "thread kid " in "".join(w.messages()), "Also" in "".join(w.messages())))


@case("approval: answered during the sends")
def _(w):
    w.family("kid1")
    w.family("kid2", parent="other")
    w.approval("kid1", "a", minutes=8)
    w.approval("kid2", "b")
    (box / "act").write_text(f"""python3 -I -c 'import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute("UPDATE {P}runtime_requests SET status = ? WHERE runtime_request_id = ?", ("resolved", "b"))
db.commit()' '{w.path}'
""")
    w.look("--wake")
    check("each request is read again right before its message", ({"kid1": "approval:woken", "kid2": "approval:changed"}, 1), (w.verdicts(), len(w.calls())))


@case("the page: a run still listed after its session ended")
def _(w):
    w.lost()
    w.list("t", {"taskId": "job", "awaited": True}, session="error")
    plain = w.look()
    w.question("t")
    stronger = w.look()
    check("its reason can be a stronger one", ("lost-run:session-unclear", "lost-run:open-question"), (plain, stronger))
    told = " ".join(PAGE.read_text().split()).split("still listed although its session has ended", 1)[1].split(" - ", 1)[0]
    check("the page names both", [True, True], [f"`{line.split(':')[1]}`" in told for line in (plain, stronger)])


@case("the record has a limit")
def _(w):
    w.lost()
    w.look("--wake")
    path = w.record() / "ledger.jsonl"
    sent = path.read_text()
    old = json.dumps({"at": ago(9), "state": "sent", "keys": ["old"]}) + "\n"
    path.write_text(old * 4001 + sent)
    check("the newest message is still remembered", ("lost-run:already-woken", 1), (w.look("--wake"), len(w.calls())))
    check("and the record is cut", 2000, len(path.read_text().splitlines()))
    claim = json.dumps({"at": ago(9), "state": "claimed", "keys": ["unsure"]}) + "\n"
    path.write_text(claim + old * 4001 + sent)
    w.look("--wake")
    check("a send of unknown end is still remembered after the cut", 1, path.read_text().count("unsure"))
    check("and the open claim is kept beside the newest lines", 2001, len(path.read_text().splitlines()))
    damaged = "{\n" + old * 4001 + sent
    path.write_text(damaged)
    w.look("--wake")
    check("a damaged line stops the look before the record is cut", (3, True), (w.rc, path.read_text() == damaged))


@case("report and the chief's word")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.lost(awaited=False)
    out = str(w.home / "report.json")
    check("a thread with no lead is listed", "lost-run:no-lead", w.look("--wake", "--chief-thread", "boss", "--report", out))
    check("and the chief is told", (1, True), (len(w.calls()), w.calls()[0].endswith(" --refuse-settled boss -")))
    check("with the thread and what happened", True, "t: lost-run (no-lead)" in w.messages()[0])
    data = json.loads(Path(out).read_text())
    check("the report names thread, lead and kind", [("lost-run", "t", None)], [(r["kind"], r["thread"], r["lead"]) for r in data["rows"]])
    w.look("--wake", "--chief-thread", "boss")
    check("the chief is told once", 1, len(w.calls()))
    w.db.execute(f"DROP TABLE {P}runtime_requests")
    w.look("--report", out)
    check("state that cannot be read is said in the report", (3, True), (w.rc, json.loads(Path(out).read_text())["error"]))


@case("the chief's word: a thread settled while another message is sent")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.cut("other")
    w.lost(awaited=False)
    settle = f"UPDATE {P}threads SET payload_json = json_set(payload_json, '\\$.settledOverride', 'settled') WHERE thread_id = 't'"
    (box / "act").write_text(f"sqlite3 '{w.path}' \"{settle}\"\n")
    w.look("--wake", "--chief-thread", "boss")
    check("the chief hears nothing about it", ["other"], [call.split()[-2] for call in w.calls()])


@case("the chief's word: a parent whose snooze ends while another message is sent")
def _(w):
    for tid in ("boss", "parent"):
        w.thread(tid)
        w.turn(tid)
    w.cut("other")
    w.change("parent", snoozedUntil=ago(-60))
    w.thread("kid", parent="parent")
    w.turn("kid", status="running")
    w.question("kid", kind="command")
    wake_up = f"UPDATE {P}threads SET payload_json = json_set(payload_json, '\\$.snoozedUntil', NULL) WHERE thread_id = 'parent'"
    (box / "act").write_text(f"sqlite3 '{w.path}' \"{wake_up}\"\n")
    w.look("--wake", "--chief-thread", "boss")
    check("the approval was held by the snooze", "approval:parent-snoozed", w.verdicts().get("kid"))
    check("the chief is not told, the parent can hear it itself", ["other"], [call.split()[-2] for call in w.calls()])
    (box / "act").unlink()
    w.look("--wake", "--chief-thread", "boss")
    check("and the parent does at the next run", "parent", w.calls()[-1].split()[-2])


@case("the chief's word: T3 takes over after a send that failed")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.cut("one", "two")
    takes = "INSERT OR IGNORE INTO orchestration_v2_effect_outbox (effect_id, status) VALUES ('effect:restart-continuation:run-one-1', 'pending')"
    (box / "act").write_text(f"case $recipient in boss) ;; *) sqlite3 '{w.path}' \"{takes}\"; echo 'WRITE_STATE: none' >&2; exit 1 ;; esac\n")
    w.look("--wake", "--chief-thread", "boss")
    check("the chief hears of the one that nobody has, not of the one T3 has", (True, False), ("two: cut-off" in w.messages()[-1], "one: cut-off" in w.messages()[-1]))


@case("the off file made during a run")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.cut("one", "two")
    w.lost(awaited=False)
    off = w.home / "off"
    off.touch()
    w.look("--wake", "--off-file", str(off), "--chief-thread", "boss")
    check("a file that is there right before a send stops it, whatever was due", [], w.calls())
    off.unlink()
    (box / "act").write_text(f"touch '{off}'\n")
    w.look("--wake", "--off-file", str(off), "--chief-thread", "boss")
    check("no further message is begun, to nobody", 1, len(w.calls()))
    check("the sender gets the file too, for the time until it sends, and takes the id only as an id", True, f" --halt-if-exists {off} --exact-id " in w.calls()[0])
    off.unlink()
    (box / "act").unlink()
    w.look("--wake", "--off-file", str(off), "--chief-thread", "boss")
    check("without the file the rest goes out", ["boss", "one", "two"], sorted(call.split()[-2] for call in w.calls()))


@case("the off file stops the same message again and again")
def _(w):
    w.cut()
    off = w.home / "off"
    (box / "act").write_text(f"touch '{off}'; echo 't3-send: halted' >&2; exit 9\n")
    for _ in range(4):
        off.unlink(missing_ok=True)
        said = w.look("--wake", "--off-file", str(off))
    check("a send that the file stopped is no failed one", ("cut-off:next-time", 0, 4), (said, w.rc, len(w.calls())))
    off.unlink(missing_ok=True)
    (box / "act").unlink()
    check("without the file it goes out", ("cut-off:woken", 5), (w.look("--wake", "--off-file", str(off)), len(w.calls())))


@case("a project named by a folder inside it")
def _(w):
    w.cut()
    w.look("--wake", project=TOP / "repo/scripts")
    check("the sender gets T3's own id of the project", ["p"], (box / "projects").read_text().split())


@case("the chief's word keeps the limits of a run")
def _(w):
    w.cut("boss")
    w.lost(awaited=False)
    w.look("--wake", "--chief-thread", "boss")
    check("a chief that was just woken gets no second message in the same run", 1, len(w.calls()))
    w.look("--wake", "--chief-thread", "boss")
    check("it is told at the next run", (2, True), (len(w.calls()), "t: lost-run (no-lead)" in w.messages()[-1]))


@case("the chief's word is no eleventh message")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.cut(*(f"t{n:02}" for n in range(10)))
    w.lost(awaited=False)
    w.look("--wake", "--chief-thread", "boss")
    check("ten in the first run", 10, len(w.calls()))
    w.look("--wake", "--chief-thread", "boss")
    check("the chief at the next", (11, "boss"), (len(w.calls()), w.calls()[-1].split()[-2]))


@case("a run listed after its session ended is shown and told")
def _(w):
    w.thread("boss")
    w.turn("boss")
    w.thread("t")
    w.turn("t")
    w.list("t", {"taskId": "job"}, session="stopped")
    out = str(w.home / "report.json")
    check("it is only listed", "lost-run:session-unclear", w.look("--wake", "--chief-thread", "boss", "--report", out))
    check("the report holds it with what it waited for", [("t", ["job"])], [(r["thread"], r["ids"]) for r in json.loads(Path(out).read_text())["rows"]])
    check("and the chief is told", (1, True), (len(w.calls()), "t: lost-run (session-unclear)" in "".join(w.messages())))


@case("arguments")
def _(w):
    for wrong in (["--limit-minutes", "0"], ["--limit-minutes", "x"], ["--bucket", "/nowhere/at/all"], ["--wak"], ["more"]):
        w.look(*wrong)
        check(f"wrong arguments {wrong}: exit 2", 2, w.rc)


print(f"test-lost-runs: {fails} failed" if fails else "test-lost-runs: no case has this name" if not ran else "test-lost-runs: all passed")
sys.exit(1 if fails or not ran else 0)
PY
