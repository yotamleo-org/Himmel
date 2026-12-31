#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || exit 3
git_env_scrub
# shellcheck source=../../lib/jira-project.sh
. "$HERE/../../lib/jira-project.sh" || exit 3
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
repo="$(cd "$HERE/../../.." && pwd)"
usage() {
    cat >&2 <<'TXT'
usage: ticket-work-check.sh [--repo <path>]
Reads the local Jira copy, the T3 threads and one list of open pull requests, and changes nothing. Prints
  NOBODY <KEY> <status> since <day>    in work and unchanged for a day or more, with no open pull request and no live thread that names it
  DONE-WITH-OPEN-PR <KEY> #<number>    done for a day or more, while an open pull request names it in its title
exit 0: nothing; 1: rows; 2: usage; 3: something could not be read
TXT
    exit 2
}
unavailable() { echo "ticket-work-check: unknown ($1)" >&2; exit 3; }
case "$#" in
    0) ;;
    2) [ "$1" = --repo ] || usage; repo="$2" ;;
    *) usage ;;
esac

cd "$repo" || unavailable "no folder $repo"
mirror="$(jira_mirror_dir)" && [ -f "$mirror/.cursor.json" ] || unavailable "no local Jira copy"
jq -e 'type == "object" and (has("complete") | not)' "$mirror/.cursor.json" >/dev/null 2>&1 || unavailable "the local Jira copy is not complete"
prs="$(GH_READ_NO_MAIN_FALLBACK=1 ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 30} "$HERE/../../lib/gh-read.sh" pr list --state open --limit 1000 --json number,title,headRefName)" \
    || unavailable "the open-PR list could not be read"

python3 -I - "$mirror" "${T3_USERDATA:-${T3CODE_HOME:-$HOME/.t3}/userdata}/statev2.sqlite" 3<<<"$prs" <<'PY'
import glob
import json
import os
import re
import sqlite3
import sys
import urllib.parse
from datetime import datetime, timedelta, timezone

mirror, db = sys.argv[1:3]
listed = os.fdopen(3, encoding="utf-8").read()
KEY = re.compile(r"\b([A-Za-z][A-Za-z0-9_]*-[0-9]+)\b")
OTHER = re.compile(r"#[0-9]+|\b[A-Z][A-Z0-9_]*-[0-9]+")
FIELD = re.compile(r'^(key|status|statusCategory|updated|resolved): "(.*)"$', re.M)


def tickets():
    old = datetime.now(timezone.utc) - timedelta(days=1)
    for path in glob.glob(os.path.join(glob.escape(mirror), "*-*.md")):
        with open(path, encoding="utf-8", errors="replace") as f:
            t = dict(FIELD.findall(f.read(4096).split("\n---\n", 1)[0]))
        since = t.get("resolved") if t.get("statusCategory") == "Done" else None
        if t.get("statusCategory") in ("In Progress", "Done") and datetime.strptime(since or t["updated"], "%Y-%m-%dT%H:%M:%S.%f%z") < old:
            yield t


def live_names():
    con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
    for title, payload in con.execute(
            "SELECT title, payload_json FROM orchestration_v2_projection_threads WHERE deleted_at IS NULL AND archived_at IS NULL"):
        body = json.loads(payload)
        override = body.get("settledOverride")
        if override == "settled" or (override is None and body.get("settledAt")):
            continue
        yield " ".join(str(x) for x in (title, body.get("branch"), os.path.basename(body.get("worktreePath") or "")))


def main():
    open_prs = json.loads(listed)
    carried = {k.upper() for pr in open_prs for k in KEY.findall(pr["title"] + " " + pr["headRefName"])}
    names = " ".join(live_names())
    numbers = set(re.findall(r"(?<![0-9])[0-9]+(?![0-9])", OTHER.sub(" ", names)))
    named = {k.upper() for k in KEY.findall(names)}
    titled = {k.upper(): pr["number"] for pr in open_prs for k in KEY.findall(pr["title"])}
    rows = []
    for t in tickets():
        key = t["key"]
        if t["statusCategory"] == "Done":
            if key in titled:
                rows.append("DONE-WITH-OPEN-PR %s #%s" % (key, titled[key]))
        elif key not in carried | named and key.rsplit("-", 1)[1] not in numbers:
            rows.append("NOBODY %s %s since %s" % (key, t["status"], t["updated"][:10]))
    return sorted(rows)


try:
    rows = main()
except (sqlite3.Error, OSError, ValueError, KeyError, TypeError, AttributeError) as e:
    print("ticket-work-check: unknown (tickets, threads or pull requests could not be read: %s)" % type(e).__name__, file=sys.stderr)
    sys.exit(3)
if rows:
    print("\n".join(rows))
    sys.exit(1)
PY
