#!/usr/bin/env bash
set -eu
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
CREATE TABLE orchestration_v2_projection_provider_turns(thread_id, provider_thread_id, completed_at, payload_json);
CREATE TABLE orchestration_v2_projection_messages(message_id, thread_id, role, created_at, payload_json);
""")
db.execute("INSERT INTO projection_projects VALUES(1,?,NULL)", (str(root),))
stamp = "2025-01-01T09:00:00Z"
for i, driver in enumerate(("claudeAgent", "codex", "codex")):
    db.execute("INSERT INTO orchestration_v2_projection_threads VALUES(?,1,?)", (i, ("builder", "chief", "sample")[i]))
    db.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES(?,?,?)",
               (i, driver, json.dumps({"nativeThreadRef":{"nativeId":"session"}})))
    usage = {"inputTokens":12, "cachedInputTokens":8, "outputTokens":2, "usageStatus":"complete"}
    db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES(?,?,?,?)",
               (i, i, stamp, json.dumps({"turnTokenUsage":usage})))
db.execute("INSERT INTO orchestration_v2_projection_messages VALUES(1,2,'user',?,?)",
           (stamp, json.dumps({"text":"ROUTE: reader\nPRIVATE_BRIEF"})))
db.commit()
db.close()

def call(key, output, day=1, copy=False):
    return json.dumps({"type":"assistant", "timestamp":stamp.replace("01T", f"0{day}T"),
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
    out.write(call("second", 6)[20:] + call("fourth", 4, day=3))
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
Path(".t3/userdata/statev2.sqlite").unlink()
git("update-ref", "-d", "refs/remotes/origin/main")
Path("records").rename("away")
bad = run(days=2)
assert set(bad["missing"]) >= {"T3", "origin/main", "recordings"}, bad
assert not bad["complete"] and bad["tokens_per_merge"] is None
PY
