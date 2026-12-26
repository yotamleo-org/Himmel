#!/usr/bin/env python3
"""Doctor's daily station audits. --watch only checks freshness and retries notices."""
import fcntl
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
STATE = Path.home() / ".himmel/state/station-checks/nightly"
DAY = 86400
WORKERS = ("dropped-work.py", "own-limits.py", "fleet-report.py")


def read(path):
    try:
        row = json.loads(path.read_text())
        if isinstance(row, dict) and type(row.get("complete")) is int:
            return row
    except (OSError, ValueError):
        pass
    return {"complete": 0}


def save(path, row):
    with tempfile.NamedTemporaryFile("w", dir=STATE, delete=False) as out:
        json.dump(row, out)
        out.write("\n")
    os.replace(out.name, path)


def scan(worker, old, now):
    row = {"complete": old["complete"], "attempt": now, "state": "incomplete",
           "last_count": old.get("last_count")}
    if "report" in old:
        row["report"] = old["report"]
    try:
        proc = sp.run([sys.executable, worker], cwd=REPO, stdin=sp.DEVNULL,
                      capture_output=True, timeout=3600)
        data = json.loads(proc.stdout)
        count = data["count"]
        if type(count) is not int or count < 0:
            return row
        row.update(count=count, report=data)
        if proc.returncode == int(count > 0) and data.get("complete") is True:
            row.update(complete=now, state="found" if count else "ok",
                       previous=old.get("last_count"), last_count=count)
    except (OSError, sp.TimeoutExpired, ValueError, TypeError, KeyError):
        pass
    return row


def deliver(name, path, row, now):
    worker = "audit-" + name
    env = dict(os.environ, CADENCE_ALERT_SEND_CMD=str(HERE / "chief-alert.sh"),
               CADENCE_ALERT_EXIT_ON_SEND_FAIL="1",
               CADENCE_ALERT_SEND_FAILED_MARK=str(STATE / (name + ".unsent")))
    args = ["clear", worker]
    age = now - row["complete"]
    if not 0 <= age < 2 * DAY or row.get("state") != "ok":
        reason = "no complete run in two days" if not 0 <= age < 2 * DAY else "read incomplete"
        if row.get("state") == "found" and 0 <= age < 2 * DAY:
            reason = f'{row["count"]} findings'
        if row.get("state") == "incomplete":
            reason += " (last attempt incomplete)"
        if row.get("state") == "found":
            reason += " on " + time.strftime("%F", time.gmtime(row["complete"]))
        args = ["fail", worker, reason, str(path), "daily station audit", "review the private report"]
    result = sp.run(["bash", HERE.parent / "luna/cadence-alert.sh", *args], env=env, cwd=REPO)
    return result.returncode == 0


def main(run):
    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True)
    failed = False
    for filename in WORKERS:
        worker = HERE / filename
        name = worker.stem
        path = STATE / (name + ".json")
        if not worker.exists() and not path.exists():
            continue
        with (STATE / (name + ".lock")).open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            row = read(path)
            now = int(time.time())
            if run and row.get("attempt", 0) // DAY != now // DAY:
                if row["complete"] and now - row["complete"] >= 2 * DAY:
                    deliver(name, path, row, now)
                row = scan(worker, row, now)
                save(path, row)
            elif not path.exists():
                save(path, row)
            if not deliver(name, path, row, now):
                print(name + ": chief delivery pending", file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    if sys.argv[1:] not in (["--run"], ["--watch"]):
        sys.exit("usage: nightly.py --run | --watch")
    sys.exit(main(sys.argv[1] == "--run"))
