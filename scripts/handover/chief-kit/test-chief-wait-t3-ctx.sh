#!/usr/bin/env bash
# Promise: the waiter runs the legacy context step at its main position every tick and the advisor after it; a slow, failing or silent advisor never changes the legacy wake, and the advisor's wake exits the waiter with its own reason.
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
export CHIEF_WAIT_T3_CTX="$work/ctx" CHIEF_WAIT_T3_CTX_TIMEOUT=1
export CHIEF_WAIT_T3_CTX_REPEAT_SEC=900
export CHIEF_WAIT_INTERVAL=1 CHIEF_WAIT_POLL_SEC=0.1
export CHIEF_WAIT_BUDGET="$work/no-op" WAIT_SWEEP_CMD="$work/no-op" WAIT_FOCUS_CMD="$work/no-op"
printf '#!/usr/bin/env bash\necho "TICK 00:00 capacity=ok"\n' > "$work/tick" || exit 1
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$work/bank" || exit 1
printf '#!/usr/bin/env bash\nexit 0\n' > "$work/no-op" || exit 1
cat > "$work/ctx" <<'EOF' || exit 1
#!/usr/bin/env bash
if [ "$HOME" != "$WORK/home" ]; then
    printf 'context probe inherited a non-fixture home\n' > "$WORK/bad-selector"
    exit 2
fi
printf '%s\n' "$*" >> "$WORK/ctx-calls"
printf 'ctx %s\n' "$(date +%s.%N)" >> "$WORK/order"
expected=(--doc "$WORK/chief.md" --over-limit)
[ -z "${EXPECT_CONTEXT_MANIFEST:-}" ] || expected+=(--manifest "$EXPECT_CONTEXT_MANIFEST")
if [ "$#" -ne "${#expected[@]}" ]; then
    printf 'unexpected context selector: %s\n' "$*" > "$WORK/bad-selector"
    exit 2
fi
for arg in "${expected[@]}"; do
    if [ "$1" != "$arg" ]; then
        printf 'unexpected context selector: %s (wanted %s)\n' "$1" "$arg" > "$WORK/bad-selector"
        exit 2
    fi
    shift
done
[ ! -e "$WORK/slow" ] || exec sleep 3
[ ! -e "$WORK/broken" ] || exit 127
cat "$WORK/rows"
EOF
chmod +x "$work/tick" "$work/bank" "$work/no-op" "$work/ctx" || exit 1
mkdir "$work/consoles" || exit 1
inbox="$work/consoles/chief.md"
touch "$inbox" "$work/chief.md" || exit 1
printf '%s\n' '{"workers":[]}' > "$work/selected.fleet.json" || exit 1
printf 'ACME-1\tt1\tp1\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample() {
    local rc=0
    EXPECT_CONTEXT_MANIFEST="$work/selected.fleet.json" CHIEF_WAIT_NOW="$1" \
        timeout -k 1 4 bash "$HERE/chief-wait.sh" "$inbox" --doc "$work/chief.md" \
        --workers-from "$work/selected.fleet.json" > "$work/out" || rc=$?  # gnu-ok: Linux-only chief waiter
    if [ -f "$work/bad-selector" ]; then
        cat "$work/bad-selector" >&2
        return 1
    fi
    if [[ "$rc" != 0 && "$rc" != 124 && "$rc" != 137 ]]; then
        cat "$work/out" >&2
        return "$rc"
    fi
}
assert_absent() {
    local rc=0
    grep "$1" "$2" || rc=$?
    [ "$rc" -eq 1 ]
}
sample 1000 || exit 1
grep -Fx 'WAKE t3-ctx ACME-1 t1 pth=p1 model=codex/model role=codex_worker used=260000 limit=250000 reread=10' "$work/out" || exit 127
sample 1300 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1
sample 1901 || exit 1
grep -q '^WAKE t3-ctx ACME-1 t1 ' "$work/out" || exit 1
printf 'ACME-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample 2802 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1
touch "$work/slow" || exit 1
sample 2900 || exit 1
grep -Fx 'WAKE t3-ctx skipped=timeout timeout_s=1 rc=124' "$work/out" || exit 1
touch "$work/.context-defaults-off" || exit 1
sample 3900 || exit 1
assert_absent '^WAKE t3-ctx' "$work/out" || exit 1

printf '%s\n' '{"workers":[{"label":"N1","lockless":true,"lane":"t3","doc":"fixture.md"}]}' > "$work/chief.fleet.json" || exit 1
export BRIDGE_ROOT="$work/bridge" RELAY_BATCH_CENSUS="$work/no-op" RELAY_BATCH_T3_WAITING="$work/no-op"
export RELAY_BATCH_T3_CTX="$work/ctx" RELAY_BATCH_T3_CTX_TIMEOUT=1
export RELAY_BATCH_T3_BUDGET=55
relay() {
    EXPECT_CONTEXT_MANIFEST="" bash "$HERE/relay-batch.sh" "$work/chief.md" --successor fixture-chief > "$work/relay.out" || return "$?"
    if [ -f "$work/bad-selector" ]; then
        cat "$work/bad-selector" >&2
        return 1
    fi
}
relay || exit 1
assert_absent '^T3-CTX' "$work/relay.out" || exit 1
rm "$work/.context-defaults-off" || exit 1
relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=124' "$work/relay.out" || exit 1
rm "$work/slow" || exit 1
relay || exit 1
grep -Fx $'T3-CTX ACME-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10' "$work/relay.out" || exit 1
touch "$work/broken" || exit 1
sample 4000 || exit 1
grep -Fx 'WAKE t3-ctx skipped=error timeout_s=1 rc=127' "$work/out" || exit 1
relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=127' "$work/relay.out" || exit 1
RELAY_BATCH_T3_BUDGET=1 relay || exit 1
grep -Fx 'T3-CTX-SKIPPED rc=124' "$work/relay.out" || { cat "$work/relay.out"; exit 1; }

REPO_ROOT="$(cd "$HERE/../../.." && pwd)" || exit 1
chk() { local name=$1; shift; "$@" > /dev/null 2>&1 || { printf 'FAIL: %s\n' "$name" >&2; [ ! -f "$work/out" ] || cat "$work/out" >&2; exit 1; }; }
nchk() { local name=$1; shift; if "$@" > /dev/null 2>&1; then printf 'FAIL: %s\n' "$name" >&2; [ ! -f "$work/out" ] || cat "$work/out" >&2; exit 1; fi; }
count() { case "$1" in "$work"/*) if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi ;; *) echo 0 ;; esac; }
LEGACY='WAKE t3-ctx ACME-1 t1 pth=p1 model=codex/model role=codex_worker used=260000 limit=250000 reread=10'
ADV1='WAKE t3-ctx ACME-9 c1 pth=p1 k=0 action=unmeasured budget_role=grok_worker driver=cursor limit=180000'
cat > "$work/compact" <<'EOF' || exit 1
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$WORK/compact-calls"
printf 'compact %s\n' "$(date +%s.%N)" >> "$WORK/order"
[ ! -e "$WORK/compact-slow" ] || exec sleep 30
now="${*: -1}"
f="$WORK/compact-out.$now"
[ -f "$f" ] || f="$WORK/compact-out"
[ ! -f "$f" ] || cat "$f"
[ ! -s "$WORK/compact-rc" ] || exit "$(cat "$WORK/compact-rc")"
exit 0
EOF
chmod +x "$work/compact" || exit 1
fresh() {
    rm -f "$inbox".wait* "$work/ctx-calls" "$work/compact-calls" "$work/order" "$work/compact-slow" "$work/compact-rc" \
        "$work/slow" "$work/broken" "$work/.context-defaults-off" "$work"/compact-out* "$work/rc" "$work/hb"
    printf 'ACME-1\tt1\tp1\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
}
sample_rc() {
    local rc=0
    EXPECT_CONTEXT_MANIFEST="$work/selected.fleet.json" CHIEF_WAIT_NOW="$1" \
        CHIEF_WAIT_T3_CTX="${CTX_BIN:-$work/ctx}" CHIEF_WAIT_T3_CTX_TIMEOUT="${CTX_TMO:-1}" \
        CHIEF_WAIT_T3_COMPACT="${COMPACT_BIN:-$work/compact}" CHIEF_WAIT_T3_COMPACT_TIMEOUT="${COMPACT_TMO-1}" \
        timeout -k 1 "${2:-4}" bash "$HERE/chief-wait.sh" "$inbox" --doc "$work/chief.md" \
        --workers-from "$work/selected.fleet.json" > "$work/out" || rc=$?  # gnu-ok: Linux-only chief waiter
    printf '%s\n' "$rc" > "$work/rc"
    cp "$inbox.wait" "$work/hb" 2> /dev/null || : > "$work/hb"
    if [ -f "$work/bad-selector" ]; then cat "$work/bad-selector" >&2; exit 1; fi
    return 0
}
only_legacy() { grep '^WAKE t3-ctx' "$work/out"; }
order_is() { [ "$(awk '{print $1}' "$work/order" | head -n "$#" | tr '\n' ' ')" = "$* " ]; }
eq_rc() { [ "$(cat "$work/rc")" = "$1" ]; }
eq_legacy() { [ "$(only_legacy)" = "$LEGACY" ]; }
first_wake_is() { [ "$(grep '^WAKE t3-ctx' "$work/out" | head -n 1)" = "$1" ]; }

fresh
: > "$work/rows"
printf '%s\n' "$ADV1" > "$work/compact-out"
sample_rc 1000
chk 'CW1 advisor call record holds --doc <chief> --manifest <legs> --scan --now 1000' \
    grep -Fx -- "--doc $work/chief.md --manifest $work/selected.fleet.json --scan --now 1000" "$work/compact-calls"
chk 'CW1 heartbeat exit=wake-t3-compact' grep -F 'exit=wake-t3-compact' "$work/hb"
chk 'CW1 advisor line printed' grep -Fx "$ADV1" "$work/out"
chk 'CW1 rc is exactly 0' eq_rc 0
chk 'CW1 the legacy step ran once in that tick' test "$(count "$work/ctx-calls")" -eq 1
chk 'CW1 ctx before compact' order_is ctx compact

fresh
sample_rc 1000
chk 'CW2 the advisor ran in a tick where it prints nothing' test -s "$work/compact-calls"
chk 'CW2 legacy first' order_is ctx compact
chk 'CW2 legacy line byte-identical to base' eq_legacy
chk 'CW2 heartbeat exit=wake-t3-ctx' grep -F 'exit=wake-t3-ctx' "$work/hb"
sample_rc 1300 3
nchk 'CW2 silent at 1300' grep '^WAKE t3-ctx' "$work/out"
sample_rc 1901
chk 'CW2 repeat at 1901' eq_legacy
printf 'ACME-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample_rc 2802 3
nchk 'CW2 silent on rotation' grep '^WAKE t3-ctx' "$work/out"

for code in 10 3 4; do
    fresh
    : > "$work/rows"
    printf '%s\n' "$code" > "$work/compact-rc"
    printf '%s\n' "$ADV1" > "$work/compact-out"
    sample_rc 1000 3
    chk "CW3 exit $code: the advisor was called" test -s "$work/compact-calls"
    nchk "CW3 exit $code: nothing printed" grep '^WAKE t3-ctx' "$work/out"
    nchk "CW3 exit $code: no fail file" test -e "$inbox.wait.t3compact.fail"
done
fresh
: > "$work/rows"
touch "$work/compact-slow" || exit 1
sample_rc 1000
chk 'CW3 a timeout writes the fail file' test -f "$inbox.wait.t3compact.fail"
rm -f "$work/compact-slow"
sample_rc 1900 3
chk 'CW3 a good call 900 s later removes it' test ! -e "$inbox.wait.t3compact.fail"

fresh
: > "$work/rows"
touch "$work/compact-slow" || exit 1
sample_rc 1000
chk 'CW4 skip line rc=124' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"
chk 'CW4 printed within the harness bound (rc 0)' eq_rc 0
chk 'CW4 heartbeat exit=wake-t3-compact' grep -F 'exit=wake-t3-compact' "$work/hb"
sample_rc 1300 3
nchk 'CW4 nothing 300 s later' grep '^WAKE t3-ctx' "$work/out"
chk 'CW4 the stub was called once' test "$(count "$work/compact-calls")" -eq 1
rm -f "$inbox.wait.t3ctx.fail"
sample_rc 1300 3
chk 'CW4 removing the legacy .fail does not reset the pause' test "$(count "$work/compact-calls")" -eq 1

fresh
touch "$work/.context-defaults-off" || exit 1
printf '%s\n' "$ADV1" > "$work/compact-out"
sample_rc 1000 3
nchk 'CW5 no advisor call with the switch on' test -e "$work/compact-calls"
nchk 'CW5 nothing printed' grep '^WAKE t3-ctx' "$work/out"
rm -f "$work/.context-defaults-off"

fresh
adv() { printf 'WAKE t3-ctx ACME-9 %s pth=p1 k=0 action=unmeasured budget_role=grok_worker driver=cursor limit=180000' "$1"; }
for t in 1000:c1 1300:c2 1901:c3 2802:c4; do
    printf '%s\n' "$(adv "${t##*:}")" > "$work/compact-out.${t%%:*}"
done
sample_rc 1000
chk 'CW6 1000: legacy line' grep -Fx "$LEGACY" "$work/out"
chk 'CW6 1000: advisor line' grep -Fx "$(adv c1)" "$work/out"
chk 'CW6 1000: legacy line first' first_wake_is "$LEGACY"
chk 'CW6 1000: heartbeat exit=wake-t3-ctx' grep -F 'exit=wake-t3-ctx' "$work/hb"
before="$(count "$work/ctx-calls")"
sample_rc 1300
chk 'CW6 1300: the advisor line' grep -Fx "$(adv c2)" "$work/out"
nchk 'CW6 1300: no legacy line' grep -F 'role=codex_worker' "$work/out"
chk 'CW6 1300: heartbeat exit=wake-t3-compact' grep -F 'exit=wake-t3-compact' "$work/hb"
chk 'CW6 1300: the legacy step still ran first' test "$(count "$work/ctx-calls")" -eq "$((before + 1))"
chk 'CW6 1300: rc 0' eq_rc 0
sample_rc 1901
chk 'CW6 1901: legacy repeat' grep -Fx "$LEGACY" "$work/out"
chk 'CW6 1901: advisor line' grep -Fx "$(adv c3)" "$work/out"
printf 'ACME-1\tt1\tp2\tcodex/model\tcodex_worker\t260000\t250000\t10\n' > "$work/rows" || exit 1
sample_rc 2802
nchk 'CW6 2802: a rotation is silent for the legacy step' grep -F 'role=codex_worker' "$work/out"
chk 'CW6 2802: the advisor line' grep -Fx "$(adv c4)" "$work/out"
chk 'CW6 2802: rc 0' eq_rc 0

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
REAL_LEGACY="WAKE t3-ctx ACME-30 o3 pth=o3-p1 model=codex/fixture role=codex_worker used=260000 limit=250000 reread=0"
REAL_ADV='WAKE t3-ctx ACME-30 o3 pth=o3-p1 k=3 action=handover reason=third-compaction budget_role=codex_worker driver=codex limit=250000'
(
    CTX_BIN="$REPO_ROOT/scripts/t3/thread-context-table.sh" COMPACT_BIN="$REPO_ROOT/scripts/t3/compact-thread.sh" CTX_TMO=4 COMPACT_TMO=4
    sample_rc 1000 8
)
chk 'CW7 legacy line for o3' grep -Fx "$REAL_LEGACY" "$work/out"
chk 'CW7 advisor third-compaction line for o3' grep -Fx "$REAL_ADV" "$work/out"
chk 'CW7 legacy line first' first_wake_is "$REAL_LEGACY"
(
    CTX_BIN="$REPO_ROOT/scripts/t3/thread-context-table.sh" COMPACT_BIN="$REPO_ROOT/scripts/t3/compact-thread.sh" CTX_TMO=4 COMPACT_TMO=4
    sample_rc 1901 8
)
chk 'CW7 a tick 901 s later: the legacy repeat' grep -Fx "$REAL_LEGACY" "$work/out"
nchk 'CW7 and no advisor line' grep -F 'action=' "$work/out"
printf '%s\n' '{"workers":[]}' > "$work/selected.fleet.json" || exit 1
unset T3_CTX_DB T3_CTX_CACHE T3_SEND_PROJECT XDG_STATE_HOME

fresh
touch "$work/compact-slow" || exit 1
sample_rc 1000
chk 'CW8 1000: legacy line' grep -Fx "$LEGACY" "$work/out"
chk 'CW8 1000: skip line' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"
chk 'CW8 1000: rc 0 (inside the harness bound)' eq_rc 0
chk 'CW8 1000: legacy ran before the advisor' order_is ctx compact
sample_rc 1300 3
nchk 'CW8 1300: nothing printed' grep '^WAKE t3-ctx' "$work/out"
sample_rc 1901 8
chk 'CW8 1901: the legacy repeat' grep -Fx "$LEGACY" "$work/out"
chk 'CW8 1901: a new skip line' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"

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
    chk "CW9 timeout '$tmo': the legacy step's timeout entry is unchanged" grep -F -- "-k 2 1 bash $work/ctx " "$work/timeout-log"
    if [ "$tmo" = 0 ]; then
        chk 'CW9 legacy line printed' grep -Fx "$LEGACY" "$work/out"
        chk 'CW9 skip line printed' grep -Fx 'WAKE t3-ctx skipped=compact rc=124' "$work/out"
        chk 'CW9 rc 0' eq_rc 0
    fi
done
rm -f "$work/compact-slow"
