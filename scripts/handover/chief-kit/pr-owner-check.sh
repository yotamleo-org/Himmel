#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/git-clean.sh
. "$HERE/../../lib/git-clean.sh" || exit 3
git_env_scrub
repo="$(cd "$HERE/../../.." && pwd)"
usage() { echo "usage: pr-owner-check.sh [--repo <path>]" >&2; exit 2; }
unavailable() { echo "pr-owner-check: unknown ($1)" >&2; exit 3; }
case "$#" in
    0) ;;
    2) [ "$1" = --repo ] || usage; repo="$2" ;;
    *) usage ;;
esac

origin="${GH_REPO:-}"
[ -n "$origin" ] || origin="$(git -C "$repo" remote get-url origin)" || unavailable "the repository has no origin"
nwo="$(printf '%s\n' "$origin" | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
[[ "$nwo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || unavailable "the repository has no owner/name"

export HIMMEL_QUOTA_DIR="${HIMMEL_QUOTA_DIR:-${TICKET_STATUS_STATE_DIR:-$HOME/.himmel/state}/quota}"
rc=0
prs="$(TICKET_STATUS_STATE_DIR=/dev/null bash "$HERE/orphan-pr-check.sh" --doc /dev/null --repo "$repo")" || rc=$?
case "$rc" in
    0) exit 0 ;;
    1) [ -n "$prs" ] || unavailable "the open-PR list came back empty" ;;
    *) unavailable "the open-PR list could not be read" ;;
esac

python3 -I - "${T3_USERDATA:-${T3CODE_HOME:-$HOME/.t3}/userdata}/statev2.sqlite" "${CP_STATE_DIR:-$HOME/.himmel/state/cp}/chief-target.json" \
    "$HERE/../../lanes/routing-table.json" "$nwo" "$prs" <<'PY'
import json
import os
import re
import sqlite3
import sys
import urllib.parse

db, registry, table, nwo, listed = sys.argv[1:6]
ROUTE = re.compile(r"^ROUTE:[ \t]*(\S+)", re.M)


def role_of(con, thread, chiefs, families):
    if thread in chiefs:
        return "chief"
    first = con.execute(
        "SELECT json_extract(payload_json, '$.text') FROM orchestration_v2_projection_messages "
        "WHERE thread_id = ? AND role = 'user' ORDER BY created_at, message_id LIMIT 1", (thread,)).fetchone()
    route = ROUTE.search(first[0]) if first and first[0] else None
    kind = route.group(1) if route else None
    if kind not in families:
        return "unknown"
    if families[kind] == "chief":
        return "chief"
    return "ship" if kind == "ship-only-resume" else "worker"


def main():
    chiefs = set()
    if os.path.exists(registry):
        with open(registry, encoding="utf-8") as f:
            chiefs = {c["threadId"] for c in json.load(f)["chiefs"].values() if c.get("threadId")}
    with open(table, encoding="utf-8") as f:
        families = {kind: row["family"] for row in json.load(f)["rows"] for kind in row["kinds"]}
    con = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True, timeout=2)
    linked = {}
    for thread, payload in con.execute(
            "SELECT thread_id, payload_json FROM orchestration_v2_projection_threads "
            "WHERE deleted_at IS NULL AND archived_at IS NULL ORDER BY thread_id"):
        body = json.loads(payload)
        override = body.get("settledOverride")
        if override == "settled" or (override is None and body.get("settledAt")):
            continue
        for link in body.get("pullRequests") or []:
            if link.get("source") != "stack-dismissed" and link["repository"].lower() == nwo.lower():
                linked.setdefault(str(link["number"]), []).append(thread)
    rows = []
    for line in listed.splitlines():
        _, number, branch = line.split(" ", 2)
        roles = [(role_of(con, t, chiefs, families), t) for t in linked.get(number, [])]
        found = {role for role, _ in roles}
        if "worker" in found:
            continue
        name = "UNOWNED" if not roles else "ROLE-UNKNOWN" if "unknown" in found else "SHIP-LINE-ONLY"
        rows.append(" ".join([name, number, branch] + ["%s:%s" % r for r in roles]))
    return rows


try:
    rows = main()
except (sqlite3.Error, OSError, ValueError, KeyError, TypeError, AttributeError) as e:
    print("pr-owner-check: unknown (T3 threads or roles could not be read: %s)" % type(e).__name__, file=sys.stderr)
    sys.exit(3)
if rows:
    print("\n".join(rows))
    sys.exit(1)
PY
