#!/usr/bin/env bash
# Promise: the waiter runs the T3 advisor every tick; its wake exits the waiter with its own reason, a slow or failing advisor is bounded and paused, and nothing wakes for a session's size.
set -uo pipefail
[ "$(uname -s)" = Linux ] || exit 0
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
parent="${HIMMEL_TEST_TMPDIR:-${TMPDIR:-${HOME}/himmel_tmp}}"
mkdir -p "$parent" || exit 1
work="$(mktemp -d "$parent/chief-wait-t3-ctx.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/home" || exit 1
unset HIMMEL_CONFIG_DIR
export HOME="$work/home" WORK="$work" HIMMEL_TEST_FIXTURE=1 HANDOVER_DIR="$work"
export CHIEF_WAIT_TICK="$work/tick" CHIEF_WAIT_USAGE="$work/bank"
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.1
export CHIEF_WAIT_BUDGET="$work/no-op" WAIT_SWEEP_CMD="$work/no-op" WAIT_FOCUS_CMD="$work/no-op"
printf '#!/usr/bin/env bash\necho "TICK 00:00 capacity=ok"\n' > "$work/tick" || exit 1
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$work/bank" || exit 1
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/no-op" || exit 1
cat > "$work/compact" <<'EOF' || exit 1
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WORK/compact-calls"
[ ! -e "$WORK/compact-slow" ] || exec sleep 30
[ ! -f "$WORK/compact-out" ] || cat "$WORK/compact-out"
[ ! -s "$WORK/compact-rc" ] || exit "$(cat "$WORK/compact-rc")"
exit 0
EOF
chmod +x "$work/tick" "$work/bank" "$work/no-op" "$work/compact" || exit 1
mkdir "$work/consoles" || exit 1
inbox="$work/consoles/chief.md"
touch "$inbox" "$work/chief.md" || exit 1
printf '%s\n' '{"workers":[]}' > "$work/selected.fleet.json" || exit 1

REPO_ROOT="$(cd "$HERE/../../.." && pwd)" || exit 1
chk() { local name=$1; shift; "$@" > /dev/null 2>&1 || { printf 'FAIL: %s\n' "$name" >&2; [ ! -f "$work/out" ] || cat "$work/out" >&2; exit 1; }; }
nchk() { local name=$1; shift; if "$@" > /dev/null 2>&1; then printf 'FAIL: %s\n' "$name" >&2; [ ! -f "$work/out" ] || cat "$work/out" >&2; exit 1; fi; }
count() { case "$1" in "$work"/*) if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi ;; *) echo 0 ;; esac; }
ADV='WAKE t3-ctx ACME-9 c1 pth=p1 k=3 action=handover reason=third-compaction budget_role=grok_worker driver=cursor'
fresh() {
    rm -f "$inbox".wait* "$work/compact-calls" "$work/compact-slow" "$work/compact-rc" "$work/.context-defaults-off" \
        "$work/compact-out" "$work/rc" "$work/hb"
}
sample_rc() {
    local rc=0
    CHIEF_WAIT_NOW="$1" \
        CHIEF_WAIT_T3_COMPACT="${COMPACT_BIN:-$work/compact}" CHIEF_WAIT_T3_COMPACT_TIMEOUT="${COMPACT_TMO-1}" \
        timeout -k 1 "${2:-4}" bash "$HERE/chief-wait.sh" "$inbox" --doc "$work/chief.md" \
        --workers-from "$work/selected.fleet.json" > "$work/out" || rc=$?  # gnu-ok: Linux-only chief waiter
    printf '%s\n' "$rc" > "$work/rc"
    cp "$inbox.wait" "$work/hb" 2> /dev/null || : > "$work/hb"
}
eq_rc() { [ "$(cat "$work/rc")" = "$1" ]; }

fresh
printf '%s\n' "$ADV" > "$work/compact-out"
sample_rc 1000
chk 'CW1 advisor call record holds --doc <chief> --manifest <legs> --scan --now 1000' \
    grep -Fx -- "--doc $work/chief.md --manifest $work/selected.fleet.json --scan --now 1000" "$work/compact-calls"
chk 'CW1 heartbeat exit=wake-t3-compact' grep -F 'exit=wake-t3-compact' "$work/hb"
chk 'CW1 advisor line printed' grep -Fx "$ADV" "$work/out"
chk 'CW1 rc is exactly 0' eq_rc 0

fresh
sample_rc 1000 3
chk 'CW2 the advisor ran in a tick where it prints nothing' test -s "$work/compact-calls"
nchk 'CW2 nothing printed' grep '^WAKE t3-ctx' "$work/out"

for code in 3 4; do
    fresh
    printf '%s\n' "$code" > "$work/compact-rc"
    printf '%s\n' "$ADV" > "$work/compact-out"
    sample_rc 1000 3
    chk "CW3 exit $code: the advisor was called" test -s "$work/compact-calls"
    nchk "CW3 exit $code: nothing printed" grep '^WAKE t3-ctx' "$work/out"
    nchk "CW3 exit $code: no fail file" test -e "$inbox.wait.t3compact.fail"
done
fresh
touch "$work/compact-slow" || exit 1
sample_rc 1000
chk 'CW3 a timeout writes the fail file' test -f "$inbox.wait.t3compact.fail"
rm -f "$work/compact-slow"
sample_rc 1900 3
chk 'CW3 a good call 900 s later removes it' test ! -e "$inbox.wait.t3compact.fail"

fresh
touch "$work/compact-slow" || exit 1
sample_rc 1000
chk 'CW4 skip line rc=124' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"
chk 'CW4 printed within the harness bound (rc 0)' eq_rc 0
chk 'CW4 heartbeat exit=wake-t3-compact' grep -F 'exit=wake-t3-compact' "$work/hb"
sample_rc 1300 3
nchk 'CW4 nothing 300 s later' grep '^WAKE t3-ctx' "$work/out"
chk 'CW4 the stub was called once' test "$(count "$work/compact-calls")" -eq 1

fresh
touch "$work/.context-defaults-off" || exit 1
printf '%s\n' "$ADV" > "$work/compact-out"
sample_rc 1000
chk 'CW5 a leftover switch file changes nothing' grep -Fx "$ADV" "$work/out"

fresh
export T3_CTX_DB="$work/fixture.db" T3_CTX_CACHE="$work/cache.json" T3_SEND_PROJECT="$work" XDG_STATE_HOME="$work/state"
sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT, title TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT, provider_instance_id TEXT, default_provider TEXT, created_at TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT, updated_at TEXT DEFAULT '2026-12-01', thread_id TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT, run_attempt_id TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, provider_thread_id TEXT, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT, provider_instance_id TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT, ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, provider_instance_id, payload_json, thread_id) VALUES ('o3-p1','codex','codex','codex_worker','{}','o3');
INSERT INTO orchestration_v2_projection_threads (thread_id, project_id, title, active_provider_thread_id, updated_at, payload_json) VALUES ('o3','project','ACME-30 codex worker','o3-p1','2026-12-01','{"modelSelection":{"model":"fixture"}}');
INSERT INTO orchestration_v2_projection_provider_turns VALUES ('o3-t1','o3-p1',1,'{"tokenUsage":{"usedTokens":260000}}',NULL);
INSERT INTO orchestration_v2_projection_turn_items VALUES ('o3-c1','o3',NULL,'o3-p1',1,'compaction','completed','2026-12-01','{}'), ('o3-c2','o3',NULL,'o3-p1',2,'compaction','completed','2026-12-01','{}'), ('o3-c3','o3',NULL,'o3-p1',3,'compaction','completed','2026-12-01','{}');
SQL
sqlite3 "$T3_CTX_DB" "INSERT INTO projection_projects (project_id, workspace_root) VALUES ('project', '$T3_SEND_PROJECT')" || exit 1
printf '%s\n' '{"workers":[{"doc":"ACME-30-o3.md","label":"o3","lane":"t3","t3_thread":"o3"}]}' > "$work/selected.fleet.json" || exit 1
REAL_ADV='WAKE t3-ctx ACME-30 o3 pth=o3-p1 k=3 action=handover reason=third-compaction budget_role=codex_worker driver=codex'
(
    COMPACT_BIN="$REPO_ROOT/scripts/t3/compact-thread.sh" COMPACT_TMO=4
    sample_rc 1000 8
)
chk 'CW7 advisor third-compaction line for o3' grep -Fx "$REAL_ADV" "$work/out"
nchk 'CW7 and no size wake' grep -F 'limit=' "$work/out"
(
    COMPACT_BIN="$REPO_ROOT/scripts/t3/compact-thread.sh" COMPACT_TMO=4
    sample_rc 1901 8
)
nchk 'CW7 a tick 901 s later: no repeat' grep -F 'action=' "$work/out"
printf '%s\n' '{"workers":[]}' > "$work/selected.fleet.json" || exit 1
unset T3_CTX_DB T3_CTX_CACHE T3_SEND_PROJECT XDG_STATE_HOME

mkdir -p "$work/shim" || exit 1
real_timeout="$(command -v timeout)" || exit 1
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/timeout-log"\nexec "%s" "$@"\n' "$work" "$real_timeout" > "$work/shim/timeout" || exit 1
chmod +x "$work/shim/timeout" || exit 1
for tmo in 0 abc ''; do
    fresh
    rm -f "$work/timeout-log"
    if [ "$tmo" = 0 ]; then touch "$work/compact-slow" || exit 1; fi
    (
        PATH="$work/shim:$PATH" COMPACT_TMO="$tmo"
        sample_rc 1000 12
    )
    chk "CW9 timeout '$tmo': the advisor's timeout is -k 2 5" grep -Fx -- "-k 2 5 bash $work/compact --doc $work/chief.md --manifest $work/selected.fleet.json --scan --now 1000" "$work/timeout-log"
    if [ "$tmo" = 0 ]; then
        chk 'CW9 skip line printed' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"
        chk 'CW9 rc 0' eq_rc 0
    fi
done
rm -f "$work/compact-slow"
