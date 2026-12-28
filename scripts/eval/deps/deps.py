#!/usr/bin/env python3
"""deps.py - the dependency event recorder (the GO predecessor check) and its weekly reader: one exclusive file per event under <ledger>/deps/.

  event --kind go-refused|override|found-late --key K --on B|- [--pr N --head SHA] --why TEXT [--ledger-dir L]

The file is <ledger>/deps/<kind>-<pr or key>-<head12 or ->-<key>-<on>.json and holds
{v, kind, pr, head, key, on, why, recorded_at}. It is written through a temp file and link(2), so a second writer of the
same event keeps the first file. Without --ledger-dir the directory is judge_accuracy.ledger_dir's rule with the subdir
swapped to deps, as conflicts.py does it.

Exit: 0, except kind override: 1 when no row records it (go.sh then refuses the override); 2 on a usage error.
go-refused and found-late exit 0 on a failed write, with one line on stderr.

  week [--days N] [--mirror DIR] [--registry FILE] [--ledger-dir L] [--now ISO]

week writes nothing and prints the count line and the fail line from the event files, the mirror, one chain-state.mjs read
and the bug-origin ledger. Exit 0 whatever the counts; 2 when a source cannot be read. A bug-origin row is in the window
when its fix PR's squash commit on origin/main (else main) of the current directory is.
A row week cannot place (no readable date or ticket key, a ticket file or bug-origin file it cannot parse) is counted
as "unreadable rows"; a dated link to a ticket the mirror lacks is counted as "blocker not in mirror".
"""
import argparse
import json
import os
import re
import statistics
import subprocess
import sys
from datetime import datetime, timedelta, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
SUBDIR = "deps"
KINDS = ("go-refused", "override", "found-late")
KEY = re.compile(r"^[A-Z][A-Z0-9]*-[0-9]+$")
HEAD = re.compile(r"^[0-9a-f]{40}$")
WHY_MAX = 300
STAMP = re.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2}(\.[0-9]+)?)?(Z|[+-][0-9]{2}:?[0-9]{2})$")


def ledger_root(override):
    if override:
        return os.path.join(override, SUBDIR)
    sys.path.insert(0, os.path.join(HERE, "..", "judge-accuracy"))
    import judge_accuracy as ja
    ja.LEDGER_SUBDIR = SUBDIR
    return ja.ledger_dir(HERE)


def write_exclusive(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = "%s.tmp-%d-%s" % (path, os.getpid(), os.urandom(8).hex())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o666)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        try:
            os.link(tmp, path)
        except FileExistsError:
            return False
        return True
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def holds(path, data):
    if os.path.islink(path) or not os.path.isfile(path):
        return False
    try:
        with open(path, encoding="utf-8") as fh:
            got = json.load(fh)
    except (OSError, ValueError):
        return False
    want = json.loads(data)
    if not isinstance(got, dict) or any(got.get(f) != want[f] for f in ("v", "kind", "pr", "head", "key", "on")):
        return False
    why = got.get("why")
    return want["kind"] != "override" or (isinstance(why, str) and bool(why.strip()))


def build(a):
    if not KEY.match(a.key or ""):
        raise ValueError("--key %r is not a ticket key" % a.key)
    if a.on != "-" and not KEY.match(a.on or ""):
        raise ValueError("--on %r is neither a ticket key nor -" % a.on)
    pr = ""
    head = ""
    if a.kind != "found-late":
        if not re.match(r"^[0-9]+$", a.pr or ""):
            raise ValueError("--pr %r is not a PR number" % a.pr)
        if not HEAD.match(a.head or ""):
            raise ValueError("--head %r is not a full 40-hex sha" % a.head)
        pr, head = a.pr, a.head
    why = " ".join((a.why or "").split())[:WHY_MAX]
    if a.kind == "override" and not why:
        raise ValueError("--why is blank: an override records its reason")
    name = "%s-%s-%s-%s-%s.json" % (a.kind, pr or a.key, head[:12] or "-", a.key, a.on)
    row = {
        "v": 1, "kind": a.kind, "pr": int(pr) if pr else None, "head": head or None, "key": a.key, "on": a.on,
        "why": why, "recorded_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    return name, json.dumps(row, sort_keys=True) + "\n"


def cmd_event(a):
    fatal = a.kind == "override"
    try:
        name, data = build(a)
        root = ledger_root(a.ledger_dir)
        if not root:
            raise OSError("no ledger directory (no handover root is configured)")
        path = os.path.join(root, name)
        if not write_exclusive(path, data) and not holds(path, data):
            raise OSError("%s is there and does not record this event" % path)
    except (ValueError, OSError) as e:
        print("deps: event %s not recorded: %s" % (a.kind, e), file=sys.stderr)
        return 1 if fatal else 0
    return 0


def stamp(when, value):
    return when(value) if isinstance(value, str) and STAMP.match(value) else None


def is_key(value):
    return isinstance(value, str) and bool(KEY.match(value))


def read_events(root, cutoff, now, when):
    """(rows of the window, count of the files that are no event row)."""
    rows, bad = [], 0
    for f in sorted(os.listdir(root)) if os.path.exists(root) else []:
        if not f.endswith(".json"):
            continue
        try:
            with open(os.path.join(root, f), encoding="utf-8") as fh:
                r = json.load(fh)
        except (OSError, ValueError):
            r = None
        at = when(r.get("recorded_at")) if isinstance(r, dict) else None
        if at is None or (cutoff <= at <= now and r.get("kind") not in KINDS):
            bad += 1
        elif cutoff <= at <= now:
            rows.append(r)
    return rows, bad


def bad_log_rows(path, field, keyed, cutoff, now, when):
    """Lines of a state log that chain-state.mjs drops or cannot file: no JSON object, no readable ts, or, inside the
    window, no ticket key. field names the row type; keyed holds the types that name a ticket. In status-events.jsonl
    only the keyed types are read."""
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = fh.read().split("\n")
    except FileNotFoundError:
        return 0
    bad = 0
    for line in lines:
        if not line.strip():
            continue
        try:
            r = json.loads(line)
        except ValueError:
            r = None
        if not isinstance(r, dict):
            bad += 1
            continue
        if field == "event" and r.get(field) not in keyed:
            continue
        at = stamp(when, r.get("ts"))
        if at is None or (cutoff <= at <= now and r.get(field) in keyed and not is_key(r.get("key"))):
            bad += 1
    return bad


def read_mirror(mirror):
    """({key: front matter} of the mirror, each line's value parsed as chain-state.mjs parses it; the count of ticket
    files with no front matter or without their own key)."""
    out, bad = {}, 0
    for f in os.listdir(mirror):
        if not re.match(r"^[A-Z][A-Z0-9]*-[0-9]+\.md$", f):
            continue
        with open(os.path.join(mirror, f), encoding="utf-8", errors="replace") as fh:
            m = re.match(r"---\n(.*?)\n---\n", fh.read(), re.S)
        fm = {}
        for k, v in re.findall(r"^ *(\w+): (.*)$", m.group(1), re.M) if m else []:
            try:
                fm[k] = json.loads(v)
            except ValueError:
                fm[k] = v
        if fm.get("key") != f[:-3]:
            bad += 1
            continue
        out[f[:-3]] = fm
    return out, bad


def chain_read(mirror, registry, days, now):
    r = subprocess.run(["node", os.path.join(HERE, "..", "..", "handover", "chief-kit", "chain-state.mjs"), "--json",
                        "--registry", registry, "--mirror", mirror, "--now", now.strftime("%Y-%m-%dT%H:%M:%SZ"),
                        "--done-days", str(max(30, days))], capture_output=True, text=True, timeout=300)
    if r.returncode != 0:
        raise OSError("chain-state failed: %s" % r.stderr.strip()[-300:])
    return json.loads(r.stdout)["tickets"]


def merged_prs(cutoff, now):
    """PR numbers of the squash commits main gained in the window."""
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE")}
    env["GIT_TERMINAL_PROMPT"] = "0"
    found = subprocess.run(["git", "rev-parse", "--verify", "--quiet", "origin/main"], capture_output=True, timeout=30, env=env)
    base = "origin/main" if found.returncode == 0 else "main"
    r = subprocess.run(["git", "log", "--since=%s" % cutoff.isoformat(), "--until=%s" % now.isoformat(), "--format=%s", base],
                       capture_output=True, timeout=30, env=env)
    if r.returncode != 0:
        raise OSError("git log exit %d" % r.returncode)
    return {int(n) for n in re.findall(r"\(#([0-9]+)\)[ \t\r]*$", r.stdout.decode("utf-8", "replace"), re.M)}


def week_lines(a):
    sys.path.insert(0, os.path.join(HERE, "..", "judge-accuracy"))
    import judge_accuracy as ja
    now = ja.when(a.now) if a.now else datetime.now(timezone.utc)
    if now is None:
        raise ValueError("--now %r is not an ISO time" % a.now)
    cutoff = now - timedelta(days=a.days)
    root = ledger_root(a.ledger_dir)
    if not root:
        raise OSError("no handover root is configured; pass --ledger-dir")
    registry = a.registry or os.environ.get("HIMMEL_CHAIN_REGISTRY")
    if not registry:
        ledger = ja.ledger_dir(HERE)
        if not ledger:
            raise OSError("no handover root is configured; pass --registry")
        registry = os.path.join(os.path.dirname(os.path.dirname(ledger)), "himmel", "chains.json")
    mirror = a.mirror or ja.MIRROR
    if not mirror or not os.path.isdir(mirror):
        raise OSError("no Jira mirror at %s" % mirror)

    events, unreadable = read_events(root, cutoff, now, ja.when)
    state = os.environ.get("TICKET_STATUS_STATE_DIR") or os.path.join(os.path.expanduser("~"), ".himmel", "state")
    unreadable += bad_log_rows(os.path.join(state, "status-events.jsonl"), "event", ("merge", "hold", "hold-release"),
                               cutoff, now, ja.when)
    unreadable += bad_log_rows(os.path.join(state, "chain-log.jsonl"), "change", ("hold", "release"), cutoff, now, ja.when)
    refused = [e for e in events if e.get("kind") == "go-refused"]
    overrides = [e for e in events if e.get("kind") == "override"]
    found = [e for e in events if e.get("kind") == "found-late"]

    issues, bad = read_mirror(mirror)
    unreadable += bad
    ended, waiting = [], []
    absent = 0
    false_blocks = {}
    for n, e in enumerate(overrides, 1):
        pair = (e.get("key"), e.get("on"))
        false_blocks[(str(pair[0]), str(pair[1]), 0 if all(is_key(k) for k in pair) else n)] = e.get("why")
    for key in sorted(issues):
        seen = issues[key].get("link_seen", {})
        if not isinstance(seen, dict):
            unreadable += 1
            continue
        for on, at in sorted(seen.items()):
            added, blocker = stamp(ja.when, at), issues.get(on)
            if added is None or not is_key(on):
                unreadable += 1
                continue
            if added > now:
                continue
            if blocker is None:
                absent += 1
                continue
            resolved = ja.when(blocker.get("resolved"))
            if blocker.get("statusCategory") != "Done" or (resolved is not None and resolved > now):
                waiting.append((added, key, on))
                continue
            if resolved is None:
                unreadable += 1
                continue
            if resolved < cutoff:
                continue
            ended.append((max(0.0, (resolved - added).total_seconds()) / 3600, blocker.get("holder") == "other"))
            if blocker.get("resolution") not in (None, "Done"):
                false_blocks.setdefault((key, on, 0), blocker["resolution"])

    checked = unknown = 0
    disorder = []
    for key, t in sorted(chain_read(mirror, registry, a.days, now).items()):
        check = t.get("check")
        if not check or not check.get("merge"):
            continue
        at = stamp(ja.when, check["merge"]["ts"])
        if at is None or not cutoff <= at <= now:
            continue
        if check["result"] == "link-age-unknown":
            unknown += 1
        elif check["result"] in ("order-held", "out-of-order"):
            checked += 1
        if check["result"] == "out-of-order":
            before = [link for link in check["links"] if link["status"] in ("open", "unknown")
                      and link["added"] and (ja.when(link["added"]) or now) <= at]
            disorder.append((key, [str(link["on"] or link["kind"]) for link in before] or ["?"]))

    bug_dir = os.path.join(os.path.dirname(root), "bug-origin")
    bugs = ja.load_ledger(bug_dir).values()
    if os.path.exists(bug_dir):
        unreadable += sum(1 for f in os.listdir(bug_dir) if ja.LEDGER_ROW.match(f)) - len(bugs)
    late_bugs = [b for b in bugs if b["class"] == "trigger:missing-prerequisite"]
    if late_bugs:
        landed = merged_prs(cutoff, now)
        late_bugs = sorted((b for b in late_bugs if b["pr"] in landed), key=lambda b: b["pr"])

    oldest = ""
    if waiting:
        added, key, on = min(waiting)
        oldest = " (oldest %s on %s, %d d)" % (key, on, (now - added).days)
    others = sum(1 for _, other in ended if other)
    count = ("deps %dd: waits ended %d (median %s h; on the fleet %d, on others %d); still waiting %d%s; "
             "GO refused %d (unreadable %d); overrides %d; merged out of order %d of %d (link age unknown %d); "
             "found late %d; false blocks %d; unreadable rows %d; blocker not in mirror %d") % (
        a.days, len(ended), "%d" % round(statistics.median(h for h, _ in ended)) if ended else "-",
        len(ended) - others, others, len(waiting), oldest,
        len(refused), sum(1 for e in refused if e.get("why") == "unreadable"), len(overrides),
        len(disorder), checked, unknown, len(found) + len(late_bugs), len(false_blocks), unreadable, absent)
    fails = ["%s out-of-order after %s" % (k, ",".join(on)) for k, on in disorder]
    fails += ['%s found-late on %s ("%s")' % (e.get("key"), e.get("on"), e.get("why")) for e in found]
    fails += ["#%d found-late (origin %s)" % (b["pr"], b["origin"]) for b in late_bugs]
    fails += ["%s false-block on %s (%s)" % (k, on, why) for (k, on, _), why in sorted(false_blocks.items(), key=lambda kv: kv[0])]
    return count, "fail: " + ("; ".join(fails) or "none")


def cmd_week(a):
    try:
        print("\n".join(week_lines(a)))
    except (ValueError, OSError, subprocess.TimeoutExpired) as e:
        print("deps: week: %s" % e, file=sys.stderr)
        return 2
    return 0


def main(argv=None):
    p = argparse.ArgumentParser(description="dependency event recorder and weekly reader")
    sub = p.add_subparsers(dest="verb", required=True)
    e = sub.add_parser("event")
    e.add_argument("--kind", required=True, choices=KINDS)
    e.add_argument("--key", required=True)
    e.add_argument("--on", required=True)
    e.add_argument("--pr")
    e.add_argument("--head")
    e.add_argument("--why", required=True)
    e.add_argument("--ledger-dir")
    w = sub.add_parser("week")
    w.add_argument("--days", type=int, default=7)
    w.add_argument("--mirror")
    w.add_argument("--registry")
    w.add_argument("--ledger-dir")
    w.add_argument("--now")
    a = p.parse_args(argv)
    return {"event": cmd_event, "week": cmd_week}[a.verb](a)


if __name__ == "__main__":
    sys.exit(main())
