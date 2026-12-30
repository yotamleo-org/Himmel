#!/usr/bin/env python3
"""The last good node count of a graphify out dir, and the floor under which a graph counts as shrunk.

check <out>                 print one line when graph.json is below the floor or the size record cannot be read, else nothing
last <out>                  print the last good node count, or nothing when there is no record; exit 2 when it cannot be read
record <out> [--keep-floor | --raise-only]
                            make the present count the last good one; --keep-floor never lowers it below the floor,
                            --raise-only never lowers it at all, and both leave an unreadable record as it is;
                            exit 3 when graph.json has no node count
"""
import json
import os
import sys
import tempfile
import time

STATE = ".graphify_size.json"


def node_count(out):
    try:
        with open(os.path.join(out, "graph.json"), encoding="utf-8") as fh:
            nodes = json.load(fh)["nodes"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return len(nodes) if isinstance(nodes, list) else None


class Unreadable(Exception):
    """The size record exists but holds no count."""


def last_good(out):
    path = os.path.join(out, STATE)
    try:
        with open(path, encoding="utf-8") as fh:
            state = json.load(fh)
        nodes = state["nodes"]
        if type(nodes) is not int or nodes < 0:
            raise ValueError("nodes is not a count")
        return nodes, str(state.get("at", "?"))
    except (OSError, ValueError, KeyError, TypeError, OverflowError) as exc:
        if isinstance(exc, FileNotFoundError) and not os.path.lexists(path):
            return None
        raise Unreadable(
            "the size record %s cannot be read, so the graph size cannot be compared; "
            "to replace it: check-graph-freshness.sh --accept-size "
            "(with no readable graph to accept, remove that file instead)" % path)


def retain_pct():
    raw = os.environ.get("GRAPHIFY_PROMOTE_MIN_RETAIN_PCT", "")
    return int(raw) if raw and not raw.strip("0123456789") and int(raw) <= 100 else 90


def shrunk(out, count):
    """One line when count is below the floor or the record cannot be read, else an empty string."""
    try:
        last = last_good(out)
    except Unreadable as exc:
        return str(exc)
    if last is None:
        return ""
    pct = retain_pct()
    floor = max(min(last[0], 1), last[0] * pct // 100)
    if count >= floor:
        return ""
    return "%s has %d nodes, the last good size was %d (recorded %s; floor %d%% = %d)" % (
        os.path.join(out, "graph.json"), count, last[0], last[1], pct, floor)


def main(argv):
    if len(argv) < 2 or argv[0] not in ("check", "last", "record"):
        print(__doc__, file=sys.stderr)
        return 2
    command, out = argv[0], argv[1]
    if command == "last":
        try:
            last = last_good(out)
        except Unreadable as exc:
            print("graph-size: %s" % exc, file=sys.stderr)
            return 2
        if last is not None:
            print(last[0])
        return 0
    count = node_count(out)
    if command == "check":
        line = shrunk(out, count or 0)
        if line:
            print(line)
        return 0
    if count is None:
        print("graph-size: %s/graph.json is missing or has no node list; nothing recorded" % out, file=sys.stderr)
        return 3
    if "--keep-floor" in argv[2:]:
        line = shrunk(out, count)
        if line:
            print("graph-size: not recorded as the last good size: %s" % line, file=sys.stderr)
            return 0
    if "--raise-only" in argv[2:]:
        try:
            last = last_good(out)
        except Unreadable as exc:
            print("graph-size: not recorded as the last good size: %s" % exc, file=sys.stderr)
            return 0
        if last is not None and count <= last[0]:
            return 0
    fd, tmp = tempfile.mkstemp(dir=out, prefix=STATE + ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump({"nodes": count, "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, fh)
            fh.write("\n")
            if hasattr(os, "fchmod"):
                umask = os.umask(0)
                os.umask(umask)
                os.fchmod(fh.fileno(), 0o666 & ~umask)
        os.replace(tmp, os.path.join(out, STATE))
    except BaseException:
        os.unlink(tmp)
        raise
    print("graph-size: last good size of %s is now %d nodes" % (out, count))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
