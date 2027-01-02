#!/usr/bin/env bash
set -uo pipefail
exec python3 -I - "$(dirname "$0")" <<'PY'
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess as sp
import sys
import tempfile

here = Path(sys.argv[1]).resolve()
scratch = Path(os.environ.get("HIMMEL_TMP_ROOT", Path.home() / "himmel_tmp"))
scratch.mkdir(parents=True, exist_ok=True)
tmp = tempfile.TemporaryDirectory(dir=scratch)
root = Path(tmp.name).resolve()
os.chdir(root)
env = dict(HOME=str(root), PATH=os.environ["PATH"], PYTHONPATH=str(root), TMPDIR=str(root))
for folder in ("scripts/audits", "scripts/luna", ".himmel", ".t3/userdata", "records"):
    Path(folder).mkdir(parents=True)
for script in ("nightly.py", "fleet-report.py"):
    if (here / script).exists():
        shutil.copy(here / script, "scripts/audits")
Path("scripts/luna/cadence-alert.sh").write_text("exit 0\n")
Path("sitecustomize.py").write_text("""
import os, time
os.getloadavg = lambda: (int(os.environ['LOAD']), 0, 0)
time.time = lambda: 1735776000 + int(os.environ['DAYS']) * 86400
""")
settings = Path(".himmel/fleet-report.json")
settings.write_text(json.dumps({"sources": ["~/records"]}))
state = Path(".himmel/state/fleet-report")
nightly = Path(".himmel/state/station-checks/nightly/fleet-report.json")

def git(*args):
    sp.run(["git", *args], env=dict(env, GIT_COMMITTER_DATE="2025-01-01T10:00:00Z"), check=True)

git("init", "-q")
for n in (1, 2):
    git("-c", "user.name=example", "-c", "user.email=a@example.invalid", "commit", "-qm", f"change {n}", "--allow-empty")
git("update-ref", "refs/remotes/origin/main", "HEAD")
db = sqlite3.connect(".t3/userdata/statev2.sqlite")
db.executescript("""
CREATE TABLE projection_projects(project_id, workspace_root, deleted_at);
CREATE TABLE orchestration_v2_projection_threads(thread_id, project_id, title);
CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id, driver, payload_json);
CREATE TABLE orchestration_v2_projection_provider_turns(thread_id, provider_thread_id, started_at, completed_at, status, payload_json);
CREATE TABLE orchestration_v2_projection_messages(message_id, thread_id, role, created_at, payload_json);
""")
db.execute("INSERT INTO projection_projects VALUES(1,?,NULL)", (str(root),))
stamp = "2025-01-01T09:00:00Z"
for i, driver in enumerate(("claudeAgent", "codex", "codex")):
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES(?,1,?)", (i, ("builder", "chief", "sample")[i]))
    db.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES(?,?,?)",
               (i, driver, json.dumps({"nativeThreadRef":{"nativeId":"session"}})))
    usage = {"inputTokens":12, "cachedInputTokens":8, "outputTokens":2, "usageStatus":"complete"}
    db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES(?,?,?,?,'completed',?)",
               (i, i, stamp, stamp, json.dumps({"turnTokenUsage":usage})))
db.execute("INSERT INTO orchestration_v2_projection_messages VALUES(1,2,'user',?,?)",
           (stamp, json.dumps({"text":"ROUTE: reader\nPRIVATE_BRIEF"})))
db.commit()
db.close()

def call(key, output, day=1, copy=False):
    return json.dumps({"type":"assistant", "timestamp":stamp.replace("01T", f"{day:02d}T"),
                       "sessionId":"session", "forkedFrom":"old" if copy else None,
                       "message":{"id":key, "content":"PRIVATE_ANSWER", "usage":{
                           "input_tokens":3, "output_tokens":output, "cache_read_input_tokens":9,
                           "cache_creation_input_tokens":2}}}) + "\n"

def brief(role):
    return json.dumps({"type":"user", "message":{"content":[{"text":"ROUTE: " + role + "\nPRIVATE_REQUEST"}]}}) + "\n"

original = Path("records/original.jsonl")
original.write_text(brief("build") + call("first", 2) + call("second", 6)[:20])
Path("records/copy.jsonl").write_text(brief("judge") + call("first", 2, copy=True))

def run(days=0, busy=False, scheduled=False):
    cmd = ["nightly.py", "--run"] if scheduled else ["fleet-report.py"]
    result = sp.run([sys.executable, "scripts/audits/" + cmd[0], *cmd[1:]], capture_output=True,
                    env=dict(env, LOAD="99999" if busy else "0", DAYS=str(days)))
    assert not result.stderr and b"PRIVATE_" not in result.stdout, result.returncode
    if scheduled:
        assert result.returncode == 0
        assert nightly.exists(), "daily audit produced no usage report"
        return json.loads(nightly.read_text())["report"]
    row = json.loads(result.stdout)
    assert result.returncode == (0 if row["complete"] else 2), row
    return row

assert "busy" in run(days=-1, busy=True, scheduled=True)["missing"]
assert not list(state.glob("*.json"))
with sqlite3.connect(state / "counts.sqlite") as cache:
    assert not cache.execute("SELECT 1 FROM files").fetchone()
partial = run(scheduled=True)
assert (state / "2024-12-31.json").exists()
assert partial["calls"] == 1 and "unfinished line" in partial["missing"], partial
Path("records/restart.jsonl").write_text(brief("build") + call("first", 2) + call("third", 4, day=2))
assert run() == partial
empty = run(days=1, scheduled=True)
assert empty["complete"] and empty["merges"] == 0 and empty["tokens_per_merge"] is None and empty["calls"] == 1, empty
with original.open("a") as out:
    out.write(call("second", 6)[20:] + call("fourth", 4, day=3).replace("09:00", "23:59"))
later = run(days=2, scheduled=True)
assert later["complete"] and later["tokens"]["build"] == 18, later
row = json.loads((state / "2025-01-01.json").read_text())
assert row["complete"] and row["calls"] == 2 and row["merges"] == 2, row
assert row["tokens"] == {"build":36, "coordinate":14, "judge":14, "other":0}, row
assert row["tokens_per_merge"] == {"build":18, "coordinate":7, "judge":7, "other":0}, row
assert run(days=2) == later
assert b"PRIVATE_" not in nightly.read_bytes()
print(json.dumps(row, sort_keys=True))
for file in state.iterdir():
    assert b"PRIVATE_" not in file.read_bytes()
db = sqlite3.connect(".t3/userdata/statev2.sqlite")
db.execute("UPDATE orchestration_v2_projection_provider_turns SET completed_at='2025-01-03T08:00:00Z', payload_json='{}' WHERE thread_id=2")
db.commit()
db.close()
assert "T3 usage" in run(days=2)["missing"]
failures = []
def check(ok, case):
    if not ok:
        failures.append(case)

def saved(day):
    return json.loads((state / f"2025-01-{day:02d}.json").read_text())

db = sqlite3.connect(".t3/userdata/statev2.sqlite")
db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES(0,0,?,?,'completed',?)",
           ("2025-01-03T23:58:00Z", "2025-01-04T00:01:00Z", json.dumps({"turnTokenUsage":usage})))
for status in ("cancelled", "failed", "interrupted"):
    db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES(1,1,NULL,?,?,'{}')",
               ("2025-01-05T12:00:00Z", status))
db.commit()
db.close()
midnight = run(days=3)
check(midnight["complete"] and midnight["calls"] == 0, "midnight")
db = sqlite3.connect(".t3/userdata/statev2.sqlite")
db.execute("UPDATE orchestration_v2_projection_provider_turns SET started_at='2025-01-04T00:00:00Z' WHERE thread_id=0")
db.commit()
db.close()
assert "Claude recording" in run(days=3)["missing"]
check(run(days=4)["complete"], "unfinished turns")
check(run(days=5)["complete"], "quiet day")
extra = Path("records/extra.jsonl")
Path("records/unknown.jsonl").write_text(call("unknown", 1, 7))
unknown = run(days=6)
check(unknown["complete"] and unknown["tokens"]["other"] == 15, "unclassified")
tail = call("late", 3, 8)
extra.write_text('{"type":"user","isMeta":true,"message":{"content":"context"}}\n' + brief("judge")
                 + call("judge", 2, 8) + tail[:10])
first = run(days=7)
check(first["tokens"]["judge"] == 16, "metadata")
with extra.open("a") as out:
    out.write(tail[10:20])
check("unfinished line" in run(days=8)["missing"], "growing tail")
next_line = call("next", 2, 10)
with extra.open("a") as out:
    out.write(tail[20:] + next_line[:12])
check("unfinished line" in run(days=9)["missing"] and saved(8)["complete"] and saved(8)["calls"] == 2
      and saved(9)["complete"],
      "new tail")
with extra.open("a") as out:
    out.write(next_line[12:] + call("bad", -1, 11))
check("recording data" in run(days=10)["missing"] and saved(10)["complete"], "later error")
Path("records/notice.jsonl").write_text('{"type":"assistant","timestamp":"2025-01-12T12:00:00Z","message":{}}\n')
check("recording data" not in run(days=11)["missing"], "no usage")

def append(path, day, text):
    with path.open("a") as out:
        out.write(text)
    written = 1735689600 + (day - 1) * 86400 + 3600
    os.utime(path, (written, written))

lines = Path("records/lines.jsonl")
delayed = call("delayed", 5, 13)
append(lines, 13, delayed[:20])
assert "busy" in run(days=12, busy=True)["missing"]
caught_up = run(days=13)
check(saved(13)["missing"] == ["unfinished line"] and caught_up["complete"], "catch-up day")
append(lines, 15, delayed[20:])
run(days=14)
check(saved(13)["complete"] and saved(13)["calls"] == 1, "catch-up repair")

append(lines, 16, "broken JSON\n")
broken = run(days=15)
assert broken["missing"] == ["recording data"] and run(days=15) == broken
append(lines, 17, call("after", 2, 17))
after = run(days=16)
check(after["complete"] and after["calls"] == 1 and saved(16) == broken, "bad line charged again")

undated = json.loads(call("undated", 3, 22))
del undated["timestamp"]
for day, line in ((19, "broken JSON\n"), (22, json.dumps(undated) + "\n")):
    path = Path(f"records/late-{day}.jsonl")
    append(path, day, line[:3])
    assert "unfinished line" in run(days=day - 1)["missing"]
    append(path, day + 1, line[3:])
    finished = run(days=day)
    check(saved(day)["missing"] == ["recording data"] and finished["complete"], f"undated day {day}")
assert not failures, failures
Path(".t3/userdata/statev2.sqlite").unlink()
git("update-ref", "-d", "refs/remotes/origin/main")
Path("records").rename("away")
bad = run(days=22)
assert set(bad["missing"]) >= {"T3", "origin/main", "recordings"}, bad
assert not bad["complete"] and bad["tokens_per_merge"] is None

Path("later/scripts/audits").mkdir(parents=True)
Path("later/scripts/luna").mkdir()
shutil.copy(here / "nightly.py", "later/scripts/audits")
Path("later/scripts/luna/cadence-alert.sh").write_text('printf "%s\\n" "$*" >> "$HOME/rings"\n')
Path("later/scripts/audits/fleet-report.py").write_text("""
import json, os, sys
from pathlib import Path
with (Path.home() / "asked").open("a") as out:
    out.write("x")
busy = os.environ["LOAD"] != "0"
print(json.dumps(dict(count=0, complete=not busy, missing=["busy"] if busy else [])))
sys.exit(2 if busy else 0)
""")
Path("home").mkdir()
Path("sitecustomize.py").write_text("import os, time\ntime.time = lambda: 1735776000 + int(os.environ['HOURS']) * 3600\n")

def audit(how, hours, busy):
    for name in ("rings", "asked"):
        Path("home", name).unlink(missing_ok=True)
    sp.run([sys.executable, "later/scripts/audits/nightly.py", how], check=True,
           env=dict(env, HOME=str(root / "home"), LOAD="1" if busy else "0", HOURS=str(hours)))
    return [Path("home", name).read_text().strip() if Path("home", name).exists() else "" for name in ("rings", "asked")]

audit("--run", 0, False)
rings, asked = audit("--run", 24, True)
assert asked == "x" and not rings, "a busy computer rings: " + rings
assert audit("--watch", 24, True) == ["", ""], "asked again at once"
assert audit("--watch", 25, True) == ["", "x"], "not asked again after an hour"
rings, asked = audit("--watch", 26, False)
assert asked == "x" and rings.startswith("clear "), "the report is not made later the same day"
assert audit("--watch", 28, False)[1] == "", "a finished report is made again"
audit("--run", 48, True)
rings, asked = audit("--watch", 75, True)
assert "no complete run in two days" in rings, "two days without a report do not ring: " + rings
PY
