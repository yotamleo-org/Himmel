#!/usr/bin/env bash
# Smoke test for scripts/luna/qmd-cadence.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/qmd-cadence.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then fail "$name" "unexpected: $needle"; else pass "$name"; fi
}
assert_rc() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "expected rc=$want, got rc=$got"; fi
}
summary() {
    echo
    echo "===================================="
    echo "test summary: $PASS passed, $FAIL failed"
    echo "===================================="
    [ "$FAIL" -gt 0 ] && exit 1 || exit 0
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/qmd-cadence-test.XXXXXX")
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)

REAL_BASH="$(command -v bash)"

# shellcheck source=../lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/hermetic-path.sh"
mkdir -p "$TMP_ROOT/bin"
printf '#!/bin/sh\nexit 0\n' > "$TMP_ROOT/bin/bash$HERMETIC_EXE_SUFFIX"
chmod +x "$TMP_ROOT/bin/bash$HERMETIC_EXE_SUFFIX"

QMD_BIN_DIR="$TMP_ROOT/qmd-bin"
mkdir -p "$QMD_BIN_DIR"
printf '#!/bin/sh\nexit 0\n' > "$QMD_BIN_DIR/qmd"
chmod +x "$QMD_BIN_DIR/qmd"
QMD_BIN_DIR_PATH="$QMD_BIN_DIR"

PATH_NOQMD=""
_oldifs=$IFS; IFS=:
for _d in $PATH; do
    [ -n "$_d" ] || continue
    if [ -x "$_d/qmd" ]; then continue; fi
    PATH_NOQMD="${PATH_NOQMD:+$PATH_NOQMD:}$_d"
done
IFS=$_oldifs

export HOME="$TMP_ROOT/home"
export HIMMEL_JOBS_DIR="$TMP_ROOT/jobs"
DEFAULT_JOBS="$HOME/.himmel/state/jobs"
mkdir -p "$DEFAULT_JOBS"
echo '{}' > "$DEFAULT_JOBS/qmd-reindex.json"
touch -t 200001010000 "$DEFAULT_JOBS/qmd-reindex.json"
default_jobs_snapshot() {
    find "$DEFAULT_JOBS" -type f | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s %s\n' "$f" "$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")"  # gnu-ok: BSD stat -f is paired on the same line
    done
}
DEFAULT_JOBS_BEFORE=$(default_jobs_snapshot)
export HIMMEL_PROVENANCE_DIR="$HOME/.himmel"
export USERPROFILE="$HOME"
export CADENCE_ALERT_SEND_CMD=/bin/true
export HIMMEL_FLOW_RUNS_LEDGER="$HOME/flow-runs.jsonl"
export BUN_INSTALL="$TMP_ROOT/bun-none"

HIMMEL_ROOT_EXP="$(cd "$SCRIPT_DIR/../.." && pwd)"

CSTATE="$TMP_ROOT/cron-state"
mkdir -p "$CSTATE"

FAKE_CRONTAB="$TMP_ROOT/crontab-fake.sh"
cat >"$FAKE_CRONTAB" <<FAKE
#!/bin/sh
CSTATE="$CSTATE"
FAKE
cat >>"$FAKE_CRONTAB" <<'FAKE'
case "${1:-}" in
    -l)
        if [ -e "$CSTATE/fail-list" ]; then
            echo "crontab: must be privileged to use -l" >&2
            exit 1
        fi
        if [ -f "$CSTATE/crontab" ]; then
            cat "$CSTATE/crontab"
        else
            echo "no crontab for fakeuser" >&2
            exit 1
        fi
        ;;
    -)
        if [ -e "$CSTATE/fail-write" ]; then
            echo "crontab: error writing new crontab" >&2
            exit 1
        fi
        cat > "$CSTATE/crontab"
        ;;
    *)
        echo "crontab-fake: unsupported argv: $*" >&2
        exit 64
        ;;
esac
FAKE
chmod +x "$FAKE_CRONTAB"

CRON_DIR="$TMP_ROOT/cron-runners"

run_cron() {
    env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
        QMD_CADENCE_BAT_DIR="$CRON_DIR" PATH="$TMP_ROOT/bin:$QMD_BIN_DIR_PATH:$PATH" \
        "$REAL_BASH" "$SCRIPT" "$@"
}

echo "TEST: missing / unknown subcommand rejected"
rc=0; out=$(run_cron 2>&1) || rc=$?
assert_rc "no subcommand -> rc 1" 1 "$rc"
rc=0; out=$(run_cron frobnicate 2>&1) || rc=$?
assert_rc "unknown subcommand -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --nope 2>&1) || rc=$?
assert_rc "unknown flag -> rc 1" 1 "$rc"

echo "TEST: cron status with no crontab installed"
out=$(run_cron status)
assert_contains "cron reindex not armed" "not armed  HIMMEL-Qmd-Reindex" "$out"
assert_contains "status names the scope" "all collections" "$out"

echo "TEST: cron arm rejects invalid --time (shared validation)"
rc=0; out=$(run_cron arm --time 24:61 2>&1) || rc=$?
assert_rc "cron bad --time -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --time 5:00 2>&1) || rc=$?
assert_rc "cron --time without leading zero -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --time 25:00 2>&1) || rc=$?
assert_rc "cron out-of-range --time -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --time 2>&1) || rc=$?
assert_rc "cron trailing --time -> rc 1" 1 "$rc"
assert_contains "trailing --time explains itself" "--time requires a value" "$out"

echo "TEST: cron arm fails fast when qmd is not on PATH"
rc=0; out=$(env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$CRON_DIR" PATH="$PATH_NOQMD" \
    "$REAL_BASH" "$SCRIPT" arm 2>&1) || rc=$?
assert_rc "cron arm without qmd -> rc 2" 2 "$rc"
assert_contains "missing-qmd error names the CLI" "no usable qmd found at arm time" "$out"
if [ ! -f "$CSTATE/crontab" ] && [ ! -d "$CRON_DIR" ]; then
    pass "failed arm installed nothing"
else
    fail "failed arm left state behind" "$(ls -a "$CRON_DIR" 2>/dev/null; cat "$CSTATE/crontab" 2>/dev/null)"
fi

echo "TEST: cron arm --dry-run prints plan, installs nothing"
out=$(run_cron arm --dry-run)
assert_contains "dry-run daily entry at 05:00" "00 05 * * *" "$out"
assert_contains "dry-run marker" "# HIMMEL-Qmd-Reindex" "$out"
assert_contains "dry-run fires qmd-reindex.sh" "qmd-reindex.sh" "$out"
assert_contains "dry-run pins the qmd binary" "--qmd-bin" "$out"

echo "TEST: retired --ship-to is rejected before arming"
rc=0; out=$(run_cron arm --ship-to receiver --dry-run 2>&1) || rc=$?
assert_rc "retired receiver cadence is rc 1" 1 "$rc"
assert_contains "retired receiver option is unknown" "unknown arg: --ship-to" "$out"
rc=0; out=$(run_cron arm --ship-to=receiver --dry-run 2>&1) || rc=$?
assert_rc "retired receiver equals form is rc 1" 1 "$rc"
assert_contains "retired equals option is unknown" "unknown arg: --ship-to=receiver" "$out"

if [ ! -f "$CSTATE/crontab" ]; then
    pass "dry-run installed no crontab"
else
    fail "dry-run installed a crontab" "$(cat "$CSTATE/crontab")"
fi
if [ ! -d "$CRON_DIR" ]; then
    pass "dry-run wrote no runner .sh"
else
    fail "dry-run wrote runners" "$(ls "$CRON_DIR")"
fi

echo "TEST: --hourly emits an hourly cron entry (fixed minute, every hour)"
out=$(run_cron arm --hourly --dry-run)
assert_contains "hourly dry-run entry uses the anchor's minute, every hour" "00 * * * *" "$out"
assert_not_contains "hourly dry-run entry is not the daily shape" "00 05 * * *" "$out"
assert_contains "hourly dry-run still marker-tagged" "# HIMMEL-Qmd-Reindex" "$out"

echo "TEST: --hourly --time uses the anchor's MINUTE only, not the hour"
out=$(run_cron arm --hourly --time 03:42 --dry-run)
assert_contains "hourly entry honors --time's minute" "42 * * * *" "$out"
assert_not_contains "hourly entry ignores --time's hour" "42 03 * * *" "$out"

echo "TEST: without --hourly the cadence stays daily (regression guard)"
out=$(run_cron arm --dry-run)
assert_contains "default cadence unchanged" "00 05 * * *" "$out"
assert_not_contains "default cadence carries no hourly shape" "00 * * * *" "$out"

echo "TEST: cron arm --hourly installs the hourly entry for real"
out=$(run_cron arm --hourly)
assert_contains "hourly arm banner" "QMD REINDEX CADENCE ARMED" "$out"
assert_contains "hourly arm banner describes itself as hourly" "hourly" "$out"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "installed entry is hourly (fixed minute, every hour)" "00 * * * *" "$tab"
assert_not_contains "installed entry is not the daily shape" "00 05 * * *" "$tab"
assert_contains "installed entry still marker-tagged" "# HIMMEL-Qmd-Reindex" "$tab"
run_cron disarm >/dev/null

echo "TEST: a commented-out entry is not armed: arm goes through and arm and disarm keep the line"
paused='#0 5 * * * /paused # HIMMEL-Qmd-Reindex'
printf '%s\n' "$paused" >"$CSTATE/crontab"
rc=0; out=$(run_cron arm 2>&1) || rc=$?
assert_rc "arm over a commented-out entry -> rc 0" 0 "$rc"
assert_contains "arm keeps the commented-out entry" "$paused" "$(cat "$CSTATE/crontab")"
run_cron disarm >/dev/null
assert_contains "disarm keeps the commented-out entry" "$paused" "$(cat "$CSTATE/crontab")"
assert_not_contains "disarm removes the active entry" "00 05 * * *" "$(cat "$CSTATE/crontab")"
rm -f "$CSTATE/crontab"

echo "TEST: --every-hours 2 emits a 2-hourly entry whose hour list contains the anchor hour"
out=$(run_cron arm --every-hours 2 --dry-run)
assert_contains "2-hourly entry: odd hours from the anchor parity, anchor 05 included" "00 1-23/2 * * *" "$out"
assert_not_contains "2-hourly entry is not the daily shape" "00 05 * * *" "$out"
assert_contains "2-hourly entry marker-tagged" "# HIMMEL-Qmd-Reindex" "$out"
out=$(run_cron arm --every-hours 2)
assert_contains "2-hourly banner names the cadence" "every 2 h" "$out"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "installed 2-hourly entry" "00 1-23/2 * * *" "$tab"
run_cron disarm >/dev/null
out=$(run_cron arm --every-hours 2 --time 04:10 --dry-run)
assert_contains "even anchor hour starts the list at 0" "10 0-23/2 * * *" "$out"

echo "TEST: the 2-hourly runner is incremental except at the anchor hour"
assert_contains "runner writes the qmd-reindex job status" "job-status.sh write qmd-reindex 0 ok" "$out"
assert_contains "runner passes --no-cleanup off the anchor hour" "--no-cleanup" "$out"
# shellcheck disable=SC2016  # the runner text is matched literally
assert_contains "runner compares the hour to the anchor" '"$(date +%H)" = 04' "$out"

echo "TEST: --every-hours rejects a non-divisor of 24 and a non-number"
rc=0; out=$(run_cron arm --every-hours 5 --dry-run 2>&1) || rc=$?
assert_rc "--every-hours 5 -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --every-hours x --dry-run 2>&1) || rc=$?
assert_rc "--every-hours x -> rc 1" 1 "$rc"
rc=0; out=$(run_cron arm --every-hours 2 --hourly --dry-run 2>&1) || rc=$?
assert_rc "--every-hours with --hourly -> rc 1" 1 "$rc"

echo "TEST: without --every-hours the runner carries no incremental branch (regression guard)"
out=$(run_cron arm --dry-run)
assert_not_contains "default runner has no --no-cleanup" "--no-cleanup" "$out"

echo "TEST: cron arm installs the entry with defaults, preserves unrelated lines"
printf '5 5 * * * /usr/bin/true # keep-me\n' > "$CSTATE/crontab"
out=$(run_cron arm)
assert_contains "cron arm banner" "QMD REINDEX CADENCE ARMED" "$out"
assert_contains "default banner names the reindex runner" "fires bash + qmd-reindex.sh" "$out"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "daily entry 05:00" "00 05 * * *" "$tab"
assert_contains "entry marker-tagged" "# HIMMEL-Qmd-Reindex" "$tab"
assert_contains "entry fires the runner" "qmd-reindex.sh" "$tab"
assert_contains "unrelated entry preserved" "keep-me" "$tab"
jobs=$( . "$SCRIPT_DIR/../lib/provenance.sh" && . "$SCRIPT_DIR/../lib/provenance-read.sh" && prov_read_load >/dev/null && prov_read_units --kind job \
    | jq -r '"\(.unit) ours=\(.ours) scheduler=\(.fields.scheduler)"' )
assert_contains "arm recorded the cron job row (ours, scheduler cron)" \
    "HIMMEL-Qmd-Reindex ours=true scheduler=cron" "$jobs"
if [ -x "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "runner .sh written + executable"
else
    fail "runner .sh missing or not executable" "$(ls -l "$CRON_DIR" 2>/dev/null || true)"
fi

echo "TEST: runner .sh fires bash qmd-reindex.sh (deterministic, no claude)"
runner=$(cat "$CRON_DIR/qmd-reindex.sh" 2>/dev/null || echo MISSING)
runner_plain=${runner//\\/}
# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$(dirname "$0")/../lib/cadence-format.sh"
FMT="$CADENCE_RUNNER_FORMAT_VERSION"
assert_contains "runner stamps the format version" "# himmel-cadence-runner-format: $FMT" "$runner"
assert_contains "runner fires qmd-reindex.sh" "qmd-reindex.sh" "$runner_plain"
assert_contains "runner points at the SHIPPED reindex script" \
    "$HIMMEL_ROOT_EXP/scripts/luna/qmd-reindex.sh" "$runner_plain"
assert_contains "runner pins the resolved qmd absolute path" \
    "--qmd-bin $QMD_BIN_DIR_PATH/qmd" "$runner_plain"
assert_contains "runner cds into himmel root" "cd $HIMMEL_ROOT_EXP" "$runner_plain"
# shellcheck disable=SC2016  # literal $lock/$log needles — expanded at fire time
assert_contains "runner takes a self-overlap lock" 'mkdir "$lock"' "$runner"
# shellcheck disable=SC2016
assert_contains "a live owner makes the run stand down" 'kill -0 "$_prev"' "$runner"
assert_contains "and says so in the log" 'still running' "$runner"
assert_contains "a stale lock BLOCKS rather than being seized" 'BLOCKED' "$runner"
# shellcheck disable=SC2016  # literal needles — the runner expands them at fire time
first_read_ln=$(printf '%s\n' "$runner" | grep -n '_prev=\$(cat "\$lock/pid"' | head -1 | cut -d: -f1)
# shellcheck disable=SC2016
zcheck_ln=$(printf '%s\n' "$runner" | grep -n 'if \[ -z "\$_prev" \]' | head -1 | cut -d: -f1)
if [ -n "$first_read_ln" ] && [ -n "$zcheck_ln" ] && [ "$first_read_ln" -lt "$zcheck_ln" ]; then
    pass "the owner pid is read BEFORE it is judged"
else
    fail "the owner pid is read BEFORE it is judged" "read@${first_read_ln:-none} check@${zcheck_ln:-none}"
fi
assert_contains "and says how to clear it" 'Remove that directory to resume' "$runner"
assert_not_contains "no mv-based takeover remains" '_nonce' "$runner"
# shellcheck disable=SC2016
assert_contains "the lock is released on exit" 'rmdir "$lock"' "$runner"
# shellcheck disable=SC2016  # literal needles — the runner expands them at fire time
lock_ln=$(printf '%s\n' "$runner" | grep -n 'mkdir "$lock"' | head -1 | cut -d: -f1)
# shellcheck disable=SC2016
rot_ln=$(printf '%s\n' "$runner" | grep -n 'mv -f "$log"' | head -1 | cut -d: -f1)
if [ -n "$lock_ln" ] && [ -n "$rot_ln" ] && [ "$lock_ln" -lt "$rot_ln" ]; then
    pass "the lock is acquired BEFORE the log rotation"
else
    fail "the lock is acquired BEFORE the log rotation" "lock@${lock_ln:-?} rotate@${rot_ln:-?}"
fi
# shellcheck disable=SC2016  # literal $log needles — the runner expands them at fire time
assert_contains "runner rotates the log" 'mv -f "$log" "$log.prev"' "$runner"
assert_contains "runner stamps every fire" '[fired' "$runner"
# shellcheck disable=SC2016
assert_contains "runner captures output to log" '>> "$log" 2>&1' "$runner"
# shellcheck disable=SC2016
assert_contains "runner records the exit rc" 'echo "[exit rc=$_rc]"' "$runner"
assert_not_contains "runner has no --settings (not a claude session)" "--settings" "$runner"
assert_not_contains "runner has no bounded-claude stdin marker" "< /dev/null" "$runner"
assert_not_contains "runner never narrows collections with -c" "-c " "$runner"

echo "TEST: generated cron runner propagates the payload exit code"
runner_src=$(cat "$CRON_DIR/qmd-reindex.sh")
probe_dir="$TMP_ROOT/rc-probe"
mkdir -p "$probe_dir"
for want_rc in 0 5; do
    printf '%s\n' "$runner_src" \
        | sed "s@^    _rc=0; .*@    _rc=0; (exit $want_rc) || _rc=\$?@" \
        | sed "s@^    cd .*@    cd . || exit 1@" \
        > "$probe_dir/runner-$want_rc.sh"
    chmod +x "$probe_dir/runner-$want_rc.sh"
    if ! grep -qF "(exit $want_rc) ||" "$probe_dir/runner-$want_rc.sh"; then
        fail "rc-probe payload substitution matched nothing" \
            "runner payload line shape changed; update the sed expression"
        continue
    fi
    got_rc=0
    "$REAL_BASH" "$probe_dir/runner-$want_rc.sh" >/dev/null 2>&1 || got_rc=$?
    assert_rc "runner exits $want_rc when the payload exits $want_rc" "$want_rc" "$got_rc"
done

echo "TEST: generated cron runner alerts on failure and clears on success"
# shellcheck source=../lib/cadence-runner-exec.sh
. "$SCRIPT_DIR/../lib/cadence-runner-exec.sh"
_hroot="$(cd "$SCRIPT_DIR/../.." && pwd)"
for want_rc in 5 0; do
    scr="$TMP_ROOT/alert-probe-$want_rc"
    got_rc=0
    mkdir -p "$scr"
    sed "s@$TMP_ROOT/bin/bash@$REAL_BASH@" "$CRON_DIR/qmd-reindex.sh" > "$scr/runner-src.sh"
    cadence_exec_runner "$scr/runner-src.sh" "$_hroot/scripts/luna/qmd-reindex.sh" "$want_rc" "$scr" || got_rc=$?
    assert_rc "alert probe: runner exits $want_rc" "$want_rc" "$got_rc"
    alerts=$(cat "$scr/alerts")
    if [ "$want_rc" = 0 ]; then
        assert_contains "rc 0 clears the qmd-reindex alert" "clear qmd-reindex" "$alerts"
        assert_not_contains "rc 0 never alerts fail" "fail " "$alerts"
    else
        assert_contains "rc $want_rc alerts fail for qmd-reindex" "fail qmd-reindex rc-$want_rc" "$alerts"
    fi
    rows=$(cat "$scr/flow-runs.jsonl" 2>/dev/null || true)
    assert_contains "rc $want_rc writes a qmd-reindex flow-run row" "qmd-reindex" "$rows"
done

echo "TEST: generated cron runner refreshes the salus index when salus.yml exists"
sal_dir="$TMP_ROOT/salus-probe"
mkdir -p "$sal_dir/home-salus/.config/qmd" "$sal_dir/home-plain"
printf 'collections:\n  salus:\n    path: %s\n' "$sal_dir/notes" > "$sal_dir/home-salus/.config/qmd/salus.yml"
cat > "$sal_dir/reindex-stub.sh" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_CALLS"
if [ -n "${CHECK_REFRESH_LOCK:-}" ]; then
    rc=0
    flock -s -n "$CHECK_REFRESH_LOCK" true || rc=$?
    [ "$rc" = 1 ] || echo "overlap rc=$rc" >> "$STUB_CALLS"
fi
case " $* " in
    *" --index salus "*) exit "${STUB_SALUS_RC:-0}" ;;
    *" --index gmail "*) exit "${STUB_GMAIL_RC:-0}" ;;
    *) exit "${STUB_MAIN_RC:-0}" ;;
esac
STUB
sal_text=$(cat "$CRON_DIR/qmd-reindex.sh")
sal_bash_stub="$TMP_ROOT/bin/bash"
sal_reindex="$HIMMEL_ROOT_EXP/scripts/luna/qmd-reindex.sh"
sal_text=${sal_text//"$sal_bash_stub"/$REAL_BASH}
sal_text=${sal_text//"$sal_reindex"/$sal_dir/reindex-stub.sh}
printf '%s\n' "$sal_text" | sed "s@^log=.*@log=$sal_dir/run.log@" > "$sal_dir/run.sh"
fire_salus() {
    : > "$sal_dir/calls"
    rm -rf "$sal_dir/run.log.lock"
    env -u QMD_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$1" STUB_CALLS="$sal_dir/calls" \
        STUB_MAIN_RC="$2" STUB_SALUS_RC="$3" sh "$sal_dir/run.sh" >/dev/null 2>&1
}
got_rc=0; CHECK_REFRESH_LOCK="$sal_dir/run.log.refresh.lock" PATH="$PATH:$SCRIPT_DIR/../lib/flock-fallback" fire_salus "$sal_dir/home-salus" 0 0 || got_rc=$?
calls_out=$(cat "$sal_dir/calls")
assert_not_contains "daily runner excludes both daytime tiers throughout reindex" "overlap" "$calls_out"
assert_rc "salus.yml present: runner exits 0" 0 "$got_rc"
assert_contains "salus.yml present: the salus index is refreshed" "--index salus" "$calls_out"
assert_contains "salus.yml present: the default index is still refreshed" "--qmd-bin" "$(grep -v -- '--index salus' <<<"$calls_out" || true)"
got_rc=0; fire_salus "$sal_dir/home-plain" 0 0 || got_rc=$?
calls_out=$(cat "$sal_dir/calls")
assert_rc "no salus.yml: runner exits 0" 0 "$got_rc"
assert_not_contains "no salus.yml: no --index salus fire" "--index salus" "$calls_out"
assert_contains "no salus.yml: the default index is refreshed" "--qmd-bin" "$calls_out"
got_rc=0; fire_salus "$sal_dir/home-salus" 0 6 || got_rc=$?
assert_rc "a failed salus refresh fails the runner" 6 "$got_rc"
got_rc=0; fire_salus "$sal_dir/home-salus" 5 0 || got_rc=$?
assert_rc "a failed default refresh keeps its rc and still tries salus" 5 "$got_rc"
assert_contains "the default failing does not skip salus" "--index salus" "$(cat "$sal_dir/calls")"

mkdir "$sal_dir/badlock"
printf '#!/bin/sh\nexit 65\n' > "$sal_dir/badlock/flock"
chmod +x "$sal_dir/badlock/flock"
got_rc=0; PATH="$sal_dir/badlock:$PATH" fire_salus "$sal_dir/home-salus" 0 0 || got_rc=$?
assert_rc "broken daily refresh lock stops the reindex" 75 "$got_rc"
assert_contains "runner reports the lock exit" "lock call exit 65" "$(cat "$sal_dir/run.log")"
assert_rc "no index is refreshed without the lock" 0 "$(wc -l < "$sal_dir/calls" | tr -d ' ')"

echo "TEST: generated cron runner refreshes the gmail index when gmail.yml exists"
gm_gmail_yml=$'collections:\n  gmail:\n    path: /gmail-notes\n'
mkdir -p "$sal_dir/home-gmail/.config/qmd" "$sal_dir/home-both/.config/qmd"
printf '%s' "$gm_gmail_yml" > "$sal_dir/home-gmail/.config/qmd/gmail.yml"
printf '%s' "$gm_gmail_yml" > "$sal_dir/home-both/.config/qmd/gmail.yml"
cp "$sal_dir/home-salus/.config/qmd/salus.yml" "$sal_dir/home-both/.config/qmd/salus.yml"
build_probe_runner() {
    local text
    text=$(cat "$CRON_DIR/qmd-reindex.sh")
    text=${text//"$sal_bash_stub"/$REAL_BASH}
    text=${text//"$sal_reindex"/$sal_dir/reindex-stub.sh}
    printf '%s\n' "$text" | sed "s@^log=.*@log=$sal_dir/run.log@" > "$1"
}
fire_named() {
    : > "$sal_dir/calls"
    rm -rf "$sal_dir/run.log.lock"
    env -u QMD_CONFIG_DIR -u XDG_CONFIG_HOME HOME="$2" STUB_CALLS="$sal_dir/calls" \
        STUB_MAIN_RC="$3" STUB_SALUS_RC="$4" STUB_GMAIL_RC="$5" sh "$1" >/dev/null 2>&1
}
default_calls() { grep -v -- '--index' "$sal_dir/calls" | grep -c -- '--qmd-bin' || true; }
build_probe_runner "$sal_dir/run-named.sh"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-gmail" 0 0 0 || got_rc=$?
calls_out=$(cat "$sal_dir/calls")
assert_rc "gmail.yml present: runner exits 0" 0 "$got_rc"
assert_contains "gmail.yml present: the gmail index is refreshed" "--index gmail" "$calls_out"
assert_not_contains "gmail.yml alone: salus is not fired" "--index salus" "$calls_out"
assert_rc "gmail.yml present: gmail is refreshed exactly once" 1 "$(grep -c -- '--index gmail' "$sal_dir/calls")"
assert_rc "gmail.yml present: the default index is refreshed exactly once" 1 "$(default_calls)"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-salus" 0 0 0 || got_rc=$?
assert_rc "no gmail.yml: runner exits 0" 0 "$got_rc"
assert_rc "no gmail.yml: the default index is refreshed exactly once" 1 "$(default_calls)"
assert_not_contains "no gmail.yml: no --index gmail fire" "--index gmail" "$(cat "$sal_dir/calls")"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-plain" 0 0 0 || got_rc=$?
assert_rc "neither yml: runner exits 0" 0 "$got_rc"
assert_rc "neither yml: the default index is refreshed exactly once" 1 "$(default_calls)"
assert_not_contains "neither yml: no named fire" "--index" "$(cat "$sal_dir/calls")"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-both" 0 0 0 || got_rc=$?
assert_rc "both ymls: runner exits 0" 0 "$got_rc"
assert_rc "both ymls: gmail is refreshed exactly once" 1 "$(grep -c -- '--index gmail' "$sal_dir/calls")"
assert_rc "both ymls: the default index is refreshed exactly once" 1 "$(default_calls)"
salus_ln=$(grep -n -- '--index salus' "$sal_dir/calls" | head -1 | cut -d: -f1)
gmail_ln=$(grep -n -- '--index gmail' "$sal_dir/calls" | head -1 | cut -d: -f1)
if [ -n "$salus_ln" ] && [ -n "$gmail_ln" ] && [ "$salus_ln" -lt "$gmail_ln" ]; then
    pass "both ymls: salus is fired before gmail"
else
    fail "both ymls: salus is fired before gmail" "salus@${salus_ln:-none} gmail@${gmail_ln:-none}"
fi
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-gmail" 0 0 7 || got_rc=$?
assert_rc "a failed gmail refresh fails the runner" 7 "$got_rc"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-gmail" 5 0 7 || got_rc=$?
assert_rc "a failed default refresh keeps its rc over gmail's" 5 "$got_rc"
assert_contains "the default failing does not skip gmail" "--index gmail" "$(cat "$sal_dir/calls")"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-both" 0 6 7 || got_rc=$?
assert_rc "salus and gmail both failing: the first failing index's rc" 6 "$got_rc"
assert_contains "a failed salus refresh does not skip gmail" "--index gmail" "$(cat "$sal_dir/calls")"
got_rc=0; fire_named "$sal_dir/run-named.sh" "$sal_dir/home-both" 0 0 7 || got_rc=$?
assert_rc "salus ok, gmail failing: gmail's rc" 7 "$got_rc"

echo "TEST: the 2-hourly runner gives gmail the same anchor-hour cleanup split as salus"
run_cron arm --force --every-hours 2 --time 04:10 >/dev/null
build_probe_runner "$sal_dir/run-hourly.sh"
# shellcheck disable=SC2016  # the runner's own $(date) is spliced in literally
sed 's@= 04 \]@= "$(date +%H)" ]@g' "$sal_dir/run-hourly.sh" > "$sal_dir/run-anchor.sh"
sed 's@= 04 \]@= 99 ]@g' "$sal_dir/run-hourly.sh" > "$sal_dir/run-off.sh"
got_rc=0; fire_named "$sal_dir/run-anchor.sh" "$sal_dir/home-both" 0 0 0 || got_rc=$?
assert_rc "anchor hour: runner exits 0" 0 "$got_rc"
assert_contains "anchor hour: gmail is refreshed" "--index gmail" "$(cat "$sal_dir/calls")"
assert_rc "anchor hour: gmail is refreshed exactly once" 1 "$(grep -c -- '--index gmail' "$sal_dir/calls")"
assert_rc "anchor hour: the default index is refreshed exactly once" 1 "$(default_calls)"
assert_not_contains "anchor hour: gmail keeps its cleanup" "--no-cleanup" "$(cat "$sal_dir/calls")"
got_rc=0; fire_named "$sal_dir/run-off.sh" "$sal_dir/home-both" 0 0 0 || got_rc=$?
assert_rc "off the anchor hour: runner exits 0" 0 "$got_rc"
assert_contains "off the anchor hour: gmail skips cleanup" "--index gmail --no-cleanup" "$(cat "$sal_dir/calls")"
assert_rc "off the anchor hour: gmail is refreshed exactly once" 1 "$(grep -c -- '--index gmail' "$sal_dir/calls")"
assert_rc "off the anchor hour: the default index is refreshed exactly once" 1 "$(default_calls)"
assert_contains "off the anchor hour: salus skips cleanup" "--index salus --no-cleanup" "$(cat "$sal_dir/calls")"
run_cron arm --force >/dev/null

echo "TEST: the armed banner names the gmail index"
out=$(run_cron arm --force --dry-run)
assert_contains "dry-run runner fires --index gmail" "--index gmail" "$out"
out=$(run_cron arm --force)
assert_contains "banner scope names gmail.yml" "gmail.yml" "$out"

echo "TEST: generated cron runner serializes concurrent fires"
dead_pid=$("$REAL_BASH" -c 'exec sh -c "echo \$\$"')
wait 2>/dev/null || true
if [ -z "$dead_pid" ] || kill -0 "$dead_pid" 2>/dev/null; then
    dead_pid=999999
fi
lock_dir="$TMP_ROOT/lock-probe"
mkdir -p "$lock_dir"
lock_log="$lock_dir/run.log"
printf '%s\n' "$runner_src" \
    | sed "s@^log=.*@log=$lock_log@" \
    | sed "s@^    _rc=0; .*@    _rc=0; { echo PAYLOAD-RAN; sleep 3; } || _rc=\$?@" \
    | sed "s@^    cd .*@    cd . || exit 1@" \
    > "$lock_dir/runner.sh"
chmod +x "$lock_dir/runner.sh"
if ! grep -qF 'PAYLOAD-RAN' "$lock_dir/runner.sh" || ! grep -qF "log=$lock_log" "$lock_dir/runner.sh"; then
    fail "lock-probe substitution matched nothing" "runner payload/log line shape changed; update the sed expressions"
else
    "$REAL_BASH" "$lock_dir/runner.sh" >/dev/null 2>&1 &
    lock_first=$!
    sleep 1
    second_rc=0
    "$REAL_BASH" "$lock_dir/runner.sh" >/dev/null 2>&1 || second_rc=$?
    wait "$lock_first" 2>/dev/null || true
    lock_log_body=$(cat "$lock_log" 2>/dev/null || echo MISSING)
    assert_rc "the overlapping fire stands down with rc 0" 0 "$second_rc"
    assert_contains "and says why, in the log" "still running" "$lock_log_body"
    ran_count=$(printf '%s\n' "$lock_log_body" | grep -c 'PAYLOAD-RAN' || true)
    if [ "$ran_count" = "1" ]; then
        pass "the payload ran exactly once across two concurrent fires"
    else
        fail "the payload ran exactly once across two concurrent fires" "ran $ran_count time(s)"
    fi
    if [ -d "$lock_log.lock" ]; then
        fail "the lock is released when the run ends" "$lock_log.lock still present"
    else
        pass "the lock is released when the run ends"
    fi
    mkdir -p "$lock_log.lock"
    echo "$dead_pid" > "$lock_log.lock/pid"
    : > "$lock_log"
    stale_rc=0
    "$REAL_BASH" "$lock_dir/runner.sh" >/dev/null 2>&1 || stale_rc=$?
    assert_rc "a stale lock BLOCKS the run with a distinct rc" 75 "$stale_rc"
    stale_body=$(cat "$lock_log" 2>/dev/null || echo MISSING)
    assert_contains "the block is logged" "BLOCKED" "$stale_body"
    assert_contains "and names the directory to remove" "$lock_log.lock" "$stale_body"
    assert_not_contains "the payload did NOT run behind a stale lock" "PAYLOAD-RAN" "$stale_body"
    if [ -d "$lock_log.lock" ]; then
        pass "the stale lock is left intact for the operator"
    else
        fail "the stale lock is left intact for the operator" "it was removed"
    fi

    : > "$lock_log"
    for _i in 1 2 3; do
        "$REAL_BASH" "$lock_dir/runner.sh" >/dev/null 2>&1 &
    done
    wait
    race_body=$(cat "$lock_log" 2>/dev/null || echo MISSING)
    race_ran=$(printf '%s\n' "$race_body" | grep -c 'PAYLOAD-RAN' || true)
    if [ "$race_ran" = "0" ]; then
        pass "no contender fires behind a stale lock (0 of 3)"
    else
        fail "no contender fires behind a stale lock (0 of 3)" "ran $race_ran time(s)"
    fi
    rm -f "$lock_log.lock/pid" 2>/dev/null || true
    rmdir "$lock_log.lock" 2>/dev/null || true
    : > "$lock_log"
    resume_rc=0
    "$REAL_BASH" "$lock_dir/runner.sh" >/dev/null 2>&1 || resume_rc=$?
    assert_rc "clearing the lock resumes the cadence" 0 "$resume_rc"
    assert_contains "and the payload runs again" "PAYLOAD-RAN" "$(cat "$lock_log" 2>/dev/null || echo MISSING)"
fi

echo "TEST: cron status reflects the armed entry"
out=$(run_cron status)
assert_contains "cron reindex armed" "ARMED      HIMMEL-Qmd-Reindex" "$out"
assert_contains "cron status surfaces run log state" "run log" "$out"
assert_not_contains "a single cron entry is not flagged duplicate" "DUPLICATE" "$out"

echo "TEST: cron status flags a doubled scheduler entry"
cp "$CSTATE/crontab" "$CSTATE/crontab.single"
grep -F "# HIMMEL-Qmd-Reindex" "$CSTATE/crontab.single" | head -1 >>"$CSTATE/crontab"
out=$(run_cron status)
assert_contains "doubled entry is flagged with its count" "[DUPLICATE: 2 cron entries]" "$out"
cp "$CSTATE/crontab.single" "$CSTATE/crontab"
printf '  # %s\n' "$(grep -F '# HIMMEL-Qmd-Reindex' "$CSTATE/crontab.single" | head -1)" >>"$CSTATE/crontab"
out=$(run_cron status)
assert_contains "commented copy beside live row stays ARMED" "ARMED      HIMMEL-Qmd-Reindex" "$out"
assert_not_contains "commented copy beside live row is not flagged duplicate" "DUPLICATE" "$out"
printf '  # %s\n' "$(grep -F '# HIMMEL-Qmd-Reindex' "$CSTATE/crontab.single" | head -1)" >"$CSTATE/crontab"
out=$(run_cron status)
assert_contains "commented-out row alone reports not armed" "not armed  HIMMEL-Qmd-Reindex" "$out"
rc=0; out=$(run_cron arm 2>&1) || rc=$?
assert_rc "arm without --force still refuses commented-out row" 3 "$rc"
cp "$CSTATE/crontab.single" "$CSTATE/crontab"

echo "TEST: qmd-cadence sets LANG=C when no locale is set and keeps set locale"
LOC_PROBE="$TMP_ROOT/locale-probe-crontab"
cat >"$LOC_PROBE" <<'LOCEOF'
#!/usr/bin/env bash
printf 'LANG=%s LC_ALL=%s\n' "${LANG:-unset}" "${LC_ALL:-unset}" >"$LOC_OUT"
exit 1
LOCEOF
chmod +x "$LOC_PROBE"
LOC_OUT="$TMP_ROOT/loc-none"
env -u LC_ALL -u LANG LOC_OUT="$LOC_OUT" QMD_CADENCE_CRONTAB="$LOC_PROBE" QMD_CADENCE_BAT_DIR="$CRON_DIR" "$REAL_BASH" "$SCRIPT" status >/dev/null 2>&1 || true
assert_rc "unset locale exports LANG=C" "LANG=C LC_ALL=unset" "$(cat "$LOC_OUT" 2>/dev/null)"
LOC_OUT="$TMP_ROOT/loc-lang"
env -u LC_ALL LANG=en_US.UTF-8 LOC_OUT="$LOC_OUT" QMD_CADENCE_CRONTAB="$LOC_PROBE" QMD_CADENCE_BAT_DIR="$CRON_DIR" "$REAL_BASH" "$SCRIPT" status >/dev/null 2>&1 || true
assert_rc "set LANG stays intact" "LANG=en_US.UTF-8 LC_ALL=unset" "$(cat "$LOC_OUT" 2>/dev/null)"
LOC_OUT="$TMP_ROOT/loc-all"
env -u LANG LC_ALL=C LOC_OUT="$LOC_OUT" QMD_CADENCE_CRONTAB="$LOC_PROBE" QMD_CADENCE_BAT_DIR="$CRON_DIR" "$REAL_BASH" "$SCRIPT" status >/dev/null 2>&1 || true
assert_rc "set LC_ALL alone adds no LANG" "LANG=unset LC_ALL=C" "$(cat "$LOC_OUT" 2>/dev/null)"

echo "TEST: cron re-arm without --force blocked (rc 3)"
rc=0; out=$(run_cron arm 2>&1) || rc=$?
assert_rc "cron dedup block rc 3" 3 "$rc"
assert_contains "cron dedup message names the existing entry" "HIMMEL-Qmd-Reindex" "$out"
if [ "$(grep -c 'HIMMEL-Qmd-' "$CSTATE/crontab")" -eq 1 ]; then
    pass "no duplicate entry after blocked re-arm (idempotent)"
else
    fail "entry count changed on blocked re-arm" "$(cat "$CSTATE/crontab")"
fi

echo "TEST: cron re-arm --force applies the --time override"
out=$(run_cron arm --force --time 01:15 2>&1)
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "cron daily override" "15 01 * * *" "$tab"
assert_not_contains "old 05:00 entry replaced" "00 05 * * *" "$tab"
assert_contains "unrelated entry survives --force re-arm" "keep-me" "$tab"
if [ "$(grep -c 'HIMMEL-Qmd-' "$CSTATE/crontab")" -eq 1 ]; then
    pass "still exactly one entry after --force re-arm"
else
    fail "duplicate entries after --force re-arm" "$(cat "$CSTATE/crontab")"
fi

echo "TEST: cron dry-run disarm prints DRY tail, touches nothing"
out=$(run_cron disarm --dry-run)
assert_contains "cron dry disarm lists removals" "would remove crontab entry" "$out"
assert_contains "cron dry disarm closing summary" "no changes made" "$out"
if [ "$(grep -c 'HIMMEL-Qmd-' "$CSTATE/crontab")" -eq 1 ]; then
    pass "dry-run disarm removed no entries"
else
    fail "dry-run disarm changed crontab state" "$(cat "$CSTATE/crontab")"
fi
if [ -f "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "dry-run disarm kept the runner .sh"
else
    fail "dry-run disarm deleted the runner .sh"
fi

echo "TEST: cron disarm removes the entry + runner, keeps unrelated lines"
out=$(run_cron disarm)
assert_contains "cron disarm reports" "cadence disarmed" "$out"
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_not_contains "cadence entry removed" "HIMMEL-Qmd-" "$tab"
assert_contains "unrelated entry survives disarm" "keep-me" "$tab"
if [ ! -f "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "runner .sh removed"
else
    fail "runner .sh left after disarm"
fi
rc=0; out=$(run_cron disarm) || rc=$?
assert_rc "cron second disarm rc 0" 0 "$rc"
assert_contains "cron second disarm is a no-op" "no-op" "$out"

echo "TEST: cron arm/status/disarm with failing crontab -l exit 2"
touch "$CSTATE/fail-list"
rc=0; out=$(run_cron arm 2>&1) || rc=$?
assert_rc "cron fail-closed arm rc 2" 2 "$rc"
assert_contains "cron arm failure surfaces stderr" "must be privileged" "$out"
rc=0; out=$(run_cron status 2>&1) || rc=$?
assert_rc "cron fail-closed status rc 2" 2 "$rc"
rm -f "$CSTATE/fail-list"
out=$(run_cron arm)
touch "$CSTATE/fail-list"
rc=0; out=$(run_cron disarm 2>&1) || rc=$?
assert_rc "cron fail-closed disarm rc 2" 2 "$rc"
assert_not_contains "no false no-op on failing crontab -l" "no-op" "$out"
if [ -f "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "runner .sh NOT deleted on crontab -l failure"
else
    fail "runner .sh deleted despite crontab -l failure"
fi
rm -f "$CSTATE/fail-list"
run_cron disarm >/dev/null

echo "TEST: cron arm with failing crontab install exits 4"
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron arm 2>&1) || rc=$?
assert_rc "cron install failure rc 4" 4 "$rc"
assert_contains "cron install failure surfaces stderr" "error writing new crontab" "$out"
if ! grep -q 'HIMMEL-Qmd-' "$CSTATE/crontab" 2>/dev/null; then
    pass "no cadence entry installed on write failure"
else
    fail "cadence entry installed despite write failure" "$(cat "$CSTATE/crontab")"
fi
if [ ! -f "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "no runner promoted to its final path on write failure"
else
    fail "runner left despite write failure" "$(ls "$CRON_DIR" 2>/dev/null || true)"
fi
if ! compgen -G "$CRON_DIR/*.tmp.*" >/dev/null; then
    pass "no staged .tmp runner litter on write failure"
else
    fail "staged .tmp runner litter left" "$(ls "$CRON_DIR")"
fi
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron --force re-arm with failing install keeps the old runner + entry"
out=$(run_cron arm --time 05:00)
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron arm --force --time 06:30 2>&1) || rc=$?
assert_rc "cron force re-arm install failure rc 4" 4 "$rc"
if ! compgen -G "$CRON_DIR/*.tmp.*" >/dev/null; then
    pass "no staged .tmp runner litter after failed --force re-arm"
else
    fail "staged .tmp runner litter left" "$(ls "$CRON_DIR")"
fi
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "old 05:00 entry still armed after failed --force re-arm" "00 05 * * *" "$tab"
assert_not_contains "new 06:30 entry NOT installed" "30 06 * * *" "$tab"
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron disarm with failing crontab install exits 4, keeps entry + runner"
out=$(run_cron arm)
touch "$CSTATE/fail-write"
rc=0; out=$(run_cron disarm 2>&1) || rc=$?
assert_rc "cron disarm install failure rc 4" 4 "$rc"
assert_contains "disarm install failure surfaces stderr" "error writing new crontab" "$out"
if [ "$(grep -c 'HIMMEL-Qmd-' "$CSTATE/crontab")" -eq 1 ]; then
    pass "entry still in crontab after failed disarm install"
else
    fail "entry lost despite failed disarm install" "$(cat "$CSTATE/crontab")"
fi
if [ -f "$CRON_DIR/qmd-reindex.sh" ]; then
    pass "runner .sh NOT deleted on failed disarm install"
else
    fail "runner .sh deleted despite failed disarm install"
fi
rm -f "$CSTATE/fail-write"
run_cron disarm >/dev/null

echo "TEST: cron entry + runner escape a hostile runner dir"
EVIL_DIR="$TMP_ROOT/cr%on rnr"
out=$(env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$EVIL_DIR" PATH="$TMP_ROOT/bin:$QMD_BIN_DIR_PATH:$PATH" \
    "$REAL_BASH" "$SCRIPT" arm)
tab=$(cat "$CSTATE/crontab" 2>/dev/null || echo MISSING)
assert_contains "percent cron-escaped in entry (\\%)" 'cr\%on' "$tab"
assert_contains "space %q-escaped in entry" 'cr\%on\ rnr' "$tab"
env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$EVIL_DIR" PATH="$TMP_ROOT/bin:$QMD_BIN_DIR_PATH:$PATH" \
    "$REAL_BASH" "$SCRIPT" disarm >/dev/null

echo "TEST: cron arm REFUSES a qmd that resolves but errors (liveness, C18)"
STUB_DIR="$TMP_ROOT/stub-bin"
mkdir -p "$STUB_DIR"
printf '#!/bin/sh\necho "error: Module not found \\"/plugins/cache/qmd/dist/cli/qmd.js\\"" >&2\nexit 1\n' \
    > "$STUB_DIR/qmd"
chmod +x "$STUB_DIR/qmd"
STUB_DIR_PATH="$STUB_DIR"
rc=0; out=$(env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$CRON_DIR" PATH="$STUB_DIR_PATH:$PATH_NOQMD" \
    "$REAL_BASH" "$SCRIPT" arm 2>&1) || rc=$?
assert_rc "arm with a broken-but-present qmd -> rc 2" 2 "$rc"
assert_contains "liveness failure says NOT USABLE" "NOT USABLE" "$out"
assert_contains "liveness failure surfaces the probe output" "Module not found" "$out"
if [ ! -f "$CRON_DIR/qmd-reindex.sh" ] \
   && ! grep -q 'HIMMEL-Qmd' "$CSTATE/crontab" 2>/dev/null; then
    pass "broken-qmd arm installed no runner and no cron entry"
else
    fail "broken-qmd arm left state behind" "$(ls -a "$CRON_DIR" 2>/dev/null; cat "$CSTATE/crontab" 2>/dev/null)"
fi

echo "TEST: cron arm names a maintenance/egress refusal (rc 10) as a refusal, not a broken install"
printf '#!/bin/sh\necho "qmd-bin: maintenance active (marker); qmd not started" >&2\nexit 10\n' > "$STUB_DIR/qmd"
rc=0; out=$(env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$CRON_DIR" PATH="$STUB_DIR_PATH:$PATH_NOQMD" \
    "$REAL_BASH" "$SCRIPT" arm 2>&1) || rc=$?
assert_rc "arm during maintenance -> rc 2" 2 "$rc"
assert_contains "refusal is named" "REFUSED the probe" "$out"
assert_not_contains "not reported as a broken install" "NOT USABLE" "$out"
if [ ! -f "$CRON_DIR/qmd-reindex.sh" ] && ! grep -q 'HIMMEL-Qmd' "$CSTATE/crontab" 2>/dev/null; then
    pass "refused arm installed no runner and no cron entry"
else
    fail "refused arm left state behind"
fi

echo "TEST: bun-served qmd pins --qmd-bin <bun> --qmd-js <qmd.js> (C19)"
BUN_ROOT="$TMP_ROOT/bunroot"
BUN_JS_DIR="$BUN_ROOT/install/global/node_modules/@tobilu/qmd/dist/cli"
mkdir -p "$BUN_JS_DIR" "$TMP_ROOT/bun-bin"
printf 'console.log("stub");\n' > "$BUN_JS_DIR/qmd.js"
printf '#!/bin/sh\necho "himmel (qmd://himmel/)"\nexit 0\n' > "$TMP_ROOT/bun-bin/bun"
chmod +x "$TMP_ROOT/bun-bin/bun"
BUN_BIN_PATH="$TMP_ROOT/bun-bin"
BUN_EXPECTED="$BUN_BIN_PATH/bun"
rc=0; out=$(env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$CRON_DIR" BUN_INSTALL="$BUN_ROOT" \
    PATH="$BUN_BIN_PATH:$STUB_DIR_PATH:$PATH_NOQMD" \
    "$REAL_BASH" "$SCRIPT" arm 2>&1) || rc=$?
assert_rc "bun-served arm succeeds" 0 "$rc"
[ "$rc" -eq 0 ] || printf '    arm output:\n%s\n' "$out" | sed 's/^/    /'
runner=$(cat "$CRON_DIR/qmd-reindex.sh" 2>/dev/null || echo MISSING)
assert_contains "runner pins --qmd-bin at the bun executable" "--qmd-bin $BUN_EXPECTED" "$runner"
assert_contains "runner pins --qmd-js at the bun-global qmd.js" "--qmd-js $BUN_JS_DIR/qmd.js" "$runner"
assert_not_contains "the broken PATH stub is NOT what got pinned" "$STUB_DIR/qmd" "$runner"
env OSTYPE=linux-gnu QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
    QMD_CADENCE_BAT_DIR="$CRON_DIR" BUN_INSTALL="$BUN_ROOT" \
    PATH="$BUN_BIN_PATH:$STUB_DIR_PATH:$PATH_NOQMD" \
    "$REAL_BASH" "$SCRIPT" disarm >/dev/null 2>&1 || true

echo "TEST: unknown platform (OSTYPE=beos) exits 2"
rc=0; out=$(env OSTYPE=beos bash "$SCRIPT" status 2>&1) || rc=$?
assert_rc "unknown platform rc 2" 2 "$rc"
assert_contains "unknown platform message" "unsupported platform" "$out"

for ostype in msys cygwin; do
    echo "TEST: Windows platform (OSTYPE=$ostype) exits 2"
    rc=0; out=$(env OSTYPE="$ostype" bash "$SCRIPT" status 2>&1) || rc=$?
    assert_rc "$ostype rc 2" 2 "$rc"
    assert_contains "$ostype unsupported platform message" "unsupported platform" "$out"
done

CRON_DIR_FDA="$TMP_ROOT/cron-runners-darwin"
run_fda() {
    local ostype="$1"; shift
    env OSTYPE="$ostype" QMD_CADENCE_CRONTAB="$FAKE_CRONTAB" \
        QMD_CADENCE_BAT_DIR="$CRON_DIR_FDA" PATH="$TMP_ROOT/bin:$QMD_BIN_DIR_PATH:$PATH" \
        "$REAL_BASH" "$SCRIPT" "$@"
}

echo "TEST: Darwin arm always warns about Full Disk Access (no vault/target-path concept here)"
out=$(run_fda darwin23 arm)
assert_contains "Darwin arm names the FDA requirement"        "Full Disk Access required" "$out"
assert_contains "Darwin arm names cron itself as the grantee" "/usr/sbin/cron"             "$out"
assert_contains "Darwin arm heading carries no issue number"  "Full Disk Access required:"  "$out"
assert_rc "Darwin arm FDA heading line is exactly the plain heading" "  ⚠ Full Disk Access required:" "$(grep -F -m1 'Full Disk Access required' <<<"$out")"
run_fda darwin23 disarm >/dev/null 2>&1

echo "TEST: non-Darwin arm never warns (the control)"
out=$(run_fda linux-gnu arm)
assert_not_contains "Linux arm prints no FDA warning" "Full Disk Access" "$out"
run_fda linux-gnu disarm >/dev/null 2>&1

echo "TEST: job status stays out of the default folder"
assert_rc "default job status folder is unchanged (files and times)" "$DEFAULT_JOBS_BEFORE" "$(default_jobs_snapshot)"
assert_contains "the fired runner wrote its status into the suite's folder" '"job": "qmd-reindex"' "$(cat "$HIMMEL_JOBS_DIR/qmd-reindex.json" 2>/dev/null || echo MISSING)"

summary
