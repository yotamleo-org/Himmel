#!/usr/bin/env bash
# compact-thread.sh - the wake-only context advisor for a chief's T3 fleet workers; it never posts and runs no t3 command.
# Usage: compact-thread.sh --doc <chief-doc> [--manifest <fleet>] (--scan [--now <epoch>] | --status --thread <id> | --disposition --thread <id> --pth <pth> --instance <i>) | --codex-prompt
# Exit: 0 done, 1 any other failure, 2 usage, 3 or 4 from the table, 10 the context-defaults switch is on (nothing read, written or printed).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
REPO="$(cd "$HERE/../.." && pwd -P)" || exit 1

PROMPT='Summarize for the same worker to continue. Keep verbatim: the ticket key, the branch, the worktree path, the last pushed HEAD, the newest CHECKPOINT line, the RETASK nonce, the worker doc path, open review findings with their ids, and the remaining steps in order. Keep every operator or chief instruction still in force. Drop tool output, file dumps and superseded plans. After compacting, re-read the worker doc and the chief'"'"'s latest message before acting.'
for arg in "$@"; do
    if [ "$arg" = --codex-prompt ]; then
        [ "$#" -eq 1 ] || { echo "compact-thread: --codex-prompt takes no other argument" >&2; exit 2; }
        printf '%s\n' "$PROMPT"
        exit 0
    fi
done

command -v python3 >/dev/null 2>&1 || exit 1
# shellcheck source=../lib/context-defaults-switch.sh
. "$REPO/scripts/lib/context-defaults-switch.sh"
context_defaults_off && exit 10
exec python3 -I - "${COMPACT_THREAD_TABLE:-$HERE/thread-context-table.sh}" "$@" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9:._-]{0,127}")
TOKEN = re.compile(r"[A-Za-z0-9_.-]{1,64}")
KEY = re.compile(r"[A-Za-z]+-[0-9]+")
ELIGIBLE_ROLES = {"claude_worker", "claude_standard", "antigravity_worker", "grok_worker", "codex_worker"}
FLAGS = {"--doc": "doc", "--manifest": "manifest", "--thread": "thread", "--pth": "pth",
         "--instance": "instance", "--now": "now"}
MODES = {"--scan": "scan", "--status": "status", "--disposition": "disposition"}
USAGE = ("usage: compact-thread.sh --doc <chief-doc> [--manifest <fleet>] "
         "(--scan [--now <epoch>] | --status --thread <id> | --disposition --thread <id> --pth <pth> --instance <i>)"
         " | --codex-prompt")


def usage(why=""):
    print(f"compact-thread: {why + ': ' if why else ''}{USAGE}", file=sys.stderr)
    sys.exit(2)


def parse(argv):
    opts = dict.fromkeys(list(FLAGS.values()) + ["mode"])
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in MODES:
            if opts["mode"]:
                usage("one mode only")
            opts["mode"] = MODES[arg]
            i += 1
        elif arg in FLAGS:
            if i + 1 >= len(argv) or opts[FLAGS[arg]] is not None:
                usage(f"{arg} needs one value")
            opts[FLAGS[arg]] = argv[i + 1]
            i += 2
        else:
            usage(f"unknown argument {arg}")
    mode = opts["mode"]
    if not mode or not opts["doc"] or not os.path.isfile(opts["doc"]):
        usage("--doc must name a chief document and one mode is needed")
    wanted = {"scan": {"doc", "manifest", "now"}, "status": {"doc", "manifest", "thread"},
              "disposition": {"doc", "manifest", "thread", "pth", "instance"}}[mode]
    needed = {"scan": {"doc"}, "status": {"doc", "thread"}, "disposition": {"doc", "thread", "pth", "instance"}}[mode]
    for name in FLAGS.values():
        if opts[name] is not None and name not in wanted:
            usage(f"--{name} is not valid with --{mode}")
        if name in needed and opts[name] is None:
            usage(f"--{name} is required with --{mode}")
    if opts["thread"] is not None and not ID.fullmatch(opts["thread"]):
        usage("bad --thread")
    if opts["now"] is not None and not opts["now"].isdigit():
        usage("bad --now")
    return opts


def read_table(table, opts):
    cmd = ["bash", table, "--doc", opts["doc"]] + (["--manifest", opts["manifest"]] if opts["manifest"] else []) + ["--json"]
    done = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True)
    if done.returncode in (3, 4):
        sys.exit(done.returncode)
    if done.returncode != 0:
        sys.exit(1)
    rows = json.loads(done.stdout)
    if not isinstance(rows, list):
        sys.exit(1)
    return rows


def read_workers(opts):
    path = Path(opts["manifest"]) if opts["manifest"] else Path(opts["doc"]).with_suffix(".fleet.json")
    try:
        fleet = json.loads(path.read_text())
    except FileNotFoundError:
        return []
    workers = fleet.get("workers") if isinstance(fleet, dict) else None
    return [w for w in workers if isinstance(w, dict)] if isinstance(workers, list) else []


def doc_key(workers, thread):
    for row in workers:
        if row.get("t3_thread") == thread and row.get("t3_kind") != "ask" and isinstance(row.get("doc"), str):
            found = KEY.match(os.path.basename(row["doc"]))
            return found[0].upper() if found else "-"
    return "-"


def decide(row, workers):
    """One decision function for every mode: (action, reason)."""
    mine = [w for w in workers if w.get("t3_thread") == row["thread_id"] and w.get("t3_kind") != "ask"]
    if len(mine) != 1 or row["settled"] or row["budget_role"] not in ELIGIBLE_ROLES:
        return "none", "not-eligible"
    if row["compactions"] >= 3:
        return "handover", "third-compaction"
    if not row["context_known"] and row["executed_runs"] >= 1:
        return "unmeasured", None
    return "none", None


def shaped(rows):
    out = {}
    for row in rows:
        thread = row.get("thread_id")
        pth = row.get("provider_thread_id") or "-"
        instance = row.get("instance") or "-"
        if not (isinstance(thread, str) and ID.fullmatch(thread) and (pth == "-" or ID.fullmatch(pth))
                and (instance == "-" or TOKEN.fullmatch(instance))):
            continue
        if not (isinstance(row.get("driver"), str) and TOKEN.fullmatch(row["driver"])
                and isinstance(row.get("budget_role"), str) and TOKEN.fullmatch(row["budget_role"])
                and isinstance(row.get("compactions"), int) and isinstance(row.get("executed_runs"), int)
                and isinstance(row.get("budget_limit"), int)):
            continue
        out[thread] = dict(row, provider_thread_id=pth, instance=instance, settled=bool(row.get("settled")),
                           context_known=bool(row.get("context_known")))
    return out


def records_path(doc):
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local/state")
    digest = hashlib.sha256(os.path.realpath(doc).encode()).hexdigest()
    return Path(base) / "himmel/t3-compact" / f"{digest}.tsv"


def read_records(path):
    records = {}
    try:
        lines = path.read_text().splitlines()
    except FileNotFoundError:
        return records
    for line in lines:
        parts = line.split(" ")
        if len(parts) == 4 and ID.fullmatch(parts[0]):
            records[parts[0]] = tuple(parts[1:])
    return records


def write_records(path, records):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle = tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False)
    try:
        with handle:
            for thread, (pth, k, action) in records.items():
                handle.write(f"{thread} {pth} {k} {action}\n")
        os.replace(handle.name, path)
    except OSError:
        try:
            os.unlink(handle.name)
        except OSError:
            pass
        raise


def main():
    table, opts = sys.argv[1], parse(sys.argv[2:])
    snapshot = shaped(read_table(table, opts))
    workers = read_workers(opts)
    mode = opts["mode"]
    if mode == "scan":
        path = records_path(opts["doc"])
        records = read_records(path)
        before = dict(records)
        wakes = []
        for thread, row in snapshot.items():
            action, reason = decide(row, workers)
            if action == "none":
                continue
            generation = (row["provider_thread_id"], str(row["compactions"]), action)
            if records.get(thread) == generation:
                continue
            records[thread] = generation
            wakes.append(f"WAKE t3-ctx {doc_key(workers, thread)} {thread} pth={row['provider_thread_id']} "
                         f"k={row['compactions']} action={action}{' reason=' + reason if reason else ''} "
                         f"budget_role={row['budget_role']} driver={row['driver']} limit={row['budget_limit']}")
        if wakes:
            print("\n".join(wakes), flush=True)
        if records != before:
            write_records(path, records)
        return 0
    thread = opts["thread"]
    row = snapshot.get(thread)
    if mode == "status":
        if row is None:
            print(f"DECISION {thread} absent")
            return 0
        action, reason = decide(row, workers)
        print(f"DECISION {thread} pth={row['provider_thread_id']} k={row['compactions']} instance={row['instance']} "
              f"{action}{' reason=' + reason if reason else ''}")
        return 0
    if row is None:
        why = "absent"
    else:
        action, reason = decide(row, workers)
        if reason == "not-eligible":
            why = "not-eligible"
        elif row["provider_thread_id"] != opts["pth"]:
            why = "rotated"
        elif row["instance"] != opts["instance"]:
            why = "instance"
        elif action == "handover":
            why = "third-compaction"
        elif action == "unmeasured":
            why = "unmeasured"
        else:
            why = ""
    print(f"DISPOSITION {thread} {'handover reason=' + why if why else 'no-action'}")
    return 0


try:
    sys.exit(main())
except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
    print(f"compact-thread: {type(error).__name__}", file=sys.stderr)
    sys.exit(1)
PY
