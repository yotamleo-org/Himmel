#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MIX="$HERE/chief-run-mix.sh"
T="$(mktemp -d -t chief-run-mix-test.XXXXXX)" || exit 1
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
DB="$T/state.sqlite"
TA="thread-a"
SINCE="2026-12-04T10:00:00Z"
UNTIL="2026-12-04T10:10:00Z"

cat > "$T/build.py" <<'PY'
import json
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
db.executescript("""
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL, provider TEXT NOT NULL, provider_thread_id TEXT, status TEXT NOT NULL,
  requested_at TEXT NOT NULL, completed_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY,
  thread_id TEXT NOT NULL, provider_thread_id TEXT NOT NULL, node_id TEXT NOT NULL, run_attempt_id TEXT,
  ordinal INTEGER NOT NULL, status TEXT NOT NULL, started_at TEXT, completed_at TEXT, payload_json TEXT NOT NULL);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY,
  thread_id TEXT, payload_json TEXT NOT NULL);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL,
  run_id TEXT, ordinal INTEGER NOT NULL, type TEXT NOT NULL, status TEXT NOT NULL, updated_at TEXT NOT NULL,
  payload_json TEXT NOT NULL);
""")

UU = "0a1b2c3d-1111-4222-8333-444455556666"
SEQ = [0]


def add(thread, ordinal, message, requested, started, completed, text, used=None, notes=()):
    run_id = f"run:{thread}:{ordinal}"
    node = f"node:{run_id}"
    run = {"id": run_id, "threadId": thread, "ordinal": ordinal, "userMessageId": message,
           "rootNodeId": node, "providerThreadId": f"pt:{thread}", "status": "completed",
           "requestedAt": requested, "startedAt": started, "completedAt": completed}
    db.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?,?,?,?,?)",
               (run_id, thread, ordinal, "x", f"pt:{thread}", "completed", requested, completed, json.dumps(run), None))
    turn = {"nodeId": node, "turnTokenUsage": {"inputTokens": 100, "cachedInputTokens": 90, "outputTokens": 10}}
    if used:
        turn["tokenUsage"] = {"usedTokens": used}
    db.execute("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?,?,?,?,?,?)",
               (f"turn:{run_id}", thread, f"pt:{thread}", node, None, ordinal, "completed", started, completed, json.dumps(turn)))
    if text is not None:
        SEQ[0] += 1
        db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?)",
                   (f"item:{SEQ[0]}", thread, run_id, ordinal * 10, "assistant_message", "completed", requested,
                    json.dumps({"text": text})))
    for note in notes:
        SEQ[0] += 1
        db.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?)",
                   (f"item:{SEQ[0]}", thread, run_id, ordinal * 10 + 1, "notification", "completed", requested,
                    json.dumps({"summary": note})))


def at(clock):
    return f"2026-12-04T{clock}Z"


a = "thread-a"
add(a, 1, f"message:pr-watch:{UU}", at("10:00:00.000"), at("10:00:00.000"), at("10:00:10.000"),
    "Noted (CodeRabbit rate-limit comment).", used=5000, notes=["#7: merged, stopped watching"])
add(a, 2, f"message:pr-watch:{UU}", at("10:01:00.000"), at("10:01:20.000"), at("10:01:40.000"),
    "Acknowledged.", notes=["#7: merged", "#8: checks passed"])
add(a, 3, f"message:mcp:{UU}:thread-send:{UU}", at("10:02:00.000"), at("10:02:40.000"), at("10:02:50.000"),
    "Done. Noted below for the record.", used=7000)
add(a, 4, f"message:thread:mcp%3A{UU}:ordinal:3:{UU}", at("10:03:00.000"), at("10:04:00.000"), at("10:04:10.000"),
    "Merged the PR.")
add(a, 5, UU, at("10:05:00.000"), at("10:06:20.000"), at("10:06:30.000"), "On it.")
add(a, 6, "somethingelse", at("10:07:00.000"), at("10:08:40.000"), at("10:08:50.000"), None)
add(a, 7, f"message:pr-watch:{UU}", at("11:00:00.000"), at("11:00:00.000"), at("11:00:05.000"), "Noted.")
add("thread-b", 1, f"message:pr-watch:{UU}", at("10:00:30.000"), at("10:00:30.000"), at("10:00:40.000"), "x")
c = "thread-c"
add(c, 4, f"message:pr-watch:{UU}", at("11:00:00.000"), at("11:00:00.000"), at("11:00:05.000"), None,
    notes=["#9: merged"])
add(c, 1, f"message:pr-watch:{UU}", at("10:00:00.000"), at("10:00:00.000"), at("10:00:30.000"), None,
    notes=["#9: merged"])
add(c, 2, f"message:pr-watch:{UU}", at("10:00:10.000"), at("10:00:10.000"), at("10:00:40.000"), None)
add(c, 3, f"message:pr-watch:{UU}", at("10:09:50.000"), at("10:09:50.000"), at("10:10:30.000"), None)
db.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)",
           ("pt:thread-a", "thread-a", json.dumps({"id": "pt:thread-a", "contextUsage": {"usedTokens": 12345}})))
db.commit()
PY

python3 -I "$T/build.py" "$DB"

cat > "$T/get.py" <<'PY'
import json
import sys

value = json.load(open(sys.argv[1]))
for part in sys.argv[2].split("."):
    value = value[part]
print(json.dumps(value) if isinstance(value, (dict, list)) else value)
PY

mix() { RC=0; bash "$MIX" "$@" >"$T/out" 2>"$T/err" </dev/null || RC=$?; }
want_rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1 (rc=$RC want $2; err: $(cat "$T/err"))"; fi; }
want_field() {
    local got
    got="$(python3 -I "$T/get.py" "$T/out" "$2" 2>&1)"
    if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (got: $got want: $3)"; fi
}

mix --db "$DB" --thread "$TA" --since "$SINCE" --until "$UNTIL" --json
want_rc "J1 json run exits 0" 0
want_field "J1 total runs inside the window" runs 6
want_field "C1 pr_watch runs" by_source.pr_watch 2
want_field "C2 worker_send runs" by_source.worker_send 1
want_field "C3 delegate_completion runs" by_source.delegate_completion 1
want_field "C4 operator runs" by_source.operator 1
want_field "C5 unrecognised source lands in other" by_source.other 1
want_field "N1 only replies that open with Noted or Acknowledged count" noted_only 2
want_field "T1 input tokens summed" tokens.input 600
want_field "T2 cached tokens summed" tokens.cached 540
want_field "T3 output tokens summed" tokens.output 60
want_field "M1 merged PRs counted once per number" merged_prs 1
want_field "M2 merged count source" merged_prs_source watch_notifications
want_field "M3 runs per merged PR" runs_per_merged_pr 6.0
want_field "M4 input tokens per merged PR" input_tokens_per_merged_pr 600
want_field "Q1 queue wait p50" queue_wait_s.p50 60.0
want_field "Q2 queue wait p90" queue_wait_s.p90 100.0
want_field "Q3 queue wait max" queue_wait_s.max 100.0
want_field "B1 busy seconds" busy_s 70.0
want_field "B2 busy percent of the requested window" busy_pct 11.7
want_field "X1 max context from per-turn usage" max_context_tokens 7000
want_field "X2 max context source" max_context_source turn_usage

mix --db "$DB" --thread "$TA" --since "$SINCE" --until "$UNTIL" --json --merged-prs 3
want_field "M5 merged-prs flag overrides the count" merged_prs 3
want_field "M6 flag source" merged_prs_source flag
want_field "M7 runs per merged PR from the flag" runs_per_merged_pr 2.0

mix --db "$DB" --thread thread-c --since "$SINCE" --until "$UNTIL" --json
want_field "B3 overlapping runs count once and a run past the window end is clipped" busy_s 50.0
want_field "M8 a PR merged again outside the window still counts inside it" merged_prs 1
mix --db "$DB" --thread "$TA" --json
want_field "W1 no window keeps every run of the thread" runs 7
mix --db "$DB" --json --since "$SINCE" --until "$UNTIL"
want_field "W2 no thread spans every thread" runs 10
mix --db "$DB" --thread thread-b --json
want_field "W3 thread filter isolates one thread" runs 1
mix --db "$DB" --thread thread-b --json
want_field "X3 no usage rows falls back to the live thread figure" max_context_tokens 0
mix --db "$DB" --thread "$TA" --json --since 2026-12-04T10:30:00Z
want_field "W4 since drops earlier runs" runs 1
want_field "X4 live thread figure when no turn reports usage" max_context_tokens 12345
want_field "X5 fallback source" max_context_source current_thread

mix --db "$DB" --thread "$TA" --since "$SINCE" --until "$UNTIL"
want_rc "H1 text run exits 0" 0
if grep -q "^runs  *6$" "$T/out" && grep -q "pr_watch  *2$" "$T/out" && grep -q "p90 100.0" "$T/out"; then
    ok "H2 text output carries runs, source split and queue p90"
else
    bad "H2 text output carries runs, source split and queue p90 ($(cat "$T/out"))"
fi

mix --help
want_rc "H3 --help exits 0" 0
if grep -q -- "--merged-prs" "$T/out" && grep -q -- "--db" "$T/out"; then ok "H4 help lists the flags"; else bad "H4 help lists the flags"; fi

mix --db "$T/missing.sqlite" --json
want_rc "E1 missing database exits 3" 3
if [ ! -s "$T/out" ] && grep -q "no T3 database" "$T/err"; then ok "E2 missing database explains itself on stderr"; else bad "E2 missing database explains itself on stderr"; fi
printf 'not a database' > "$T/garbage.sqlite"
mix --db "$T/garbage.sqlite" --json
want_rc "E3 unreadable database exits 3" 3
printf '' > "$T/empty.sqlite"
mix --db "$T/empty.sqlite" --json
want_rc "E4 database without the projection tables exits 3" 3
mix --db "$DB" --since not-a-date
want_rc "E5 bad timestamp exits 2" 2
mix --db "$DB" --bogus
want_rc "E6 unknown flag exits 2" 2

chmod 0444 "$DB"
BEFORE="$(cksum < "$DB")"
mix --db "$DB" --thread "$TA" --since "$SINCE" --until "$UNTIL" --json
want_rc "R1 a read-only database still reads" 0
want_field "R2 read-only database gives the same runs" runs 6
AFTER="$(cksum < "$DB")"
if [ "$BEFORE" = "$AFTER" ]; then ok "R3 database bytes unchanged"; else bad "R3 database bytes unchanged"; fi
LEFT=0
for f in "$DB"-journal "$DB"-wal "$DB"-shm; do [ -e "$f" ] && LEFT=$((LEFT+1)); done
if [ "$LEFT" = "0" ]; then ok "R4 no journal, wal or shm file created"; else bad "R4 no journal, wal or shm file created"; fi

cat > "$T/wal.py" <<'PY'
import json
import os
import shutil
import sqlite3
import sys

source, root = sys.argv[1], sys.argv[2]
for name in ("clean", "writer", "pending", "live"):
    os.makedirs(os.path.join(root, name))
clean = os.path.join(root, "clean", "state.sqlite")
shutil.copyfile(source, clean)
db = sqlite3.connect(clean)
db.execute("PRAGMA journal_mode=WAL")
db.close()

base = os.path.join(root, "writer", "state.sqlite")
shutil.copyfile(source, base)
writer = sqlite3.connect(base)
writer.execute("PRAGMA journal_mode=WAL")
writer.execute("PRAGMA wal_autocheckpoint=0")
run = {"id": "run:w", "threadId": "thread-w", "userMessageId": "message:pr-watch:x", "rootNodeId": "node:w",
       "requestedAt": "2026-12-04T10:00:00.000Z", "startedAt": "2026-12-04T10:00:00.000Z",
       "completedAt": "2026-12-04T10:00:05.000Z"}
writer.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?,?,?,?,?)",
               ("run:w", "thread-w", 1, "x", None, "completed", run["requestedAt"], run["completedAt"], json.dumps(run), None))
writer.commit()
for target in ("pending", "live"):
    for suffix in ("", "-wal"):
        shutil.copyfile(base + suffix, os.path.join(root, target, "state.sqlite" + suffix))
shutil.copyfile(base + "-shm", os.path.join(root, "live", "state.sqlite-shm"))
writer.close()
PY
chmod u+w "$DB"
python3 -I "$T/wal.py" "$DB" "$T/walfx" || bad "WAL fixture build failed"
sidecars() { find "$1" -maxdepth 1 \( -name '*-wal' -o -name '*-shm' \) | wc -l | tr -d ' '; }
listing() { find "$1" -mindepth 1 -maxdepth 1 | sort | tr '\n' ' '; }

CLEAN="$T/walfx/clean"
chmod 0444 "$CLEAN/state.sqlite"
mix --db "$CLEAN/state.sqlite" --thread "$TA" --since "$SINCE" --until "$UNTIL" --json
want_rc "L1 a clean WAL-mode read-only database reads" 0
want_field "L2 clean WAL database gives the same runs" runs 6
if [ "$(sidecars "$CLEAN")" = "0" ]; then ok "L3 a clean WAL database gains no wal or shm file"; else bad "L3 a clean WAL database gains no wal or shm file"; fi
chmod 0555 "$CLEAN"
mix --db "$CLEAN/state.sqlite" --thread "$TA" --since "$SINCE" --until "$UNTIL" --json
want_rc "L4 a clean WAL database in a read-only directory reads" 0
chmod 0755 "$CLEAN"

PEND="$T/walfx/pending"
BEFORE_LS="$(listing "$PEND")"
mix --db "$PEND/state.sqlite" --thread thread-w --json
want_field "L5 uncheckpointed WAL rows are read when no shm exists" runs 1
if [ "$BEFORE_LS" = "$(listing "$PEND")" ]; then ok "L6 the original directory is left untouched"; else bad "L6 the original directory is left untouched"; fi

LIVE="$T/walfx/live"
BEFORE_LS="$(listing "$LIVE")"
mix --db "$LIVE/state.sqlite" --thread thread-w --json
want_field "L7 uncheckpointed WAL rows are read beside an existing shm" runs 1
if [ "$BEFORE_LS" = "$(listing "$LIVE")" ]; then ok "L8 an existing shm leaves the directory file set unchanged"; else bad "L8 an existing shm leaves the directory file set unchanged"; fi

echo "chief-run-mix: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
