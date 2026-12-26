#!/usr/bin/env bash
# scripts/handover/chief-kit/waiting-ask-drift.sh - lists where the operator's "waiting on you" rows and the
# chief's open asks disagree, so the two lists cannot drift unseen.
#
# Usage: waiting-ask-drift.sh --doc <chief doc> [--bucket <dir>]
#
# Definitions (the same ones the Shift page and the chief waiter use):
#   waiting row  an add row of <bucket>/owed.jsonl whose actor is "operator" and that no close row refers
#                to. This is what scripts/config-ui/board.ts ledgerItems puts under Waiting on you;
#                a chief-owned, actor-less, closed or notify-action (owed-service) row is never waiting.
#   open ask     a bullet `- [HH:MM ]OWED <key> <text>` in the chief doc (chief-wait.sh owed_wake reads the
#                same shape) that has a receipt bullet `- [HH:MM ]DELIVERED <key> msg=<id> chat=<id>`, so the
#                operator was really asked, and whose key names no closed row. An OWED bullet with no
#                receipt is the chief's own undelivered step (board.ts undeliveredItems), never an open ask.
#   match        an ask matches a row when its <key> is the row's id (o1, o2, ...) or the row's ticket key.
#                A closed row's id and ticket key are spent (a new row with that key needs an ask keyed by
#                its own id), unless superseded_by leads it to a waiting row: then its asks count there.
# <bucket> is the chief doc's directory (where tick.sh and readOwed read owed.jsonl) unless --bucket says so.
#
# Output, TAB-separated, one line per disagreement or item not ready, and nothing when there is neither:
#   waiting-no-ask <id> <ticket key or -> <row text>    ask-no-waiting <key> <ask text>
#   waiting-not-ready <id> <ticket key or -> <what is missing>   (a covered row is in no waiting line)
# Exit codes: 0 nothing to report, 1 drift or an item not ready, 2 usage or an unreadable input.
# Read-only: neither the ledger nor the doc is written.
set -u

usage() { echo "usage: waiting-ask-drift.sh --doc <chief doc> [--bucket <dir>]" >&2; exit 2; }

DOC=""; BUCKET=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --doc) [ "$#" -ge 2 ] || usage; DOC="$2"; shift 2 ;;
        --bucket) [ "$#" -ge 2 ] || usage; BUCKET="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$DOC" ] || usage
[ -f "$DOC" ] && [ -r "$DOC" ] || { echo "waiting-ask-drift: chief doc '$DOC' is not a readable file" >&2; exit 2; }
[ -n "$BUCKET" ] || BUCKET="$(cd "$(dirname "$DOC")" && pwd)"
[ -d "$BUCKET" ] || { echo "waiting-ask-drift: bucket directory '$BUCKET' does not exist" >&2; exit 2; }
LEDGER="$BUCKET/owed.jsonl"
command -v python3 >/dev/null 2>&1 || { echo "waiting-ask-drift: python3 is required" >&2; exit 2; }

REASONS="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/operator-reasons.json"

python3 -I - "$DOC" "$LEDGER" "$REASONS" <<'PY'
import datetime, json, re, sys

doc, ledger, reasons_file = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    doc_lines = open(doc, encoding="utf-8").read().split("\n")
except (OSError, UnicodeDecodeError) as e:
    print(f"waiting-ask-drift: cannot read {doc}: {e}", file=sys.stderr); sys.exit(2)
try:
    reasons = set(json.load(open(reasons_file, encoding="utf-8")))
except (OSError, ValueError) as e:
    print(f"waiting-ask-drift: cannot read {reasons_file}: {e}", file=sys.stderr); sys.exit(2)

adds, closed = {}, {}
try:
    raw = open(ledger, encoding="utf-8").read()
except FileNotFoundError:
    raw = ""
except (OSError, UnicodeDecodeError) as e:
    print(f"waiting-ask-drift: cannot read {ledger}: {e}", file=sys.stderr); sys.exit(2)
for n, line in enumerate(raw.split("\n"), 1):
    if not line.strip():
        continue
    try:
        row = json.loads(line)
        if not isinstance(row, dict) or row.get("op") not in ("add", "close", "correct"):
            raise ValueError("not an add, close or correct row")
        if row["op"] == "add" and not isinstance(row.get("id"), str):
            raise ValueError("an add row without a text id")
        if row["op"] == "close" and not isinstance(row.get("ref"), str):
            raise ValueError("a close row without a text ref")
    except ValueError as e:
        print(f"waiting-ask-drift: {ledger} line {n} is unreadable: {e}", file=sys.stderr); sys.exit(2)
    if row["op"] == "add":
        adds[row["id"]] = row
    elif row["op"] == "close":
        closed.setdefault(row["ref"], row)

def keys_of(row):
    k = row.get("key")
    return {row["id"]} | ({k} if isinstance(k, str) and k else set())

def newest(i, rewoken=True):
    passed = set()
    while isinstance(i, str) and i in adds and i not in passed:
        passed.add(i)
        close = closed.get(i)
        if close is None:
            return i
        i, key = close.get("superseded_by"), close.get("key")
        if i is None and rewoken and isinstance(key, str) and key.startswith("rewake:"):
            i = key[len("rewake:"):]
    return None

open_rows = [r for i, r in adds.items() if i not in closed and r.get("actor") == "operator"]
waiting = [r for r in open_rows if r.get("action") != "notify"]
waiting_ids = {r["id"] for r in waiting}
spent_keys, earlier_keys = set(), {}
for i, r in adds.items():
    if i not in closed:
        continue
    successor = newest(i, rewoken=False)
    if successor in waiting_ids:
        earlier_keys.setdefault(successor, set()).update(keys_of(r))
    else:
        spent_keys |= keys_of(r)

def unspent_keys_of(row):
    return (keys_of(row) | earlier_keys.get(row["id"], set())) - spent_keys

def is_date(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        return False
    try:
        datetime.date.fromisoformat(value)
    except ValueError:
        return False
    return True

def missing_from(row):
    step = row.get("next_action")
    if row.get("kind") != "step":
        return "a step row"
    if row.get("action") != "next-step":
        return "action next-step"
    if not isinstance(step, str) or not step.strip():
        return "next_action"
    if not isinstance(row.get("capability"), str) or row["capability"] not in reasons:
        return "a reason"
    if not is_date(row.get("due")):
        return "a due date"
    if row.get("answers") is not None and newest(row["answers"]) is None:
        return "its question is closed"
    return None

ready = {r["id"]: r for r in waiting if missing_from(r) is None}

def names_itself(i):
    at, passed = i, set()
    while at in ready and at not in passed:
        passed.add(at)
        at = newest(ready[at].get("answers"))
        if at == i:
            return True
    return False

looped = {i for i in ready if names_itself(i)}
covered = {newest(r.get("answers")) for i, r in ready.items() if i not in looped} - looped
ready_keys = {r["key"] for r in ready.values() if r.get("key")}

def item_of(row):
    source = row.get("source_id")
    if row.get("action") != "notify" or not isinstance(source, str) or not source:
        return row["id"], row.get("key"), missing_from(row)
    if not re.fullmatch(r"o[0-9]+", source):
        return None if source in ready_keys else (source, source, "a step row")
    target = newest(source)
    if target is None or (target != row["id"] and adds[target].get("actor") == "operator"):
        return None
    return target, adds[target].get("key"), "a step row"

unfit = {}
for r in open_rows:
    item = item_of(r)
    if item is None or item[2] is None or item[0] in covered or item[0] in unfit:
        continue
    unfit[item[0]] = item

ask_re = re.compile(r"^- (?:\d{1,2}:\d{2} )?OWED ([A-Za-z0-9_.-]+)(?: (.*))?$")
got_re = re.compile(r"^- (?:\d{1,2}:\d{2}Z? )?DELIVERED ([A-Za-z0-9_.-]+) msg=\d+ chat=-?\d+(?: .*)?$")
receipts = {m.group(1) for m in map(got_re.match, doc_lines) if m}
asks, seen = [], set()
for l in doc_lines:
    m = ask_re.match(l)
    if m and m.group(1) in receipts and m.group(1) not in seen:
        seen.add(m.group(1)); asks.append((m.group(1), m.group(2) or ""))

flat = lambda s: re.sub(r"[\t\n]", " ", s)
waiting_keys = set().union(*[unspent_keys_of(r) for r in waiting]) if waiting else set()
out = []
for r in waiting:
    if r["id"] not in covered and not unspent_keys_of(r) & seen:
        out.append("\t".join(["waiting-no-ask", r["id"], r.get("key") or "-", flat(str(r.get("text", "")))]))
for key, text in asks:
    if key not in waiting_keys and key not in spent_keys:
        out.append("\t".join(["ask-no-waiting", key, flat(text)]))
for item, key, missing in unfit.values():
    out.append("\t".join(["waiting-not-ready", item, key or "-", missing]))
if out:
    print("\n".join(out))
    sys.exit(1)
PY
