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
        if (isinstance(row, dict) and type(row.get("complete")) is int
                and type(row.get("attempt", 0)) is int and type(row.get("missed", 0)) is int
                and (row.get("state") != "found" or type(row.get("count")) is int)):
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


def keep(name, row):
    if "report" not in row:
        return
    day = time.strftime("%F", time.gmtime(row.get("attempt", 0)))
    save(STATE / f"{name}.missed-{day}.json", row)
    for old in sorted(STATE.glob(name + ".missed-*.json"))[:-3]:
        old.unlink()


def notice(name, path, row, now):
    worker = "audit-" + name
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
    return args


def deliver(name, args):
    env = dict(os.environ, CADENCE_ALERT_SEND_CMD=str(HERE / "chief-alert.sh"),
               CADENCE_ALERT_EXIT_ON_SEND_FAIL="1",
               CADENCE_ALERT_SEND_FAILED_MARK=str(STATE / (name + ".unsent")))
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
                fcntl.flock(lock, fcntl.LOCK_EX | (0 if run else fcntl.LOCK_NB))
            except BlockingIOError:
                continue
            row = read(path)
            now = int(time.time())
            if run and row.get("attempt", 0) // DAY != now // DAY:
                missed = row.get("missed", 0)
                if path.exists():
                    before = notice(name, path, row, now)
                    if before[0] == "fail" and not deliver(name, before):
                        missed += 1
                        keep(name, row)
                row = scan(worker, row, now)
                if missed:
                    row["missed"] = missed
                save(path, row)
            elif not path.exists():
                save(path, row)
            if row.get("missed") and deliver(name, [
                    "fail", "audit-" + name, f'warnings nobody received from {row["missed"]} daily checks',
                    str(STATE / (name + ".missed-*.json")), "daily station audit", "review the kept reports"]):
                del row["missed"]
                save(path, row)
            if not deliver(name, notice(name, path, row, now)) or "missed" in row:
                print(name + ": chief delivery pending", file=sys.stderr)
                failed = True
    return int(failed)


if __name__ == "__main__":
    if sys.argv[1:] not in (["--run"], ["--watch"]):
        sys.exit("usage: nightly.py --run | --watch")
    sys.exit(main(sys.argv[1] == "--run"))
