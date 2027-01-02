#!/usr/bin/env python3
"""slow_tests.py - one speed ticket for each test file that CI found slow.

  slow_tests.py collect (--dry-run | --live)

Reads the slow records of the finished CI runs of the last 14 days (branches of our own repo only) and
files through failure_router.py's helpers. A record is untrusted: only a test file name that origin/main
has exactly once, that the run's manifest shows as run, and two numbers are used. A dry run makes no Jira
call and writes no state.
"""
import argparse
import collections
import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from datetime import timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import failure_router as fr  # noqa: E402

TMP_LIB = os.path.join(HERE, "..", "..", "lib", "himmel-tmp.sh")
ALERT = os.path.join(HERE, "..", "..", "luna", "cadence-alert.sh")
ROOTS = ("scripts/", "templates/", "marketplace/", "packaging/")
SECTOR = "Quality & proof"
DAYS = 14
MAX_NEW = 5
ALERT_AFTER = 3
MAX_RECORD_BYTES = 64 * 1024
MAX_MANIFEST_BYTES = 1024 * 1024
ARTIFACT = re.compile(r"slow-tests-shard([A-Za-z0-9-]*)-attempt([0-9]+)")
MANIFEST = "shell-unit-manifest-ubuntu-latest-shard"
NUMBER = re.compile(r"[0-9]{1,9}")
UNITS = {"suite": "s", "row": "ms"}

HEAD = ("Slow test file (speed ticket).", "",
        "## Impact", "A test file runs longer than its time limit, so every pull request that runs it waits.",
        "## What", "CI found this test file slower than its limit.",
        "## Why", "A slow test is not a fault, so it does not turn CI red. It needs its own ticket.",
        "## Plan", "1. Find where the time goes and make the test file faster.",
        "## DoD", "- The test file stays under its limit in the next CI runs.",
        "## Proof", "The next CI runs write no slow record for this file.",
        "## Agent detail")
UPDATE = ("Slow test file: seen again.", "")
FIELD = re.compile(r"- (class: slow/test-[A-Za-z0-9._+-]+\.sh|(slowest time|cap): [0-9]{1,9} (s|ms)|runs: [0-9]{1,6})")


def say(text):
    print("slow-tests: " + text, flush=True)


class GitHubError(Exception):
    pass


class OutOfTime(Exception):
    pass


def gh(a, args):
    """The answer's bytes."""
    try:
        r = subprocess.run([a.gh_bin] + args, capture_output=True, timeout=300, cwd=a.repo)
    except (OSError, subprocess.SubprocessError) as e:
        raise GitHubError(fr.excerpt(str(e))) from e
    if r.returncode != 0:
        raise GitHubError(fr.excerpt(r.stderr.decode("utf-8", "replace")) or "gh exit %d" % r.returncode)
    return r.stdout


def pages(a, url, key):
    try:
        return [x for page in json.loads(gh(a, ["api", "--paginate", "--slurp", url])) for x in page[key]]
    except (ValueError, KeyError, TypeError) as e:
        raise GitHubError("unexpected answer: " + fr.excerpt(str(e))) from e


def own_runs(a, now):
    """Finished runs of our own branches, one day per query: a filtered list stops at 1000 results."""
    for back in range(DAYS, -1, -1):
        day = (now - timedelta(days=back)).strftime("%Y-%m-%d")
        url = "repos/{owner}/{repo}/actions/workflows/ci.yml/runs?status=completed&created=%s&per_page=100" % day
        for run in pages(a, url, "workflow_runs"):
            head = (run.get("head_repository") or {}).get("full_name")
            if head and head == run["repository"]["full_name"] and fr.now_utc(run["created_at"]) >= now - timedelta(DAYS):
                yield run


def test_files(repo):
    """name -> the paths origin/main has it at."""
    out = subprocess.run(["git", "-C", repo, "ls-tree", "-r", "--name-only", "--full-tree", "origin/main"],
                         capture_output=True, text=True, timeout=60, check=True).stdout
    by = collections.defaultdict(list)
    for path in out.splitlines():
        name = path.rpartition("/")[2]
        if path.startswith(ROOTS) and name.startswith("test-") and name.endswith(".sh"):
            by[name].append(path)
    return by


def disk_temp():
    r = subprocess.run(["bash", "-c", '. "$1" && himmel_tmp_mkdir slow-tests', "slow-tests", TMP_LIB],
                       capture_output=True, text=True, timeout=30)
    return r.stdout.strip() if r.returncode == 0 and r.stdout.strip() else tempfile.mkdtemp(prefix="slow-tests-")


def fetch(a, art, top, limit, pattern):
    """The lines of the artifact's files that match, or None when it is too big. Nothing is unpacked to disk,
    and no file is read past the limit: a small zip can hold a huge file."""
    if art.get("size_in_bytes", 0) > limit:
        return None
    path = os.path.join(top, "%d.zip" % art["id"])
    with open(path, "wb") as fh:
        fh.write(gh(a, ["api", "repos/{owner}/{repo}/actions/artifacts/%d/zip" % art["id"]]))
    lines, left = [], limit
    try:
        with zipfile.ZipFile(path) as z:
            for name in sorted(z.namelist()):
                if not re.fullmatch(pattern, name):
                    continue
                with z.open(name) as fh:
                    data = fh.read(left + 1)
                left -= len(data)
                if left < 0:
                    return None
                lines += data.decode("utf-8", "replace").split("\n")
    except Exception as e:
        raise GitHubError("unreadable artifact: " + fr.excerpt(str(e))) from e
    return [ln for ln in lines if ln]


def merge(into, entry):
    for kind in UNITS:
        if kind in entry and (kind not in into or entry[kind][0] > into[kind][0]):
            into[kind] = entry[kind]
    into["runs"] = sorted(set(into.get("runs", [])) | set(entry.get("runs", [])))


def read_pair(a, run_id, attempt, arts, names, top, deadline):
    """name -> {suite|row: [slowest, limit], runs} of one attempt of one run."""
    found, ran = {}, {}
    for art in arts:
        m = ARTIFACT.fullmatch(art["name"])
        if not m or int(m.group(2)) != attempt or art.get("expired"):
            continue
        if time.monotonic() >= deadline:
            raise OutOfTime()
        lines = fetch(a, art, top, MAX_RECORD_BYTES, r"slow-tests\.tsv")
        if lines is None:
            say("run %d attempt %d: %s is over 64 KiB, refused" % (run_id, attempt, art["name"]))
            continue
        shard = m.group(1)
        if shard not in ran:
            ran[shard] = set()
            man = next((x for x in arts if x["name"] == MANIFEST + shard and not x.get("expired")), None)
            for ln in (man and fetch(a, man, top, MAX_MANIFEST_BYTES, r"manifest-shard[A-Za-z0-9-]*\.txt")) or ():
                f = ln.split(" ", 2)
                if len(f) == 3 and f[0] == "ran":
                    ran[shard].add(f[2])
        refused = 0
        for ln in lines:
            f = ln.split("\t")
            name = f[1].rpartition("/")[2] if len(f) == 4 else ""
            if (len(f) != 4 or f[0] not in UNITS or names.get(name) != [f[1]] or f[1] not in ran[shard]
                    or not NUMBER.fullmatch(f[2]) or not NUMBER.fullmatch(f[3]) or int(f[2]) <= int(f[3])):
                refused += 1
                continue
            merge(found.setdefault(name, {}), {f[0]: [int(f[2]), int(f[3])], "runs": [run_id]})
        if refused:
            say("run %d attempt %d: refused %d lines of %s" % (run_id, attempt, refused, art["name"]))
    return found


def figures(entry):
    return [(k, entry[k][0], entry[k][1], UNITS[k]) for k in ("suite", "row") if k in entry]


def build_body(name, entry, update):
    """The fixed text, the file name and numbers; None when a line is outside that alphabet."""
    out = list(UPDATE if update else HEAD) + ["- class: slow/" + name]
    for _, slowest, limit, unit in figures(entry):
        out += ["- slowest time: %d %s" % (slowest, unit), "- cap: %d %s" % (limit, unit)]
    out.append("- runs: %d" % len(entry["runs"]))
    if any(ln not in HEAD + UPDATE and not FIELD.fullmatch(ln) for ln in out):
        return None
    return "\n".join(out) + "\n"


def create(jbin, args):
    """(key, why). The command prints Created before its later steps, so a failed exit can still mean a ticket."""
    if not jbin:
        return None, "no jira CLI found"
    try:
        r = subprocess.run(jbin + args, capture_output=True, text=True, timeout=fr.JIRA_TIMEOUT, cwd=fr.primary_root())
        out, err, why = r.stdout, r.stderr, "exit %d" % r.returncode if r.returncode else ""
    except subprocess.TimeoutExpired as e:
        out, err, why = e.stdout, "", "timed out"
    except (OSError, subprocess.SubprocessError) as e:
        return None, fr.excerpt(str(e))
    if isinstance(out, bytes):
        out = out.decode("utf-8", "replace")
    m = re.search(r"^Created ([A-Z][A-Z0-9]+-\d+)$", out or "", re.M)
    if why:
        partial = next((x for x in err.splitlines() if x.startswith("jira: PARTIAL:")), "")
        why = partial[:200] or fr.refusal("\n".join(x for x in err.splitlines() if not x.startswith("jira: --new-reason:"))) or why
    elif not m:
        why = fr.excerpt(out)
    return m.group(1) if m else None, why


def file_one(a, state, name, entry, today, project, jbin):
    """True when the file is handled, False when Jira failed, None when today's new tickets are used up."""
    cls = "slow/" + name
    c = state["classes"].setdefault(cls, {})
    if c.get("last_comment_day") == today:
        return True
    hits = fr.search(jbin, project, cls)
    if hits is None:
        say("%s: search failed: %s" % (cls, fr.JIRA_ERR))
        return False
    status = dict(hits)
    still_open = [k for k, s in hits if s not in fr.DONE]
    key = c.get("ticket") if c.get("ticket") in still_open else next(iter(still_open), None)
    key = key or c.get("ticket") or next(iter(status), None)
    body = build_body(name, entry, bool(key))
    if body is None:
        say("%s: a line outside the alphabet, nothing sent" % cls)
        return True
    if key:
        c["ticket"] = key
        if status.get(key) in fr.DONE:
            fr.notify(a, "chief", "slow-tests: %s is slow again and its ticket %s is done" % (cls, key))
        elif fr.with_file(body, lambda f: fr.jira(jbin, ["comment", key, "--comment-file", f])) is None:
            say("%s: comment failed: %s" % (cls, fr.JIRA_ERR))
            return False
        else:
            say("%s: commented %s" % (cls, key))
        c["last_comment_day"] = today
        return True
    new = state.get("new") or {}
    used = new.get("n", 0) if new.get("day") == today else 0
    if used >= MAX_NEW:
        return None
    title = fr.fit_title("a slow test file, " + name[:-len(".sh")], SECTOR)
    state["new"] = {"day": today, "n": used + 1}
    fr.save_state(a.state, state)
    key, why = fr.with_file(body, lambda f: create(jbin, [
        "create", "--type", "Task", "--title", title, "--desc-file", f,
        "--labels", "failure-loop,fl-%s,standalone" % fr.slug(cls), "--sector", SECTOR, "--backlog",
        "--proposed-version", "backlog", "--why", "filed for a slow test file, awaiting triage", "--project", project,
        "--new-reason", "one ticket per slow test file; no ticket carries this file's label"]))
    if not key:
        say("%s: create failed: %s" % (cls, why))
        return False
    c["ticket"], c["last_comment_day"] = key, today
    say("%s: filed %s%s" % (cls, key, "; a later step failed: " + why if why else ""))
    owed = "; a later step of the create failed, see the daily log" if why else ""
    fr.notify(a, "intake", key, "filed for a slow test file: class %s%s" % (cls, owed))
    return True


def alert(a, verb, *args):
    try:
        subprocess.run(["bash", ALERT, verb, "slow-tests"] + list(args), timeout=fr.JIRA_TIMEOUT, check=False)
    except (OSError, subprocess.SubprocessError) as e:
        say("alert %s failed: %s" % (verb, fr.excerpt(str(e))))


def collect(a, state):
    now = fr.now_utc(a.now)
    today = now.strftime("%Y-%m-%d")
    cutoff = fr.iso(now - timedelta(days=DAYS))
    read = state["read"] = {k: v for k, v in state.get("read", {}).items() if v >= cutoff}
    part = state["part"] = {k: v for k, v in state.get("part", {}).items() if v[0] >= cutoff}
    deadline = time.monotonic() + a.budget_seconds
    waiting = state.setdefault("waiting", {})
    names = test_files(a.repo)
    failed = False
    fresh = {}
    pairs = []
    top = disk_temp()
    try:
        for run in own_runs(a, now):
            attempts = [n for n in range(1, run["run_attempt"] + 1) if "%d/%d" % (run["id"], n) not in read]
            if not attempts:
                continue
            try:
                if time.monotonic() >= deadline:
                    raise OutOfTime()
                arts = pages(a, "repos/{owner}/{repo}/actions/runs/%d/artifacts?per_page=100" % run["id"], "artifacts")
                got = [(n, read_pair(a, run["id"], n, arts, names, top, deadline)) for n in attempts]
            except OutOfTime:
                say("out of time, the rest of the runs waits for the next call")
                break
            except (GitHubError, KeyError) as e:
                say("run %d: %s" % (run["id"], e))
                failed = True
                continue
            for n, found in got:
                key = "%d/%d" % (run["id"], n)
                for name in part.get(key, ["", []])[1]:
                    found.pop(name, None)
                if not found:
                    read[key] = run["created_at"]
                    part.pop(key, None)
                    continue
                pairs.append((key, run["created_at"], set(found)))
                for name, entry in found.items():
                    merge(fresh.setdefault(name, {}), entry)
            if a.live:
                fr.save_state(a.state, state)
    finally:
        shutil.rmtree(top, ignore_errors=True)

    todo = {name: dict(entry) for name, entry in waiting.items()}
    for name, entry in fresh.items():
        merge(todo.setdefault(name, {}), entry)
    order = sorted(todo, key=lambda n: (-len(todo[n]["runs"]), n))
    if a.dry_run:
        for name in order:
            figs = ", ".join("slowest %d %s, cap %d %s" % (s, u, c, u) for _, s, c, u in figures(todo[name]))
            say("would file slow/%s: %s, runs %d" % (name, figs, len(todo[name]["runs"])))
        say("dry run: %d files, nothing sent or kept" % len(order))
        return failed

    jbin = [a.jira_bin] if a.jira_bin else fr.default_jira()
    unfiled, new_waiting = set(), 0
    for name in order:
        done = file_one(a, state, name, todo[name], today, a.project, jbin)
        if done:
            waiting.pop(name, None)
        elif done is None:
            new_waiting += name not in waiting
            waiting[name] = todo[name]
        else:
            unfiled.add(name)
            failed = True
        for key, created, found in pairs:
            if name in found and name not in unfiled:
                part.setdefault(key, [created, []])[1].append(name)
        fr.save_state(a.state, state)
    if new_waiting:
        fr.notify(a, "chief", "slow-tests: %d slow test files wait for the next day, %d new tickets a day"
                  % (len(waiting), MAX_NEW))
    for key, created, found in pairs:
        if not found & unfiled:
            read[key] = created
            part.pop(key, None)
    return failed


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("collect")
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--live", action="store_true")
    p.add_argument("--state", default=os.path.expanduser("~/.himmel/state/slow-tests.json"))
    p.add_argument("--repo", default=HERE)
    p.add_argument("--now")
    p.add_argument("--gh-bin", default="gh")
    p.add_argument("--jira-bin")
    p.add_argument("--alert-log", default="")
    p.add_argument("--budget-seconds", type=int, default=1200)
    a = ap.parse_args(argv)
    a.notify_cmd = os.environ.get(fr.NOTIFY_ENV)
    a.project = os.environ.get("JIRA_PROJECT_KEY", "")
    if a.live and not fr.PROJECT.match(a.project):
        say("JIRA_PROJECT_KEY is not set to a project key, nothing read")
        return 1

    lock = None
    if a.live:
        os.makedirs(os.path.dirname(os.path.abspath(a.state)), exist_ok=True)
        lock = open(a.state + ".lock", "a")
        fcntl.flock(lock, fcntl.LOCK_EX)
    try:
        state, ok = fr.load_state(a.state)
        if not ok:
            say("the state file %s is unreadable, nothing filed" % a.state)
            if a.live:
                alert(a, "fail", "the slow-test state file is unreadable", a.alert_log)
            return 1
        failing = ("the slow-test ticket step failed on %d days or more with no good run between" % ALERT_AFTER,
                   a.alert_log, "the step stopped on an error or was cut off", "read the log, then rerun the cadence by hand")
        if a.live:
            today = fr.now_utc(a.now).strftime("%Y-%m-%d")
            days = state.get("failed_days", [])
            if len(days) >= ALERT_AFTER:
                alert(a, "fail", *failing)
            state["failed_days"] = days + [today] * (today not in days)
            fr.save_state(a.state, state)
        try:
            failed = collect(a, state)
        except (GitHubError, OSError, subprocess.SubprocessError) as e:
            say("stopped: %s" % fr.excerpt(str(e)))
            failed = True
        if a.live:
            if not failed:
                state["failed_days"] = []
                alert(a, "clear")
            elif len(state["failed_days"]) >= ALERT_AFTER:
                alert(a, "fail", *failing)
            fr.save_state(a.state, state)
        return 1 if failed else 0
    finally:
        if lock:
            lock.close()


if __name__ == "__main__":
    sys.exit(main())
