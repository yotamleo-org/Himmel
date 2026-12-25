#!/usr/bin/env bash
# test-worker-lifecycle.sh -- regression suite for the pre-arm
# live-worker guard, stale-running reconciliation, and shared-lock cleanup.
# PID liveness is fully stubbed.

set -uo pipefail
KP=ACME

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
RECONCILE="$SCRIPT_DIR/reconcile-workers.sh"
LOCK="$SCRIPT_DIR/../lib/shared-branch-lock.sh"

PASSED=0
FAILED=0
pass() { echo "PASS: $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }
assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" -eq "$expected" ]; then pass "$label"; else fail "$label (expected rc=$expected, got $actual)"; fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in *"$needle"*) pass "$label" ;; *) fail "$label (missing: $needle)" ;; esac
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in *"$needle"*) fail "$label (unexpected: $needle)" ;; *) pass "$label" ;; esac
}
assert_file_contains() {
    local label="$1" needle="$2" file="$3"
    if grep -qF "$needle" "$file" 2>/dev/null; then pass "$label"; else fail "$label ($file missing: $needle)"; fi
}

TMP="$(mktemp -d -t worker-lifecycle.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT
export UNGUARDED_LAUNCH_OK=1

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_assert_isolated "$TMP" || exit 1
export FLEET_CAP_OK=1
reset_fleet_slots() { rm -rf "${XDG_RUNTIME_DIR:?}/himmel-fleet-$(id -u)"; }

export WORKER_BRIDGE_ROOT="$TMP/bridge"
mkdir -p "$WORKER_BRIDGE_ROOT/claudex-sessions"

PID_STUB="$TMP/pid-alive"
cat > "$PID_STUB" <<'EOF'
#!/usr/bin/env bash
case ",${LIVE_PIDS:-}," in
    *",$1,"*) exit 0 ;;
esac
case ",${UNPROBEABLE_PIDS:-}," in
    *",$1,"*) exit 2 ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$PID_STUB"
export WORKER_PID_ALIVE_CMD="$PID_STUB"

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"
HANDOVER_DIR="$TMP/state/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/state"
HANDOVER="$HANDOVER_DIR/acme-1463.md"
cat > "$HANDOVER" <<EOF
---
resume_cwd: $WORK_REPO
---
# $KP-1463 test handover
EOF

export HANDOVER_DIR
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export ARM_SHIPPED_OK=1
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export ARM_BRIDGE_LIVE=0
export ARM_MAX_SLOTS=0
export ARM_TEMP_CWD_OK=1

SCHED_STUB="$TMP/sched-stub"
mkdir -p "$SCHED_STUB"
cat > "$SCHED_STUB/schtasks" <<EOF
#!/usr/bin/env bash
db="$TMP/sched-stub.tasks"
cmd="\${1:-}"; shift || true
tn=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        /tn)   tn="\${2:-}"; shift 2 ;;
        /tn=*) tn="\${1#/tn=}"; shift ;;
        *)     shift ;;
    esac
done
case "\$cmd" in
    /query)
        [ -f "\$db" ] || exit 0
        while IFS= read -r t; do
            [ -n "\$t" ] && printf '"\\\\%s","2026-01-01","Ready"\\n' "\$t"
        done < "\$db"
        exit 0 ;;
    /create|/delete)
        if [ -f "\$db" ]; then
            grep -vFx "\$tn" "\$db" > "\$db.tmp" 2>/dev/null || : > "\$db.tmp"
            mv "\$db.tmp" "\$db"
        fi
        [ "\$cmd" = /create ] && printf '%s\\n' "\$tn" >> "\$db"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$SCHED_STUB/schtasks"
cat > "$SCHED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$SCHED_STUB/powershell"
AT_DB="$TMP/at-jobs"
mkdir -p "$AT_DB"
cat > "$SCHED_STUB/at" <<EOF
#!/usr/bin/env bash
db="$AT_DB"
if [ "\${1:-}" = "-c" ]; then
    # at -c <job-id> -- print back the recorded job body. list_existing
    # greps this for the leading "# \$TASK_NAME" marker line.
    cat "\$db/\${2:-}" 2>/dev/null
    exit 0
fi
# Otherwise a submission (\`at -t <stamp>\`, job body on stdin). Record it
# under an incrementing id so atq/'at -c'/atrm below can round-trip it.
next=1
[ -f "\$db/.next-id" ] && next=\$(cat "\$db/.next-id")
cat > "\$db/\$next"
echo \$((next + 1)) > "\$db/.next-id"
exit 0
EOF
cat > "$SCHED_STUB/atq" <<EOF
#!/usr/bin/env bash
db="$AT_DB"
for f in "\$db"/[0-9]*; do
    [ -f "\$f" ] || continue
    printf '%s\tThu Jan  1 00:00:00 2026 a testuser\n' "\$(basename "\$f")"
done
exit 0
EOF
cat > "$SCHED_STUB/atrm" <<EOF
#!/usr/bin/env bash
f="$AT_DB/\${1:-}"
[ -f "\$f" ] || exit 1
rm -f "\$f"
EOF
cat > "$SCHED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$SCHED_STUB/at" "$SCHED_STUB/atq" "$SCHED_STUB/atrm" "$SCHED_STUB/claude"

CRON_STORE="$TMP/cron.store"; : > "$CRON_STORE"
cat > "$SCHED_STUB/crontab" <<EOF
#!/bin/sh
case "\$1" in
  -l) if [ -s "$CRON_STORE" ]; then cat "$CRON_STORE"; exit 0; else exit 1; fi ;;
  -)  cat > "$CRON_STORE" ;;
  *)  exit 0 ;;
esac
EOF
chmod +x "$SCHED_STUB/crontab"
export ARM_RUNNER_DIR="$TMP/arm-runners" ARM_TERMINAL_APP=none

REAL_MKTEMP="$(command -v mktemp)"
cat > "$SCHED_STUB/mktemp" <<EOF
#!/usr/bin/env bash
if [ -n "\${MKTEMP_FAIL_RECONCILE:-}" ]; then
    for a in "\$@"; do
        case "\$a" in
            *arm-resume.reconcile-err.*) exit 1 ;;
        esac
    done
fi
exec "$REAL_MKTEMP" "\$@"
EOF
chmod +x "$SCHED_STUB/mktemp"

NEAR_HHMM=$(node -e 'const d = new Date(Date.now() + 5 * 60 * 1000); process.stdout.write(String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0"))')

_set_mtime_seconds_ago() {
    node -e '
const fs = require("fs");
const t = (Date.now() - Number(process.argv[2]) * 1000) / 1000;
fs.utimesSync(process.argv[1], t, t);
' "$1" "$2"
}

_stat_mtime_ms() {
    node -e 'process.stdout.write(String(require("fs").statSync(process.argv[1]).mtimeMs))' "$1"
}

LIVE_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-live"
mkdir -p "$LIVE_DIR"
cat > "$LIVE_DIR/meta.json" <<'EOF'
{
  "status": "running",
  "pid": 111,
  "started_at": "2026-08-03T00:00:00Z",
  "lane": "claudex",
  "task_name": "live-guard"
}
EOF
reset_fleet_slots
out=$(PATH="$SCHED_STUB:$PATH" LIVE_PIDS=111 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T1 live worker blocks arm" 10 "$rc"
assert_contains "T1 refusal lists task" "task=live-guard pid=111" "$out"
assert_contains "T1 refusal names override" "ARM_WITH_LIVE_WORKERS=1" "$out"
assert_file_contains "T1 live metadata remains running" '"status": "running"' "$LIVE_DIR/meta.json"

OLD_CENSUS_PATH_FILE="$TMP/old-census-path"
SECURE_STDERR_TMP="$TMP/secure-stderr"
mkdir -p "$SECURE_STDERR_TMP"
out=$(OLD_CENSUS_PATH_FILE="$OLD_CENSUS_PATH_FILE" TMPDIR="$SECURE_STDERR_TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS=111 bash -c '
old="/tmp/arm-resume.census-err.$$"
printf "%s\n" "$old" > "$OLD_CENSUS_PATH_FILE"
if ! (set -o noclobber; printf "old-path-sentinel\n" > "$old"); then
    echo "T1a setup: $old already exists and noclobber refused the write" >&2
    exit 1
fi
exec bash "$@"
' _ "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
OLD_CENSUS_PATH=$(<"$OLD_CENSUS_PATH_FILE")
assert_rc "T1a occupied old census path does not break census" 10 "$rc"
assert_contains "T1a census still lists live worker" "task=live-guard pid=111" "$out"
assert_file_contains "T1a old census path is not clobbered" "old-path-sentinel" "$OLD_CENSUS_PATH"
if [ -z "$(ls -A "$SECURE_STDERR_TMP" 2>/dev/null)" ]; then pass "T1a secure stderr files cleaned on refusal"; else fail "T1a secure stderr files leaked"; fi
rm -f "$OLD_CENSUS_PATH"

reset_fleet_slots
out=$(MKTEMP_FAIL_RECONCILE=1 PATH="$SCHED_STUB:$PATH" LIVE_PIDS=111 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T1b mktemp failure refuses arm" 2 "$rc"
assert_contains "T1b mktemp failure is diagnosable" "mktemp failed for worker reconcile stderr" "$out"
rm -rf "$LIVE_DIR"

DEAD_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-dead"
mkdir -p "$DEAD_DIR"
cat > "$DEAD_DIR/meta.json" <<'EOF'
{
  "status": "running",
  "pid": 222,
  "started_at": "2026-08-03T00:00:00Z",
  "lane": "codex",
  "task_name": "dead-row",
  "preserve_me": "yes"
}
EOF
reset_fleet_slots
out=$(TMPDIR="$TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS='' RECONCILE_GRACE_SECS=0 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T2 dead row is reconciled and arm proceeds" 0 "$rc"
assert_contains "T2 reconciliation is reported" "reconcile-workers: orphaned codex/dead-row pid=222" "$out"
assert_contains "T2 scheduler was still armed" "RESUME ARMED" "$out"
assert_file_contains "T2 metadata marked orphaned" '"status": "orphaned"' "$DEAD_DIR/meta.json"
assert_file_contains "T2 unrelated metadata preserved" '"preserve_me": "yes"' "$DEAD_DIR/meta.json"
rm -rf "$DEAD_DIR"

LOCK_REPO="$TMP/lock-repo"
mkdir -p "$LOCK_REPO"
git init -q "$LOCK_REPO"
git -C "$LOCK_REPO" config user.email test@example.com
git -C "$LOCK_REPO" config user.name "Test User"
: > "$LOCK_REPO/README.md"
git -C "$LOCK_REPO" add README.md
git -C "$LOCK_REPO" commit -q -m init

KEEP_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-keep-lock"
DROP_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-drop-lock"
mkdir -p "$KEEP_DIR" "$DROP_DIR"
cat > "$KEEP_DIR/meta.json" <<EOF
{"status":"running","pid":333,"lane":"claudex","task_name":"keep-lock","shared_branch":"feat/keep-lock","repo_dir":"$LOCK_REPO"}
EOF
cat > "$DROP_DIR/meta.json" <<EOF
{"status":"running","pid":555,"lane":"codex","task_name":"drop-lock","shared_branch":"feat/drop-lock","repo_dir":"$LOCK_REPO"}
EOF
SHARED_BRANCH_LOCK_HOLDER_PID=444 bash "$LOCK" acquire "$LOCK_REPO" "feat/keep-lock" claudex >/dev/null 2>&1
SHARED_BRANCH_LOCK_HOLDER_PID=666 bash "$LOCK" acquire "$LOCK_REPO" "feat/drop-lock" codex >/dev/null 2>&1
KEEP_LOCK=$(git -C "$LOCK_REPO" rev-parse --path-format=absolute --git-common-dir)/himmel-shared-branch/feat-keep-lock.lock
DROP_LOCK=$(git -C "$LOCK_REPO" rev-parse --path-format=absolute --git-common-dir)/himmel-shared-branch/feat-drop-lock.lock
out=$(LIVE_PIDS=444 RECONCILE_GRACE_SECS=0 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T3 reconciliation succeeds" 0 "$rc"
if [ -d "$KEEP_LOCK" ]; then pass "T3 live holder lock retained"; else fail "T3 live holder lock was removed"; fi
if [ ! -d "$DROP_LOCK" ]; then pass "T3 dead holder lock released"; else fail "T3 dead holder lock remains"; fi
assert_contains "T3 dead-holder release reported" "released shared lock feat/drop-lock" "$out"
assert_file_contains "T3 live-holder worker still orphaned" '"status": "orphaned"' "$KEEP_DIR/meta.json"
assert_file_contains "T3 dead-holder worker orphaned" '"status": "orphaned"' "$DROP_DIR/meta.json"
bash "$LOCK" release "$LOCK_REPO" "feat/keep-lock" >/dev/null 2>&1
rm -rf "$KEEP_DIR" "$DROP_DIR"

SETTLING_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-settling"
mkdir -p "$SETTLING_DIR"
cat > "$SETTLING_DIR/meta.json" <<EOF
{"status":"running","pid":999,"lane":"codex","task_name":"fresh-row","shared_branch":"feat/settling","repo_dir":"$LOCK_REPO"}
EOF
SHARED_BRANCH_LOCK_HOLDER_PID=999 bash "$LOCK" acquire "$LOCK_REPO" "feat/settling" codex >/dev/null 2>&1
SETTLING_LOCK=$(git -C "$LOCK_REPO" rev-parse --path-format=absolute --git-common-dir)/himmel-shared-branch/feat-settling.lock
out=$(LIVE_PIDS='' bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T3b fresh dead-pid reconciliation succeeds safely" 0 "$rc"
assert_contains "T3b settling row is reported" "settling codex/fresh-row pid=999" "$out"
assert_file_contains "T3b settling metadata remains running" '"status":"running"' "$SETTLING_DIR/meta.json"
if [ -d "$SETTLING_LOCK" ]; then pass "T3b settling lock retained"; else fail "T3b settling lock was removed"; fi
out=$(LIVE_PIDS='' bash "$RECONCILE" --list-live 2>&1)
assert_contains "T3b settling row remains guard-visible" "task=fresh-row pid=999 state=settling" "$out"
bash "$LOCK" release "$LOCK_REPO" "feat/settling" >/dev/null 2>&1
rm -rf "$SETTLING_DIR"

UNPROBEABLE_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-unprobeable"
mkdir -p "$UNPROBEABLE_DIR"
cat > "$UNPROBEABLE_DIR/meta.json" <<EOF
{"status":"running","pid":888,"lane":"codex","task_name":"census-failed","shared_branch":"feat/unprobeable","repo_dir":"$LOCK_REPO"}
EOF
SHARED_BRANCH_LOCK_HOLDER_PID=888 bash "$LOCK" acquire "$LOCK_REPO" "feat/unprobeable" codex >/dev/null 2>&1
UNPROBEABLE_LOCK=$(git -C "$LOCK_REPO" rev-parse --path-format=absolute --git-common-dir)/himmel-shared-branch/feat-unprobeable.lock
reset_fleet_slots
out=$(TMPDIR="$TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS='' UNPROBEABLE_PIDS=888 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T4 unprobeable worker blocks arm" 10 "$rc"
assert_contains "T4 census failure warns" "WARN reconcile-workers: unprobeable codex/census-failed pid=888" "$out"
assert_contains "T4 census summary marks unprobeable" "task=census-failed pid=888 state=unprobeable" "$out"
assert_contains "T4 guard says possibly alive" "live or unprobeable (possibly alive)" "$out"
assert_file_contains "T4 unprobeable metadata remains running" '"status":"running"' "$UNPROBEABLE_DIR/meta.json"
if [ -d "$UNPROBEABLE_LOCK" ]; then pass "T4 unprobeable lock retained"; else fail "T4 unprobeable lock was removed"; fi
bash "$LOCK" release "$LOCK_REPO" "feat/unprobeable" >/dev/null 2>&1
rm -rf "$UNPROBEABLE_DIR"

MARKER_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-marker"
mkdir -p "$MARKER_DIR"
cat > "$MARKER_DIR/meta.json" <<'EOF'
{"status":"running","pid_probe":"unprobeable","lane":"codex","task_name":"meta-write-failed"}
EOF
out=$(LIVE_PIDS='' UNPROBEABLE_PIDS='' bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T5 missing-pid reconciliation succeeds safely" 0 "$rc"
assert_contains "T5 missing-pid row warns unprobeable" "unprobeable codex/meta-write-failed pid=absent" "$out"
assert_file_contains "T5 missing-pid metadata remains running" '"status":"running"' "$MARKER_DIR/meta.json"
out=$(LIVE_PIDS='' UNPROBEABLE_PIDS='' bash "$RECONCILE" --list-live 2>&1)
assert_contains "T5 missing-pid row remains guard-visible" "task=meta-write-failed pid=absent state=unprobeable" "$out"
rm -rf "$MARKER_DIR"

BYPASS_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-bypass"
mkdir -p "$BYPASS_DIR"
cat > "$BYPASS_DIR/meta.json" <<'EOF'
{"status":"running","pid":777,"lane":"codex","task_name":"bypass-live"}
EOF
reset_fleet_slots
out=$(TMPDIR="$TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS=777 ARM_WITH_LIVE_WORKERS=1 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" --force 2>&1)
rc=$?
assert_rc "T6 explicit bypass still arms" 0 "$rc"
assert_contains "T6 bypass warning is loud" "WARN arm-resume: ARM_WITH_LIVE_WORKERS=1" "$out"
assert_contains "T6 bypass warning lists worker" "task=bypass-live pid=777" "$out"
assert_contains "T6 bypass reaches scheduler success" "RESUME ARMED" "$out"
assert_file_contains "T6 live bypass metadata remains running" '"status":"running"' "$BYPASS_DIR/meta.json"

CEIL_OLD_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-ceil-old"
mkdir -p "$CEIL_OLD_DIR"
cat > "$CEIL_OLD_DIR/meta.json" <<'EOF'
{"status":"running","pid":0,"lane":"codex","task_name":"relic-old"}
EOF
_set_mtime_seconds_ago "$CEIL_OLD_DIR" 10
out=$(LIVE_PIDS='' UNPROBEABLE_PIDS='' RECONCILE_UNPROBEABLE_CEILING_SECS=5 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T7 ceiling-exceeded relic reconciliation succeeds" 0 "$rc"
assert_contains "T7 relic past ceiling is orphaned" "orphaned codex/relic-old pid=never-written" "$out"
assert_file_contains "T7 relic metadata marked orphaned" '"status": "orphaned"' "$CEIL_OLD_DIR/meta.json"
rm -rf "$CEIL_OLD_DIR"

CEIL_NEW_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-ceil-new"
mkdir -p "$CEIL_NEW_DIR"
cat > "$CEIL_NEW_DIR/meta.json" <<'EOF'
{"status":"running","pid":0,"lane":"codex","task_name":"relic-new"}
EOF
_set_mtime_seconds_ago "$CEIL_NEW_DIR" 1
out=$(LIVE_PIDS='' UNPROBEABLE_PIDS='' RECONCILE_UNPROBEABLE_CEILING_SECS=5 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T8 within-ceiling relic reconciliation succeeds" 0 "$rc"
assert_contains "T8 relic within ceiling warns unprobeable" "unprobeable codex/relic-new pid=0" "$out"
assert_file_contains "T8 relic metadata remains running" '"status":"running"' "$CEIL_NEW_DIR/meta.json"
rm -rf "$CEIL_NEW_DIR"

CEIL_EXACT_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-ceil-exact"
mkdir -p "$CEIL_EXACT_DIR"
cat > "$CEIL_EXACT_DIR/meta.json" <<'EOF'
{"status":"running","pid":0,"lane":"codex","task_name":"relic-exact"}
EOF
_set_mtime_seconds_ago "$CEIL_EXACT_DIR" 10
CEIL_EXACT_MTIME_MS=$(_stat_mtime_ms "$CEIL_EXACT_DIR")
CEIL_EXACT_NOW_MS=$(node -e 'process.stdout.write(String(Number(process.argv[1]) + 5000))' "$CEIL_EXACT_MTIME_MS")
out=$(LIVE_PIDS='' UNPROBEABLE_PIDS='' RECONCILE_UNPROBEABLE_CEILING_SECS=5 RECONCILE_TEST_NOW_MS="$CEIL_EXACT_NOW_MS" bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T8x exact-boundary relic reconciliation succeeds" 0 "$rc"
assert_contains "T8x relic exactly at ceiling is orphaned" "orphaned codex/relic-exact pid=never-written" "$out"
assert_file_contains "T8x relic metadata marked orphaned" '"status": "orphaned"' "$CEIL_EXACT_DIR/meta.json"
rm -rf "$CEIL_EXACT_DIR"

REAL_NODE=$(command -v node)
RACE_NODE_DIR="$TMP/race-node"
RACE_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-race"
RACE_MARK_RC="$TMP/race-mark-rc"
mkdir -p "$RACE_NODE_DIR" "$RACE_DIR"
cat > "$RACE_DIR/meta.json" <<'EOF'
{"status":"running","pid":0,"lane":"codex","task_name":"pid-arrived"}
EOF
_set_mtime_seconds_ago "$RACE_DIR" 10
cat > "$RACE_NODE_DIR/node" <<'EOF'
#!/usr/bin/env bash
"$REAL_NODE" "$@"
rc=$?
case "${2:-}" in
    *'fs.statSync(path.dirname(p))'*)
        if [ "$rc" -eq 0 ]; then
            "$REAL_NODE" -e '
const fs = require("fs");
const p = process.argv[1];
const o = JSON.parse(fs.readFileSync(p, "utf8"));
o.pid = 4242;
fs.writeFileSync(p, JSON.stringify(o, null, 2) + "\n");
' "$RACE_META"
        fi
        ;;
    *'o.status !== "running" ||'*)
        printf '%s\n' "$rc" > "$RACE_MARK_RC"
        ;;
esac
exit "$rc"
EOF
chmod +x "$RACE_NODE_DIR/node"
out=$(REAL_NODE="$REAL_NODE" RACE_META="$RACE_DIR/meta.json" RACE_MARK_RC="$RACE_MARK_RC" PATH="$RACE_NODE_DIR:$PATH" LIVE_PIDS='' UNPROBEABLE_PIDS='' RECONCILE_UNPROBEABLE_CEILING_SECS=5 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T8a pid-arrival race remains fail-safe" 0 "$rc"
assert_file_contains "T8a compare-and-rewrite exits 3" "3" "$RACE_MARK_RC"
assert_file_contains "T8a metadata remains running" '"status": "running"' "$RACE_DIR/meta.json"
assert_file_contains "T8a newly written pid is preserved" '"pid": 4242' "$RACE_DIR/meta.json"
assert_contains "T8a row remains guard-visible" "unprobeable codex/pid-arrived" "$out"
rm -rf "$RACE_DIR"

STAT_NODE_DIR="$TMP/stat-node"
STAT_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-stat-failure"
mkdir -p "$STAT_NODE_DIR" "$STAT_DIR"
cat > "$STAT_DIR/meta.json" <<'EOF'
{"status":"running","pid":0,"lane":"codex","task_name":"stat-failure"}
EOF
cat > "$STAT_NODE_DIR/node" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
    *'const vals = [o.status, o.pid'*)
        input=$(cat)
        printf '%s' "$input" | "$REAL_NODE" "$@"
        rc=$?
        if [ "$rc" -eq 0 ]; then
            case "$input" in
                *"$STAT_META_DIR/meta.json"*) rm -rf "$STAT_META_DIR" ;;
            esac
        fi
        ;;
    *)
        "$REAL_NODE" "$@" </dev/null
        rc=$?
        ;;
esac
exit "$rc"
EOF
chmod +x "$STAT_NODE_DIR/node"
out=$(REAL_NODE="$REAL_NODE" STAT_META_DIR="$STAT_DIR" PATH="$STAT_NODE_DIR:$PATH" LIVE_PIDS='' UNPROBEABLE_PIDS='' RECONCILE_UNPROBEABLE_CEILING_SECS=5 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T8b ceiling stat failure fails open" 0 "$rc"
assert_contains "T8b ceiling stat failure is diagnosable" "ERR reconcile-workers: cannot stat" "$out"
assert_contains "T8b stat-failed row remains unprobeable" "unprobeable codex/stat-failure" "$out"
assert_not_contains "T8b stat failure does not authorize orphaning" "orphaned codex/stat-failure" "$out"

MALFORMED_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-malformed"
mkdir -p "$MALFORMED_DIR"
printf '{not valid json' > "$MALFORMED_DIR/meta.json"
reset_fleet_slots
out=$(TMPDIR="$TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS='' bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T9 malformed meta refuses without override" 2 "$rc"
assert_contains "T9 refusal names the offending meta path" "claudex-malformed/meta.json" "$out"
rm -f "$TMP/sched-stub.tasks"
: > "$CRON_STORE"
rm -rf "$AT_DB"
mkdir -p "$AT_DB"
reset_fleet_slots
out=$(TMPDIR="$TMP" PATH="$SCHED_STUB:$PATH" LIVE_PIDS='' ARM_WITH_LIVE_WORKERS=1 bash "$ARM" --time "$NEAR_HHMM" --handover "$HANDOVER" 2>&1)
rc=$?
assert_rc "T9 override warns and proceeds" 0 "$rc"
assert_contains "T9 override warning is loud" "WARN arm-resume: ARM_WITH_LIVE_WORKERS=1" "$out"
assert_contains "T9 override still names the offending meta path" "claudex-malformed/meta.json" "$out"
assert_contains "T9 override reaches scheduler success" "RESUME ARMED" "$out"
rm -rf "$MALFORMED_DIR"

T10_TERMINAL_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t10-terminal"
T10_LIVE_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t10-live"
T10_MALFORMED_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t10-malformed"
mkdir -p "$T10_TERMINAL_DIR" "$T10_LIVE_DIR" "$T10_MALFORMED_DIR"
cat > "$T10_TERMINAL_DIR/meta.json" <<'EOF'
{"status":"completed","pid":1009,"lane":"claudex","task_name":"t10-terminal"}
EOF
cat > "$T10_LIVE_DIR/meta.json" <<'EOF'
{"status":"running","pid":1010,"lane":"codex","task_name":"t10-live"}
EOF
printf '{not valid json' > "$T10_MALFORMED_DIR/meta.json"
out=$(LIVE_PIDS=1010 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T10 mixed batch with a malformed row exits 2" 2 "$rc"
assert_contains "T10 malformed row is still reported" "claudex-t10-malformed/meta.json" "$out"
assert_file_contains "T10 terminal row untouched" '"status":"completed"' "$T10_TERMINAL_DIR/meta.json"
assert_file_contains "T10 live row untouched" '"status":"running"' "$T10_LIVE_DIR/meta.json"
out=$(LIVE_PIDS=1010 bash "$RECONCILE" --list-live 2>&1)
assert_contains "T10 live row still surfaces via --list-live" "task=t10-live pid=1010" "$out"
rm -rf "$T10_TERMINAL_DIR" "$T10_LIVE_DIR" "$T10_MALFORMED_DIR"

SWAP_STUB="$TMP/pid-alive-swap"
cat > "$SWAP_STUB" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "$SWAP_PID" ]; then printf '%s\n' "$SWAP_JSON" > "$SWAP_FILE"; fi
exit 1
EOF
chmod +x "$SWAP_STUB"

T11_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t11"
mkdir -p "$T11_DIR"
cat > "$T11_DIR/meta.json" <<EOF
{"status":"running","pid":1101,"lane":"codex","task_name":"t11","shared_branch":"feat/new-owner","repo_dir":"$LOCK_REPO"}
EOF
SHARED_BRANCH_LOCK_HOLDER_PID=1102 bash "$LOCK" acquire "$LOCK_REPO" "feat/new-owner" codex >/dev/null 2>&1
T11_COMMON=$(git -C "$LOCK_REPO" rev-parse --path-format=absolute --git-common-dir)
T11_LOCK="${T11_COMMON:?}/himmel-shared-branch/feat-new-owner.lock"
out=$(SWAP_PID=1102 SWAP_JSON='{"pid":1103}' SWAP_FILE="$T11_LOCK/owner.json" WORKER_PID_ALIVE_CMD="$SWAP_STUB" RECONCILE_GRACE_SECS=0 bash "$RECONCILE" 2>&1)
assert_contains "T11 dead row is orphaned" "orphaned codex/t11 pid=1101" "$out"
assert_file_contains "T11 dead row metadata marked orphaned" '"status": "orphaned"' "$T11_DIR/meta.json"
assert_file_contains "T11 lock took a new owner between the two reads" '"pid":1103' "$T11_LOCK/owner.json"
rm -rf "$T11_DIR" "$T11_LOCK"

T12_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t12"
mkdir -p "$T12_DIR"
printf '{"status":"running","pid":1201,"lane":"codex","task_name":"t12"}\n' > "$T12_DIR/meta.json"
out=$(SWAP_PID=1201 SWAP_JSON='{"status":"running","pid":1202,"lane":"codex","task_name":"t12"}' SWAP_FILE="$T12_DIR/meta.json" WORKER_PID_ALIVE_CMD="$SWAP_STUB" RECONCILE_GRACE_SECS=0 bash "$RECONCILE" 2>&1)
rc=$?
assert_rc "T12 row that changed meanwhile is no error" 0 "$rc"
assert_file_contains "T12 row with a new pid stays running" '"status":"running","pid":1202' "$T12_DIR/meta.json"
rm -rf "$T12_DIR"

T13_DIR="$WORKER_BRIDGE_ROOT/claudex-sessions/claudex-t13"
mkdir -p "$T13_DIR"
printf '{"status":"running","pid":1301,"lane":"codex","task_name":"t13"}\n' > "$T13_DIR/meta.json"
cp "$T13_DIR/meta.json" "$TMP/t13.before"
out=$(LIVE_PIDS='' RECONCILE_GRACE_SECS=0 bash "$RECONCILE" --list-live 2>&1)
rc=$?
assert_rc "T13 list-live on a dead row succeeds" 0 "$rc"
if cmp -s "$TMP/t13.before" "$T13_DIR/meta.json"; then pass "T13 list-live leaves the dead row unchanged"; else fail "T13 list-live changed the dead row"; fi
rm -rf "$T13_DIR"

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
if [ "$FAILED" -eq 0 ]; then
    echo "SUITE-EXIT=0"
    exit 0
fi
echo "SUITE-EXIT=1"
exit 1
