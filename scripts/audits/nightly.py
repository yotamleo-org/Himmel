#!/usr/bin/env python3
"""Doctor's daily station audits. --watch checks freshness, retries notices and, once an hour, a report the computer was too busy for."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess as sp
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
STATE = Path.home() / ".himmel/state/station-checks/nightly"
DAY = 86400
RETRY = 3600
WORKERS = ("dropped-work.py", "own-limits.py", "fleet-report.py")


def read(path):
    try:
        row = json.loads(path.read_text())
        if (isinstance(row, dict) and type(row.get("complete")) is int
                and type(row.get("attempt", 0)) is int and type(row.get("missed", 0)) is int
                and (row.get("state") != "found" or type(row.get("count")) is int)):
            return row
    except (FileNotFoundError, ValueError):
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
            state = "unset" if data.get("setup") is False else "found" if count else "ok"
            row.update(complete=now, state=state, previous=old.get("last_count"), last_count=count)
        elif data.get("missing") == ["busy"]:
            row["state"] = "busy"
    except (OSError, sp.TimeoutExpired, ValueError, TypeError, KeyError):
        pass
    return row


def keep(name, row):
    day = time.strftime("%F", time.gmtime(row.get("attempt", 0)))
    kept = STATE / f"{name}.missed-{day}.json"
    report = row.get("report")
    full = report.get("all") if isinstance(report, dict) else None
    if isinstance(full, str) and os.path.isfile(full):
        shutil.copyfile(full, kept.with_suffix(".txt"))
        row = {**row, "report": {**report, "all": str(kept.with_suffix(".txt"))}}
    save(kept, row)
    for old in sorted(STATE.glob(name + ".missed-*.json"))[:-3]:
        old.unlink()
        old.with_suffix(".txt").unlink(missing_ok=True)


def fail(name, reason, day, log, todo):
    stamp = time.strftime("%F", time.gmtime(day))
    return ["fail", "audit-" + name, f"{reason} on {stamp}", str(log), "daily station audit", todo]


def new_findings(report):
    kinds = report.get("kinds") if isinstance(report, dict) else None
    if not isinstance(kinds, dict):
        return ""
    total, parts = 0, []
    for kind in ("working copies", "missing work", "unowned", "stalled", "unreferenced commits"):
        group = kinds.get(kind)
        n = group.get("new") if isinstance(group, dict) else None
        if type(n) is not int or n < 0:
            return ""
        total += n
        if n:
            parts.append(f"{n} {kind}")
    return f", {total} new" + (": " + ", ".join(parts) if parts else "")


def notice(name, path, row, now):
    stale = not 0 <= now - row["complete"] < 2 * DAY
    state = row.get("state")
    if not stale and state in ("ok", "unset"):
        return ["clear", "audit-" + name]
    if not stale and state == "busy":
        return None
    reason = "read incomplete"
    if stale:
        reason = "no complete run in two days"
    elif state == "found":
        reason = f'{row["count"]} findings'
        if name == "dropped-work":
            reason += new_findings(row.get("report"))
    return fail(name, reason, now if stale else row.get("attempt", now), path, "review the private report")


def deliver(name, args):
    env = dict(os.environ, CADENCE_ALERT_SEND_CMD=str(HERE / "chief-alert.sh"),
               CADENCE_ALERT_EXIT_ON_SEND_FAIL="1", CADENCE_ALERT_EACH="1",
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
        try:
            if not path.exists() and not (run and worker.exists()):
                continue
            with (STATE / (name + ".lock")).open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | (0 if run else fcntl.LOCK_NB))
                except BlockingIOError:
                    continue
                row = read(path)
                now = int(time.time())
                new_day = run and row.get("attempt", 0) // DAY != now // DAY
                if new_day or (row.get("state") == "busy" and now - row["attempt"] >= RETRY):
                    missed = row.get("missed", 0)
                    if row.get("unsent"):
                        missed += 1
                        keep(name, row)
                    if not new_day:
                        save(path, {**row, "attempt": now})
                    row = scan(worker, row, now)
                    if missed:
                        row["missed"] = missed
                if row.get("missed") and deliver(name, fail(
                        name, f'warnings nobody received from {row["missed"]} daily checks', now,
                        STATE / (name + ".missed-*.json"), "review the kept reports")):
                    del row["missed"]
                note = notice(name, path, row, now)
                row["unsent"] = note is not None and not deliver(name, note)
                save(path, row)
                if row["unsent"] or "missed" in row:
                    print(name + ": chief delivery pending", file=sys.stderr)
                    failed = True
        except OSError as error:
            print(f"{name}: {error}", file=sys.stderr)
            deliver(name, fail(name, "report or lock could not be opened", int(time.time()),
                               path, "check the private state folder"))
            failed = True
    return int(failed)


if __name__ == "__main__":
    if sys.argv[1:] not in (["--run"], ["--watch"]):
        sys.exit("usage: nightly.py --run | --watch")
    sys.exit(main(sys.argv[1] == "--run"))
