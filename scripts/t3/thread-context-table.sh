#!/usr/bin/env bash
# Exit: 0 ok, 2 invalid arguments, missing Python, unreadable inputs/cache or failed --thread query,
# 3 no SQLite or database, 4 chief document outside the T3 project bucket, 5 --thread names no visible thread.
# --counts prints {"total","byProvider","byRole","byProviderRole"} over the live (unsettled) threads of the
# project as one JSON line; with no T3 database it prints zero counts and exits 0.
# --failed --doc prints one row per failed run of an unsettled fleet thread:
# <TICKET> <threadId> r<ordinal> <class> <code> <resetAt>, tab-separated, `-` for empty; enum values only, no message text.
# Error text on stderr goes through redact_high (scripts/lib/redact.sh); titles are never printed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 2
project="$(bash "$HERE/thread-list.sh" --project)" || exit 2
command -v python3 >/dev/null 2>&1 || exit 2
exec python3 - "$HERE/../lanes/plugin-profiles.json" "$project" "$@" <<'PY'
import argparse
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile


THREADS = "orchestration_v2_projection_threads"
PROVIDERS = "orchestration_v2_projection_provider_threads"
TURNS = "orchestration_v2_projection_provider_turns"
VISIBLE = "t.deleted_at IS NULL AND t.thread_id NOT LIKE 'import:%'"
REVISIONS = """pth.updated_at AS provider_revision,
       (SELECT MAX(sequence) FROM orchestration_events
        WHERE stream_id = t.thread_id AND aggregate_kind = 'thread'
          AND application_event_version = 2 AND event_type = 'provider-turn.updated')
       AS application_turn_revision"""
WORKER_PROFILES = {
    "worker-impl", "worker-eval", "worker-docs", "worker-bus", "worker-vm", "worker-e2e", "worker-gcp",
}
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9:._-]{0,127}")
ENUM = re.compile(r"[A-Za-z0-9-][A-Za-z0-9._:-]{0,79}")
RESET = re.compile(r"[0-9][0-9TZ:.+-]*")
TICKET = re.compile(r"(?<!\w)[A-Z][A-Z0-9_]*-[0-9]+(?!\w)")
FIELDS = ("ticket", "thread_id", "provider_thread_id", "driver", "instance_id",
          "model", "role", "used_tokens", "limit", "threshold", "turns", "reread_tokens", "settled")


def redacted(text):
    lib = Path(sys.argv[1]).parent.parent / "lib/redact.sh"
    try:
        done = subprocess.run(["bash", "-c", '. "$1" && redact_high "$2"', "redact", str(lib), text],
                              capture_output=True, text=True, check=True)
    except (OSError, subprocess.SubprocessError):
        return "message withheld: redaction unavailable"
    return done.stdout


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        print(f"{self.prog}: error: {redacted(message)}", file=sys.stderr)
        sys.exit(2)


def literal(value):
    return "CAST(X'" + value.encode().hex() + "' AS TEXT)"


def ids(values):
    return ", ".join(map(literal, values))


def query(sql):
    result = subprocess.run(
        [sqlite, "-readonly", "-cmd", ".timeout 2000", "-json", str(db), sql],
        capture_output=True, text=True, check=True,
    )
    return json.loads(result.stdout or "[]")


def details(where, *, cache_revisions=False, extras=False):
    revisions = REVISIONS + "," if cache_revisions else ""
    more = extras_cols("t.active_provider_thread_id") + "," if extras else ""
    return query(f"""
WITH selected AS (
  SELECT t.* FROM {THREADS} t WHERE {VISIBLE} AND ({where})
), totals AS (
  SELECT pt.provider_thread_id, MAX(pt.ordinal) AS last_ordinal, COUNT(pt.provider_turn_id) AS turns,
         SUM(COALESCE(pt.payload_json ->> '$.turnTokenUsage.cachedInputTokens', 0)) AS reread,
         SUM(CASE WHEN pt.payload_json ->> '$.turnTokenUsage.usageStatus' = 'unavailable'
                  THEN 1 ELSE 0 END) AS unavailable
  FROM (SELECT DISTINCT active_provider_thread_id FROM selected) t
  JOIN {TURNS} pt ON pt.provider_thread_id = t.active_provider_thread_id
  GROUP BY pt.provider_thread_id
)
SELECT t.thread_id, t.title, t.updated_at, t.active_provider_thread_id AS provider_thread_id,
       {revisions}
       {more}
       COALESCE(pth.driver, pth.provider) AS driver,
       COALESCE(pth.provider_instance_id, t.payload_json ->> '$.providerInstanceId', pth.provider) AS instance_id,
       CASE WHEN t.archived_at IS NOT NULL OR t.payload_json ->> '$.settledOverride' = 'settled'
                 OR (t.payload_json ->> '$.settledOverride' IS NULL
                     AND t.payload_json ->> '$.settledAt' IS NOT NULL)
            THEN 1 ELSE 0 END AS settled,
       COALESCE(last.payload_json ->> '$.tokenUsage.usedTokens',
                pth.payload_json ->> '$.contextUsage.usedTokens', 0) AS used_tokens,
       last.payload_json ->> '$.tokenUsage.autoCompactThreshold' AS threshold,
       COALESCE(last.payload_json ->> '$.model', t.payload_json ->> '$.modelSelection.model', 'unknown') AS model,
       COALESCE(totals.turns, 0) AS turns,
       CASE WHEN totals.turns = totals.unavailable THEN 'unavailable' ELSE COALESCE(totals.reread, 0) END AS reread_tokens
FROM selected t
LEFT JOIN {PROVIDERS} pth ON pth.provider_thread_id = t.active_provider_thread_id
LEFT JOIN totals ON totals.provider_thread_id = t.active_provider_thread_id
LEFT JOIN {TURNS} last ON last.provider_thread_id = totals.provider_thread_id AND last.ordinal = totals.last_ordinal
ORDER BY t.updated_at DESC, t.thread_id
""")


def thread_row(thread, gen_start):
    found = details(f"t.thread_id = {literal(thread)}")
    if not found:
        return None
    row = found[0]
    known, first = 0, None
    if row["provider_thread_id"]:
        pid = literal(row["provider_thread_id"])
        known = 1 if query(f"SELECT {known_col(pid)} AS known")[0]["known"] else 0
        if gen_start is None:
            first = query(f"""SELECT payload_json ->> '$.tokenUsage.usedTokens' AS used FROM {TURNS}
                              WHERE provider_thread_id = {pid} AND payload_json ->> '$.tokenUsage.usedTokens' IS NOT NULL
                              ORDER BY ordinal LIMIT 1""")
            first = first[0]["used"] if first else None
        else:
            scope = query(f"""
WITH turns AS (
  SELECT ordinal, unixepoch(payload_json ->> '$.startedAt') AS started,
         payload_json ->> '$.tokenUsage.usedTokens' AS used
  FROM {TURNS} WHERE provider_thread_id = {pid}
), generation AS (
  SELECT * FROM turns WHERE ordinal >= (SELECT MIN(ordinal) FROM turns WHERE started >= {gen_start})
)
SELECT COUNT(*) AS turns, (SELECT COUNT(*) FROM turns) AS total,
       (SELECT used FROM generation WHERE used IS NOT NULL ORDER BY ordinal LIMIT 1) AS first_used,
       (SELECT started FROM turns ORDER BY ordinal DESC LIMIT 1) AS last_started
FROM generation""")[0]
            row["provider_turns"] = scope["total"]
            row["turns"], first = scope["turns"], scope["first_used"]
            if not row["turns"]:
                if scope["total"] and scope["last_started"] is None:
                    row["turns"] = 1
                else:
                    known = 0
    row.pop("title")
    row.update(used_tokens=row["used_tokens"] if known else None, first_used_tokens=first,
               context_known=known, settled=bool(row["settled"]))
    return row


def fleet_ids(doc, manifest):
    try:
        fleet = json.loads((manifest or doc.with_suffix(".fleet.json")).read_text())
    except FileNotFoundError:
        if manifest is not None:
            raise
        return set()
    workers = fleet.get("workers")
    if workers is None:
        workers = fleet.get("legs", [])
    return {thread for row in workers if isinstance(thread := row.get("t3_thread"), str)
            and thread != "pending" and ID.fullmatch(thread)}


def failed_rows(owned, scope):
    if not owned:
        return []
    return query(f"""
SELECT t.thread_id, t.title, r.ordinal AS ordinal,
       CAST(i.payload_json ->> '$.failure.class' AS TEXT) AS class,
       CAST(i.payload_json ->> '$.failure.code' AS TEXT) AS code,
       CAST(i.payload_json ->> '$.failure.resetAt' AS TEXT) AS reset_at, MAX(i.updated_at)
FROM {THREADS} t
JOIN orchestration_v2_projection_runs r ON r.thread_id = t.thread_id AND r.status = 'failed'
LEFT JOIN orchestration_v2_projection_turn_items i ON i.run_id = r.run_id AND i.type = 'error'
WHERE {VISIBLE} AND {scope} AND t.thread_id IN ({ids(sorted(owned))}) AND t.archived_at IS NULL
  AND COALESCE(t.payload_json ->> '$.settledOverride',
               CASE WHEN t.payload_json ->> '$.settledAt' IS NOT NULL THEN 'settled' END, '') <> 'settled'
GROUP BY r.run_id
ORDER BY r.completed_at, r.run_id
""")


def print_failed(rows):
    for row in rows:
        match = TICKET.search(row["title"])
        thread = row["thread_id"]
        if not match or not ID.fullmatch(thread):
            continue
        reset = row["reset_at"]
        fields = (match[0], thread, f'r{row["ordinal"]}',
                  row["class"] if row["class"] and ENUM.fullmatch(row["class"]) else "-",
                  row["code"] if row["code"] and ENUM.fullmatch(row["code"]) else "-",
                  reset if reset and RESET.fullmatch(reset) else "-")
        print(*fields, sep="\t")


def load_effective_limits(registry_path):
    done = subprocess.run(["node", str(registry_path.with_suffix(".mjs")), "--t3-effective-limits"], capture_output=True, text=True)
    if done.returncode != 0:
        raise ValueError(done.stderr.strip() or f"plugin-profiles --t3-effective-limits exited {done.returncode}")
    if done.stderr:
        sys.stderr.write(done.stderr)
    return json.loads(done.stdout)


def role_for(row, profiles, chief_titles, owned):
    title = row["title"].strip()
    instance = row["instance_id"] or ""
    driver = row["driver"]
    profile = instance.removeprefix("claudeAgent_") if instance.startswith("claudeAgent_") else ""
    if profile not in profiles:
        profile = ""
    if re.search(r"-(chief|console)$", title, re.I) or title in chief_titles or profile == "chief":
        return "chief"
    if re.search(r"(^|[^a-z0-9])coordinator([^a-z0-9]|$)", title, re.I):
        return "coordinator"
    if driver == "claudeAgent":
        if not row["model"].startswith("claude-haiku-") and (
            profile in WORKER_PROFILES or (instance == "claudeAgent" and row["thread_id"] in owned)
        ):
            return "claude_worker"
        return "claude_standard"
    return {"codex": "codex_worker", "antigravity": "antigravity_worker", "grok": "grok_worker"}.get(driver, "default")


def save_cache(path, rows):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as handle:
        temp = Path(handle.name)
    try:
        temp.write_text(json.dumps({"db": str(db.resolve()), "rows": rows}))
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def project_scope(project):
    return f"""t.project_id IN (
      SELECT project_id FROM projection_projects
      WHERE deleted_at IS NULL AND workspace_root = {literal(str(project))}
    )"""


@contextmanager
def cache_lock(cache):
    prim = Path(sys.argv[1]).parent.parent / "lib/prim.sh"
    lock_path = cache.with_name(cache.name + ".cache-lock")
    # with_lock owns the mutex until its callback sees EOF. The readiness byte
    # lets the Python caller bound acquisition without timing out the scan.
    command = '. "$1" && with_lock "$2" bash -c \'printf 1; read -r line || :\''
    try:
        cache.parent.mkdir(parents=True, exist_ok=True)
        holder = subprocess.Popen(
            ["bash", "-c", command, "context-cache-lock", str(prim), str(lock_path)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        yield False
        return
    with holder:
        acquired = False
        try:
            readable, _, _ = select.select([holder.stdout], [], [], 2)
            acquired = bool(readable and holder.stdout.read(1) == b"1")
            if acquired:
                yield True
                return
        finally:
            holder.stdin.close()
            if not acquired and holder.poll() is None:
                try:
                    os.killpg(holder.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
    yield False


def scan_project(scope, cache):
    cached = {}
    if cache is not None:
        try:
            data = json.loads(cache.read_text())
            cached = data["rows"] if data["db"] == str(db.resolve()) else {}
        except (OSError, ValueError, KeyError, TypeError):
            pass
    catalog = query(f"""SELECT t.thread_id, t.updated_at, t.active_provider_thread_id AS provider_thread_id,
                               {REVISIONS}
                        FROM {THREADS} t
                        LEFT JOIN {PROVIDERS} pth ON pth.provider_thread_id = t.active_provider_thread_id
                        WHERE {VISIBLE} AND {scope}
                        ORDER BY t.updated_at DESC, t.thread_id""")
    current_ids = {row["thread_id"] for row in catalog}
    cached = {key: value for key, value in cached.items() if key in current_ids}
    scanned = 0
    hits = 0
    for offset in range(0, len(catalog), 50):
        changed = []
        for entry in catalog[offset:offset + 50]:
            key = entry["thread_id"]
            if key in cached and all(field in cached[key] and cached[key][field] == value
                                     for field, value in entry.items()):
                hits += 1
            else:
                changed.append(key)
                cached.pop(key, None)
        if changed:
            batch = details(f"{scope} AND t.thread_id IN ({ids(changed)})", cache_revisions=True)
            cached.update((row["thread_id"], row) for row in batch)
            scanned += len(batch)
            if cache is not None:
                save_cache(cache, cached)
    rows = [cached[key] for entry in catalog if (key := entry["thread_id"]) in cached]
    return rows, scanned, hits


def project_rows(scope):
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    cache = Path(os.environ.get("T3_CTX_CACHE") or state / "himmel/t3-context-cache.json")
    with cache_lock(cache) as acquired:
        if not acquired:
            print("thread-context-table: cache lock unavailable; reading without cache", file=sys.stderr)
        return scan_project(scope, cache if acquired else None)


def count_live(rows):
    counts = {"total": 0, "byProvider": {}, "byRole": {}, "byProviderRole": {}}
    for row in rows:
        if row["settled"]:
            continue
        driver = row["driver"] or "unknown"
        counts["total"] += 1
        counts["byProvider"][driver] = counts["byProvider"].get(driver, 0) + 1
        counts["byRole"][row["role"]] = counts["byRole"].get(row["role"], 0) + 1
        by_role = counts["byProviderRole"].setdefault(driver, {})
        by_role[row["role"]] = by_role.get(row["role"], 0) + 1
    return counts


def render(rows, args, registry, owned):
    titles = os.environ.get("HIMMEL_T3_CHIEF_TITLES", "Manage T3 Code Sync")
    chief_titles = {title.strip() for title in titles.splitlines() if title.strip()}
    for row in rows:
        row.pop("provider_revision", None)
        row.pop("application_turn_revision", None)
        role = role_for(row, registry["profiles"], chief_titles, owned)
        match = TICKET.search(row.pop("title"))
        pspec = None
        if row["driver"] == "claudeAgent" and role == "claude_standard":
            pspec = registry["profiles"].get((row["instance_id"] or "").removeprefix("claudeAgent_"))
        local = pspec["autocompact"] if isinstance(pspec, dict) and pspec.get("localContextOverride") is True else None
        row.update(ticket=match[0] if match else None, role=role,
                   limit=local if local is not None else registry["t3RoleLimits"][role], settled=bool(row["settled"]))
        if args.json:
            brole = budget_role_of(role, row["driver"])
            row.update(budget_role=brole, budget_limit=local if local is not None else registry["t3RoleLimits"][brole],
                       instance=row.pop("x_instance"), context_known=bool(row.pop("x_known")),
                       compactions=row.pop("x_compactions"), executed_runs=row.pop("x_runs"))
    if args.over_limit:
        for row in rows:
            pth = row["provider_thread_id"]
            if (row["settled"] or row["role"] == "chief" or row["used_tokens"] <= row["limit"]
                    or not row["ticket"] or not pth or not ID.fullmatch(pth)):
                continue
            model = f'{row["driver"]}/{row["model"]}'
            if not re.fullmatch(r"[A-Za-z0-9:/._+@%-]+", model):
                continue
            fields = (row["ticket"], row["thread_id"], pth, model, row["role"],
                      row["used_tokens"], row["limit"], row["reread_tokens"])
            print(*fields, sep="\t")
    elif args.counts:
        print(json.dumps(count_live(rows)))
    elif args.json:
        print(json.dumps(rows))
    else:
        print(*FIELDS, sep="\t")
        for row in rows:
            print(*(json.dumps(row[field], ensure_ascii=False) if isinstance(row[field], str)
                    and any(c in row[field] for c in "\t\r\n") else
                    "-" if row[field] is None else row[field] for field in FIELDS), sep="\t")


ITEMS = "orchestration_v2_projection_turn_items"
RUNS = "orchestration_v2_projection_runs"
def known_col(pid):
    return f"""COALESCE((SELECT l.payload_json ->> '$.tokenUsage.usedTokens' FROM {TURNS} l
                 WHERE l.provider_thread_id = {pid} ORDER BY l.ordinal DESC LIMIT 1),
                (SELECT p2.payload_json ->> '$.contextUsage.usedTokens' FROM {PROVIDERS} p2
                 WHERE p2.provider_thread_id = {pid})) IS NOT NULL"""


def extras_cols(pid):
    return f"""(SELECT COALESCE(p2.provider_instance_id, p2.provider) FROM {PROVIDERS} p2
        WHERE p2.provider_thread_id = {pid}) AS x_instance,
       {known_col(pid)} AS x_known,
       (SELECT COUNT(*) FROM {ITEMS} i LEFT JOIN {RUNS} r ON r.run_id = i.run_id
        WHERE i.provider_thread_id = {pid} AND i.type = 'compaction' AND i.status = 'completed'
          AND COALESCE(r.status, '') <> 'rolled_back') AS x_compactions,
       (SELECT COUNT(*) FROM {RUNS} r WHERE r.provider_thread_id = {pid} AND r.status <> 'queued'
          AND r.payload_json ->> '$.startedAt' IS NOT NULL) AS x_runs"""


def apply_extras(rows):
    pids = sorted({row["provider_thread_id"] for row in rows if row["provider_thread_id"]})
    found = {}
    for offset in range(0, len(pids), 400):
        values = ", ".join(f"({literal(p)})" for p in pids[offset:offset + 400])
        for row in query(f"WITH ids(pid) AS (VALUES {values}) SELECT pid, {extras_cols('ids.pid')} FROM ids"):
            found[row["pid"]] = row
    for row in rows:
        got = found.get(row["provider_thread_id"], {})
        row.update(x_instance=got.get("x_instance"), x_known=got.get("x_known", 0),
                   x_compactions=got.get("x_compactions", 0), x_runs=got.get("x_runs", 0))


def budget_role_of(role, driver):
    return "grok_worker" if role == "default" and driver == "cursor" else role


def main():
    parser = Parser(prog="thread-context-table.sh")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--table", action="store_true")
    mode.add_argument("--json", action="store_true")
    mode.add_argument("--counts", action="store_true")
    parser.add_argument("--doc", type=Path)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--over-limit", action="store_true")
    parser.add_argument("--failed", action="store_true")
    parser.add_argument("--stats", action="store_true")
    parser.add_argument("--thread")
    parser.add_argument("--gen-start", type=int, metavar="EPOCH")
    args = parser.parse_args(sys.argv[3:])
    if args.gen_start is not None and (args.thread is None or args.gen_start < 0):
        parser.error("--gen-start requires --thread and a nonnegative epoch")
    if args.thread is not None:
        others = [a for a in sys.argv[3:] if a.startswith("--")
                  and a.partition("=")[0] not in ("--thread", "--json", "--gen-start")]
        if not args.json or others or not ID.fullmatch(args.thread):
            parser.error("--thread takes an id, --json and optional --gen-start")
        if not shutil.which(sqlite) or not db.is_file():
            return 3
        try:
            row = thread_row(args.thread, args.gen_start)
        except (subprocess.CalledProcessError, ValueError):
            print("thread-context-table: SQLite query failed for --thread", file=sys.stderr)
            return 2
        if row is None:
            return 5
        print(json.dumps(row))
        return 0
    if args.failed and (not args.doc or args.over_limit or args.table or args.json or args.counts):
        parser.error("--failed requires --doc and emits failure rows")
    if args.over_limit and (not args.doc or args.table or args.json or args.counts):
        parser.error("--over-limit requires --doc and emits wake rows")
    if args.counts and args.doc:
        parser.error("--counts covers the whole project and takes no --doc")
    if args.manifest and not args.doc:
        parser.error("--manifest requires --doc")
    project = Path(sys.argv[2])
    if args.doc:
        if not args.doc.is_file():
            parser.error("--doc must name a chief document")
        bucket = args.doc.parent.resolve().name
        if bucket.lower() != project.name.lower():
            print(f"off bucket={bucket} project={project.name}")
            return 4
    if args.counts and not db.is_file():
        print(json.dumps(count_live([])))
        return 0
    if not shutil.which(sqlite) or not db.is_file():
        return 3
    registry = load_effective_limits(Path(sys.argv[1]))
    owned = fleet_ids(args.doc, args.manifest) if args.doc else set()
    scope = project_scope(project)
    if args.failed:
        print_failed(failed_rows(owned, scope))
        return 0
    if args.doc:
        rows = details(f"{scope} AND t.thread_id IN ({ids(sorted(owned))})", extras=args.json) if owned else []
        scanned, hits = len(rows), 0
    else:
        rows, scanned, hits = project_rows(scope)
        if args.json:
            apply_extras(rows)
    render(rows, args, registry, owned)
    if args.stats:
        print(f"scanned_threads={scanned} cached_threads={hits}", file=sys.stderr)
    return 0


sqlite = os.environ.get("T3_CTX_SQLITE3") or "sqlite3"
home = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3")
db = Path(os.environ.get("T3_CTX_DB") or home / "userdata/statev2.sqlite")
try:
    sys.exit(main())
except (OSError, ValueError, TypeError, KeyError, AttributeError, subprocess.SubprocessError) as error:
    print(f"thread-context-table: {redacted(str(error))}", file=sys.stderr)
    sys.exit(2)
PY
