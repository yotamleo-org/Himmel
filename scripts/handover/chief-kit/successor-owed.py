#!/usr/bin/env python3
"""Index current open obligations in the incoming chief's predecessor bucket."""

import argparse
from collections import Counter
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys


PREFACE = re.compile(
    r"^> predecessor's learnings (?:are )?in \*\*(?:(?P<digest>[^*]+-DIGEST\.md)"
    r"\*\* and the full HANDOFF \*\*)?(?P<handoff>[^*]+-HANDOFF\.md)\*\* (?:and )?win where they$"
)
TITLE = re.compile(r"# .+ — CHIEF — successor to (.+?\.md)(?: \(fill signal .+\))?")
ID = re.compile(r"o[1-9][0-9]*")
ROW = re.compile(r"- (o[1-9][0-9]*) (?:ticket|proof|ruling|step), owed since \S+ by .+?: .+")
OPEN = re.compile(r"Open rows of (.+/owed\.jsonl); close each with a key, sha or decision id \(chief-sections/owed\.md\):")
CLOSED = re.compile(r"Every row of (.+/owed\.jsonl) is closed\.")
UNREADABLE = re.compile(r"The owed ledger (.+/owed\.jsonl) could not be read: .*")
FOOTER = re.compile(
    r"> (?:HANDOFF over budget: \d+ bytes \(limit \d+\); wrapped-PR list \d+ bytes"
    r"(?:, in-flight pointers \d+ bytes)?|orphan-pr check unavailable \(rc=\d+\): "
    r"this handover was not gated on unowned open PRs; run orphan-pr-check\.sh)"
)
ACTORS = ("chief", "operator", "unknown", "proof", "worker")
PAGE_SIZE = 24
PREVIEW_BYTES = 224
OWE = Path(__file__).resolve().with_name("owe.sh")
READ_ERRORS = (OSError, ValueError, RuntimeError)


def incoming(path):
    chief_doc = Path(os.environ.get("HIMMEL_CONSOLE_DOC", ""))
    if path == Path(path.name) and chief_doc.is_absolute() and chief_doc.name == path.name:
        path = chief_doc
    if not path.is_file():
        raise ValueError("incoming chief doc unavailable; pass its absolute path")
    return path.resolve()


def predecessor(doc, allow_first=False):
    with doc.open(encoding="utf-8") as source:
        preface = []
        for line in source:
            if line.startswith("## "):
                break
            preface.append(line.rstrip("\n"))
    refs = [line for line in preface if line.startswith("> predecessor's learnings")]
    if (allow_first and refs == ["> predecessor's learnings in **none** win where they"]
            and re.fullmatch(r"# .+ — CHIEF — successor to none — [^(]+?(?: \(fill signal .+\))?", preface[0])):
        return None
    match = PREFACE.fullmatch(refs[0]) if len(refs) == 1 else None
    title = TITLE.fullmatch(preface[0]) if preface else None
    if not match or not title:
        raise ValueError("missing or ambiguous predecessor reference")
    ref = doc.parent / match["handoff"]
    handoff = ref.resolve()
    stem = ref.name.removesuffix("-HANDOFF.md")
    titled_doc = Path(title[1])
    if (
        handoff != ref.parent.resolve() / ref.name
        or titled_doc.name != stem + ".md"
        or (title[1] != titled_doc.name and (doc.parent / titled_doc).resolve() != handoff.with_name(stem + ".md"))
        or (match["digest"] and (doc.parent / match["digest"]).resolve() != handoff.with_name(stem + "-DIGEST.md"))
    ):
        raise ValueError("conflicting predecessor references")
    return handoff


def sections(handoff):
    if not handoff.is_file():
        raise ValueError("predecessor HANDOFF unavailable")
    return re.findall(r"^## Owed\n(.*?)(?=^## |\Z)", handoff.read_text(encoding="utf-8"), flags=re.M | re.S)


def verify_ledger_reference(handoff, owed_sections, ledger):
    if ledger.resolve() != ledger:
        raise ValueError("ledger resolves outside its expected path")
    for section in owed_sections:
        for line in section.splitlines():
            match = OPEN.fullmatch(line) or CLOSED.fullmatch(line) or UNREADABLE.fullmatch(line)
            if match and (handoff.parent / match[1]).resolve() != ledger:
                raise ValueError("conflicting ledger reference in HANDOFF")


def previous_handoff(handoff):
    outgoing = handoff.with_name(handoff.name.removesuffix("-HANDOFF.md") + ".md")
    return predecessor(outgoing.resolve(), allow_first=True)


def baseline_rows(handoff, ledger):
    baseline = previous_handoff(handoff)
    if baseline is None:
        return {}
    if baseline == handoff or baseline.parent != ledger.parent:
        raise ValueError("the previous HANDOFF is not a distinct snapshot of this ledger")
    owed_sections = sections(baseline)
    verify_ledger_reference(baseline, owed_sections, ledger)
    if len(owed_sections) != 1:
        raise ValueError("previous HANDOFF has no unique Owed section")
    lines = [line for line in owed_sections[0].splitlines() if line.strip()]
    while lines and FOOTER.fullmatch(lines[-1]):
        lines.pop()
    if len(lines) == 1 and CLOSED.fullmatch(lines[0]):
        return {}
    if len(lines) < 2 or not OPEN.fullmatch(lines[0]):
        raise ValueError("previous HANDOFF has no recognized snapshot")
    old_rows = {}
    for line in lines[1:]:
        match = ROW.fullmatch(line)
        if not match or match[1] in old_rows:
            raise ValueError("previous HANDOFF has an invalid or duplicate row")
        old_rows[match[1]] = line
    return old_rows


def open_rows(ledger, handoff, owed_sections):
    if not os.path.lexists(ledger) and not owed_sections:
        prior = previous_handoff(handoff)
        if prior is None or prior.parent != ledger.parent or (prior != handoff and not sections(prior)):
            return {}
    if not ledger.is_file():
        raise ValueError("live ledger is missing or is not a regular file")
    command = ["bash", str(OWE), "list", "--json", "--bucket", str(ledger.parent)]
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f"owe.sh list exited {result.returncode} ({preview(result.stderr or 'no diagnostic', 160)})")
    rows = json.loads(result.stdout)
    if not isinstance(rows, list):
        raise ValueError("owe.sh list did not return an array")
    indexed = {}
    for row in rows:
        if (
            not isinstance(row, dict)
            or not isinstance(row.get("id"), str)
            or not ID.fullmatch(row["id"])
            or row["id"] in indexed
            or row.get("kind") not in ("ticket", "proof", "ruling", "step")
            or any(not isinstance(row.get(field), str) for field in ("chief", "text"))
            or any(field in row and not isinstance(row[field], str) for field in ("actor", "action", "due", "key"))
            or type(row.get("epoch")) is not int
            or row.get("closed") is not False
        ):
            raise ValueError("invalid or duplicate row in owe.sh list output")
        indexed[row["id"]] = row
    if not ledger.is_file():
        raise ValueError("live ledger disappeared while reading")
    return indexed


def matches_snapshot(row, line):
    epoch = row["epoch"]
    key = f" (key {row['key']})" if row.get("key") else ""
    body = row["text"].replace("\t", " ")
    prefix = f"- {row['id']} {row['kind']}, owed since "
    suffix = f" by {row['chief']}{key}: {body}"
    if line == f"{prefix}{epoch}{suffix}":
        return True
    try:
        stamp = datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%dT%H:%MZ")
    except (ValueError, OverflowError, OSError):
        return False
    return line == f"{prefix}{stamp}{suffix}"


def actor(row):
    owner = row.get("actor")
    return owner if owner in ACTORS else "unknown"


def preview(text, limit):
    line = " ".join(text.split())
    data = line.encode("utf-8")
    if len(data) <= limit:
        return line
    return data[:limit - 3].decode("utf-8", "ignore") + "…"


def print_index(rows, old_rows, args):
    changed = {row["id"] for row in rows if old_rows is not None
               and not matches_snapshot(row, old_rows.get(row["id"]))}
    counts = Counter(actor(row) for row in rows)
    recent = Counter(actor(row) for row in rows if row["id"] in changed)
    comparison = f"{len(changed)} new or changed" if old_rows is not None else "change status unknown"
    print(f"{len(rows)} open ({comparison}). Pending by actor (new or changed in parentheses):")
    print(", ".join(f"{owner} {counts[owner]}{' (' + str(recent[owner]) + ')' if old_rows is not None else ''}"
                    for owner in ACTORS))
    if old_rows is not None:
        print("Review new or changed work with --changed.")
    print("Before your first dispatch, check the intended ticket with --key and use the existing chief duty "
          "and proof staging checks in next-dispatchable.sh and gen-briefs.py.")
    print("Filter with --changed, --actor NAME or --key KEY. Full rows: --id o<N> or --full.")
    rows = [row for row in rows
            if (not args.actor or actor(row) == args.actor)
            and (not args.key or row.get("key") == args.key)
            and (not args.changed or old_rows is None or row["id"] in changed)]
    rows.sort(key=lambda row: (ACTORS.index(actor(row)), row["id"] not in changed, len(row["id"]), row["id"]))
    pages = max(1, (len(rows) + PAGE_SIZE - 1) // PAGE_SIZE)
    if not 1 <= args.page <= pages:
        print(f"Page must be between 1 and {pages}.", file=sys.stderr)
        return 1
    start = (args.page - 1) * PAGE_SIZE
    print(f"Page {args.page}/{pages} ({len(rows)} matching).")
    if args.page < pages:
        print(f"Keep the same filters and add --page {args.page + 1} for more IDs.")
    for row in rows[start:start + PAGE_SIZE]:
        row_id = row["id"]
        status = "new/changed" if row_id in changed else "standing" if old_rows is not None else "unverified"
        fields = [status, actor(row), row.get("action") or "unknown", row.get("due") or "-",
                  row.get("key") or "-", row["kind"]]
        print(preview(f"{row_id} {' '.join(fields)} | {row['text']}", PREVIEW_BYTES))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("doc", type=Path, help="incoming chief doc")
    detail = parser.add_mutually_exclusive_group()
    detail.add_argument("--id", help="print one exact open row as JSON")
    detail.add_argument("--full", action="store_true", help="print all open rows as JSON")
    parser.add_argument("--actor", choices=ACTORS)
    parser.add_argument("--key", help="filter by an exact ledger key")
    parser.add_argument("--changed", action="store_true", help="filter by new or changed rows when a baseline is known")
    parser.add_argument("--page", type=int)
    args = parser.parse_args()
    if (args.full or args.id is not None) and (
        args.actor is not None or args.key is not None or args.changed or args.page is not None
    ):
        parser.error("--id and --full cannot be combined with index filters or --page")
    if args.page is None:
        args.page = 1
    ledger = None
    try:
        handoff = predecessor(incoming(args.doc))
        ledger = handoff.parent / "owed.jsonl"
        owed_sections = sections(handoff)
        verify_ledger_reference(handoff, owed_sections, ledger)
        rows = open_rows(ledger, handoff, owed_sections)
    except READ_ERRORS as error:
        print(f"Owed unavailable: {preview(str(error), 240)}", file=sys.stderr)
        if ledger:
            print(f"After checking the predecessor bucket, run: bash scripts/handover/chief-kit/owe.sh "
                  f"list --json --bucket {shlex.quote(str(ledger.parent))}", file=sys.stderr)
        return 1
    if args.id is not None:
        if args.id not in rows:
            print(f"No open row {preview(args.id, 80)}.", file=sys.stderr)
            return 1
        print(json.dumps(rows[args.id], indent=2))
        return 0
    if args.full:
        print(json.dumps(list(rows.values()), indent=2))
        return 0
    try:
        old_rows = baseline_rows(handoff, ledger)
    except READ_ERRORS as error:
        print(f"Baseline unavailable: {preview(str(error), 240)}. All open rows remain indexed.")
        old_rows = None
    return print_index(list(rows.values()), old_rows, args)


if __name__ == "__main__":
    sys.exit(main())
