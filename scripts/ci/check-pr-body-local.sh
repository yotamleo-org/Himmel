#!/usr/bin/env bash
set -uo pipefail

if ! { [ "$#" -eq 2 ] || { [ "$#" -eq 4 ] && [ "$3" = --ticket-file ]; }; }; then
    echo 'Usage: check-pr-body-local.sh <title-file> <body-file> [--ticket-file <mirror-md>]' >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd) || exit 2
title=$(cat -- "$1" && printf x) || exit 2 # read-sink-ok: caller PR title file for local lint
title=${title%x}
title=${title%$'\n'}
title=${title%$'\r'}
if [[ "$title" == *$'\n'* || "$title" == *$'\r'* || ! "$title" =~ [^[:space:]] ]]; then
    echo 'Expected a single nonempty PR title' >&2
    exit 1
fi
bash "$here/../lib/check-pr-title.sh" "$title" || exit $?
summary_rc=0
python3 -I "$here/../lib/pr_user_summary.py" "$2" || summary_rc=$?
[ "$summary_rc" -le 1 ] || { echo 'cannot run the user-summary check' >&2; exit 2; }
[ "$summary_rc" -eq 0 ] || exit 1
. "$here/../lib/review-default-base.sh" || exit 2
base=$(cr_default_base_ref) || { echo 'Cannot resolve the local origin default branch' >&2; exit 2; }
needs=$(git diff --no-renames --name-only "$base...HEAD" | bash "$here/../lib/attest-trailers.sh" needs) || exit 2
python3 -I - "$2" "${4:-}" "$needs" <<'PY'
import re
import sys
from pathlib import Path

body_path, ticket_path, needs = sys.argv[1:]
body = Path(body_path).read_text(encoding="utf-8")
if re.search(r"\{\{[^{}\n]+\}\}|<(?:summary\s+[^>\n]+|(?:ask|key|ticket|n|proof|describe|insert|one line)\b[^>\n]*)>|\b(?:TODO|TBD)\b", body, re.I):
    sys.exit("Replace the template placeholders in the PR body")

body = re.sub(r"<!--.*?(?:-->|\Z)", "", body, flags=re.S)
asks = set()
section = fence = ""
proof = False
for raw in body.splitlines():
    if raw.expandtabs(4).startswith("    "):
        continue
    line = raw.strip()
    delimiter = re.match(r"^(`{3,}|~{3,})", line)
    if fence:
        if line.startswith(fence) and not line.strip(fence[0]):
            fence = ""
        continue
    if delimiter:
        fence = delimiter[1]
        continue
    if line.startswith(">"):
        continue
    heading = re.fullmatch(r"#{1,6}\s+(.+)", line)
    if heading:
        section = line
        continue
    if section == "## Ticket coverage" and re.match(r"^(?:[-*+]|\d+\.)\s", line):
        row = re.fullmatch(r"-\s+(\S(?:.*\S)?):\s*(?:done|deferred\s*(?:->|→)\s*[A-Z][A-Z0-9]*-[1-9][0-9]*)", line)
        if not row:
            sys.exit(f"Invalid Ticket coverage line: {line}")
        ask = row[1].casefold()
        if ask in asks:
            sys.exit(f"Duplicate Ticket coverage item: {row[1]}")
        asks.add(ask)
    inline = re.match(r"\bRED\s*(?:->|→)\s*GREEN\b\s*[:–—-]?\s*(.*)", line)
    if inline:
        proof |= bool(re.search(r"\w", inline[1]))
    elif re.fullmatch(r"## RED\s*(?:->|→)\s*GREEN", section) and re.search(r"\w", line):
        proof = True
if not asks:
    sys.exit("Missing Ticket coverage bullets")
if "security" in needs.splitlines() and not proof:
    sys.exit("Code changes need nonempty RED -> GREEN proof")
if ticket_path:
    ticket = Path(ticket_path).read_text(encoding="utf-8")
    dod = re.search(r"^(?:#{1,6}\s+)?DoD[ \t]*\r?\n(.*?)(?=^#{1,6}\s|^(?:Proof|Agent detail)$|\Z)", ticket, re.M | re.S)
    required = re.findall(r"^\s*(?:[-*]|\d+\.)\s+([^\n]+)", dod[1], re.M) if dod else []
    if not required:
        sys.exit("Ticket mirror needs a DoD list")
    for ask in required:
        if ask.strip().casefold() not in asks:
            sys.exit(f"Ticket coverage is missing the DoD item: {ask}")
PY
