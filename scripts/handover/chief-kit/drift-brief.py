#!/usr/bin/env python3
"""drift-brief.py - counts the actionable rows of the open nightly drift issue (label fork-drift).
No model call, no network: it reads the issue body (stdin or --body-file) and
scripts/upstreams/pin-holds.json.

  count --holds <pin-holds.json> [--body-file <file>]
      prints the number of actionable rows: every Needs-update table row, plus every
      HELD row of the body whose hold in pin-holds.json has ended (its `eligible` 72 h
      buffer has cleared, by pin-scan.py's own hold_in_force, with DRIFT_NOW as the clock).
      A hold still in force, or one with no `eligible`, is never counted.

tick.sh runs it on a copy of the open issue's body it re-reads at most once an hour
(no open issue counts 0).
"""
import argparse
import importlib.util
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PIN_SCAN = os.path.join(HERE, "..", "..", "upstreams", "pin-scan.py")


def read_body(path):
    if path in ("", "-"):
        return sys.stdin.read()
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def needs_update_rows(body):
    rows, in_section, in_table = [], False, False
    for line in body.splitlines():
        if line.startswith("### "):
            in_section = line.startswith("### Needs update")
            in_table = False
            continue
        if not in_section:
            continue
        if line.startswith("|"):
            in_table = True
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if cells and cells[0] != "Name" and not set(cells[0]) <= set("-: "):
                cells += [""] * (5 - len(cells))
                rows.append(tuple(cells[:5]))
        elif in_table:
            in_section = False
    return rows


def hold_in_force(hold):
    spec = importlib.util.spec_from_file_location("pin_scan", PIN_SCAN)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.hold_in_force(hold)


class HoldsUnreadable(Exception):
    pass


def cleared_holds(body, holds_path):
    try:
        with open(holds_path, encoding="utf-8") as f:
            holds = json.load(f).get("holds", [])
    except (OSError, ValueError, AttributeError, TypeError) as e:
        raise HoldsUnreadable("%s: %s" % (holds_path, e)) from e
    if not isinstance(holds, list):
        raise HoldsUnreadable("%s: holds is not a list" % holds_path)
    holds = [h for h in holds if isinstance(h, dict)]
    held_lines = [l for l in body.splitlines() if "HELD" in l]
    out = []
    for h in holds:
        key = str(h.get("key", ""))
        if "eligible" not in h or not key or hold_in_force(h):
            continue
        pat = re.compile(r"(?<![\w.@/-])" + re.escape(key) + r"(?![\w.-])")
        if any(pat.search(l) for l in held_lines):
            out.append(h)
    return out


def actionable(body, holds_path):
    rows = needs_update_rows(body)
    named = {r[0].removeprefix("npm:") for r in rows}
    holds = [h for h in cleared_holds(body, holds_path) if str(h["key"]) not in named]
    return rows, holds


def cmd_count(args):
    rows, holds = actionable(read_body(args.body_file), args.holds)
    print(len(rows) + len(holds))
    return 0


def main():
    ap = argparse.ArgumentParser(prog="drift-brief.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("count")
    c.add_argument("--holds", required=True)
    c.add_argument("--body-file", default="-")
    c.set_defaults(fn=cmd_count)
    args = ap.parse_args()
    try:
        return args.fn(args)
    except HoldsUnreadable as e:
        print("drift-brief: cannot read the holds file: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
