#!/usr/bin/env bash
# scripts/t3/t3-fail-rows.sh - the T3 failure rows chief-wait.sh (CHIEF_WAIT_T3_FAIL) and the mode=t3 poller read.
#
# Usage: t3-fail-rows.sh --doc <chief doc>
# Prints one tab row `<TICKET> <threadId> <runId> <class> <code> <reset_at>` per event, `-` for an empty field, ids and
# enum values only (never a title or message text), for the unsettled worker threads named by <doc minus .md>.fleet.json:
#   - a run with status error|failed: class and code from its last error item (a provider safety refusal is class
#     safety_refusal), reset_at from a usage_limit reset;
#   - a thread whose last run completed early (launch-preflight.sh early-exit --rows): class early_exit, code = item count.
# The run id is r<ordinal>. A run started by a nudge or reply, not a launch, is never an early exit.
# Reads statev2.sqlite read-only and leaves no -wal/-shm file. An unreadable or missing database prints nothing.
# rc: 0 rows printed or none; 2 usage or unreadable fleet manifest; 3 no database, unreadable database or early-exit failure.
# Env seams: T3_CTX_DB (state database), T3CODE_HOME.
# Platform: bash 3.2+, python3, jq.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
command -v python3 >/dev/null 2>&1 || { echo "t3-fail-rows: python3 is required" >&2; exit 2; }
exec python3 -I - "$HERE/launch-preflight.sh" "$@" <<'PY'
import argparse
import json
import os
import re
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tempfile
from pathlib import Path
from urllib.parse import quote

THREADS = "orchestration_v2_projection_threads"
RUNS = "orchestration_v2_projection_runs"
ITEMS = "orchestration_v2_projection_turn_items"
COUNTS = "orchestration_v2_projection_thread_item_counts"
FAILED = ("error", "failed")
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9:._-]{0,79}")
ENUM = re.compile(r"[A-Za-z0-9-][A-Za-z0-9._:-]{0,79}")
RESET = re.compile(r"[0-9][0-9TZ:.+-]*")
TICKET = re.compile(r"(?<!\w)[A-Z][A-Z0-9_]*-[0-9]+(?!\w)")
SAFETY = re.compile(r"cyberpolicy|refusal|safety", re.I)
GIT_VALUE_OPTIONS = ("-C", "-c", "--git-dir", "--work-tree", "--namespace")
SEPARATORS = (";", "&&", "||", "|", "&", "(", ")")
SHELLS = ("bash", "sh", "zsh", "dash")
ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*=.*")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        print(f"t3-fail-rows: error: {message}", file=sys.stderr)
        sys.exit(2)


def literal(value):
    return "CAST(X'" + value.encode().hex() + "' AS TEXT)"


def connect(path, flags):
    uri = "file:" + quote(os.path.abspath(path)) + "?" + flags
    db = sqlite3.connect(uri, uri=True, timeout=2.0)
    db.execute("PRAGMA query_only = ON")
    return db


def signature(path):
    parts = []
    for name in (path, path + "-wal"):
        try:
            info = os.stat(name)
            parts.append((info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns))
        except OSError:
            parts.append(None)
    return parts


def snapshot(path, owned):
    wal, shm = path + "-wal", path + "-shm"
    if not (os.path.isfile(wal) and os.path.getsize(wal) > 0):
        return read(path, "mode=ro&immutable=1", owned)
    if os.path.exists(shm):
        try:
            return read(path, "mode=ro", owned)
        except sqlite3.OperationalError:
            pass
    with tempfile.TemporaryDirectory(prefix="t3-fail-rows-") as scratch:
        copy = os.path.join(scratch, "state.sqlite")
        shutil.copyfile(path, copy)
        shutil.copyfile(wal, copy + "-wal")
        return read(copy, "mode=rwc", owned)


def load(path, owned):
    result, failure = None, None
    for _ in range(3):
        before = signature(path)
        try:
            result = snapshot(path, owned)
        except (sqlite3.Error, OSError) as err:
            failure = err
            continue
        if signature(path) == before:
            return result
    if result is None:
        raise failure
    return result


def fleet_ids(doc):
    manifest = doc.with_suffix(".fleet.json")
    try:
        fleet = json.loads(manifest.read_text())
    except FileNotFoundError:
        return set()
    workers = fleet.get("workers")
    if workers is None:
        workers = fleet.get("legs", [])
    if not isinstance(workers, list):
        raise ValueError("workers must be an array")
    return {thread for row in workers if isinstance(thread := row.get("t3_thread"), str)
            and thread != "pending" and ID.fullmatch(thread)}


def git_commits(words, at):
    while at < len(words) and words[at].startswith("-"):
        at += 2 if words[at] in GIT_VALUE_OPTIONS else 1
    return at < len(words) and words[at] == "commit"


def shell_commits(words, at, depth):
    for flag in range(at, len(words)):
        if not words[flag].startswith("-"):
            return False
        if not words[flag].startswith("--") and "c" in words[flag]:
            return flag + 1 < len(words) and has_commit(words[flag + 1], depth + 1)
    return False


def has_commit(command, depth=0):
    lexer = shlex.shlex(command.replace("\n", " ; "), posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = ""
    try:
        words = list(lexer)
    except ValueError:
        return False
    start = True
    for at, word in enumerate(words):
        if word in SEPARATORS:
            start = True
            continue
        if not start or ASSIGNMENT.fullmatch(word):
            continue
        start = False
        name = word.rsplit("/", 1)[-1]
        if name == "git" and git_commits(words, at + 1):
            return True
        if name in SHELLS and depth < 3 and shell_commits(words, at + 1, depth):
            return True
    return False


def trigger_of(message_id):
    message_id = message_id or ""
    if message_id.startswith("mcp:launch:") or message_id.startswith("message:delegated-task"):
        return "launch"
    if ":thread-send:" in message_id:
        return "chief-nudge"
    return "nudge"


def read(path, flags, owned):
    db = connect(path, flags)
    try:
        return project(db, owned)
    finally:
        db.close()


def project(db, owned):
    marks = ", ".join(map(literal, sorted(owned)))
    db.execute("BEGIN")
    threads = {}
    for thread_id, title, payload in db.execute(
        f"""SELECT thread_id, title, payload_json FROM {THREADS}
            WHERE thread_id IN ({marks}) AND deleted_at IS NULL AND archived_at IS NULL"""
    ):
        body = json.loads(payload)
        override = body.get("settledOverride")
        if override == "settled" or (override is None and body.get("settledAt")):
            continue
        match = TICKET.search(title)
        threads[thread_id] = {"ticket": match[0] if match else None, "pullRequests": body.get("pullRequests") or []}
    runs = {}
    for thread_id, ordinal, status, payload in db.execute(
        f"""SELECT thread_id, ordinal, status, payload_json FROM {RUNS}
            WHERE thread_id IN ({marks}) AND status <> 'queued' ORDER BY thread_id, ordinal"""
    ):
        if thread_id in threads:
            runs.setdefault(thread_id, []).append((ordinal, status, json.loads(payload).get("userMessageId")))
    failures = {}
    for thread_id, ordinal, payload in db.execute(
        f"""SELECT r.thread_id, r.ordinal, i.payload_json FROM {RUNS} r
            JOIN {ITEMS} i ON i.run_id = r.run_id AND i.type = 'error'
            WHERE r.thread_id IN ({marks}) AND r.status IN ('error', 'failed')
            ORDER BY i.updated_at, i.ordinal"""
    ):
        failures[(thread_id, ordinal)] = json.loads(payload).get("failure") or {}
    counts = dict(db.execute(f"SELECT thread_id, item_count FROM {COUNTS} WHERE thread_id IN ({marks})"))
    commits = {}
    for thread_id, command in db.execute(
        f"""SELECT thread_id, json_extract(payload_json, '$.input') FROM {ITEMS}
            WHERE thread_id IN ({marks}) AND type = 'command_execution'
              AND CAST(json_extract(payload_json, '$.exitCode') AS TEXT) = '0'
              AND json_extract(payload_json, '$.input') LIKE '%commit%'"""
    ):
        if has_commit(command or ""):
            commits[thread_id] = commits.get(thread_id, 0) + 1
    return threads, runs, failures, counts, commits


def token(value, pattern, fallback):
    return value if isinstance(value, str) and pattern.fullmatch(value) else fallback


def failure_rows(threads, runs, failures):
    rows = []
    for thread_id, history in runs.items():
        ticket = threads[thread_id]["ticket"]
        if not ticket:
            continue
        for ordinal, status, _ in history:
            if status not in FAILED:
                continue
            failure = failures.get((thread_id, ordinal), {})
            kind = token(failure.get("class"), ENUM, "unknown")
            code = token(failure.get("code"), ENUM, "-")
            if SAFETY.search(code) or SAFETY.search(kind):
                kind = "safety_refusal"
            reset = token(failure.get("resetAt"), RESET, "-") if kind == "usage_limit" else "-"
            rows.append((ticket, thread_id, f"r{ordinal}", kind, code, reset))
    return rows


def early_exit_input(threads, runs, counts, commits):
    records = []
    for thread_id, history in runs.items():
        ordinal, status, message = history[-1]
        info = threads[thread_id]
        if not info["ticket"]:
            continue
        records.append({
            "threadId": thread_id, "title": "", "status": status, "itemCount": counts.get(thread_id, 0),
            "commitCount": commits.get(thread_id, 0), "pullRequests": info["pullRequests"],
            "ticket": info["ticket"], "runId": f"r{ordinal}", "triggerSource": trigger_of(message),
        })
    return json.dumps(records)


def main():
    parser = Parser(prog="t3-fail-rows.sh", description="Read-only T3 failure rows for a chief.")
    parser.add_argument("--doc", type=Path, required=True, help="chief document")
    args = parser.parse_args(sys.argv[2:])
    if not args.doc.is_file():
        parser.error("--doc must name a chief document")
    try:
        owned = fleet_ids(args.doc)
    except (OSError, ValueError, AttributeError) as err:
        print(f"t3-fail-rows: cannot read the fleet manifest: {err}", file=sys.stderr)
        return 2
    home = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3")
    db = Path(os.environ.get("T3_CTX_DB") or home / "userdata/statev2.sqlite")
    if not db.is_file():
        print(f"t3-fail-rows: no T3 database at {db}", file=sys.stderr)
        return 3
    if not owned:
        return 0
    try:
        threads, runs, failures, counts, commits = load(str(db), owned)
    except (sqlite3.Error, json.JSONDecodeError, OSError, TypeError, AttributeError) as err:
        print(f"t3-fail-rows: cannot read {db}: {err}", file=sys.stderr)
        return 3
    lines = ["\t".join(row) for row in failure_rows(threads, runs, failures)]
    done = subprocess.run(["bash", sys.argv[1], "early-exit", "--rows"],
                          input=early_exit_input(threads, runs, counts, commits),
                          capture_output=True, text=True)
    if done.returncode not in (0, 1):
        print(f"t3-fail-rows: early-exit failed: {done.stderr.strip()}", file=sys.stderr)
        return 3
    lines += done.stdout.splitlines()
    for line in lines:
        print(line)
    return 0


sys.exit(main())
PY
