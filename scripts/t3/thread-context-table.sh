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
KEY = re.compile(r"[A-Za-z]+-[0-9]+")
INSTANCE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]*")
TS = re.compile(r"(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d+))?(?:Z|\+00:00)")
BUILTIN = {"codex", "claudeAgent", "antigravity", "grok", "cursor"}
PRIMARY = ("window", "inventory", "coverage", "routing")
STRATUM = ("driver", "instance", "budget_role", "title_class", "model", "effort")
COUNTERS = ("turns", "turns_complete", "input_complete", "cached_known_turns", "input_cached_known", "cached",
            "percall_turns", "cached_percall", "calls_est", "thread_hours")
RATIOS = ("coverage", "cached_share", "cached_per_call_est", "max_thread_share", "turns_per_thread_hour",
          "cached_per_thread_hour")
UNTIMED = "NOT GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*'"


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


def die(message):
    print(message, file=sys.stderr)
    sys.exit(2)


def parse_ts(value):
    match = TS.fullmatch(value or "")
    if not match:
        return None
    y, mo, d, h, mi, s, frac = match.groups()
    try:
        return datetime(int(y), int(mo), int(d), int(h), int(mi), int(s),
                        int((frac or "0")[:6].ljust(6, "0")), tzinfo=timezone.utc)
    except ValueError:
        return None


def iso(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%S.000Z")


def enc(value):
    if value is None:
        return "%"
    return "".join(chr(b) if re.fullmatch(r"[A-Za-z0-9:/._+@-]", chr(b)) else f"%{b:02X}"
                   for b in str(value).encode())


def star(value):
    return "*" if value == "*" else enc(value)


def ratio(num, den):
    return None if den == 0 else num / den


def fmt(value):
    return "unavailable" if value is None else f"{value:.4f}"


def num(value):
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def time_filter(expr, lo, hi):
    low, high = literal(iso(lo - timedelta(seconds=1))), literal(iso(hi + timedelta(seconds=1)))
    return f"(({expr} >= {low} AND {expr} < {high}) OR {expr} IS NULL OR {expr} {UNTIMED})"


def chief_title_set():
    titles = os.environ.get("HIMMEL_T3_CHIEF_TITLES", "Manage T3 Code Sync")
    return {title.strip() for title in titles.splitlines() if title.strip()}


def budget_role_of(role, driver):
    return "grok_worker" if role == "default" and driver == "cursor" else role


def settings_instances():
    try:
        data = json.loads((home / "userdata/settings.json").read_text())
    except (OSError, ValueError):
        return {}
    found = data.get("providerInstances") if isinstance(data, dict) else None
    if not isinstance(found, dict):
        return {}
    return {key: value["driver"] for key, value in found.items()
            if isinstance(value, dict) and isinstance(value.get("driver"), str)}


def read_pairs(path, mode, what):
    pairs = {}
    try:
        lines = Path(path).read_text().splitlines()
    except OSError:
        die(f"{mode}: bad {what} line 1")
    for number, line in enumerate(lines, 1):
        parts = line.split("\t")
        if (len(parts) != 2 or not ID.fullmatch(parts[0]) or parts[0] == "pending" or parts[0] in pairs
                or not (parts[1] == "-" or KEY.fullmatch(parts[1]))):
            die(f"{mode}: bad {what} line {number}")
        pairs[parts[0]] = parts[1]
    return pairs


def read_ledger(path, mode):
    assign, nonfleet = {}, {}
    try:
        lines = Path(path).read_text().splitlines()
    except OSError:
        die(f"{mode}: bad ledger line 1")
    for number, line in enumerate(lines, 1):
        parts = line.split()
        if not parts:
            continue
        if (parts[0] == "ASSIGN" and len(parts) == 5 and ID.fullmatch(parts[1])
                and (parts[2] == "-" or KEY.fullmatch(parts[2])) and INSTANCE.fullmatch(parts[3]) and parse_ts(parts[4])):
            assign.setdefault(parts[1], set()).add((parts[2].upper(), parts[3]))
        elif parts[0] == "NONFLEET" and len(parts) == 3 and ID.fullmatch(parts[1]) and parse_ts(parts[2]):
            nonfleet.setdefault(parts[1], []).append(parse_ts(parts[2]))
        else:
            die(f"{mode}: bad ledger line {number}")
    return assign, nonfleet


def check_window_args(mode, bounds):
    moments = []
    for value in bounds:
        moment = parse_ts(value)
        if moment is None:
            die(f"{mode}: bad timestamp {value}")
        moments.append(moment)
    if len(moments) >= 2 and moments[0] >= moments[1]:
        die(f"{mode}: FROM must be before TO")
    return moments


def run_roster(args):
    count = dict(manifests=0, rows=0, pending=0, invalid=0, ask=0)
    found = {}
    for top in args.roster:
        paths = []
        def unreadable(error):
            die(f"roster: bad manifest {error.filename}")
        for base, dirs, files in os.walk(top, followlinks=False, onerror=unreadable):
            dirs[:] = sorted(d for d in dirs if not os.path.islink(os.path.join(base, d)))
            paths += [os.path.join(base, f) for f in sorted(files)
                      if f.endswith(".fleet.json") and not os.path.islink(os.path.join(base, f))]
        if not os.path.isdir(top):
            die(f"roster: bad manifest {top}")
        for path in paths:
            try:
                data = json.loads(Path(path).read_text())
                if not isinstance(data, dict):
                    raise ValueError
                workers = data.get("workers")
                if workers is None:
                    workers = data.get("legs", [])
                if not isinstance(workers, list) or not all(isinstance(w, dict) for w in workers):
                    raise ValueError
            except (OSError, ValueError):
                die(f"roster: bad manifest {path}")
            count["manifests"] += 1
            for row in workers:
                count["rows"] += 1
                thread = row.get("t3_thread")
                if row.get("t3_kind") == "ask":
                    count["ask"] += 1
                elif thread is None or thread == "pending":
                    count["pending"] += 1
                elif not isinstance(thread, str) or not ID.fullmatch(thread):
                    count["invalid"] += 1
                else:
                    doc = row.get("doc")
                    match = KEY.match(os.path.basename(doc)) if isinstance(doc, str) else None
                    key = match[0].upper() if match else "-"
                    if found.setdefault(thread, key) != key:
                        die(f"roster: conflicting key {thread}")
    for thread in sorted(found):
        print(thread, found[thread], sep="\t")
    keyless = sum(1 for key in found.values() if key == "-")
    print(f"roster: manifests={count['manifests']} rows={count['rows']} threads={len(found)} keyless={keyless} "
          f"pending={count['pending']} invalid={count['invalid']} ask={count['ask']}", file=sys.stderr)
    return 0


def turn_counts(lo, hi):
    out = {}
    expr = "payload_json ->> '$.startedAt'"
    for row in query(f"SELECT provider_thread_id AS pid, {expr} AS s FROM {TURNS} WHERE {time_filter(expr, lo, hi)}"):
        moment = parse_ts(row["s"])
        slot = out.setdefault(row["pid"], [0, 0])
        if moment is None:
            slot[1] += 1
        elif lo <= moment < hi:
            slot[0] += 1
    return out


def effort_of(options):
    if isinstance(options, str):
        try:
            options = json.loads(options)
        except ValueError:
            return None
    if isinstance(options, list):
        for entry in options:
            if isinstance(entry, dict) and entry.get("id") in ("reasoningEffort", "effort") \
                    and isinstance(entry.get("value"), str):
                return entry["value"]
    elif isinstance(options, dict):
        value = options.get("reasoningEffort", options.get("effort"))
        return value if isinstance(value, str) else None
    return None


def new_acc():
    return {name: 0 for name in COUNTERS} | {"calls_est": 0.0, "hours": set()}


def sort_key(row, names):
    return tuple((row[n] is None, row[n] or "") for n in names)


def run_window(args, registry):
    lo, hi = args.bounds
    after = parse_ts(args.created_after) if args.created_after else None
    population = read_pairs(args.population, "window", "population") if args.population else None
    chief = chief_title_set()
    expr = "pt.payload_json ->> '$.startedAt'"
    rows = query(f"""
SELECT pt.provider_thread_id AS pid, pth.thread_id AS thread, COALESCE(pth.driver, pth.provider) AS driver,
       COALESCE(pth.provider_instance_id, pth.provider) AS instance, {expr} AS started,
       pt.payload_json ->> '$.model' AS model, pt.run_attempt_id AS attempt,
       pt.payload_json ->> '$.turnTokenUsage.usageStatus' AS status,
       pt.payload_json ->> '$.turnTokenUsage.inputTokens' AS inp,
       pt.payload_json ->> '$.turnTokenUsage.cachedInputTokens' AS cached,
       pt.payload_json ->> '$.tokenUsage.inputTokens' AS last,
       t.title AS title, t.created_at AS created, pr.title AS project
FROM {TURNS} pt
JOIN {PROVIDERS} pth ON pth.provider_thread_id = pt.provider_thread_id
JOIN {THREADS} t ON t.thread_id = pth.thread_id
LEFT JOIN projection_projects pr ON pr.project_id = t.project_id
WHERE {VISIBLE} AND {time_filter(expr, lo, hi)}""")
    efforts = {}
    for run in query(f"SELECT payload_json ->> '$.activeAttemptId' AS aid, payload_json -> '$.modelSelection.options' AS opts "
                     f"FROM {RUNS} WHERE payload_json ->> '$.activeAttemptId' IS NOT NULL"):
        efforts[run["aid"]] = effort_of(run["opts"])
    untimed, invalid = 0, set()
    cells = {}
    for row in rows:
        thread = row["thread"]
        if row["project"] in args.exclude_project:
            continue
        if after is not None and not ((created := parse_ts(row["created"])) and created >= after):
            continue
        if args.instance and row["instance"] != args.instance:
            continue
        key = None
        if population is not None:
            if thread not in population:
                continue
            key = population[thread]
            if args.key_parity and (key == "-" or int(key.rsplit("-", 1)[1]) % 2 != (args.key_parity == "odd")):
                continue
        moment = parse_ts(row["started"])
        if moment is None:
            untimed += 1
            continue
        if not lo <= moment < hi:
            continue
        if not ID.fullmatch(thread):
            invalid.add(thread)
            continue
        title = row["title"] or ""
        model = row["model"]
        role = role_for({"title": title, "instance_id": row["instance"], "driver": row["driver"],
                         "model": model or "", "thread_id": thread}, registry["profiles"], chief, set())
        brole = budget_role_of(role, row["driver"])
        if role == "chief":
            tclass = "chief"
        elif re.search(r"(^|[^a-z0-9])(review|critic|judge)", title, re.I):
            tclass = "review"
        elif TICKET.search(title):
            tclass = "ticket"
        else:
            tclass = "other"
        effort = efforts.get(row["attempt"])
        if args.proof_strata:
            stratum = (row["driver"], row["instance"], "*", "*", model, effort)
        else:
            stratum = (row["driver"], row["instance"], brole, tclass, model, effort)
        acc = cells.setdefault((stratum, thread), (new_acc(), key if key is not None else "-"))[0]
        acc["turns"] += 1
        if row["status"] != "complete":
            continue
        inp, cached, last = num(row["inp"]) or 0, num(row["cached"]), num(row["last"])
        acc["turns_complete"] += 1
        acc["input_complete"] += inp
        if cached is None:
            continue
        acc["cached_known_turns"] += 1
        acc["input_cached_known"] += inp
        acc["cached"] += cached
        acc["hours"].add(moment.strftime("%Y-%m-%dT%H"))
        if last and last > 0 and inp > 0:
            acc["percall_turns"] += 1
            acc["cached_percall"] += cached
            acc["calls_est"] += inp / last
    print(f"window: turns_untimed={untimed}", file=sys.stderr)
    if invalid:
        print(f"window: invalid_ids={len(invalid)}", file=sys.stderr)
    out = []
    groups = {}
    for (stratum, thread), (acc, key) in cells.items():
        acc["thread_hours"] = len(acc["hours"])
        base = dict(zip(STRATUM, stratum))
        item = dict(base, thread=thread, pop_key=key, **{n: acc[n] for n in COUNTERS})
        item.update(derive(item))
        out.append(item)
        group = groups.setdefault(stratum, [])
        group.append(item)
    if not args.per_thread:
        out = []
        for stratum, items in groups.items():
            item = dict(zip(STRATUM, stratum), threads=len(items))
            for name in COUNTERS:
                item[name] = sum(i[name] for i in items)
            item["max_thread_hours"] = max(i["thread_hours"] for i in items)
            item.update(derive(item))
            out.append(item)
    order = STRATUM + (("thread",) if args.per_thread else ())
    out.sort(key=lambda r: sort_key(r, order))
    tail = ["cached_known_turns", "input_cached_known", "cached", "percall_turns", "cached_percall", "calls_est"]
    if args.per_thread:
        cols = list(STRATUM) + ["thread", "pop_key", "turns", "turns_complete", "input_complete"] + tail + [
            "thread_hours", "coverage", "cached_share", "cached_per_call_est", "turns_per_thread_hour",
            "cached_per_thread_hour"]
    else:
        cols = list(STRATUM) + ["threads", "turns", "turns_complete", "input_complete"] + tail + [
            "thread_hours", "max_thread_hours", "coverage", "cached_share", "cached_per_call_est",
            "max_thread_share", "turns_per_thread_hour", "cached_per_thread_hour"]
    if args.json:
        print(json.dumps([{c: row[c] for c in cols} for row in out]))
        return 0
    print(*cols, sep="\t")
    for row in out:
        cells_out = []
        for c in cols:
            v = row[c]
            if c in STRATUM:
                cells_out.append(star(v) if c in ("budget_role", "title_class") else enc(v))
            elif c in ("thread", "pop_key"):
                cells_out.append(v)
            elif c == "calls_est" or c in RATIOS:
                cells_out.append(fmt(v))
            else:
                cells_out.append(str(v))
        print(*cells_out, sep="\t")
    return 0


def derive(item):
    out = {"coverage": ratio(item["turns_complete"], item["turns"]),
           "cached_share": ratio(item["cached"], item["input_cached_known"]),
           "cached_per_call_est": ratio(item["cached_percall"], item["calls_est"]),
           "turns_per_thread_hour": ratio(item["cached_known_turns"], item["thread_hours"]),
           "cached_per_thread_hour": ratio(item["cached"], item["thread_hours"])}
    if "max_thread_hours" in item:
        out["max_thread_share"] = ratio(item["max_thread_hours"], item["thread_hours"])
    return out


def load_world(deleted_too):
    where = "t.thread_id NOT LIKE 'import:%'" + ("" if deleted_too else " AND t.deleted_at IS NULL")
    world = {}
    for t in query(f"""SELECT t.thread_id, t.title, t.created_at, t.provider_instance_id AS sel, t.default_provider AS dflt,
                              t.active_provider_thread_id AS active, pr.title AS project
                       FROM {THREADS} t LEFT JOIN projection_projects pr ON pr.project_id = t.project_id
                       WHERE {where}"""):
        world[t["thread_id"]] = dict(t, created=parse_ts(t["created_at"]), pths=[])
    by_id = {}
    inst_driver = {}
    for p in query(f"""SELECT provider_thread_id AS pid, thread_id, COALESCE(driver, provider) AS driver,
                              COALESCE(provider_instance_id, provider) AS instance,
                              payload_json ->> '$.createdAt' AS pcreated FROM {PROVIDERS}"""):
        p["created"] = parse_ts(p["pcreated"])
        by_id[p["pid"]] = p
        inst_driver.setdefault(p["instance"], p["driver"])
        if p["thread_id"] in world:
            world[p["thread_id"]]["pths"].append(p)
    settings = settings_instances()

    def resolve(inst):
        return settings.get(inst) or (inst if inst in BUILTIN else None) or inst_driver.get(inst)
    for t in world.values():
        active = by_id.get(t["active"])
        t["selected"] = t["sel"] or t["dflt"] or (active["instance"] if active else None)
        t["active_pth"] = active
        driver = resolve(t["selected"]) if t["selected"] else None
        if driver == "codex" or any(p["driver"] == "codex" for p in t["pths"]):
            t["cls"] = "codex"
        elif driver is None:
            t["cls"] = "unresolved"
        else:
            t["cls"] = "other"
    return world


def emit_lines(mode, lines, args, names):
    lines.sort(key=lambda x: x[0])
    fails = sum(1 for _, row in lines if row[0] == "fail")
    if args.json:
        print(json.dumps([dict(zip(names, [None if v == "-" else v for v in row])) for _, row in lines]))
    else:
        for _, row in lines:
            print(*[enc(v) if i >= 3 else v for i, v in enumerate(row)])
    print(f"{mode}: rows={len(lines)} fail={fails}", file=sys.stderr)
    return 0


def run_coverage(args):
    lo, hi = args.bounds
    roster = read_pairs(args.roster[0], "coverage", "roster")
    assign, nonfleet = read_ledger(args.ledger, "coverage")
    world = load_world(True)
    lines = []
    for tid in sorted(world):
        t = world[tid]
        c = t["created"]
        if t["project"] in args.exclude_project or not (c and lo <= c < hi) or t["cls"] == "other":
            continue
        if not ID.fullmatch(tid):
            continue
        times = nonfleet.get(tid)
        if t["cls"] == "unresolved":
            res = ("fail", "unresolved-instance")
        elif tid in roster:
            res = ("fail", "conflict") if times else ("ok", "fleet")
        elif times:
            floor = c.replace(microsecond=0)
            if tid in assign:
                res = ("fail", "conflict")
            elif floor - timedelta(seconds=60) <= min(times) <= c + timedelta(hours=1):
                res = ("ok", "nonfleet")
            else:
                res = ("fail", "late-nonfleet")
        else:
            res = ("fail", "unaccounted")
        lines.append(((tid, 0), (*res, tid)))
    for tid in sorted(nonfleet):
        t = world.get(tid)
        if t and t["project"] in args.exclude_project:
            continue
        if t and t["cls"] != "other" and t["created"]:
            if t["created"] >= hi or t["created"] >= lo:
                continue
        lines.append(((tid, 1), ("fail", "stray-nonfleet", tid)))
    return emit_lines("coverage", lines, args, ("status", "reason", "thread"))


def run_inventory(args):
    lo, hi = args.bounds
    inst = args.instance
    counts = turn_counts(lo, hi)
    world = load_world(False)
    lines, invalid = [], 0
    for tid in sorted(world):
        t = world[tid]
        active = t["active_pth"]
        if t["project"] in args.exclude_project:
            continue
        rows = []
        for p in sorted(t["pths"], key=lambda p: p["pid"]):
            timed, untimed = counts.get(p["pid"], (0, 0))
            if p["instance"] == inst and (timed or untimed):
                rows.append(("turns", tid, p["pid"], inst, t["selected"], active["instance"] if active else None,
                             t["created_at"], timed, untimed))
        if t["selected"] == inst or (active and active["instance"] == inst):
            rows.append(("state", tid, active["pid"] if active else "none", inst, t["selected"],
                         active["instance"] if active else None, t["created_at"], None, None))
        for row in rows:
            if not ID.fullmatch(row[1]) or (row[2] != "none" and not ID.fullmatch(row[2])):
                invalid += 1
            else:
                lines.append(row)
    names = ("kind", "thread", "provider_thread", "instance", "selected_instance", "active_instance", "created_at",
             "turns_timed", "turns_untimed")
    lines.sort(key=lambda r: (r[1], r[0], r[2]))
    if args.json:
        print(json.dumps([dict(zip(names, ("none" if v is None and i in (4, 5) else v for i, v in enumerate(r))))
                          for r in lines]))
    else:
        print(*names, sep="\t")
        for r in lines:
            print(r[0], r[1], r[2], *[enc("none" if v is None else v) for v in r[3:7]],
                  *["-" if v is None else v for v in r[7:]], sep="\t")
    if invalid:
        print(f"inventory: invalid_ids={invalid}", file=sys.stderr)
    return 0


def run_routing(args):
    lo, hi = args.bounds
    restart = parse_ts(args.restart)
    if restart is None:
        die(f"routing: bad timestamp {args.restart}")
    roster = read_pairs(args.roster[0], "routing", "roster")
    assign, _ = read_ledger(args.ledger, "routing")
    counts = turn_counts(lo, hi)
    world = load_world(True)
    treated, control = args.treated, args.control

    def evidence(t, with_d):
        found = []
        for p in sorted(t["pths"], key=lambda p: p["pid"]):
            if any(counts.get(p["pid"], (0, 0))):
                found.append((p["pid"], p["instance"]))
        if with_d and t["created"] and t["created"] >= lo:
            found += [(p["pid"], p["instance"]) for p in sorted(t["pths"], key=lambda p: p["pid"])
                      if p["created"] and p["created"] < hi]
        if t["active_pth"]:
            found.append((t["active_pth"]["pid"], t["active_pth"]["instance"]))
        if t["selected"]:
            found.append(("-", t["selected"]))
        return found

    def rep(t):
        if t["active_pth"]:
            return t["active_pth"]["pid"], t["active_pth"]["instance"]
        return "-", t["selected"] or "-"
    lines = []

    def add(tid, status, reason, pid, instance, seq=0):
        lines.append(((tid, seq), (status, reason, tid, pid, instance)))
    for tid in sorted(roster):
        t = world.get(tid)
        if t is None:
            add(tid, "fail", "unresolved", "-", "-")
            continue
        if not (t["created"] and restart <= t["created"] < hi):
            continue
        pid, inst = rep(t)
        if t["cls"] == "unresolved":
            add(tid, "fail", "unresolved-instance", pid, inst)
        elif t["cls"] == "other":
            add(tid, "ok", "non-codex", pid, inst)
        else:
            key = roster[tid]
            even = key != "-" and int(key.rsplit("-", 1)[1]) % 2 == 0
            want = treated if even else control
            given = assign.get(tid, set())
            wrong = [e for e in evidence(t, True) if e[1] != want]
            if not given:
                add(tid, "fail", "unassigned", pid, inst)
            elif len(given) > 1 or next(iter(given))[0] != key.upper():
                add(tid, "fail", "conflict", pid, inst)
            elif next(iter(given))[1] != want:
                add(tid, "fail", "wrong-parity", pid, inst)
            elif wrong:
                add(tid, "fail", "wrong-instance", *wrong[0])
            else:
                timed = any(counts.get(p["pid"], (0, 0))[0] for p in t["pths"])
                add(tid, "ok", "assigned" if timed else "idle", pid, want)
    for tid in sorted(world):
        t = world[tid]
        c = t["created"]
        if not c or c >= hi or (tid in roster and c >= restart):
            continue
        found = evidence(t, False)
        on_i = [e for e in found if e[1] == treated]
        on_j = [e for e in found if e[1] == control]
        if on_i:
            add(tid, "fail", "not-treated", *on_i[0])
        elif on_j:
            add(tid, "ok", "exempt", *on_j[0])
    for tid in sorted(assign):
        t = world.get(tid)
        if t and t["created"] and t["created"] >= hi:
            continue
        if tid not in roster:
            add(tid, "fail", "unknown-assign", "-", "-", 1)
        elif t is not None and not (t["created"] and restart <= t["created"] < hi and t["cls"] != "other"):
            add(tid, "fail", "out-of-domain", "-", "-", 1)
    bad = [x for x in lines if not ID.fullmatch(x[1][2])]
    lines = [x for x in lines if x not in bad]
    return emit_lines("routing", lines, args, ("status", "reason", "thread", "provider_thread", "instance"))


def new_mode(args):
    primary = [m for m in PRIMARY if getattr(args, m) is not None]
    mode = primary[0] if primary else ("roster" if args.roster else None)
    if mode is None:
        return None
    flags = [("doc", args.doc), ("over-limit", args.over_limit), ("failed", args.failed), ("counts", args.counts)]
    flags += [(m, getattr(args, m)) for m in PRIMARY if m != mode]
    if mode not in ("coverage", "routing", "roster"):
        flags.append(("roster", args.roster))
    for name, value in flags:
        if value:
            die(f"{mode}: not with --{name}")
    if mode == "window":
        if args.key_parity and not args.population:
            die("window: --key-parity needs --population")
    elif mode == "roster":
        return mode
    if mode in ("coverage", "routing") and (not args.roster or len(args.roster) != 1 or not args.ledger):
        die(f"{mode}: --roster FILE and --ledger FILE required")
    bounds = list(getattr(args, mode))
    if mode == "window" and args.created_after:
        bounds.append(args.created_after)
    moments = check_window_args(mode, bounds)
    if mode == "inventory" and not args.instance:
        die("inventory: --instance required")
    if mode == "routing" and not (args.restart and args.treated and args.control):
        die("routing: --restart, --treated and --control required")
    args.bounds = moments[:2]
    return mode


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
    parser.add_argument("--window", nargs=2, metavar=("FROM", "TO"))
    parser.add_argument("--inventory", nargs=2, metavar=("FROM", "TO"))
    parser.add_argument("--coverage", nargs=2, metavar=("FROM", "TO"))
    parser.add_argument("--routing", nargs=2, metavar=("FROM", "TO"))
    parser.add_argument("--roster", nargs="+")
    parser.add_argument("--ledger", type=Path)
    parser.add_argument("--restart")
    parser.add_argument("--treated")
    parser.add_argument("--control")
    parser.add_argument("--created-after")
    parser.add_argument("--instance")
    parser.add_argument("--exclude-project", action="append", default=[])
    parser.add_argument("--population", type=Path)
    parser.add_argument("--key-parity", choices=("even", "odd"))
    parser.add_argument("--proof-strata", action="store_true")
    parser.add_argument("--per-thread", action="store_true")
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
    mode = new_mode(args)
    if mode == "roster":
        return run_roster(args)
    if mode:
        if not shutil.which(sqlite) or not db.is_file():
            return 3
        registry = load_effective_limits(Path(sys.argv[1]))
        return {"window": lambda: run_window(args, registry), "inventory": lambda: run_inventory(args),
                "coverage": lambda: run_coverage(args), "routing": lambda: run_routing(args)}[mode]()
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
