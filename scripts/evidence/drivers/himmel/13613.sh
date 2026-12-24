#!/usr/bin/env bash
# evidence: a T3 start into a worktree where another worker is at work is refused when both name the same file, and goes on when their files are apart
# verify: fix
# mutate: scripts/hooks/guard-t3-route.sh::select(.type == "existing_worktree")
set -u
# not-shown: A start in a running T3 Code (https://github.com/pingdotgg/t3code is not run); the database, the worktree and the threads are made up.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$PWD}"
hook="$repo/scripts/hooks/guard-t3-route.sh"
[ -f "$hook" ] || fail "no route guard at this ref"

w="$(mktemp -d "${TMPDIR:?}/driver.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
home="$w/home" class=himmel-code
mkdir -p "$home/.t3/userdata" "$w/wt" || fail "no scratch home"

python3 -I - "$home/.t3/userdata/statev2.sqlite" "$w/wt" <<'PY' || fail "no fixture database"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, active_provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT, thread_id TEXT, role TEXT, created_at TEXT, payload_json TEXT);
""")
when = "2026-12-24T10:00:00.000Z"
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-worker','Worker one',?,NULL,NULL,'p1',?)", (when, json.dumps({"worktreePath": sys.argv[2]})))
con.execute("INSERT INTO orchestration_v2_projection_runs VALUES ('r1','t-worker',0,'running','{}')")
con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES ('p1','t-worker','{}')")
con.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m1','t-worker','user',?,?)", (when, json.dumps({"text": "ROUTE: build\n> **Writes:** scripts/a.sh"})))
con.commit()
PY

start() {
    jq -cn --arg m "$(printf 'ROUTE: build\n> **Writes:** %s' "$1")" --arg wt "$w/wt" '{session_id: "s-chief", tool_use_id: "toolu_ev", tool_name: "mcp__t3-code__t3_thread_launch",
        tool_input: {title: "Work", message: $m, workspaceStrategy: {type: "existing_worktree", worktreePath: $wt},
            modelSelection: {instanceId: "claudeAgent_worker-impl", model: "claude-sonnet-5-6", options: [{id: "effort", value: "medium"}]}}}' > "$w/start.json" || fail "no start"
    env -i PATH="$PATH" HOME="$home" TMPDIR="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_ROUTE_CLASS="$class" HIMMEL_ROUTE_LEDGER="$w/ledger.jsonl" \
        bash "$hook" < "$w/start.json" > "$w/out" 2> "$w/err"
}

echo "== the worker at work names scripts/a.sh, the start names scripts/a.sh"
start scripts/a.sh
rc=$?
sed "s#$w#<scratch>#g" "$w/err"
[ "$rc" = 2 ] || fail "the start was not refused (exit $rc)"
grep -qF '"Worker one" (thread t-worker)' "$w/err" || fail "the refusal does not name the worker"
grep -qF 'scripts/a.sh' "$w/err" || fail "the refusal does not name the file"

echo "== the worker at work names scripts/a.sh, the start names scripts/b.sh"
start scripts/b.sh
rc=$?
sed "s#$w#<scratch>#g" "$w/err"
[ "$rc" = 0 ] || fail "a start with files apart was refused (exit $rc)"
if grep -qF 'worktree check' "$w/err"; then fail "the check did not run"; fi

echo "EVIDENCE-CLAIM holds"
