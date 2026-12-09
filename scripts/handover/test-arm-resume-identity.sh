#!/usr/bin/env bash
# test-arm-resume-identity.sh -- regression suite for the two
# pre-existing, verified defects in scripts/handover/arm-resume.sh:
#
#   Defect A -- the dedup identity is a lossy, uncanonicalized transform.
#     _path_suffix (arm-resume.sh ~:1025) is derived straight from
#     $HANDOVER_PATH as typed:
#         tr '/\\' '__' | tr -cd '[:alnum:]_-'
#     Two directions of breakage:
#       * false-negative (aliasing): the SAME handover reached as ./x.md vs an
#         absolute path vs through a symlink vs a Windows case variant produces
#         DIFFERENT identities => two slots armed for one handover.
#       * false-positive (collision): tr -cd DELETES out-of-class characters,
#         so a+b.md and ab.md both reduce to the same suffix => a spurious rc 3
#         refusal, and --force replaces the OTHER handover's slot.
#
#   Defect B -- --force replace is non-transactional. Deletion of the matched
#     job(s) happens early (~:1508), but the rc 7 (FRESH queue lock) and rc 8
#     (pending arm on another host) refusals run LATER (~:1861/:1891), and the
#     new job is only registered inside schedule_arm (~:2678). So an arm that
#     deletes and then exits 7/8 -- or fails inside schedule_arm -- leaves the
#     previous slot(s) destroyed with no replacement and no rollback.
#
# This suite is written BLACK-BOX (it arms via arm-resume.sh and observes the
# scheduler slot count / exit code) so it is valid regardless of how the parent
# session implements the fix. It is TDD: every assertion below is expected to
# FAIL against current main -- that is the deliverable, not a defect.
#
# ----------------------------------------------------------------------------
# EXPECTED FAILURE SHAPE ON PRE-FIX main. The list below was written from the
# defect analysis, NOT transcribed from a completed run — the authoring session
# could not finish one (MSYS fork exhaustion on a loaded Windows host), so treat
# the individual rc/count values as predicted rather than measured. What IS
# measured, on the fixed tree, is the PASS line each case prints today.
#
# One prediction below was wrong in an instructive way and has been corrected in
# the assertions: the Group 1 alias arms were expected to exit rc 0. They do
# not, and should not — once the identity is canonical, the second (alias) arm
# is the SAME handover, so the dedup guard correctly REFUSES it rc 3. That
# refusal IS the proof the alias was recognised; pre-fix it returned rc 0 and
# armed a second slot. The assertions therefore expect rc 3 + exactly one slot.
#
#   Group 1 -- aliasing must collapse to ONE slot (defect A, false-negative):
#     G1.1 ./x.md  vs absolute      -> pre-fix: 2 slots, alias arm rc=0
#     G1.2 redundant `..` segment   -> pre-fix: 2 slots, alias arm rc=0
#     G1.3 symlink alias            -> pre-fix: 2 slots (SKIPs where a real
#                                       symlink cannot be created -- MSYS ln -s
#                                       copies, and a copy is a DIFFERENT file,
#                                       so 2 slots would be correct there)
#     G1.4 case variant             -> pre-fix: 2 slots  [case-insensitive FS]
#   Group 2 -- sanitization collisions must stay TWO slots (defect A, false-+):
#     G2.1 a+b.md vs ab.md          -> FAIL  arm2 rc=3 ("already scheduled"),
#                                              1 slot
#     (G2.2 v1.2.md vs v12.md dropped -- same tr -cd collision
#      branch as G2.1, representative drop)
#   Group 3 -- --force replace must be transactional (defect B):
#     G3.1 force fails at rc 7      -> FAIL  pre-existing slot DESTROYED (0)
#     G3.2 force fails at rc 8      -> FAIL  pre-existing slot DESTROYED (0)
#     G3.3 force fails in schedule_arm -> FAIL  slot DESTROYED (0); arm rc=4
#     G3.4 --dedup-any --force worst case -> FAIL  UNRELATED victim slot wiped (0)
#
# On a fixed arm-resume.sh every line above turns PASS (or SKIP for the
# platform-gated G1.3/G1.4 cases). If an assertion already PASSES on main it
# means the defect does not manifest that way or the test does not exercise it;
# both are reported below, never silently omitted.
# ----------------------------------------------------------------------------
#
# Usage: bash scripts/handover/test-arm-resume-identity.sh
# Exit:  0 = all pass, 1 = one or more failures.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ARM="$SCRIPT_DIR/arm-resume.sh"
QL="$SCRIPT_DIR/queue-lock.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export FLEET_CAP_OK=1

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
export UNGUARDED_LAUNCH_OK=1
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
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label -- output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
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

echo "== Group 1: aliasing must collapse to ONE slot (defect A false-negative) =="

G1A_DIR="$HANDOVER_DIR/g1a"
HO_ABS="$G1A_DIR/x.md"; mk_ho "$HO_ABS"
DB1=$(new_db "$TMP/db1.tasks")
out=$(SCHED_DB="$DB1" SCHED_DB_DIR="${DB1}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_ABS" 2>&1)
rc=$?
assert_rc "G1.1a canonical absolute arm succeeds" 0 "$rc" "$out"
out=$( cd "$G1A_DIR" && SCHED_DB="$DB1" SCHED_DB_DIR="${DB1}.atdir" PATH="$STUB:$PATH" \
    bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover ./x.md 2>&1 )
rc=$?
assert_rc "G1.1b alias ./x.md is RECOGNIZED as the same handover (rc 3)" 3 "$rc" "$out"
assert_slots "G1.1c ONE slot for ./x.md == absolute" 1 "$DB1" "${DB1}.atdir" "$out"

G1B_DIR="$HANDOVER_DIR/g1b"; mkdir -p "$G1B_DIR/sub"
HO_DOT="$G1B_DIR/x.md"; mk_ho "$HO_DOT"
HO_DOT_ALIAS="$G1B_DIR/sub/../x.md"
DB2=$(new_db "$TMP/db2.tasks")
out=$(SCHED_DB="$DB2" SCHED_DB_DIR="${DB2}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_DOT" 2>&1)
rc=$?
assert_rc "G1.2a canonical arm succeeds" 0 "$rc" "$out"
out=$(SCHED_DB="$DB2" SCHED_DB_DIR="${DB2}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_DOT_ALIAS" 2>&1)
rc=$?
assert_rc "G1.2b redundant-.. alias is RECOGNIZED as the same handover (rc 3)" 3 "$rc" "$out"
assert_slots "G1.2c ONE slot for x.md == sub/../x.md" 1 "$DB2" "${DB2}.atdir" "$out"

G1C_DIR="$HANDOVER_DIR/g1c"; mkdir -p "$G1C_DIR"
HO_REAL="$G1C_DIR/real.md"; mk_ho "$HO_REAL"
HO_REAL_ABS=$(realpath "$HO_REAL" 2>/dev/null || printf '%s' "$HO_REAL")
HO_LINK="$G1C_DIR/link.md"
if MSYS=winsymlinks:nativestrict ln -s "$HO_REAL" "$HO_LINK" 2>/dev/null \
    && [ "$(realpath "$HO_LINK" 2>/dev/null)" = "$HO_REAL_ABS" ]; then
    DB3=$(new_db "$TMP/db3.tasks")
    out=$(SCHED_DB="$DB3" SCHED_DB_DIR="${DB3}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_REAL" 2>&1)
    rc=$?
    assert_rc "G1.3a canonical (real path) arm succeeds" 0 "$rc" "$out"
    out=$(SCHED_DB="$DB3" SCHED_DB_DIR="${DB3}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_LINK" 2>&1)
    rc=$?
    assert_rc "G1.3b symlink alias is RECOGNIZED as the same handover (rc 3)" 3 "$rc" "$out"
    assert_slots "G1.3c ONE slot for real.md == symlink link.md" 1 "$DB3" "${DB3}.atdir" "$out"
else
    echo "SKIP G1.3 symlink aliasing -- ln -s unavailable or non-resolving on this host"
fi

G1D_DIR="$HANDOVER_DIR/g1d"; mkdir -p "$G1D_DIR"
HO_CC="$G1D_DIR/HandoverCase.md"; mk_ho "$HO_CC"
if [ -f "$G1D_DIR/handovercase.md" ]; then
    HO_CC_ALIAS="$G1D_DIR/handovercase.md"
    DB4=$(new_db "$TMP/db4.tasks")
    out=$(SCHED_DB="$DB4" SCHED_DB_DIR="${DB4}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_CC" 2>&1)
    rc=$?
    assert_rc "G1.4a canonical (mixed-case) arm succeeds" 0 "$rc" "$out"
    out=$(SCHED_DB="$DB4" SCHED_DB_DIR="${DB4}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$HO_CC_ALIAS" 2>&1)
    rc=$?
    assert_rc "G1.4b lower-case variant is RECOGNIZED as the same handover (rc 3)" 3 "$rc" "$out"
    assert_slots "G1.4c ONE slot for HandoverCase.md == handovercase.md" 1 "$DB4" "${DB4}.atdir" "$out"
else
    echo "SKIP G1.4 case-variant aliasing -- FS is case-sensitive (two cases are genuinely two files)"
fi

echo
echo "== Group 2: sanitization collisions must stay TWO slots (defect A false-positive) =="

test_collision_pair() {
    local label="$1" name_a="$2" name_b="$3" db="$4"
    mk_ho "$HANDOVER_DIR/g2/$label/$name_a"
    mk_ho "$HANDOVER_DIR/g2/$label/$name_b"
    out=$(SCHED_DB="$db" SCHED_DB_DIR="${db}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap \
        --handover "$HANDOVER_DIR/g2/$label/$name_a" 2>&1)
    rc=$?
    assert_rc "$label a: first distinct handover arms" 0 "$rc" "$out"
    out=$(ARM_COLLISION_CANDIDATES='' SCHED_DB="$db" SCHED_DB_DIR="${db}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap \
        --handover "$HANDOVER_DIR/g2/$label/$name_b" 2>&1)
    rc=$?
    assert_ne_rc "$label b: second DISTINCT handover is NOT a dedup block (rc!=3)" 3 "$rc" "$out"
    assert_not_contains "$label b: no 'already scheduled' refusal" "already scheduled" "$out"
    assert_slots "$label c: TWO distinct slots coexist" 2 "$db" "${db}.atdir" "$out"
}

DB5=$(new_db "$TMP/db5.tasks")
test_collision_pair "G2.1" "a+b.md" "ab.md" "$DB5"

echo
echo "== Group 3: --force replace must be transactional (defect B) =="

SEED_OUT=""
seed_slot() {
    local ho="$1" db="$2"
    SEED_OUT=$(SCHED_DB="$db" SCHED_DB_DIR="${db}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$ho" 2>&1)
}
assert_seeded() {
    local label="$1" db="$2" dir="$3" got
    got=$(count_slots "$db" "$dir")
    if [ "$got" = "1" ]; then
        echo "PASS $label (seeded 1 slot)"
    else
        echo "FAIL $label -- seed arm left $got slot(s) (expected 1); downstream assertions are meaningless"
        echo "----- captured seed arm output -----"; printf '%s\n' "$SEED_OUT"; echo "-----------------------------------"
        FAILED=$((FAILED + 1))
    fi
}

G3A="$HANDOVER_DIR/g3/t1.md"; mk_ho "$G3A"
DB7=$(new_db "$TMP/db7.tasks")
seed_slot "$G3A" "$DB7"
assert_seeded "G3.1 seed: pre-existing slot armed" "$DB7" "${DB7}.atdir"
bash "$QL" acquire "$G3A" "live-session-7" >/dev/null 2>&1
out=$(SCHED_DB="$DB7" SCHED_DB_DIR="${DB7}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G3A" --force 2>&1)
rc=$?
assert_rc "G3.1 failing arm exits rc=7 (FRESH queue lock)" 7 "$rc" "$out"
assert_slots "G3.1 pre-existing slot SURVIVES a force that fails at rc 7" 1 "$DB7" "${DB7}.atdir" "$out"
bash "$QL" release "$G3A" "live-session-7" >/dev/null 2>&1 || true
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

G3B="$HANDOVER_DIR/g3/t2.md"; mk_ho "$G3B"
DB8=$(new_db "$TMP/db8.tasks")
seed_slot "$G3B" "$DB8"
assert_seeded "G3.2 seed: pre-existing slot armed" "$DB8" "${DB8}.atdir"
mkdir -p "$HANDOVER_DIR/.locks"
G3B_FIRE_AT="$(date -d '+2 hours' +%Y%m%d%H%M 2>/dev/null || date -v+2H +%Y%m%d%H%M)"
printf '{"host":"other-host","handover":"%s","fire-at":"%s","task-name":"HIMMEL-Resume-g3b-other"}\n' \
    "$G3B" "$G3B_FIRE_AT" > "$HANDOVER_DIR/.locks/arms.jsonl"
out=$(SCHED_DB="$DB8" SCHED_DB_DIR="${DB8}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G3B" --force 2>&1)
rc=$?
assert_rc "G3.2 failing arm exits rc=8 (pending arm on another host)" 8 "$rc" "$out"
assert_slots "G3.2 pre-existing slot SURVIVES a force that fails at rc 8" 1 "$DB8" "${DB8}.atdir" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

G3C="$HANDOVER_DIR/g3/t3.md"; mk_ho "$G3C"
DB9=$(new_db "$TMP/db9.tasks")
seed_slot "$G3C" "$DB9"
assert_seeded "G3.3 seed: pre-existing slot armed" "$DB9" "${DB9}.atdir"
out=$(SCHED_CREATE_FAIL=1 SCHED_DB="$DB9" SCHED_DB_DIR="${DB9}.atdir" PATH="$STUB:$PATH" \
    bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G3C" --force 2>&1)
rc=$?
assert_rc "G3.3 failing arm exits rc=4 (schedule_arm create failed)" 4 "$rc" "$out"
assert_contains "G3.3 reaches transactional replacement path" "replacing THIS handover's own job(s) AFTER the new one is registered" "$out"
assert_slots "G3.3 pre-existing slot SURVIVES a force that fails in schedule_arm" 1 "$DB9" "${DB9}.atdir" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

seed_unrelated_victim() {
    local db="$1" dir="$2" marker="${3:-HIMMEL-Resume-G3-4-unrelated-victim}"
    case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
        msys*|cygwin*|win32*|MINGW*)
            printf '%s\n' "$marker" >> "$db" ;;
        darwin*)
            mkdir -p "$dir"
            printf '0 9 * * * cd /nonexistent && claude fixture # %s\n' "$marker" > "$dir/crontab.fixture" ;;
        *)
            mkdir -p "$dir"
            printf '1' > "$dir/.counter"
            printf '# %s\nexit 0\n' "$marker" > "$dir/job-1" ;;
    esac
    SEED_OUT="direct scheduler fixture: $marker"
}
G3X="$HANDOVER_DIR/g3/t4x.md"; mk_ho "$G3X"
DB10=$(new_db "$TMP/db10.tasks")
seed_unrelated_victim "$DB10" "${DB10}.atdir"
assert_seeded "G3.4 seed: unrelated victim slot armed" "$DB10" "${DB10}.atdir"
out=$(SCHED_CREATE_FAIL=1 SCHED_DB="$DB10" SCHED_DB_DIR="${DB10}.atdir" PATH="$STUB:$PATH" \
    bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G3X" --dedup-any --force 2>&1)
rc=$?
assert_rc "G3.4 failing arm exits rc=4 (schedule_arm create failed)" 4 "$rc" "$out"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    msys*|cygwin*|win32*|MINGW*)
        assert_not_contains "G3.4 foreign victim NOT named for replacement" "HIMMEL-Resume-G3-4-unrelated-victim" "$out" ;;
    darwin*)
        assert_not_contains "G3.4 foreign victim NOT named for replacement" "HIMMEL-Resume-G3-4-unrelated-victim" "$out" ;;
    *)
        assert_not_contains "G3.4 foreign victim NOT named for replacement" "at-job-1" "$out" ;;
esac
assert_contains "G3.4 says it leaves other chains' arms untouched" "leaving other chains' resume job(s) untouched" "$out"
assert_slots "G3.4 UNRELATED victim slot is NOT destroyed by a failed --dedup-any --force" 1 "$DB10" "${DB10}.atdir" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo
echo "== Group 4: ACME-1475 long-gap guard still fires (regression coverage) =="
G4_DIR="$HANDOVER_DIR/g4"; HO_FAR="$G4_DIR/far.md"; mk_ho "$HO_FAR"
FAR_TIME=$(python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(hours=2)).strftime("%H:%M"))')
DB11=$(new_db "$TMP/db11.tasks")
out=$(SCHED_DB="$DB11" SCHED_DB_DIR="${DB11}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FAR_TIME" --handover "$HO_FAR" 2>&1)
rc=$?
assert_rc "G4.1 long-gap guard REFUSES a >60min arm without --long-gap (rc=9)" 9 "$rc" "$out"
assert_contains "G4.1 refused by the long-gap guard specifically (not another rc=9 path)" "Refusing without --long-gap" "$out"
assert_slots "G4.1 refused arm armed NO slot" 0 "$DB11" "${DB11}.atdir" "$out"
out=$(SCHED_DB="$DB11" SCHED_DB_DIR="${DB11}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FAR_TIME" --long-gap --handover "$HO_FAR" 2>&1)
rc=$?
assert_rc "G4.2 --long-gap SANCTIONS the >60min arm (rc=0)" 0 "$rc" "$out"
assert_slots "G4.2 sanctioned far arm armed ONE slot" 1 "$DB11" "${DB11}.atdir" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo
echo "== Group 4b: ACME-2147 a past --time gets an explicit rollover refusal =="
G4B_DIR="$HANDOVER_DIR/g4b"; HO_PAST="$G4B_DIR/past.md"; mk_ho "$HO_PAST"
PAST_TIME=$(python3 -c 'import datetime; n=datetime.datetime.now(); t=n-datetime.timedelta(minutes=5); print("00:00" if t.date()!=n.date() else t.strftime("%H:%M"))')
DB12=$(new_db "$TMP/db12.tasks")
out=$(SCHED_DB="$DB12" SCHED_DB_DIR="${DB12}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$PAST_TIME" --handover "$HO_PAST" 2>&1)
rc=$?
assert_rc "G4B.1 a past --time still REFUSES rc=9 without --long-gap" 9 "$rc" "$out"
assert_contains "G4B.1 refusal names the past-time rollover explicitly" "already past for today" "$out"
assert_slots "G4B.1 refused arm armed NO slot" 0 "$DB12" "${DB12}.atdir" "$out"
out=$(SCHED_DB="$DB12" SCHED_DB_DIR="${DB12}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$PAST_TIME" --long-gap --handover "$HO_PAST" 2>&1)
rc=$?
assert_rc "G4B.2 --long-gap SANCTIONS the rolled-to-tomorrow arm (rc=0)" 0 "$rc" "$out"
assert_slots "G4B.2 sanctioned rolled arm armed ONE slot" 1 "$DB12" "${DB12}.atdir" "$out"
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo
echo "== Group 5: a foreign chain's arm SURVIVES a cancel/replace (ACME-1563) =="

G5_FOREIGN="HIMMEL-Resume-trust-envelope-chain-06"

marker_recorded() {
    local db="$1" dir="$2" marker="$3"
    case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
        msys*|cygwin*|win32*|MINGW*)
            grep -qxF "$marker" "$db" 2>/dev/null ;;
        darwin*)
            grep -qF "$marker" "$dir/crontab.fixture" 2>/dev/null ;;
        *)
            grep -qF -- "$marker" "$dir"/job-* 2>/dev/null ;;
    esac
}

G5X="$HANDOVER_DIR/g5/t5x.md"; mk_ho "$G5X"
DB12=$(new_db "$TMP/db12.tasks")
seed_unrelated_victim "$DB12" "${DB12}.atdir" "$G5_FOREIGN"
assert_seeded "G5.1 seed: foreign chain arm present" "$DB12" "${DB12}.atdir"
out=$(SCHED_DB="$DB12" SCHED_DB_DIR="${DB12}.atdir" PATH="$STUB:$PATH" \
    bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G5X" --dedup-any --force 2>&1)
rc=$?
assert_rc "G5.1 --dedup-any --force arms alongside a foreign chain arm (rc 0)" 0 "$rc" "$out"
assert_slots "G5.1 foreign chain arm SURVIVES a --dedup-any --force of our own" 2 "$DB12" "${DB12}.atdir" "$out"
if marker_recorded "$DB12" "${DB12}.atdir" "$G5_FOREIGN"; then
    echo "PASS G5.1 foreign victim name still recorded verbatim after the force"
else
    echo "FAIL G5.1 foreign victim was reaped by --dedup-any --force (ACME-1563 regression): $G5_FOREIGN not in scheduler"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

G5Y="$HANDOVER_DIR/g5/t5y.md"; mk_ho "$G5Y"
DB13=$(new_db "$TMP/db13.tasks")
seed_unrelated_victim "$DB13" "${DB13}.atdir" "$G5_FOREIGN"
assert_seeded "G5.2 seed: foreign chain arm present" "$DB13" "${DB13}.atdir"
out=$(SCHED_DB="$DB13" SCHED_DB_DIR="${DB13}.atdir" PATH="$STUB:$PATH" \
    bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G5Y" --force 2>&1)
rc=$?
assert_rc "G5.2 plain --force arms alongside a foreign chain arm (rc 0)" 0 "$rc" "$out"
assert_slots "G5.2 foreign chain arm SURVIVES a plain --force (always own-scoped)" 2 "$DB13" "${DB13}.atdir" "$out"
if marker_recorded "$DB13" "${DB13}.atdir" "$G5_FOREIGN"; then
    echo "PASS G5.2 foreign victim name still recorded verbatim after plain --force"
else
    echo "FAIL G5.2 foreign victim deleted by plain --force"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo
echo "== Group 6: ACME-2774 fleet reservation sanitization + release-on-every-exit =="

OBS="$TMP/obs-bin"; mkdir -p "$OBS"
for _obs_tool in at atq atrm schtasks crontab; do
    cat > "$OBS/$_obs_tool" <<OBSEOF
#!/usr/bin/env bash
ls -A "\${HIMMEL_FLEET_SLOTS:?}" >> "\${OBS_LOG:?}" 2>/dev/null
exec "$STUB/$_obs_tool" "\$@"
OBSEOF
    chmod +x "$OBS/$_obs_tool"
done
G6_SLOTS="$TMP/g6-fleet-slots"; mkdir -p "$G6_SLOTS"
G6_HO="$HANDOVER_DIR/g6/slash.md"; mk_ho "$G6_HO"
EXPECT_WORKER="${G6_HO//\//-}"
DB14=$(new_db "$TMP/db14.tasks")
G6_OBS_LOG="$TMP/g6-obs.log"; : > "$G6_OBS_LOG"
out=$(OBS_LOG="$G6_OBS_LOG" HIMMEL_FLEET_SLOTS="$G6_SLOTS" SCHED_DB="$DB14" SCHED_DB_DIR="${DB14}.atdir" PATH="$OBS:$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G6_HO" 2>&1)
rc=$?
assert_rc "G6.1a arm with a slash-bearing handover path succeeds" 0 "$rc" "$out"
if grep -qxF -- "$EXPECT_WORKER" "$G6_OBS_LOG"; then
    echo "PASS G6.1c reservation was OBSERVED existing mid-arm (so G6.1b's absence is a real release, codex-5)"
else
    echo "FAIL G6.1c reservation never observed mid-arm -- G6.1b would pass vacuously (codex-5)"
    FAILED=$((FAILED + 1))
fi
if [ -d "$G6_SLOTS/$EXPECT_WORKER" ]; then
    echo "FAIL G6.1b reservation SURVIVED a successful arm (should release immediately -- codex-4)"
    FAILED=$((FAILED + 1))
else
    echo "PASS G6.1b reservation released immediately on success (never consumable, codex-4)"
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

G6B_SLOTS="$TMP/g6b-fleet-slots"; mkdir -p "$G6B_SLOTS"
G6B_HO="$HANDOVER_DIR/g6b/abort.md"; mk_ho "$G6B_HO"
EXPECT_WORKER_B="${G6B_HO//\//-}"
DB15=$(new_db "$TMP/db15.tasks")
SEED_OUT=$(HIMMEL_FLEET_SLOTS="$G6B_SLOTS" SCHED_DB="$DB15" SCHED_DB_DIR="${DB15}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G6B_HO" 2>&1)
assert_seeded "G6.2 seed: pre-existing slot armed" "$DB15" "${DB15}.atdir"
rm -rf "${G6B_SLOTS:?}/$EXPECT_WORKER_B" 2>/dev/null
bash "$QL" acquire "$G6B_HO" "live-session-6b" >/dev/null 2>&1
out=$(HIMMEL_FLEET_SLOTS="$G6B_SLOTS" SCHED_DB="$DB15" SCHED_DB_DIR="${DB15}.atdir" PATH="$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G6B_HO" --force 2>&1)
rc=$?
assert_rc "G6.2a failing arm exits rc=7 (FRESH queue lock)" 7 "$rc" "$out"
if [ -d "$G6B_SLOTS/$EXPECT_WORKER_B" ]; then
    echo "FAIL G6.2b reservation SURVIVED an abort-after-preflight (should release immediately)"
    FAILED=$((FAILED + 1))
else
    echo "PASS G6.2b reservation released immediately on rc=7 abort"
fi
bash "$QL" release "$G6B_HO" "live-session-6b" >/dev/null 2>&1 || true
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

G6C_SLOTS="$TMP/g6c-fleet-slots"; mkdir -p "$G6C_SLOTS"
_g6c_seg="$(printf 'z%.0s' $(seq 1 90))"
G6C_HO="$HANDOVER_DIR/g6c/$_g6c_seg/$_g6c_seg/$_g6c_seg/long.md"; mk_ho "$G6C_HO"
G6C_FLAT="${G6C_HO//\//-}"
if [ "${#G6C_FLAT}" -gt 255 ]; then
    echo "PASS G6.3 seed: flattened worker name is ${#G6C_FLAT} bytes (> NAME_MAX 255)"
else
    echo "FAIL G6.3 seed: flattened worker name only ${#G6C_FLAT} bytes -- not over-length"
    FAILED=$((FAILED + 1))
fi
G6C_KEY="$(printf '%s' "$G6C_FLAT" | cksum | awk '{print $1}')"
DB16=$(new_db "$TMP/db16.tasks")
G6C_OBS_LOG="$TMP/g6c-obs.log"; : > "$G6C_OBS_LOG"
out=$(OBS_LOG="$G6C_OBS_LOG" HIMMEL_FLEET_SLOTS="$G6C_SLOTS" SCHED_DB="$DB16" SCHED_DB_DIR="${DB16}.atdir" PATH="$OBS:$STUB:$PATH" bash "$ARM" --time "$FUTURE_TIME" --long-gap --handover "$G6C_HO" 2>&1)
rc=$?
assert_rc "G6.3a arm with an over-length flattened handover path succeeds" 0 "$rc" "$out"
if grep -qxF -- "$G6C_KEY" "$G6C_OBS_LOG"; then
    echo "PASS G6.3b hashed-key reservation OBSERVED mid-arm (the fleet did count this launch)"
else
    echo "FAIL G6.3b no reservation under the hashed key $G6C_KEY mid-arm"
    FAILED=$((FAILED + 1))
fi
G6C_LEFT="$(ls -A "$G6C_SLOTS" 2>/dev/null)"
if [ -z "$G6C_LEFT" ]; then
    echo "PASS G6.3c hashed-key reservation released on exit (nothing left in the slot dir)"
else
    echo "FAIL G6.3c reservation SURVIVED exit under the hashed key: $G6C_LEFT (codex-4)"
    FAILED=$((FAILED + 1))
fi
rm -f "$HANDOVER_DIR/.locks/arms.jsonl"

echo "---"
echo "FAILED=$FAILED"
[ "$FAILED" -eq 0 ]
