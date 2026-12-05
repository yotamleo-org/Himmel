#!/usr/bin/env bash
set -uo pipefail
command -v python3 >/dev/null 2>&1 || { echo "chief-run-mix: python3 is required" >&2; exit 2; }
exec python3 -I - "$@" <<'PY'
import argparse
from datetime import datetime, timezone
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
from urllib.parse import quote

SOURCES = ("pr_watch", "worker_send", "delegate_completion", "operator", "other")
RUNS = "orchestration_v2_projection_runs"
TURNS = "orchestration_v2_projection_provider_turns"
PROVIDERS = "orchestration_v2_projection_provider_threads"
ITEMS = "orchestration_v2_projection_turn_items"
NOTED = re.compile(r"(noted|acknowledged)\b", re.I)
MERGED = re.compile(r"#(\d+): merged")
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        print(f"chief-run-mix: error: {message}", file=sys.stderr)
        sys.exit(2)


def moment(text):
    try:
        value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        raise argparse.ArgumentTypeError(f"not an ISO timestamp: {text!r}")
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def stamp(text):
    if not text:
        return None
    try:
        return moment(text)
    except argparse.ArgumentTypeError:
        return None


def source_of(message_id):
    if not message_id:
        return "other"
    if message_id.startswith("message:pr-watch:"):
        return "pr_watch"
    if ":thread-send:" in message_id:
        return "worker_send"
    if message_id.startswith("message:thread:"):
        return "delegate_completion"
    if UUID.fullmatch(message_id) or message_id.startswith("mcp:"):
        return "operator"
    return "other"


def nearest(values, fraction):
    if not values:
        return 0
    return values[min(len(values) - 1, int(fraction * len(values)))]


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


def load(path, thread):
    result, failure = None, None
    for _ in range(3):
        before = signature(path)
        try:
            result = snapshot(path, thread)
        except (sqlite3.Error, OSError) as err:
            failure = err
            continue
        if signature(path) == before:
            return result
    if result is None:
        raise failure
    print("chief-run-mix: warning: the database changed while it was read; figures are a best-effort snapshot", file=sys.stderr)
    return result


def snapshot(path, thread):
    wal, shm = path + "-wal", path + "-shm"
    pending = os.path.isfile(wal) and os.path.getsize(wal) > 0
    if not pending:
        return read(connect(path, "mode=ro&immutable=1"), thread)
    if os.path.exists(shm):
        try:
            return read(connect(path, "mode=ro"), thread)
        except sqlite3.OperationalError:
            pass
    with tempfile.TemporaryDirectory(prefix="chief-run-mix-") as scratch:
        copy = os.path.join(scratch, "state.sqlite")
        shutil.copyfile(path, copy)
        shutil.copyfile(wal, copy + "-wal")
        return read(connect(copy, "mode=rwc"), thread)


def read(db, thread):
    where, args = ("WHERE thread_id = ?", (thread,)) if thread else ("", ())
    runs = [json.loads(p) for (p,) in db.execute(f"SELECT payload_json FROM {RUNS} {where}", args)]
    usage = {}
    context = {}
    for payload in (row[0] for row in db.execute(f"SELECT payload_json FROM {TURNS} {where}", args)):
        turn = json.loads(payload)
        node = turn.get("nodeId")
        used = turn.get("turnTokenUsage") or {}
        slot = usage.setdefault(node, [0, 0, 0])
        slot[0] += used.get("inputTokens") or 0
        slot[1] += used.get("cachedInputTokens") or 0
        slot[2] += used.get("outputTokens") or 0
        window = (turn.get("tokenUsage") or {}).get("usedTokens")
        if window:
            context[node] = max(context.get(node, 0), window)
    live = {}
    for payload in (row[0] for row in db.execute(f"SELECT payload_json FROM {PROVIDERS} {where}", args)):
        provider = json.loads(payload)
        live[provider.get("id")] = (provider.get("contextUsage") or {}).get("usedTokens") or 0
    last = {}
    for run_id, payload in db.execute(
        f"SELECT run_id, payload_json FROM {ITEMS} {where + ' AND' if where else 'WHERE'} type = 'assistant_message' ORDER BY ordinal",
        args,
    ):
        last[run_id] = (json.loads(payload).get("text") or "").strip()
    merged = {}
    for run_id, payload in db.execute(
        f"SELECT run_id, payload_json FROM {ITEMS} {where + ' AND' if where else 'WHERE'} type = 'notification'", args
    ):
        summary = json.loads(payload).get("summary") or ""
        for number in MERGED.findall(summary):
            merged.setdefault(number, set()).add(run_id)
    return runs, usage, context, live, last, merged


def main():
    parser = Parser(prog="chief-run-mix.sh", description="Read-only run-mix baseline for a T3 thread.")
    parser.add_argument("--thread", help="thread id to measure (default: every thread)")
    parser.add_argument("--since", type=moment, help="ISO start, inclusive, on a run's requestedAt")
    parser.add_argument("--until", type=moment, help="ISO end, inclusive, on a run's requestedAt")
    parser.add_argument("--merged-prs", type=int, help="merged PR count for the per-PR figures (default: counted from watch notifications)")
    parser.add_argument("--json", action="store_true", help="print one JSON object")
    parser.add_argument("--db", default=os.path.expanduser("~/.t3/userdata/statev2.sqlite"), help="state database path")
    args = parser.parse_args()
    if args.merged_prs is not None and args.merged_prs < 0:
        parser.error("--merged-prs must not be negative")
    if not os.path.isfile(args.db):
        print(f"chief-run-mix: no T3 database at {args.db}", file=sys.stderr)
        return 3
    try:
        runs, usage, context, live, last, merged = load(args.db, args.thread)
    except (sqlite3.Error, json.JSONDecodeError, OSError) as err:
        print(f"chief-run-mix: cannot read {args.db}: {err}", file=sys.stderr)
        return 3

    picked = []
    for run in runs:
        requested = stamp(run.get("requestedAt"))
        if requested is None:
            continue
        if args.since and requested < args.since:
            continue
        if args.until and requested > args.until:
            continue
        picked.append((requested, run))
    ids = {run["id"] for _, run in picked}

    by_source = dict.fromkeys(SOURCES, 0)
    tokens = [0, 0, 0]
    waits, busy, noted, max_context, current = [], 0.0, 0, 0, 0
    times, spans = [], []
    for requested, run in picked:
        by_source[source_of(run.get("userMessageId"))] += 1
        slot = usage.get(run.get("rootNodeId"), [0, 0, 0])
        tokens = [a + b for a, b in zip(tokens, slot)]
        max_context = max(max_context, context.get(run.get("rootNodeId"), 0))
        current = max(current, live.get(run.get("providerThreadId"), 0))
        started, completed = stamp(run.get("startedAt")), stamp(run.get("completedAt"))
        times.append(requested)
        if started:
            waits.append((started - requested).total_seconds())
        if started and completed:
            spans.append((started, completed))
            times.append(completed)
        text = last.get(run["id"], "")
        if NOTED.match(text):
            noted += 1
    context_source = "turn_usage" if max_context else "current_thread"
    max_context = max_context or current
    waits.sort()
    lo = args.since or (min(times) if times else None)
    hi = args.until or (max(times) if times else None)
    window = (hi - lo).total_seconds() if lo and hi else 0.0
    reach = None
    for begin, end in sorted(spans):
        begin, end = max(begin, lo), min(end, hi)
        if end <= begin:
            continue
        begin = max(begin, reach) if reach else begin
        if end > begin:
            busy += (end - begin).total_seconds()
            reach = end
    count = args.merged_prs if args.merged_prs is not None else sum(1 for runs_of in merged.values() if runs_of & ids)
    count_source = "flag" if args.merged_prs is not None else "watch_notifications"
    total = len(picked)
    result = {
        "thread": args.thread,
        "since": lo.isoformat().replace("+00:00", "Z") if lo else None,
        "until": hi.isoformat().replace("+00:00", "Z") if hi else None,
        "runs": total,
        "by_source": by_source,
        "noted_only": noted,
        "tokens": {"input": tokens[0], "cached": tokens[1], "output": tokens[2]},
        "merged_prs": count,
        "merged_prs_source": count_source,
        "runs_per_merged_pr": round(total / count, 2) if count else None,
        "input_tokens_per_merged_pr": round(tokens[0] / count) if count else None,
        "queue_wait_s": {
            "p50": round(nearest(waits, 0.5), 1),
            "p90": round(nearest(waits, 0.9), 1),
            "max": round(waits[-1], 1) if waits else 0,
        },
        "busy_s": round(busy, 1),
        "window_s": round(window, 1),
        "busy_pct": round(100 * busy / window, 1) if window > 0 else 0.0,
        "max_context_tokens": max_context,
        "max_context_source": context_source,
    }
    if args.json:
        print(json.dumps(result, sort_keys=True))
        return 0
    print(f"thread        {args.thread or 'all'}")
    print(f"window        {result['since']} .. {result['until']}")
    print(f"runs          {total}")
    for name in SOURCES:
        print(f"  {name:20s}{by_source[name]:5d}")
    print(f"noted_only    {noted}")
    print(f"tokens        input {tokens[0]:,}  cached {tokens[1]:,}  output {tokens[2]:,}")
    print(f"merged_prs    {count} ({count_source})")
    if count:
        print(f"per merged PR {result['runs_per_merged_pr']} runs, {result['input_tokens_per_merged_pr']:,} input tokens")
    wait = result["queue_wait_s"]
    print(f"queue wait s  p50 {wait['p50']}  p90 {wait['p90']}  max {wait['max']}")
    print(f"busy          {result['busy_pct']}% ({result['busy_s']}s of {result['window_s']}s)")
    print(f"max context   {max_context:,} ({context_source})")
    return 0


sys.exit(main())
PY
