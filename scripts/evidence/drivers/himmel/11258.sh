#!/usr/bin/env bash
# evidence: a second chief generation on the same T3 provider thread gets its own load row, with ctx_start from its own first turn and runs counting only its own turns.
# not-shown: a real T3 database (a fixture holds only the tables the reader queries), untimed turns, a pulse close and resume, the report by role, macOS
# mutate: scripts/t3/thread-context-table.sh::row["turns"], first = scope["turns"], scope["first_used"]
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-11258.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w"

db="$w/state.sqlite"
bucket="$w/bucket"
mkdir -p "$bucket" || setup "no bucket"
now="$(date +%s)"
gen1_start=$((now - 7200))
gen2_start=$((now - 3600))

sql() { sqlite3 "$db" "$1" || setup "no fixture database"; }
sql "
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT,
  created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, run_id TEXT, provider_thread_id TEXT, type TEXT, status TEXT);
INSERT INTO orchestration_v2_projection_threads VALUES ('sc', 'p', 'sub-chief', 'pt', '2026-01-01', '2026-01-01', NULL, NULL, '{}');
INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt', 'claudeAgent', 'claudeAgent', NULL, '{}');
"
addturn() {
    local ordinal="$1" started="$2" used="$3"
    sql "INSERT INTO orchestration_v2_projection_provider_turns VALUES ('t$ordinal', 'pt', $ordinal,
        json_object('startedAt', strftime('%Y-%m-%dT%H:%M:%SZ', $started, 'unixepoch'), 'tokenUsage', json_object('usedTokens', $used)));"
}
close_generation() {
    local gen="$1" gen_start="$2"
    bash "$repo/scripts/handover/chief-kit/chief-load-row.sh" --bucket "$bucket" --live-checkpoint --t3-db "$db" \
        --thread sc --gen "$gen" --gen-start "$gen_start" --role subchief --slots 10 --workers 3 --close >/dev/null
}
report="$repo/scripts/handover/chief-kit/chief-load-report.py"
row() {
    local shift_row role_row
    shift_row="$(python3 -I "$report" "$bucket" --last 1 |
        sed -n 's/^shift \([^ ]*\) .* start \([0-9]*\) end \([0-9]*\) .*/\1 \2 \3/p')"
    role_row="$(python3 -I "$report" "$bucket" --last 1 --by-role |
        sed -n 's/^role subchief .* per-wake \([0-9,]*\) .*/\1/p')"
    echo "$shift_row $role_row"
}

addturn 1 $((gen1_start + 60)) 40000
addturn 2 $((gen1_start + 120)) 55000
close_generation 1 "$gen1_start" || fail "the writer did not close generation 1"
first="$(row)"
echo "generation 1 (shift ctx_start ctx_end tokens-per-run): $first"
[ "$first" = "t3:sc#gen1 40000 55000 7,500" ] || fail "generation 1 row is wrong"

addturn 3 $((gen2_start + 60)) 20000
addturn 4 $((gen2_start + 120)) 35000
addturn 5 $((gen2_start + 180)) 45000
close_generation 2 "$gen2_start" || fail "the writer did not close generation 2"
second="$(row)"
echo "generation 2 (shift ctx_start ctx_end tokens-per-run): $second"
[ "$second" = "t3:sc#gen2 20000 45000 8,333" ] || fail "generation 2 is not scoped to its own turns"

echo "EVIDENCE-CLAIM holds"
