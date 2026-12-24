#!/usr/bin/env python3
"""The last good node count of a graphify out dir, and the floor under which a graph counts as shrunk.

check <out>                 print one line when graph.json is below the floor, else nothing
last <out>                  print the last good node count, or nothing when there is none
record <out> [--keep-floor] make the present count the last good one; --keep-floor never lowers it below the floor
"""
import json
import os
import sys
import time

STATE = ".graphify_size.json"


def node_count(out):
    try:
        with open(os.path.join(out, "graph.json"), encoding="utf-8") as fh:
            nodes = json.load(fh)["nodes"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return len(nodes) if isinstance(nodes, list) else None


def last_good(out):
    try:
        with open(os.path.join(out, STATE), encoding="utf-8") as fh:
            state = json.load(fh)
        return int(state["nodes"]), str(state.get("at", "?"))
    except (OSError, ValueError, KeyError, TypeError):
        return None


def retain_pct():
    raw = os.environ.get("GRAPHIFY_PROMOTE_MIN_RETAIN_PCT", "")
    return int(raw) if raw.isdigit() and int(raw) <= 100 else 90


def shrunk(out, count):
    """One line naming both numbers when count is below the floor, else an empty string."""
    last = last_good(out)
    if last is None:
        return ""
    pct = retain_pct()
    floor = last[0] * pct // 100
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
        last = last_good(out)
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
        return 2
    if "--keep-floor" in argv[2:]:
        line = shrunk(out, count)
        if line:
            print("graph-size: not recorded as the last good size: %s" % line, file=sys.stderr)
            return 0
    tmp = os.path.join(out, "%s.%d" % (STATE, os.getpid()))
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump({"nodes": count, "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}, fh)
        fh.write("\n")
    os.replace(tmp, os.path.join(out, STATE))
    print("graph-size: last good size of %s is now %d nodes" % (out, count))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
