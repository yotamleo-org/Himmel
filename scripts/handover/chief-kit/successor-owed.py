#!/usr/bin/env python3
"""Read the incoming chief's immutable owed snapshot and its explicit baseline."""

import argparse
from collections import defaultdict
from datetime import date, datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import sys


PREFACE = re.compile(
    r"^> predecessor's learnings (?:are )?in \*\*(?:(?P<digest>[^*]+-DIGEST\.md)"
    r"\*\* and the full HANDOFF \*\*)?(?P<handoff>[^*]+-HANDOFF\.md)\*\* (?:and )?win where they$"
)
ROW = re.compile(
    r"- (o[1-9][0-9]*) (ticket|proof|ruling|step), owed since (\S+) by "
    r"(\S+?)(?: \(key (\S+)\))?: (.*)"
)
LEDGER = re.compile(r"Open rows of (.+/owed\.jsonl); close each with a key, sha or decision id \(chief-sections/owed\.md\):")
DELEGATED_PROOF = re.compile(r"(\S+) PR #([1-9][0-9]*): (.+): owed → proof by (\d{4}-\d{2}-\d{2})")
PROOF_DEPENDENCY = re.compile(
    r"\b(?:chief|operator|dispatch\w*|launch\w*|sign\w*|decision\w*|ruling\w*|"
    r"approv\w*|reconcil\w*|block\w*|before|after|until)\b|\d{4}-\d{2}-\d{2}",
    re.IGNORECASE,
)


def predecessor(doc):
    with doc.open(encoding="utf-8") as source:
        preface = []
        for line in source:
            if line.startswith("## "):
                break
            preface.append(line.rstrip("\n"))
    refs = [line for line in preface if line.startswith("> predecessor's learnings")]
    match = PREFACE.fullmatch(refs[0]) if len(refs) == 1 else None
    title = re.fullmatch(r"# .+ — CHIEF — successor to (.+\.md) \(fill signal .+\)", preface[0]) if preface else None
    if not match or not title:
        raise ValueError(f"missing or ambiguous predecessor reference in {doc}")
    ref = match["handoff"]
    stem = ref.removesuffix("-HANDOFF.md")
    if Path(title[1]).name != Path(stem + ".md").name or (
        match["digest"] and match["digest"] != stem + "-DIGEST.md"
    ):
        raise ValueError(f"conflicting predecessor references in {doc}")
    return doc.parent / ref


def owed_section(text):
    return re.findall(r"^## Owed\n(.*?)(?=^## |\Z)", text, flags=re.MULTILINE | re.DOTALL)


def snapshot(sections):
    if len(sections) != 1:
        raise ValueError("missing or duplicate Owed section")
    lines = [line for line in sections[0].splitlines() if line.strip()]
    if lines and lines[-1].startswith("> HANDOFF over budget: "):
        lines.pop()
    if len(lines) == 1 and (closed := re.fullmatch(r"Every row of (.+/owed\.jsonl) is closed\.", lines[0])):
        return Path(closed[1]), {}
    ledger = LEDGER.fullmatch(lines[0]) if lines else None
    if not ledger or len(lines) < 2:
        raise ValueError("unrecognized Owed section or unreadable ledger")
    rows = {}
    for line in lines[1:]:
        row = ROW.fullmatch(line)
        if not row or row[1] in rows:
            raise ValueError("unrecognized or duplicate owed row")
        rows[row[1]] = row
    return Path(ledger[1]), rows


def ledger_metadata(handoff, ledger):
    if ledger != handoff.parent / "owed.jsonl":
        raise ValueError("the snapshot ledger is in another directory")
    owe = Path(__file__).with_name("owe.sh")
    result = subprocess.run(
        ["bash", str(owe), "list", "--json", "--bucket", str(ledger.parent)],
        check=True, capture_output=True, text=True,
    )
    rows = json.loads(result.stdout)
    indexed = {}
    for row in rows:
        row_id = row.get("id")
        if not isinstance(row_id, str) or row_id in indexed:
            raise ValueError("missing or duplicate IDs in the live ledger")
        indexed[row_id] = row
    return indexed


def can_fold(row, metadata, today):
    _, kind, stamp, chief, key, text = row.groups()
    proof = DELEGATED_PROOF.fullmatch(text)
    if kind != "step" or not proof or proof[1] != key or not metadata or PROOF_DEPENDENCY.search(proof[3]):
        return False
    if metadata.keys() - {
        "id", "op", "kind", "chief", "text", "epoch", "ts", "key", "identity",
        "actor", "action", "due", "capability", "wake", "closed",
    }:
        return False
    try:
        due = date.fromisoformat(proof[4])
        added = datetime.fromtimestamp(metadata["epoch"], timezone.utc).strftime("%Y-%m-%dT%H:%MZ")
    except (ValueError, KeyError, TypeError, OverflowError, OSError):
        return False
    required = dict(kind=kind, chief=chief, key=key, text=text, actor="proof", action="next-step",
                    due=proof[4], capability="read-only proof worker", closed=False,
                    wake=f"complete the accepted PR #{proof[2]} remainder")
    return due > today and stamp == added and all(metadata.get(k) == v for k, v in required.items())


def print_grouped(rows):
    groups = defaultdict(list)
    for row in rows:
        row_id, kind, stamp, chief, key, body = row.groups()
        groups[kind, chief].append(f"{row_id} {stamp}{f' (key {key})' if key else ''}: {body}")
    for (kind, chief), lines in groups.items():
        print(f"\n{kind} — owed by {chief}")
        print("\n".join(lines))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("doc", type=Path, help="incoming chief doc, as named by the digest")
    parser.add_argument("--id", help="print one exact row from the current HANDOFF")
    args = parser.parse_args()
    sections = []
    try:
        current = predecessor(args.doc.absolute())
        sections = owed_section(current.read_text(encoding="utf-8"))
        if not sections and not args.id:
            print(f"No Owed section in {current}.")
            return 0
        ledger, rows = snapshot(sections)
        if args.id:
            if args.id not in rows:
                print(f"{args.id} is absent from {current} § Owed.", file=sys.stderr)
                return 1
            print(rows[args.id][0])
            return 0
        outgoing = current.with_name(current.name.removesuffix("-HANDOFF.md") + ".md")
        baseline = predecessor(outgoing)
        old_ledger, old_rows = snapshot(owed_section(baseline.read_text(encoding="utf-8")))
        if current.resolve() == baseline.resolve() or ledger != old_ledger:
            raise ValueError(f"{baseline} does not give a distinct baseline for {ledger}")
    except (OSError, ValueError) as error:
        print(f"Owed fallback: {error}", file=sys.stderr)
        for section in sections:
            print(section, end="")
        return 0 if sections and not args.id else 1

    try:
        metadata = ledger_metadata(current, ledger)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Owed metadata unavailable ({error}). Showing every snapshot row.", file=sys.stderr)
        metadata = {}

    changed, unchanged = [], []
    folded = 0
    today = datetime.now(timezone.utc).date()
    for row_id, row in rows.items():
        if row_id not in old_rows or row[0] != old_rows[row_id][0]:
            changed.append(row)
        elif can_fold(row, metadata.get(row_id), today):
            folded += 1
        else:
            unchanged.append(row)
    print(f"Owed in {current} (baseline {baseline})")
    print(f"{len(rows)} open: {len(changed)} new or changed, {len(unchanged)} unchanged shown, "
          f"{folded} unchanged delegated future proof row(s) folded. Full rows: --id o<N>.")
    if changed or unchanged:
        print("Rows show ID, owed-since timestamp, key when present, and obligation.")
    if changed:
        print("\nNew or changed")
        print_grouped(changed)
    if unchanged:
        print("\nUnchanged obligations")
        print_grouped(unchanged)
    return 0


if __name__ == "__main__":
    sys.exit(main())
