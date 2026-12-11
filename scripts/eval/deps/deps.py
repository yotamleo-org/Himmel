#!/usr/bin/env python3
"""deps.py - the dependency event recorder (the GO predecessor check): one exclusive file per event under <ledger>/deps/.

  event --kind go-refused|override|found-late --key K --on B|- [--pr N --head SHA] --why TEXT [--ledger-dir L]

The file is <ledger>/deps/<kind>-<pr or key>-<head12 or ->-<key>-<on>.json and holds
{v, kind, pr, head, key, on, why, recorded_at}. It is written through a temp file and link(2), so a second writer of the
same event keeps the first file. Without --ledger-dir the directory is judge_accuracy.ledger_dir's rule with the subdir
swapped to deps, as conflicts.py does it.

Exit: 0, except kind override: 1 when no row records it (go.sh then refuses the override); 2 on a usage error.
go-refused and found-late exit 0 on a failed write, with one line on stderr.
This file is on ci-trust-paths.txt: go.sh trusts its exit code for the override. Stdlib only.
"""
import argparse
import json
import os
import re
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
SUBDIR = "deps"
KINDS = ("go-refused", "override", "found-late")
KEY = re.compile(r"^[A-Z][A-Z0-9]*-[0-9]+$")
HEAD = re.compile(r"^[0-9a-f]{40}$")
WHY_MAX = 300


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


def main(argv=None):
    p = argparse.ArgumentParser(description="dependency event recorder")
    sub = p.add_subparsers(dest="verb", required=True)
    e = sub.add_parser("event")
    e.add_argument("--kind", required=True, choices=KINDS)
    e.add_argument("--key", required=True)
    e.add_argument("--on", required=True)
    e.add_argument("--pr")
    e.add_argument("--head")
    e.add_argument("--why", required=True)
    e.add_argument("--ledger-dir")
    a = p.parse_args(argv)
    return {"event": cmd_event}[a.verb](a)


if __name__ == "__main__":
    sys.exit(main())
