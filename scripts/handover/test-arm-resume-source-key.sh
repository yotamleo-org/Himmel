#!/usr/bin/env bash
# test-arm-resume-source-key.sh -- arm-resume --source-key dedups a
# re-arm for the SAME source even when the handover path differs (an edited
# source gets a new content-digest path from vmsdk.trigger_claude), so two
# guest sessions can never queue for one source.
#
# Hermetic: stub scheduler only. The fixture header (everything down to
# new_db) is copied from test-arm-resume-identity.sh so it carries the same
# shields (fleet cap, HANDOVER_DIR, XDG_RUNTIME_DIR, telemetry, ledger).
#
# Usage: bash scripts/handover/test-arm-resume-source-key.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"

TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export FLEET_CAP_OK=1
export UNGUARDED_LAUNCH_OK=1

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
export HANDOVER_DIR

XDG_RUNTIME_DIR="$TMP/xdg"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
export XDG_RUNTIME_DIR
. "$SCRIPT_DIR/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1

export SKILL_TELEMETRY_DIR="$TMP/telemetry"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export WORKER_BRIDGE_ROOT="$TMP/bridge"
export ARM_TEMP_CWD_OK=1
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
export ARM_SHIPPED_OK=1
mkdir -p "$WORKER_BRIDGE_ROOT/glm-sessions" "$WORKER_BRIDGE_ROOT/claudex-sessions"
unset QUEUE_LOCK_TAKEOVER QUEUE_LOCK_TTL_SECONDS ARM_DUP_OK SCHED_CREATE_FAIL 2>/dev/null || true

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"

FUTURE_TIME=$(python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(hours=8)).strftime("%H:%M"))')
FAILED=0

assert_rc() {
    local label="$1" expected="$2" actual="$3" cap="${4:-}"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label -- expected rc=$expected, got rc=$actual"
        [ -n "$cap" ] && { echo "----- captured arm output -----"; printf '%s\n' "$cap"; echo "-------------------------------"; }
        FAILED=$((FAILED + 1))
    fi
}
assert_ne_rc() {
    local label="$1" bad="$2" actual="$3" cap="${4:-}"
    if [ "$actual" != "$bad" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label -- must NOT exit rc=$bad (got exactly that)"
        [ -n "$cap" ] && { echo "----- captured arm output -----"; printf '%s\n' "$cap"; echo "-------------------------------"; }
        FAILED=$((FAILED + 1))
    fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label -- output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}

count_slots() {
    case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
        msys*|cygwin*|win32*|MINGW*)
            if [ -f "$1" ]; then local c; c=$(grep -c . "$1" 2>/dev/null); echo "${c:-0}"; else echo 0; fi ;;
        darwin*)
            if [ -f "$2/crontab.fixture" ]; then local c; c=$(grep -c . "$2/crontab.fixture" 2>/dev/null); echo "${c:-0}"; else echo 0; fi ;;
        *)
            find "$2" -maxdepth 1 -name 'job-*' 2>/dev/null | wc -l | tr -d ' ' ;;
    esac
}
assert_slots() {
    local label="$1" expected="$2" db="$3" dir="$4" cap="${5:-}"
    local got; got=$(count_slots "$db" "$dir")
    if [ "$got" = "$expected" ]; then
        echo "PASS $label (slots=$got)"
    else
        echo "FAIL $label -- expected $expected slot(s), got $got"
        [ -n "$cap" ] && { echo "----- captured arm output -----"; printf '%s\n' "$cap"; echo "-------------------------------"; }
        FAILED=$((FAILED + 1))
    fi
}

mk_ho() {
    local p="$1" d
    d=$(dirname "$p"); mkdir -p "$d"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        printf 'resume_cwd: %s\n' "$WORK_REPO"
        printf -- '---\n'
        printf '# ACME-1304 test handover\n'
    } > "$p"
}

make_stub() {
    local dir="$1"
    mkdir -p "$dir"
    cat > "$dir/schtasks" <<'EOF'
#!/usr/bin/env bash
# Stateful schtasks stub. State = $SCHED_DB (flat file, one task name/line).
db="${SCHED_DB:?SCHED_DB unset}"
cmd="${1:-}"; shift || true
tn=""
while [ $# -gt 0 ]; do
    case "$1" in
        /tn)   tn="${2:-}"; shift 2 ;;
        /tn=*) tn="${1#/tn=}"; shift ;;
        *)     shift ;;
    esac
done
case "$cmd" in
    /query)
        [ -f "$db" ] || exit 0
        while IFS= read -r t; do
            [ -n "$t" ] && printf '"\\%s","2026-01-01","Ready"\n' "$t"
        done < "$db"
        exit 0 ;;
    /create)
        # Failure injection: when SCHED_CREATE_FAIL=1,
        # /create exits nonzero so schedule_arm fails AFTER --force already
        # deleted the prior slot -- the non-transactional delete this suite
        # must catch.
        if [ "${SCHED_CREATE_FAIL:-0}" = "1" ]; then
            echo "stub: schtasks /create deliberately failing (SCHED_CREATE_FAIL=1)" >&2
            exit 9
        fi
        printf '%s\n' "$tn" >> "$db"; exit 0 ;;
    /delete)
        if [ -f "$db" ]; then
            grep -vFx "$tn" "$db" > "$db.tmp" 2>/dev/null || : > "$db.tmp"
            mv "$db.tmp" "$db"
        fi
        exit 0 ;;
    *) exit 0 ;;
esac
EOF
    cat > "$dir/at" <<'EOF'
#!/usr/bin/env bash
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; mkdir -p "$d"
case "${1:-}" in
    -c) cat "$d/job-${2:-}" 2>/dev/null; exit 0 ;;
    -t)
        n=$(cat "$d/.counter" 2>/dev/null || echo 0); n=$((n + 1))
        printf '%s' "$n" > "$d/.counter"
        if [ "${SCHED_CREATE_FAIL:-0}" = "1" ]; then exit 9; fi
        cat > "$d/job-$n"
        exit 0 ;;
    *) cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
    cat > "$dir/atq" <<'EOF'
#!/usr/bin/env bash
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; [ -d "$d" ] || exit 0
for f in "$d"/job-*; do
    [ -f "$f" ] || continue
    printf '%s\tThu Jun 11 09:00:00 2026 a user\n' "${f##*/job-}"
done
exit 0
EOF
    cat > "$dir/atrm" <<'EOF'
#!/usr/bin/env bash
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; rm -f "$d/job-${1:-}" 2>/dev/null || true
exit 0
EOF
    cat > "$dir/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    cat > "$dir/powershell" <<'EOF'
#!/usr/bin/env bash
# Probe "unavailable" -> arm-resume's post-arm verify fail-opens
# (WARN, arm stands). Faking a NextRunTime would need the TARGET_EPOCH this
# stub can't know; the fail-open path is the honest fake for tests that
# exercise identity/dedup/transactionality, not the verify feature itself.
exit 1
EOF
    cat > "$dir/reg" <<'EOF'
#!/usr/bin/env bash
# Locale probe stub: emit a parseable US short-date pattern so arm-resume's
# _win_short_date_pattern SUCCEEDS (locale HEALTHY -> _locale_degraded=0) and
# the dead powershell probe above fail-OPENS instead of tripping the rc-2 +
# delete-the-task dual-failure refuse. Args are ignored.
echo 'HKEY_CURRENT_USER\Control Panel\International'
echo '    sShortDate    REG_SZ    M/d/yyyy'
exit 0
EOF
    cat > "$dir/crontab" <<'EOF'
#!/usr/bin/env bash
# Stateful crontab stub. arm-resume.sh routes macOS (Darwin)
# through crontab ONLY -- list_existing()'s macos arm calls _crontab_list, which
# is `crontab -l | grep`, and _crontab_schedule/_crontab_delete rewrite via
# `| crontab -` (arm-resume.sh ~:1415-1629). Without a stub here, a local
# Darwin run resolves the REAL crontab binary and reads -- and via
# _crontab_delete's rewrite, WRITES -- the operator's machine-wide crontab
# outside this suite's fixture. That is a fixture escape; this stub closes it.
# State lives in a fixture file inside $SCHED_DB_DIR -- `:?` so an unset var is
# a LOUD failure, never a silent fall-through to the real binary (mirrors the
# at/atq/atrm guard). PATH="$STUB:$PATH" puts this ahead of any real crontab,
# and the `:?` is the belt-and-suspenders: there is no code path where an unset
# var degrades into touching $HOME's crontab.
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; mkdir -p "$d"
db="$d/crontab.fixture"
case "${1:-}" in
    -l)
        # Real `crontab -l` exits 1 ("no crontab for user"), no output, when the
        # crontab is empty. _crontab_list/_crontab_delete/_crontab_schedule all
        # guard that (`2>/dev/null || true` / `if ! crontab -l; then : > snap`),
        # so model it honestly rather than always exiting 0.
        if [ -s "$db" ]; then cat "$db"; exit 0; else exit 1; fi ;;
    -)
        # Install from stdin (REPLACE the whole fixture) -- the verb both
        # _crontab_schedule (append entry) and _crontab_delete (drop one line)
        # rewrite through. SCHED_CREATE_FAIL=1 makes the install path exit
        # nonzero so G3.3/G3.4's "fails inside schedule_arm" failure injection
        # works on Darwin exactly as schtasks /create and `at -t` do on the
        # other two platforms. Fail BEFORE writing so the fixture is untouched.
        if [ "${SCHED_CREATE_FAIL:-0}" = "1" ]; then
            echo "stub: crontab install deliberately failing (SCHED_CREATE_FAIL=1)" >&2
            exit 9
        fi
        cat > "$db"; exit 0 ;;
    -r)
        : > "$db"; exit 0 ;;
    "")
        # Piped stdin with no flag = replace (some call sites `printf ... | crontab`).
        if [ "${SCHED_CREATE_FAIL:-0}" = "1" ]; then exit 9; fi
        cat > "$db"; exit 0 ;;
    -*)
        # Unknown flag (-e editor, -u user): NEVER touch real state. Drain any
        # piped stdin so a writer does not see a spurious SIGPIPE, exit 0 so a
        # probe-by-existence sees a present binary.
        cat > /dev/null 2>&1 || true; exit 0 ;;
    *)
        # A bare file arg = install from that file (real `crontab <file>`).
        if [ -f "$1" ]; then
            if [ "${SCHED_CREATE_FAIL:-0}" = "1" ]; then exit 9; fi
            cat "$1" > "$db"; exit 0
        fi
        cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
    chmod +x "$dir/schtasks" "$dir/at" "$dir/atq" "$dir/atrm" "$dir/claude" "$dir/powershell" "$dir/reg" "$dir/crontab"
}

STUB="$TMP/stub-bin"
make_stub "$STUB"

new_db() {
    local db="$1" dir
    dir="${db}.atdir"; mkdir -p "$dir"; : > "$db"
    printf '%s' "$db"
}


arm_key() {
    local db="$1" ho="$2" key="$3"; shift 3
    SCHED_DB="$db" SCHED_DB_DIR="${db}.atdir" PATH="$STUB:$PATH" \
        bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$ho" --source-key "$key" "$@" 2>&1
}

echo "== --source-key: a re-arm for the same source dedups across handover paths =="

mk_ho "$HANDOVER_DIR/sk/in/aaaa1111-d1-next.md"
mk_ho "$HANDOVER_DIR/sk/in/aaaa1111-d2-next.md"
DBK1=$(new_db "$TMP/dbk1.tasks")
out=$(arm_key "$DBK1" "$HANDOVER_DIR/sk/in/aaaa1111-d1-next.md" src1); rc=$?
assert_rc "SK1a first arm with --source-key succeeds" 0 "$rc" "$out"
out=$(arm_key "$DBK1" "$HANDOVER_DIR/sk/in/aaaa1111-d2-next.md" src1); rc=$?
assert_rc "SK1b edited path, SAME source key is refused (rc 3)" 3 "$rc" "$out"
assert_slots "SK1c ONE slot for one source key" 1 "$DBK1" "${DBK1}.atdir" "$out"

out=$(arm_key "$DBK1" "$HANDOVER_DIR/sk/in/aaaa1111-d2-next.md" src1 --force); rc=$?
assert_rc "SK2a --force re-arm for the same source key succeeds" 0 "$rc" "$out"
assert_slots "SK2b --force leaves exactly ONE slot" 1 "$DBK1" "${DBK1}.atdir" "$out"

mk_ho "$HANDOVER_DIR/sk/in/bbbb2222-d1-next.md"
out=$(ARM_COLLISION_CANDIDATES='' arm_key "$DBK1" "$HANDOVER_DIR/sk/in/bbbb2222-d1-next.md" src2); rc=$?
assert_rc "SK3a a different source key arms" 0 "$rc" "$out"
assert_slots "SK3b two sources, TWO slots" 2 "$DBK1" "${DBK1}.atdir" "$out"

out=$(arm_key "$(new_db "$TMP/dbk4.tasks")" "$HANDOVER_DIR/sk/in/aaaa1111-d1-next.md" 'bad key;x'); rc=$?
assert_ne_rc "SK4 invalid --source-key is refused" 0 "$rc" "$out"
assert_contains "SK4 names the flag" "--source-key" "$out"

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$FAILED FAILED"; exit 1
