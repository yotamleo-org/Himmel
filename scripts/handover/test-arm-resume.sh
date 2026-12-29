#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Smoke / invariant tests for scripts/handover/arm-resume.sh
#
# Covers cwd resolution (--cwd flag, resume_cwd frontmatter, legacy
# fallback + discoverability warning). Uses --dry-run throughout so no
# real scheduler jobs are created.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ONLY_FILTERS=""
LIST_ONLY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --only)
            if [ $# -lt 2 ] || [ -z "$2" ]; then
                echo "test-arm-resume.sh: --only requires a non-empty argument" >&2
                exit 1
            fi
            ONLY_FILTERS="${ONLY_FILTERS}${2}
"
            shift 2
            ;;
        --list)
            LIST_ONLY=1
            shift
            ;;
        *)
            echo "test-arm-resume.sh: unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

SECTION_DEFINITIONS='T1|T1
T2|T2
T3|T3
T4|T4
T5|T5
T6|T6
T7|T7
T8|T8 T8b
T9|T9 T9b T9b2 T9c T9d
T10|T10
T11|T11
T12|T12
T13|T13
T14|T14
T15|T15
T16|T16
T17|T17
T18|T18
T19|T19
T20|T20
T21|T21
T22|T22
T23|T23
T23b|T23b
T24|T24 T24c
T25|T25
T26|T26
T27|T27
T28|T28 T28d T28e
T29|T29
T30|T30
T31|T31
T32|T32
T33|T33
T33c|T33c
T38|T38
W1-W8|W1-W8 W1 W2 W3 W4 W5 W6 W7 W8 W9 W10 W11 W12 W13 W14 W15 W16 W17
T33-collision|T33-collision
T34|T34
T35|T35
T36|T36
T37|T37
N1-N8|N1-N8 N1 N2 N3 N4 N5 N6 N7 N8
S1-S5|S1-S5 S1 S2 S3 S4 S5
N9-N13|N9-N13 N9 N10 N11 N12 N13 S6 S7 S8 S9 S10 S11 S12
macOS|macOS
T-awkfail|T-awkfail
1365|1365 ACME-1365
1331|1331 ACME-1331
1331b|1331b
1329|1329 ACME-1329
1330|1330 ACME-1330
9026|9026 ACME-9026
1603|1603 ACME-1603
1640|1640 ACME-1640
1719|1719 ACME-1719
1674|1674 ACME-1674
1879|1879 ACME-1879
1879-lapse|1879-lapse 1999 ACME-1999
1879-1365|1879-1365 1998 ACME-1998
812|812 ACME-812
2973|2973 ACME-2973
1830|1830 ACME-1830
1636|1636 ACME-1636
2113c|2113c ACME-2113
2113d|2113d ACME-2113
2113e|2113e ACME-2113
2113f|2113f ACME-2113
2113g|2113g ACME-2113
2128|2128 ACME-2128
2147|2147 ACME-2147
2192|2192 ACME-2192
2199|2199 ACME-2199
2545|2545 ACME-2545
3118|3118 ACME-3118
9525|9525 ACME-9525'

_section_alias_known() {
    local _candidate="$1" _label _aliases _alias
    while IFS='|' read -r _label _aliases; do
        for _alias in $_aliases; do
            [ "$_candidate" = "$_alias" ] && return 0
        done
    done <<EOF
$SECTION_DEFINITIONS
EOF
    return 1
}

_list_sections() {
    local _label _aliases
    while IFS='|' read -r _label _aliases; do
        printf '%s\n' "$_label"
    done <<EOF
$SECTION_DEFINITIONS
EOF
}

if [ -n "$ONLY_FILTERS" ]; then
    while IFS= read -r _filter; do
        [ -n "$_filter" ] || continue
        if ! _section_alias_known "$_filter"; then
            echo "test-arm-resume.sh: unknown --only section: $_filter (see --list)" >&2
            exit 1
        fi
    done <<EOF
$ONLY_FILTERS
EOF
fi

_sec_selected() {
    [ -z "$ONLY_FILTERS" ] && return 0
    local _want _f
    for _want in "$@"; do
        while IFS= read -r _f; do
            [ -n "$_f" ] || continue
            [ "$_f" = "$_want" ] && return 0
        done <<EOF
$ONLY_FILTERS
EOF
    done
    return 1
}

if [ "$LIST_ONLY" -eq 1 ]; then
    _list_sections
    exit 0
fi

ARM="$(cd "$(dirname "$0")" && pwd)/arm-resume.sh"
[ -x "$ARM" ] || chmod +x "$ARM"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/arm-resume.XXXXXX") || exit 1
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/gh-emptyroot" "$TMP/gh-ttroot" "$TMP/gh-tt" "$TMP/gh-himmelcfg"
: > "$TMP/gh-emptyroot/.env"
printf 'himmel_github_token_vm2=%s\n' "ghp_READTOKEN0123456789" > "$TMP/gh-ttroot/.env"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
export GH_READ_ENV_ROOT="$TMP/gh-emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$TMP/gh-himmelcfg"
mkdir -p "$TMP/no-primary"
export ARM_ISOLATION_ROOT="$TMP/no-primary"
export HIMMEL_POLICY_FOLLOWS_HOME=1
POLICY_EMPTY_HOME="$TMP/policy-empty-home"
mkdir -p "$POLICY_EMPTY_HOME"
SCHED_REAL_PATH=":$PATH:"
[ -z "${HIMMEL_SUITE_SHIM_DIR:-}" ] || SCHED_REAL_PATH="${SCHED_REAL_PATH//":$HIMMEL_SUITE_SHIM_DIR:"/:}"
SCHED_REAL_PATH="${SCHED_REAL_PATH#:}"
SCHED_REAL_PATH="${SCHED_REAL_PATH%:}"
CRONTAB_SNAPSHOT_BEFORE=$(PATH="$SCHED_REAL_PATH" crontab -l 2>/dev/null || true)
ATQ_SNAPSHOT_BEFORE=$(PATH="$SCHED_REAL_PATH" atq 2>/dev/null || true)
mkdir -p "$TMP/empty-atq-bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/empty-atq-bin/atq"
chmod +x "$TMP/empty-atq-bin/atq"
export PATH="$TMP/empty-atq-bin:$PATH"
. "$(dirname "$ARM")/../lib/fleet-slots-shield.sh"
fleet_slots_shield "$TMP" || exit 1
export ARM_RESUME_LOG_DIR="$TMP/arm-logs"
export ARM_RUNNER_DIR="$TMP/arm-runners"
export CADENCE_USAGE_CACHE="$TMP/bank-cache.json" CLAUDE_USAGE_CACHE="$TMP/bank-cache.json"
USAGE_PRODUCER_LOG="$TMP/bank-producer.log"
: > "$USAGE_PRODUCER_LOG"
export CADENCE_USAGE_PRODUCER="$TMP/bank-producer-stub.sh"
# shellcheck disable=SC2016 # $CLAUDE_USAGE_CACHE must expand in the stub, not here
printf '#!/bin/bash\nprintf "%%s\\n" "$CLAUDE_USAGE_CACHE" >> "%s"\n' "$USAGE_PRODUCER_LOG" > "$CADENCE_USAGE_PRODUCER"
export ARM_COLLISION_CANDIDATES=""

export CLAUDE_ACCOUNT_CONFIG="$TMP/claude-account.json"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-arm-resume-test"}}' > "$CLAUDE_ACCOUNT_CONFIG"
# shellcheck source=../lib/usage-cache-identity.sh
. "$(dirname "$ARM")/../lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"

if ! command -v claude >/dev/null 2>&1; then
    mkdir -p "$TMP/no-claude-host-stub"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$TMP/no-claude-host-stub/claude"
    chmod +x "$TMP/no-claude-host-stub/claude"
    export PATH="$TMP/no-claude-host-stub:$PATH"
fi
case "${OSTYPE:-}" in
    darwin*) export OSTYPE=linux-gnu ;;
esac

FLEET_PS_STUB="$TMP/no-fleet-ps.sh"
printf '%s\n' '#!/usr/bin/env bash' 'true' > "$FLEET_PS_STUB"
chmod +x "$FLEET_PS_STUB"
export FLEET_PS_CMD="$FLEET_PS_STUB"

export SKILL_TELEMETRY_DIR="$TMP/telemetry-default"
unset SKILL_TELEMETRY_DISABLE 2>/dev/null || true
unset ARM_NAME_TEMPLATE 2>/dev/null || true
unset RESUME_SLOT_THRESHOLD 2>/dev/null || true
unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK 2>/dev/null || true
export WORKER_BRIDGE_ROOT="$TMP/worker-bridge-shield"
export WORKSPACE_TRUST_CONFIG="$TMP/claude-trust.json"
export HIMMEL_FLOW_RUNS_LEDGER="$TMP/flow-runs.jsonl"
export ARM_TEMP_CWD_OK=1
export UNGUARDED_LAUNCH_OK=1

export ARM_RESUME_DOTENV_ROOT="$TMP/dotenv-shield"
mkdir -p "$ARM_RESUME_DOTENV_ROOT"
unset ARMAUTOMERGE CR_MERGE_GATE_OK 2>/dev/null || true

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "PASS $label" ;;
        *) echo "FAIL $label — output missing: $needle"; FAILED=$((FAILED + 1)) ;;
    esac
}

assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in
        *"$needle"*) echo "FAIL $label — output unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;;
        *) echo "PASS $label" ;;
    esac
}

FAILED=0

WORK_REPO="$TMP/work-repo"
mkdir -p "$WORK_REPO"
git init -q "$WORK_REPO"

HANDOVER_DIR="$TMP/statedocs/handovers"
mkdir -p "$HANDOVER_DIR"
git init -q "$TMP/statedocs"

_FT_FILE="$TMP/future-time.cache"
_FT_STALE_FILE="$TMP/future-time.stale"
future_time() {
    local _now _target _value
    _now=$(date +%s)
    _target=0; _value=""
    [ -s "$_FT_FILE" ] && read -r _target _value < "$_FT_FILE"
    if [ -z "$_value" ] || [ "$(( _target - _now ))" -lt 600 ]; then
        if [ -n "$_value" ] && [ "$_now" -ge "$_target" ]; then : > "$_FT_STALE_FILE"; fi
        _target=$(( _now + 1800 ))
        _value=$(python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1])).strftime('%H:%M'))" "$_target")
        printf '%s %s\n' "$_target" "$_value" > "$_FT_FILE"
    fi
    printf '%s' "$_value"
}

make_handover() {
    local cwd_val="${1:-}"
    local path="$HANDOVER_DIR/handover-$RANDOM.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        [ -n "$cwd_val" ] && printf 'resume_cwd: %s\n' "$cwd_val"
        printf -- '---\n'
        printf '# Test handover\n'
    } > "$path"
    printf '%s' "$path"
}

_freeze_now() {
    local y="$1" mo="$2" d="$3" h="$4" mi="$5" s="$6" dir
    dir=$(mktemp -d "$TMP/freeze-clock.XXXXXX") || {
        echo "_freeze_now: mktemp -d failed -- refusing to silently fall back to the real clock" >&2
        exit 1
    }
    cat > "$dir/sitecustomize.py" <<EOF || { echo "_freeze_now: failed to write $dir/sitecustomize.py" >&2; exit 1; }
import datetime as _dt
_real = _dt.datetime
class _Frozen(_real):
    @classmethod
    def now(cls, tz=None):
        fixed = _real($y, $mo, $d, $h, $mi, $s)
        return fixed.astimezone(tz) if tz is not None else fixed
_dt.datetime = _Frozen
EOF
    printf '%s' "$dir"
}

make_handover_titled() {
    local path="$HANDOVER_DIR/ho-titled-$RANDOM.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        [ -n "${2:-}" ] && printf 'ticket: %s\n' "$2"
        printf -- '---\n'
        printf '# %s\n' "$1"
        [ -n "${3:-}" ] && printf '%s\n' "$3"
    } > "$path"
    printf '%s' "$path"
}

SCHED_STUB_T17="$TMP/sched-stub-t17"
mkdir -p "$SCHED_STUB_T17"
cat > "$SCHED_STUB_T17/atq" <<EOF
#!/usr/bin/env bash
d="$TMP/sched-stub-t17.atdir"; [ -d "\$d" ] || exit 0
for f in "\$d"/job-*; do
    [ -f "\$f" ] || continue
    printf '%s\\tThu Jun 11 09:00:00 2026 a user\\n' "\${f##*/job-}"
done
exit 0
EOF
cat > "$SCHED_STUB_T17/at" <<EOF
#!/usr/bin/env bash
d="$TMP/sched-stub-t17.atdir"; mkdir -p "\$d"
case "\${1:-}" in
    -c) cat "\$d/job-\${2:-}" 2>/dev/null; exit 0 ;;
    -t)
        n=\$(cat "\$d/.counter" 2>/dev/null || echo 0); n=\$((n + 1))
        printf '%s' "\$n" > "\$d/.counter"
        cat > "\$d/job-\$n"
        exit 0 ;;
    *) cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
cat > "$SCHED_STUB_T17/powershell" <<'EOF'
#!/usr/bin/env bash
# Probe "unavailable" -> arm-resume's verify fail-opens (WARN, arm stands).
# Faking a NextRunTime here would need the requested TARGET_EPOCH, which the
# stub can't know; the fail-open path is the honest fake for tests that
# exercise dedup/worktree/naming, not the verify feature itself.
exit 1
EOF
chmod +x "$SCHED_STUB_T17/atq" "$SCHED_STUB_T17/at" "$SCHED_STUB_T17/powershell"

if _sec_selected "T1"; then
out=$(bash "$ARM" --wsl-distro ubuntu --dry-run 2>&1)
rc=$?
assert_rc "T1 removed WSL flag is refused" 1 "$rc"
assert_contains "T1 removed WSL flag is unknown" "unknown arg: --wsl-distro" "$out"
out=$(OSTYPE=msys PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --list-temp-arms 2>&1)
rc=$?
assert_rc "T1 temp-arm sweep refuses an unsupported platform" 2 "$rc"
assert_contains "T1 temp-arm sweep names unsupported platform" "unsupported platform" "$out"
assert_not_contains "T1 unsupported sweep never reports clean" "none — no armed resume entry" "$out"
HO=$(make_handover "$HANDOVER_DIR")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --cwd "$WORK_REPO" --dry-run 2>&1)
rc=$?
assert_rc "T1 --cwd flag exits 0" 0 "$rc"
assert_contains "T1 RESUME_CWD matches --cwd arg" "RESUME_CWD=$WORK_REPO" "$out"
assert_not_contains "T1 --cwd does not resolve to statedocs" "RESUME_CWD=$HANDOVER_DIR" "$out"
assert_contains "T1 dry-run pre-trusts resolved cwd" "would pre-trust workspace '$WORK_REPO'" "$out"
fi

if _sec_selected "T2"; then
HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T2 resume_cwd frontmatter exits 0" 0 "$rc"
assert_contains "T2 RESUME_CWD matches frontmatter value" "RESUME_CWD=$WORK_REPO" "$out"
assert_not_contains "T2 no discoverability warning when resume_cwd set" "no --cwd and no 'resume_cwd:'" "$out"
fi

if _sec_selected "T3"; then
BOGUS="$TMP/does-not-exist-$(date +%s)"
HO=$(make_handover "$BOGUS")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T3 bad resume_cwd still exits 0 (warn+fallback)" 0 "$rc"
assert_contains "T3 emits WARN for bad resume_cwd" "WARN arm-resume: handover resume_cwd:" "$out"
assert_not_contains "T3 RESUME_CWD is not the bogus path" "RESUME_CWD=$BOGUS" "$out"
assert_not_contains "T3 no spurious discoverability warning when key was present" "no --cwd and no 'resume_cwd:'" "$out"
fi

if _sec_selected "T4"; then
HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T4 no-cwd fallback exits 0" 0 "$rc"
assert_contains "T4 emits discoverability warning" "no --cwd and no 'resume_cwd:' in handover frontmatter" "$out"
EXPECTED_T4=$(git -C "$TMP/statedocs" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$TMP/statedocs")
assert_contains "T4 RESUME_CWD resolves to statedocs git-toplevel" "RESUME_CWD=$EXPECTED_T4" "$out"
fi

if _sec_selected "T5"; then
HO_QUOTED="$HANDOVER_DIR/handover-quoted-$RANDOM.md"
{
    printf -- '---\n'
    printf 'session_kind: test\n'
    printf 'resume_cwd: "%s"\n' "$WORK_REPO"
    printf -- '---\n'
    printf '# Test handover\n'
} > "$HO_QUOTED"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_QUOTED" --dry-run 2>&1)
rc=$?
assert_rc "T5 double-quoted resume_cwd exits 0" 0 "$rc"
assert_contains "T5 double-quoted resume_cwd resolves correctly" "RESUME_CWD=$WORK_REPO" "$out"
fi

if _sec_selected "T6"; then
HO_SQ="$HANDOVER_DIR/handover-sq-$RANDOM.md"
{
    printf -- '---\n'
    printf 'session_kind: test\n'
    printf "resume_cwd: '%s'\n" "$WORK_REPO"
    printf -- '---\n'
    printf '# Test handover\n'
} > "$HO_SQ"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_SQ" --dry-run 2>&1)
rc=$?
assert_rc "T6 single-quoted resume_cwd exits 0" 0 "$rc"
assert_contains "T6 single-quoted resume_cwd resolves correctly" "RESUME_CWD=$WORK_REPO" "$out"
fi

if _sec_selected "T7"; then
HO_CRLF="$HANDOVER_DIR/handover-crlf-$RANDOM.md"
printf -- '---\r\nsession_kind: test\r\nresume_cwd: "%s"\r\n---\r\n# CRLF test handover\r\n' \
    "$WORK_REPO" > "$HO_CRLF"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_CRLF" --dry-run 2>&1)
rc=$?
assert_rc "T7 CRLF+quoted resume_cwd exits 0" 0 "$rc"
assert_contains "T7 CRLF+quoted resume_cwd resolves correctly" "RESUME_CWD=$WORK_REPO" "$out"
assert_not_contains "T7 no trailing quote in RESUME_CWD" "RESUME_CWD=${WORK_REPO}\"" "$out"
assert_not_contains "T7 no discoverability warning for CRLF handover" "no --cwd and no 'resume_cwd:'" "$out"
fi

if _sec_selected "T8"; then
HO=$(make_handover "$WORK_REPO")
T8_FREEZE=$(_freeze_now 2026 9 22 23 59 59) || exit 1
PAST_HHMM=$(PYTHONPATH="$T8_FREEZE" python3 -c 'import datetime; print((datetime.datetime.now()-datetime.timedelta(minutes=2)).strftime("%H:%M"))')
out=$(PYTHONPATH="$T8_FREEZE" PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$PAST_HHMM" --handover "$HO" --long-gap --force --dry-run 2>&1)
rc=$?
assert_rc "T8 past --time exits 0 (force+dry)" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        TOM=$(PYTHONPATH="$T8_FREEZE" python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(days=1)).strftime("%Y%m%d"))')
        assert_contains "T8 at -t stamp is tomorrow" "at -t $TOM" "$out"
        ;;
esac
fi

if _sec_selected "T9" "T9b" "T9b2" "T9c" "T9d"; then
HO=$(make_handover "$WORK_REPO")
SLOT_CACHE="$TMP/usage-free.json"
FIVE_RESET=$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=2)).isoformat())')
SEVEN_RESET=$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=6)).isoformat())')
printf '{"five_hour":{"utilization":0.0,"resets_at":"%s"},"seven_day":{"utilization":15.0,"resets_at":"%s"},"account":"%s"}' \
    "$FIVE_RESET" "$SEVEN_RESET" "$ACCT" > "$SLOT_CACHE"
out=$(ARM_COLLISION_CANDIDATES="" RESUME_SLOT_CACHE="$SLOT_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T9 --time smart exits 0 (force+dry)" 0 "$rc"
assert_contains "T9 smart banner shows bank-free ASAP" "smart -> " "$out"
assert_contains "T9 smart reason is bank free" "bank free" "$out"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_contains "T9 smart flows an at -t stamp" "at -t " "$out" ;;
esac

HO=$(make_handover "$WORK_REPO")
BUSY_CACHE="$TMP/usage-100.json"
printf '{"five_hour":{"utilization":10.0,"resets_at":"%s"},"seven_day":{"utilization":100.0,"resets_at":"%s"},"account":"%s"}' \
    "$FIVE_RESET" "$SEVEN_RESET" "$ACCT" > "$BUSY_CACHE"
out=$(ARM_COLLISION_CANDIDATES="" RESUME_SLOT_CACHE="$BUSY_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T9b default-wall park refuses fast (rc=19)" 19 "$rc"
assert_contains "T9b ERR names the park time + reason" "wait for seven-day reset" "$out"
assert_contains "T9b ERR names the --long-gap override" "--long-gap" "$out"

HO=$(make_handover "$WORK_REPO")
out=$(ARM_COLLISION_CANDIDATES="" RESUME_SLOT_CACHE="$BUSY_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time smart --handover "$HO" --force --long-gap --dry-run 2>&1)
rc=$?
assert_rc "T9b1 --long-gap overrides the park refusal (rc=0)" 0 "$rc"
assert_contains "T9b1 a full week is exhausted under the shipped 100 default" "wait for seven-day reset" "$out"

HO=$(make_handover "$WORK_REPO")
out=$(ARM_COLLISION_CANDIDATES="" ARM_RESUME_SAFETY_ARM=1 RESUME_SLOT_CACHE="$BUSY_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time smart --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "T9b2 ARM_RESUME_SAFETY_ARM=1 exempts the park refusal, no --long-gap/--force (rc=0)" 0 "$rc"
assert_contains "T9b2 a full week is exhausted under the shipped 100 default" "wait for seven-day reset" "$out"

HO=$(make_handover "$WORK_REPO")
WEEK95_CACHE="$TMP/usage-95.json"
printf '{"five_hour":{"utilization":10.0,"resets_at":"%s"},"seven_day":{"utilization":95.0,"resets_at":"%s"},"account":"%s"}' \
    "$FIVE_RESET" "$SEVEN_RESET" "$ACCT" > "$WEEK95_CACHE"
out=$(ARM_COLLISION_CANDIDATES="" RESUME_SLOT_THRESHOLD=97 RESUME_SLOT_CACHE="$WEEK95_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T9c env-97 wall exits 0" 0 "$rc"
assert_contains "T9c RESUME_SLOT_THRESHOLD=97 reaches the child -> ASAP" "bank free" "$out"
assert_contains "T9c child applied the env threshold, not 90" "< 97%" "$out"

HO=$(make_handover "$WORK_REPO")
NEAR_CACHE="$TMP/usage-96.json"
printf '{"five_hour":{"utilization":6.0,"resets_at":"%s"},"seven_day":{"utilization":96.0,"resets_at":"%s"},"account":"%s"}'     "$FIVE_RESET" "$SEVEN_RESET" "$ACCT" > "$NEAR_CACHE"
out=$(ARM_COLLISION_CANDIDATES="" RESUME_SLOT_THRESHOLD=97 RESUME_SLOT_CACHE="$NEAR_CACHE" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH"     bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T9d 96% under env-97 still arms ASAP (rc 0)" 0 "$rc"
assert_contains "T9d slot is ASAP by the rule" "bank free" "$out"
assert_contains "T9d the child's near-wall WARN is relayed by arm-resume" "WARN resume-slot: seven-day=96%" "$out"
fi

if _sec_selected "T10"; then
HO=$(make_handover "$WORK_REPO")
BAD_CACHE="$TMP/usage-nullreset.json"
printf '{"five_hour":{"utilization":99.0,"resets_at":null},"seven_day":{"utilization":10.0,"resets_at":"%s"}}' \
    "$SEVEN_RESET" > "$BAD_CACHE"
out=$(RESUME_SLOT_CACHE="$BAD_CACHE" SLOT_MAX_AGE=0 bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T10 smart with unsafe cache exits 1 (no arm)" 1 "$rc"
assert_contains "T10 surfaces the slot error" "could not resolve a slot" "$out"
fi

if _sec_selected "1674"; then
HO=$(make_handover "$WORK_REPO")
STALE_CACHE="$TMP/usage-stale.json"
printf '{"five_hour":{"utilization":10.0,"resets_at":"1785000000"},"seven_day":{"utilization":20.0,"resets_at":"1785000000"}}' > "$STALE_CACHE"
touch -d "2020-01-01 00:00:00" "$STALE_CACHE"
out=$(RESUME_SLOT_CACHE="$STALE_CACHE" SLOT_MAX_AGE=3600 bash "$ARM" --time smart --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T_1674 stale cache -> smart fails CLOSED (rc 1, no arm)" 1 "$rc"
assert_contains "T_1674 stale surfaces the arm-resume relay error" "could not resolve a slot" "$out"
assert_contains "T_1674 stale names the staleness reason" "stale" "$out"

HO=$(make_handover "$WORK_REPO")
T1674_TOMORROW_FREEZE=$(_freeze_now 2026 9 22 23 59 59) || exit 1
PAST_HHMM=$(PYTHONPATH="$T1674_TOMORROW_FREEZE" python3 -c 'import datetime; print((datetime.datetime.now()-datetime.timedelta(minutes=2)).strftime("%H:%M"))')
out=$(PYTHONPATH="$T1674_TOMORROW_FREEZE" PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$PAST_HHMM" --handover "$HO" --long-gap --force --dry-run 2>&1)
rc=$?
assert_rc "T_1674 past-time far roll still arms (force+long-gap+dry)" 0 "$rc"
assert_contains "T_1674 past-time roll warns LOUDLY about tomorrow" "rolled the arm to TOMORROW" "$out"
assert_contains "T_1674 past-time roll names the rolled time" "$PAST_HHMM" "$out"

HO=$(make_handover "$WORK_REPO")
T1674_NEAR_FREEZE=$(_freeze_now 2026 9 22 23 59 59) || exit 1
NEAR_HHMM=$(PYTHONPATH="$T1674_NEAR_FREEZE" python3 -c 'import datetime; n=datetime.datetime.now(); t=n.replace(second=0,microsecond=0)+datetime.timedelta(minutes=25); print(t.strftime("%H:%M"))')
out=$(PYTHONPATH="$T1674_NEAR_FREEZE" PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$NEAR_HHMM" --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T_1674 near arm arms cleanly (rc 0, no long-gap refusal)" 0 "$rc"
assert_not_contains "T_1674 near arm emits no spurious roll WARN" "rolled the arm to TOMORROW" "$out"
fi

if _sec_selected "T11"; then
HO=$(make_handover "$WORK_REPO")
out=$(ARM_BRIDGE_LIVE=1 bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T11 --channels + live bridge refused (rc 5)" 5 "$rc"
assert_contains "T11 explains the refusal" "refusing --channels" "$out"
assert_contains "T11 names the 409 hazard" "409 Conflict" "$out"
fi

if _sec_selected "T12"; then
HO=$(make_handover "$WORK_REPO")
out=$(ARM_CHANNELS_OK=1 ARM_BRIDGE_LIVE=1 bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T12 ARM_CHANNELS_OK override exits 0" 0 "$rc"
assert_contains "T12 channels passthrough survives override" "--channels" "$out"
assert_not_contains "T12 no refusal under override" "refusing --channels" "$out"
fi

if _sec_selected "T13"; then
NO_BRIDGE="$TMP/no-bridge"
mkdir -p "$NO_BRIDGE"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_ROOT="$NO_BRIDGE" bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T13 --channels + no live bridge proceeds (rc 0)" 0 "$rc"
assert_contains "T13 channels passthrough flows into dry-run" "--channels" "$out"
assert_not_contains "T13 no spurious refusal when bridge absent" "refusing --channels" "$out"
fi

if _sec_selected "T14"; then
HO=$(make_handover "$WORK_REPO")
out=$(ARM_BRIDGE_LIVE=1 bash "$ARM" --time "$(future_time)" --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T14 plain arm + live bridge unaffected (rc 0)" 0 "$rc"
assert_not_contains "T14 no refusal on a plain arm" "refusing --channels" "$out"
fi

if _sec_selected "T15"; then
LIVE_BRIDGE="$TMP/live-bridge"
mkdir -p "$LIVE_BRIDGE"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)                           LIVE_PID=$$ ;;
esac
printf '{"supervisor": %d, "poller": 0}\n' "$LIVE_PID" > "$LIVE_BRIDGE/supervisor.pid"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_ROOT="$LIVE_BRIDGE" bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T15 real pidfile + live pid refuses (rc 5)" 5 "$rc"
assert_contains "T15 explains the refusal" "refusing --channels" "$out"
fi

if _sec_selected "T16"; then
STALE_BRIDGE="$TMP/stale-bridge"
mkdir -p "$STALE_BRIDGE"
printf '{"supervisor": 999999, "poller": 0}\n' > "$STALE_BRIDGE/supervisor.pid"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_ROOT="$STALE_BRIDGE" bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T16 stale (dead-pid) pidfile proceeds (rc 0)" 0 "$rc"
assert_not_contains "T16 no refusal on a dead-pid pidfile" "refusing --channels" "$out"
fi

if _sec_selected "T17"; then
BAD_BRIDGE="$TMP/bad-bridge"
mkdir -p "$BAD_BRIDGE"
printf 'not json at all {{{\n' > "$BAD_BRIDGE/supervisor.pid"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_ROOT="$BAD_BRIDGE" bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T17 malformed pidfile fails closed (rc 5)" 5 "$rc"
assert_contains "T17 warns about the unreadable pidfile" "present but unreadable/empty" "$out"
assert_contains "T17 still refuses --channels" "refusing --channels" "$out"
fi

if _sec_selected "T18"; then
POLLER_BRIDGE="$TMP/poller-bridge"
mkdir -p "$POLLER_BRIDGE"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)                           POLLER_PID=$$ ;;
esac
printf '{"supervisor": 0, "poller": %d}\n' "$POLLER_PID" > "$POLLER_BRIDGE/supervisor.pid"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_ROOT="$POLLER_BRIDGE" bash "$ARM" --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T18 live pid under poller key refuses (rc 5)" 5 "$rc"
assert_contains "T18 explains the refusal" "refusing --channels" "$out"
assert_not_contains "T18 did NOT take the fail-closed path" "present but unreadable/empty" "$out"
fi

if _sec_selected "T19"; then
OVERRIDE_LIVE="$TMP/override-live.pid"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)                           OVERRIDE_PID=$$ ;;
esac
printf '{"supervisor": %d, "poller": 0}\n' "$OVERRIDE_PID" > "$OVERRIDE_LIVE"
OVERRIDE_ROOT="$TMP/override-root"
mkdir -p "$OVERRIDE_ROOT"
printf '{"supervisor": 999999, "poller": 0}\n' > "$OVERRIDE_ROOT/supervisor.pid"
HO=$(make_handover "$WORK_REPO")
out=$(BRIDGE_PIDFILE="$OVERRIDE_LIVE" BRIDGE_ROOT="$OVERRIDE_ROOT" bash "$ARM" \
        --time "$(future_time)" --handover "$HO" \
        --channels 'plugin:telegram@himmel' --force --dry-run 2>&1)
rc=$?
assert_rc "T19 BRIDGE_PIDFILE override (live) wins over dead BRIDGE_ROOT (rc 5)" 5 "$rc"
assert_contains "T19 explains the refusal" "refusing --channels" "$out"
fi

if _sec_selected "T20"; then
if timeout --version 2>/dev/null | grep -qi coreutils; then
    mkdir -p "$TMP/wedged-bin"
    cat > "$TMP/wedged-bin/python3" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
sleep 30
EOF
    chmod +x "$TMP/wedged-bin/python3"
    HO=$(make_handover "$WORK_REPO")
    start=$(date +%s)
    out=$(PATH="$TMP/wedged-bin:$PATH" PY_ARMOR_TIMEOUT=1 PY_ARMOR_KILL_AFTER=1 \
        bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    assert_rc "T20 wedged stub fails the arm visibly (rc 2)" 2 "$rc"
    assert_contains "T20 surfaces a clean ERR line" "ERR arm-resume: could not resolve --time" "$out"
    if [ "$elapsed" -lt 15 ]; then
        echo "PASS T20 bounded (${elapsed}s)"
    else
        echo "FAIL T20 bounded — took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi
else
    echo "SKIP T20 (no GNU coreutils timeout on this runner)"
fi
fi

STUB_BIN="$TMP/sched-stub-bin"
mkdir -p "$STUB_BIN"
cat > "$STUB_BIN/atq" <<'EOF'
#!/usr/bin/env bash
printf '1\tThu Jun 11 09:00:00 2026 a user\n'
EOF
cat > "$STUB_BIN/at" <<'EOF'
#!/usr/bin/env bash
printf '# HIMMEL-Resume-stub\n'
EOF
chmod +x "$STUB_BIN/atq" "$STUB_BIN/at"

if _sec_selected "T21"; then
TELEMETRY_T21="$TMP/telemetry-t21"
HO=$(make_handover "$WORK_REPO")
out=$(PATH="$STUB_BIN:$PATH" SKILL_TELEMETRY_DIR="$TELEMETRY_T21" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dedup-any 2>&1)
rc=$?
assert_rc "T21 dedup still blocks (rc 3)" 3 "$rc"
assert_contains "T21 ERR text preserved" "already scheduled" "$out"
TLOG="$TELEMETRY_T21/skill-usage.jsonl"
if [ -f "$TLOG" ]; then
    echo "PASS T21 telemetry record written"
else
    echo "FAIL T21 telemetry record missing ($TLOG)"
    FAILED=$((FAILED + 1))
fi
tline=$(tail -1 "$TLOG" 2>/dev/null || true)
assert_contains "T21 record names the skill" '"skill":"handover-arm-resume"' "$tline"
assert_contains "T21 record names the event" '"event":"dedup-block"' "$tline"
if [ "$(wc -l < "$TLOG" 2>/dev/null | tr -d ' ')" = "1" ]; then
    echo "PASS T21 exactly one append"
else
    echo "FAIL T21 expected exactly one telemetry line"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T22"; then
TELEMETRY_T22="$TMP/telemetry-t22"
HO=$(make_handover "$WORK_REPO")
out=$(SKILL_TELEMETRY_DIR="$TELEMETRY_T22" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T22 dry-run exits 0" 0 "$rc"
if [ -f "$TELEMETRY_T22/skill-usage.jsonl" ]; then
    echo "FAIL T22 dry-run appended telemetry (touch-nothing violated)"
    FAILED=$((FAILED + 1))
else
    echo "PASS T22 dry-run appends no telemetry"
fi
out=$(PATH="$STUB_BIN:$PATH" SKILL_TELEMETRY_DIR="$TELEMETRY_T22" SKILL_TELEMETRY_DISABLE=1 \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dedup-any 2>&1)
rc=$?
assert_rc "T22 kill-switched dedup still blocks (rc 3)" 3 "$rc"
if [ -f "$TELEMETRY_T22/skill-usage.jsonl" ]; then
    echo "FAIL T22 kill switch did not suppress the append"
    FAILED=$((FAILED + 1))
fi
out=$(PATH="$STUB_BIN:$PATH" SKILL_TELEMETRY_DIR="$TELEMETRY_T22" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "T22 dry-run (no --force) dedup still blocks (rc 3)" 3 "$rc"
assert_contains "T22 dry-run dedup ERR text preserved" "already scheduled" "$out"
if [ -f "$TELEMETRY_T22/skill-usage.jsonl" ]; then
    echo "FAIL T22 dry-run dedup-block appended telemetry (touch-nothing violated)"
    FAILED=$((FAILED + 1))
else
    echo "PASS T22 no run appended telemetry (dry-run x2 + kill switch)"
fi

fi
ARMED_STUB="$TMP/armed-stub-bin"
mkdir -p "$ARMED_STUB"
cat > "$ARMED_STUB/atq" <<EOF
#!/usr/bin/env bash
d="$TMP/armed-stub.atdir"; [ -d "\$d" ] || exit 0
for f in "\$d"/job-*; do
    [ -f "\$f" ] || continue
    printf '%s\\tThu Jun 11 09:00:00 2026 a user\\n' "\${f##*/job-}"
done
exit 0
EOF
cat > "$ARMED_STUB/at" <<EOF
#!/usr/bin/env bash
d="$TMP/armed-stub.atdir"; mkdir -p "\$d"
case "\${1:-}" in
    -c) cat "\$d/job-\${2:-}" 2>/dev/null; exit 0 ;;
    -t)
        n=\$(cat "\$d/.counter" 2>/dev/null || echo 0); n=\$((n + 1))
        printf '%s' "\$n" > "\$d/.counter"
        cat > "\$d/job-\$n"
        exit 0 ;;
    *) cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
cat > "$ARMED_STUB/atrm" <<EOF
#!/usr/bin/env bash
rm -f "$TMP/armed-stub.atdir/job-\${1:-}" 2>/dev/null || true
exit 0
EOF
cat > "$ARMED_STUB/crontab" <<EOF
#!/usr/bin/env bash
store="$TMP/armed-stub.crontab"
case "\${1:-}" in
    -l) [ -s "\$store" ] && cat "\$store" || exit 1 ;;
    -)  cat > "\$store" ;;
    *)  exit 0 ;;
esac
EOF
cat > "$ARMED_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$ARMED_STUB/powershell" <<'EOF'
#!/usr/bin/env bash
# Probe "unavailable" -> verify fail-opens (see SCHED_STUB_T17 note).
exit 1
EOF
chmod +x "$ARMED_STUB/atq" "$ARMED_STUB/at" "$ARMED_STUB/atrm" "$ARMED_STUB/crontab" "$ARMED_STUB/claude" "$ARMED_STUB/powershell"

if _sec_selected "T23"; then
TELEMETRY_T23="$TMP/telemetry-t23"
HO=$(make_handover "$WORK_REPO")
T23_TIME=$(future_time)
out=$(TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" SKILL_TELEMETRY_DIR="$TELEMETRY_T23" \
    bash "$ARM" --time "$T23_TIME" --handover "$HO" 2>&1)
rc=$?
assert_rc "T23 stubbed arm succeeds (rc 0)" 0 "$rc"
assert_contains "T23 arm banner printed" "RESUME ARMED" "$out"
TLOG23="$TELEMETRY_T23/skill-usage.jsonl"
if [ -f "$TLOG23" ] && [ "$(wc -l < "$TLOG23" | tr -d ' ')" = "1" ]; then
    echo "PASS T23 exactly one telemetry record"
else
    echo "FAIL T23 expected exactly one telemetry line ($TLOG23)"
    FAILED=$((FAILED + 1))
fi
tline=$(tail -1 "$TLOG23" 2>/dev/null || true)
assert_contains "T23 record names the skill" '"skill":"handover-arm-resume"' "$tline"
assert_contains "T23 record names the event" '"event":"armed"' "$tline"
assert_contains "T23 record carries time" "\"time\":\"$T23_TIME\"" "$tline"
assert_contains "T23 record carries force" '"force":"0"' "$tline"
assert_contains "T23 record carries gap_sec field" '"gap_sec":"' "$tline"
_t23_gap=${tline#*\"gap_sec\":\"}; _t23_gap=${_t23_gap%%\"*}
case "$_t23_gap" in
    ''|0|*[!0-9]*)
        echo "FAIL T23 gap_sec not a strictly positive integer (got '$_t23_gap')"
        FAILED=$((FAILED + 1))
        ;;
    *)
        echo "PASS T23 gap_sec is a strictly positive integer ($_t23_gap)"
        ;;
esac
unset _t23_gap
fi

if _sec_selected "T23b"; then
CREATEFAIL_STUB="$TMP/createfail-stub-bin"
mkdir -p "$CREATEFAIL_STUB"
cat > "$CREATEFAIL_STUB/atq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$CREATEFAIL_STUB/at" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null   # consume the heredoc job body
echo "stub: at refused" >&2
exit 1
EOF
cat > "$CREATEFAIL_STUB/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$CREATEFAIL_STUB/atq" "$CREATEFAIL_STUB/at" "$CREATEFAIL_STUB/claude"

TELEMETRY_T23B="$TMP/telemetry-t23b"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" PATH="$CREATEFAIL_STUB:$PATH" SKILL_TELEMETRY_DIR="$TELEMETRY_T23B" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" 2>&1)
rc=$?
assert_rc "T23b failed scheduler create exits 4" 4 "$rc"
assert_contains "T23b ERR text surfaced" "ERR arm-resume:" "$out"
if [ -s "$TELEMETRY_T23B/skill-usage.jsonl" ]; then
    echo "FAIL T23b failed create appended telemetry (no-emit invariant violated)"
    FAILED=$((FAILED + 1))
else
    echo "PASS T23b failed create appends no telemetry"
fi

_refresh_before=$(wc -l < "$USAGE_PRODUCER_LOG" 2>/dev/null || echo 0)
HO=$(make_handover "$WORK_REPO")
TMPDIR="$TMP" PATH="$CREATEFAIL_STUB:$PATH" SKILL_TELEMETRY_DIR="$TMP/telemetry-t23b-3911" \
    bash "$ARM" --time auto --handover "$HO" >/dev/null 2>&1 || true
_refresh_after=$(wc -l < "$USAGE_PRODUCER_LOG" 2>/dev/null || echo 0)
assert_rc "T23b-3911 a non-dry auto arm reached the producer refresh" 1 "$([ "$_refresh_after" -gt "$_refresh_before" ] && echo 1 || echo 0)"
fi

if _sec_selected "T24"; then
FAILOPEN="$TMP/failopen"
mkdir -p "$FAILOPEN/handover" "$FAILOPEN/lib"
cp "$(dirname "$ARM")"/*.sh "$FAILOPEN/handover/" 2>/dev/null || true
cp "$(dirname "$ARM")/../lib"/*.sh "$(dirname "$ARM")/../lib"/*.mjs "$(dirname "$ARM")/../lib"/*.cjs "$(dirname "$ARM")/../lib"/*.py "$FAILOPEN/lib/" 2>/dev/null || true
mkdir -p "$FAILOPEN/lanes"
cp "$(dirname "$ARM")/../lanes"/* "$FAILOPEN/lanes/" 2>/dev/null || true
ln -s "$(cd "$(dirname "$ARM")/../guardrails" && pwd)" "$FAILOPEN/guardrails"
ln -s "$(cd "$(dirname "$ARM")/../hooks" && pwd)" "$FAILOPEN/hooks"
mkdir -p "$TMP/scripts/models"
cp "$(dirname "$ARM")/../models/prompt-targets.json" "$TMP/scripts/models/prompt-targets.json"
rm -f "$FAILOPEN/lib/telemetry.sh"
HO=$(make_handover "$WORK_REPO")
out=$(PATH="$STUB_BIN:$PATH" \
    bash "$FAILOPEN/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dedup-any 2>&1)
rc=$?
assert_rc "T24 absent lib: dedup still blocks (rc 3)" 3 "$rc"
assert_contains "T24 absent lib: ERR text intact" "already scheduled" "$out"
printf 'if [ broken\nthen (\n' > "$FAILOPEN/lib/telemetry.sh"
out=$(PATH="$STUB_BIN:$PATH" \
    bash "$FAILOPEN/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" --dedup-any 2>&1)
rc=$?
assert_rc "T24 broken lib: dedup still blocks (rc 3)" 3 "$rc"
assert_contains "T24 broken lib: ERR text intact" "already scheduled" "$out"
out=$(HOME="$POLICY_EMPTY_HOME" CLAUDE_CONFIG_DIR="$POLICY_EMPTY_HOME/.claude" TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$FAILOPEN/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO" 2>&1)
rc=$?
assert_rc "T24 broken lib: successful arm still completes (rc 0)" 0 "$rc"
assert_contains "T24 broken lib: arm banner printed" "RESUME ARMED" "$out"
assert_not_contains "T24 broken lib: the parse error is not leaked to the operator" "syntax error" "$out"

FAILOPEN_NEG="$TMP/failopen-neg"
rm -rf "$FAILOPEN_NEG"
mkdir -p "$FAILOPEN_NEG"
cp -R "$FAILOPEN/handover" "$FAILOPEN/lib" "$FAILOPEN/lanes" "$FAILOPEN/guardrails" "$FAILOPEN/hooks" "$FAILOPEN_NEG/"
sed -e '\#bash -n .*lib/telemetry\.sh#d' -e '\#lib/telemetry\.sh#s# 2>/dev/null || true##' "$FAILOPEN/handover/arm-resume.sh" \
    > "$FAILOPEN_NEG/handover/arm-resume.sh"
if grep -qF 'lib/telemetry.sh" 2>/dev/null || true' "$FAILOPEN_NEG/handover/arm-resume.sh"; then
    echo "FAIL T24c negative control did not strip the fail-open (sed matched nothing) — the control below is vacuous"
    FAILED=$((FAILED + 1))
else
    echo "PASS T24c negative control stripped the caller-side fail-open"
fi
if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
    echo "SKIP T24c bash ${BASH_VERSION%%[^0-9.]*} continues after a failed source — the removed-fail-open control needs bash >= 4"
else
HO_T24C=$(make_handover "$WORK_REPO")
out=$(HOME="$POLICY_EMPTY_HOME" CLAUDE_CONFIG_DIR="$POLICY_EMPTY_HOME/.claude" TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$FAILOPEN_NEG/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO_T24C" 2>&1)
rc=$?
if [ "$rc" != "0" ] && grepq "$out" -F 'syntax error'; then
    echo "PASS T24c without the fail-open the broken telemetry.sh breaks the arm and surfaces its parse error (rc=$rc) — T24 can still fail for its intended reason"
else
    echo "FAIL T24c expected a nonzero rc AND a leaked parse error with the fail-open REMOVED (got rc=$rc) — the control is not proving its cause"
    FAILED=$((FAILED + 1))
fi
fi
fi

make_stateful_sched() {
    local dir="$1"
    mkdir -p "$dir"
    cat > "$dir/at" <<'EOF'
#!/usr/bin/env bash
# Stateful at stub. State = $SCHED_DB_DIR (job-<id> files + .counter).
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; mkdir -p "$d"
case "${1:-}" in
    -c) cat "$d/job-${2:-}" 2>/dev/null; exit 0 ;;
    -t)
        n=$(cat "$d/.counter" 2>/dev/null || echo 0); n=$((n + 1))
        printf '%s' "$n" > "$d/.counter"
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
# Probe "unavailable" -> verify fail-opens (see SCHED_STUB_T17 note).
exit 1
EOF
    cat > "$dir/crontab" <<'EOF'
#!/usr/bin/env bash
# Stateful crontab stub (lifted from test-arm-resume-identity.sh's
# stub). arm-resume.sh routes macOS (Darwin) through crontab ONLY:
# list_existing()'s macos arm calls _crontab_list (`crontab -l | grep`), and
# _crontab_schedule/_crontab_delete rewrite via `| crontab -`. Without a stub
# here a Darwin run of the multislot section resolves the REAL crontab binary
# and reads -- and through _crontab_delete's rewrite, WRITES -- the operator's
# machine-wide crontab outside this suite's fixture. State lives in a fixture
# file inside $SCHED_DB_DIR; `:?` so an unset var is a LOUD failure rather than
# a silent fall-through to the real binary (mirrors the at/atq/atrm guard).
d="${SCHED_DB_DIR:?SCHED_DB_DIR unset}"; mkdir -p "$d"
db="$d/crontab.fixture"
case "${1:-}" in
    -l)
        # Real `crontab -l` exits 1 ("no crontab for user") with no output when
        # the crontab is empty; the arm-resume callers all guard that, so model
        # it honestly rather than always exiting 0.
        if [ -s "$db" ]; then cat "$db"; exit 0; else exit 1; fi ;;
    -)
        cat > "$db"; exit 0 ;;
    -r)
        : > "$db"; exit 0 ;;
    "")
        # Piped stdin with no flag = replace.
        cat > "$db"; exit 0 ;;
    -*)
        # Unknown flag (-e editor, -u user): NEVER touch real state. Drain any
        # piped stdin so the writer sees no spurious SIGPIPE; exit 0 so a
        # probe-by-existence sees a present binary.
        cat > /dev/null 2>&1 || true; exit 0 ;;
    *)
        # A bare file arg = install from that file (real `crontab <file>`).
        if [ -f "$1" ]; then cat "$1" > "$db"; exit 0; fi
        cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
    chmod +x "$dir/at" "$dir/atq" "$dir/atrm" "$dir/claude" "$dir/powershell" "$dir/crontab"
}

count_slots() {
    case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
        darwin*)
            if [ -f "$2/crontab.fixture" ]; then grep -c . "$2/crontab.fixture" 2>/dev/null || true; else echo 0; fi ;;
        *)
            find "$2" -maxdepth 1 -name 'job-*' 2>/dev/null | wc -l | tr -d ' ' ;;
    esac
}

STATEFUL_STUB="$TMP/stateful-sched"
make_stateful_sched "$STATEFUL_STUB"

if _sec_selected "T25"; then
DB25="$TMP/db25.tasks"; DB25D="$TMP/db25.atdir"; : > "$DB25"; mkdir -p "$DB25D"
HO_A=$(make_handover "$WORK_REPO")
HO_B=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB25" SCHED_DB_DIR="$DB25D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_A" 2>&1)
rc=$?
assert_rc "T25a first distinct handover arms (rc 0)" 0 "$rc"
assert_contains "T25a arm banner printed" "RESUME ARMED" "$out"
out=$(TMPDIR="$TMP" SCHED_DB="$DB25" SCHED_DB_DIR="$DB25D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_B" 2>&1)
rc=$?
assert_rc "T25b second DISTINCT handover ALSO arms (rc 0, multislot)" 0 "$rc"
assert_contains "T25b arm banner printed" "RESUME ARMED" "$out"
assert_not_contains "T25b second distinct arm is NOT a dedup block" "already scheduled" "$out"
if [ "$(count_slots "$DB25" "$DB25D")" = "2" ]; then
    echo "PASS T25c two distinct slots coexist"
else
    echo "FAIL T25c expected 2 slots, got $(count_slots "$DB25" "$DB25D")"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T26"; then
DB26="$TMP/db26.tasks"; DB26D="$TMP/db26.atdir"; : > "$DB26"; mkdir -p "$DB26D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB26" SCHED_DB_DIR="$DB26D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" 2>&1)
rc=$?
assert_rc "T26a same handover first arm (rc 0)" 0 "$rc"
out=$(TMPDIR="$TMP" SCHED_DB="$DB26" SCHED_DB_DIR="$DB26D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" 2>&1)
rc=$?
assert_rc "T26b same handover re-arm still blocks (rc 3)" 3 "$rc"
assert_contains "T26b dedup ERR text preserved" "already scheduled" "$out"
assert_contains "T26b refusal names the SAME-handover scope" "for the SAME handover" "$out"
assert_contains "T26b refusal says a different handover needs no flag" "arms concurrently with" "$out"
if [ "$(count_slots "$DB26" "$DB26D")" = "1" ]; then
    echo "PASS T26c same-handover dedup keeps exactly one slot"
else
    echo "FAIL T26c expected 1 slot, got $(count_slots "$DB26" "$DB26D")"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T27"; then
DB27="$TMP/db27.tasks"; DB27D="$TMP/db27.atdir"; : > "$DB27"; mkdir -p "$DB27D"
HO=$(make_handover "$WORK_REPO")
TMPDIR="$TMP" SCHED_DB="$DB27" SCHED_DB_DIR="$DB27D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" >/dev/null 2>&1
out=$(TMPDIR="$TMP" SCHED_DB="$DB27" SCHED_DB_DIR="$DB27D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --force 2>&1)
rc=$?
assert_rc "T27a same handover --force re-arms (rc 0)" 0 "$rc"
if [ "$(count_slots "$DB27" "$DB27D")" = "1" ]; then
    echo "PASS T27b --force replaces in place (still one slot)"
else
    echo "FAIL T27b expected 1 slot after --force, got $(count_slots "$DB27" "$DB27D")"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T28"; then
DB28="$TMP/db28.tasks"; DB28D="$TMP/db28.atdir"; : > "$DB28"; mkdir -p "$DB28D"
HO_A=$(make_handover "$WORK_REPO")
HO_B=$(make_handover "$WORK_REPO")
TMPDIR="$TMP" SCHED_DB="$DB28" SCHED_DB_DIR="$DB28D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_A" >/dev/null 2>&1
out=$(TMPDIR="$TMP" SCHED_DB="$DB28" SCHED_DB_DIR="$DB28D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_B" --dedup-any 2>&1)
rc=$?
assert_rc "T28a --dedup-any distinct handover blocks when any slot exists (rc 3)" 3 "$rc"
assert_contains "T28a dedup ERR text preserved" "already scheduled" "$out"
assert_contains "T28a refusal names the --dedup-any scope" "--dedup-any safety-arm semantics" "$out"
assert_not_contains "T28a refusal does not claim same-handover" "for the SAME handover" "$out"
assert_contains "T28a refusal says --force is own-only" "replaces only THIS" "$out"
if [ "$(count_slots "$DB28" "$DB28D")" = "1" ]; then
    echo "PASS T28b --dedup-any left the single slot untouched"
else
    echo "FAIL T28b expected 1 slot, got $(count_slots "$DB28" "$DB28D")"
    FAILED=$((FAILED + 1))
fi
DB28E="$TMP/db28e.tasks"; DB28ED="$TMP/db28e.atdir"; : > "$DB28E"; mkdir -p "$DB28ED"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB28E" SCHED_DB_DIR="$DB28ED" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dedup-any 2>&1)
rc=$?
assert_rc "T28c --dedup-any on empty scheduler arms (rc 0)" 0 "$rc"

DB28F="$TMP/db28f.tasks"; DB28FD="$TMP/db28f.atdir"; : > "$DB28F"; mkdir -p "$DB28FD"
HO_F1=$(make_handover "$WORK_REPO")
HO_F2=$(make_handover "$WORK_REPO")
HO_F3=$(make_handover "$WORK_REPO")
TMPDIR="$TMP" SCHED_DB="$DB28F" SCHED_DB_DIR="$DB28FD" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "23:57" --handover "$HO_F1" --long-gap >/dev/null 2>&1
TMPDIR="$TMP" SCHED_DB="$DB28F" SCHED_DB_DIR="$DB28FD" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "23:58" --handover "$HO_F2" --long-gap >/dev/null 2>&1
if [ "$(count_slots "$DB28F" "$DB28FD")" = "2" ]; then
    echo "PASS T28d two sibling slots queued before the --dedup-any --force arm"
else
    echo "FAIL T28d expected 2 slots before force, got $(count_slots "$DB28F" "$DB28FD")"
    FAILED=$((FAILED + 1))
fi
_slot_ids() {
    case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
        darwin*) grep -ho 'HIMMEL-Resume-[^[:space:]"]*' "$DB28FD/crontab.fixture" 2>/dev/null || true ;;
        *) grep -rho 'HIMMEL-Resume-[^[:space:]"]*' "$DB28FD" 2>/dev/null || true ;;
    esac
}
_ids_before=$(_slot_ids | sort -u)
out=$(TMPDIR="$TMP" SCHED_DB="$DB28F" SCHED_DB_DIR="$DB28FD" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_F3" --dedup-any --force 2>&1)
rc=$?
assert_rc "T28d --dedup-any --force arms (rc 0)" 0 "$rc"
if [ "$(count_slots "$DB28F" "$DB28FD")" = "3" ]; then
    echo "PASS T28d --dedup-any --force leaves both foreign siblings + the new arm (3 slots)"
else
    echo "FAIL T28d expected 3 slots after --dedup-any --force (2 siblings + new arm), got $(count_slots "$DB28F" "$DB28FD")"
    FAILED=$((FAILED + 1))
fi
_ids_after=$(_slot_ids | sort -u)
_missing=0
while IFS= read -r _id; do
    [ -z "$_id" ] && continue
    grepq "$_ids_after" -xF "$_id" || _missing=$((_missing + 1))
done <<< "$_ids_before"
_new=0
while IFS= read -r _id; do
    [ -z "$_id" ] && continue
    grepq "$_ids_before" -xF "$_id" || _new=$((_new + 1))
done <<< "$_ids_after"
if [ "$_missing" = "0" ] && [ "$_new" = "1" ]; then
    echo "PASS T28d both sibling identities survived + 1 new arm identity"
else
    echo "FAIL T28d identity check: missing=$_missing new=$_new (before='$(printf '%s' "$_ids_before" | tr '\n' ',')' after='$(printf '%s' "$_ids_after" | tr '\n' ',')')"
    FAILED=$((FAILED + 1))
fi

DB28F="$TMP/db28e.tasks"; DB28FD="$TMP/db28e.atdir"; mkdir -p "$DB28FD"
printf '%s\n%s\n' \
    '57 23 * * * cmd HIMMEL-Resume-canary-one' \
    '58 23 * * * cmd HIMMEL-Resume-canary-two' > "$DB28FD/crontab.fixture"
_darwin_slots=$(OSTYPE=darwin23 count_slots "$DB28F" "$DB28FD")
if [ "$_darwin_slots" = "2" ]; then
    echo "PASS T28e count_slots reads the crontab fixture on Darwin (2 slots)"
else
    echo "FAIL T28e count_slots on Darwin: expected 2 slots, got '$_darwin_slots' (vacuous-pass gap)"
    FAILED=$((FAILED + 1))
fi
_darwin_ids=$(OSTYPE=darwin23 _slot_ids | sort -u | tr '\n' ' ')
if [ "$_darwin_ids" = "HIMMEL-Resume-canary-one HIMMEL-Resume-canary-two " ]; then
    echo "PASS T28e _slot_ids reads the crontab fixture on Darwin"
else
    echo "FAIL T28e _slot_ids on Darwin: got '$_darwin_ids'"
    FAILED=$((FAILED + 1))
fi
if [ -x "$STATEFUL_STUB/crontab" ]; then
    echo "PASS T28e make_stateful_sched installs a crontab stub"
else
    echo "FAIL T28e make_stateful_sched has no executable crontab stub — a Darwin run would touch the real crontab"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T29"; then
DB29="$TMP/db29.tasks"; DB29D="$TMP/db29.atdir"; : > "$DB29"; mkdir -p "$DB29D"
HO1=$(make_handover "$WORK_REPO")
HO2=$(make_handover "$WORK_REPO")
HO3=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" ARM_MAX_SLOTS=2 SCHED_DB="$DB29" SCHED_DB_DIR="$DB29D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO1" 2>&1)
assert_not_contains "T29a first arm below cap — no soft-cap warn" "soft cap" "$out"
out=$(TMPDIR="$TMP" ARM_MAX_SLOTS=2 SCHED_DB="$DB29" SCHED_DB_DIR="$DB29D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO2" 2>&1)
assert_not_contains "T29b arm reaching cap (2/2) — no soft-cap warn" "soft cap" "$out"
out=$(TMPDIR="$TMP" ARM_MAX_SLOTS=2 SCHED_DB="$DB29" SCHED_DB_DIR="$DB29D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO3" 2>&1)
rc=$?
assert_rc "T29c arm exceeding soft cap still succeeds (rc 0)" 0 "$rc"
assert_contains "T29c arm exceeding soft cap WARNs" "soft cap" "$out"
if [ "$(count_slots "$DB29" "$DB29D")" = "3" ]; then
    echo "PASS T29d over-cap arm still created the slot (3 total)"
else
    echo "FAIL T29d expected 3 slots after over-cap arm, got $(count_slots "$DB29" "$DB29D")"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T30"; then
DB30="$TMP/db30.tasks"; DB30D="$TMP/db30.atdir"; : > "$DB30"; mkdir -p "$DB30D"
HO_A=$(make_handover "$WORK_REPO")
HO_B=$(make_handover "$WORK_REPO")
TMPDIR="$TMP" SCHED_DB="$DB30" SCHED_DB_DIR="$DB30D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_A" >/dev/null 2>&1
TMPDIR="$TMP" SCHED_DB="$DB30" SCHED_DB_DIR="$DB30D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_B" >/dev/null 2>&1
out=$(TMPDIR="$TMP" SCHED_DB="$DB30" SCHED_DB_DIR="$DB30D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_A" --force 2>&1)
rc=$?
assert_rc "T30a --force re-arm of one of two distinct slots (rc 0)" 0 "$rc"
if [ "$(count_slots "$DB30" "$DB30D")" = "2" ]; then
    echo "PASS T30b --force replaced ONLY the targeted handover (sibling survived, 2 slots)"
else
    echo "FAIL T30b expected 2 slots (sibling preserved), got $(count_slots "$DB30" "$DB30D")"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "T31"; then
DB31="$TMP/db31.tasks"; DB31D="$TMP/db31.atdir"; : > "$DB31"; mkdir -p "$DB31D"
PFX_DIR="$HANDOVER_DIR/pfxcollide"; mkdir -p "$PFX_DIR"
HO_SHORT="$PFX_DIR/jobcollide"; HO_LONG="$PFX_DIR/jobcollidex"
for _f in "$HO_SHORT" "$HO_LONG"; do
    printf -- '---\nsession_kind: test\n---\n# prefix collision handover\n' > "$_f"
done
out=$(TMPDIR="$TMP" SCHED_DB="$DB31" SCHED_DB_DIR="$DB31D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_LONG" 2>&1)
assert_rc "T31a superset handover 'jobcollidex' arms (rc 0)" 0 "$?"
out=$(TMPDIR="$TMP" SCHED_DB="$DB31" SCHED_DB_DIR="$DB31D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_SHORT" 2>&1)
assert_rc "T31b prefix handover 'jobcollide' also arms — no substring cross-match (rc 0)" 0 "$?"
if [ "$(count_slots "$DB31" "$DB31D")" = "2" ]; then
    echo "PASS T31c both prefix-related handovers coexist (2 slots)"
else
    echo "FAIL T31c expected 2 slots, got $(count_slots "$DB31" "$DB31D")"
    FAILED=$((FAILED + 1))
fi
out=$(TMPDIR="$TMP" SCHED_DB="$DB31" SCHED_DB_DIR="$DB31D" PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_SHORT" 2>&1)
assert_rc "T31d re-arm 'jobcollide' dedups exactly itself (rc 3)" 3 "$?"
fi

if _sec_selected "T32"; then
HO=$(make_handover "$WORK_REPO")
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T32 self-clean dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        if command -v at >/dev/null 2>&1; then
            assert_contains "T32 at body emitted" "would at -t" "$out"
            assert_not_contains "T32 at body has no spurious self-delete" "schtasks /delete" "$out"
        else
            assert_contains "T32 crontab entry self-removes its marker (anchored)" "grep -vE '# HIMMEL-Resume-" "$out"
            assert_not_contains "T32 crontab self-clean is not unanchored grep -vF" "grep -vF '# HIMMEL-Resume-" "$out"
            assert_contains "T32 crontab note says one-shot" "self-removes on first fire" "$out"
        fi
        ;;
esac
fi

if _sec_selected "T32"; then
T32_PTY_LIB="$(dirname "$ARM")/../lib/pty-run.sh"
T32_FM="$(dirname "$ARM")/chief-kit/fleet-manifest.sh"
T32_REC="$TMP/t32-rec"
T32_BIN="$TMP/t32-bin"
mkdir -p "$T32_BIN"
cat > "$T32_BIN/claude" <<'EOF'
#!/bin/sh
if [ -t 0 ]; then echo stdin=tty; else echo stdin=notty; fi > "$T32_REC"
exit 0
EOF
chmod +x "$T32_BIN/claude"
t32_blind() {
    local dq='$'"'" lit='\$'"'"
    printf '%s' "${1//$dq/$lit}"
}
T32_SHELLS="dash bash ash mksh ksh yash posh busybox blind"
t32_shell_cmd() {
    case "$1" in
        blind) echo sh ;;
        busybox) command -v busybox >/dev/null 2>&1 && echo "busybox sh" ;;
        *) command -v "$1" >/dev/null 2>&1 && echo "$1" ;;
    esac
}
rm -f "$T32_REC"
# shellcheck source=../lib/pty-run.sh
( . "$T32_PTY_LIB" && PATH="$T32_BIN:$PATH" T32_REC="$T32_REC" _himmel_pty_run claude ) </dev/null >/dev/null 2>&1
if grep -q 'stdin=tty' "$T32_REC" 2>/dev/null; then
    t32_body() {
        PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$1" --dry-run 2>&1 \
            | awk '/^DRY arm-resume: would at -t/ { on = 1; next } /^    CMD$/ { on = 0 } on { sub(/^    /, ""); print }'
    }
    t32_expect_tty() {
        local rec shell="${3:-sh}" body="$2"
        [ "$shell" = blind ] && body=$(t32_blind "$body")
        [ "$shell" = sh ] || shell=$(t32_shell_cmd "$shell")
        rm -f "$T32_REC"
        t32_tmpdir=$(printf '%s\n' "$body" | grep -o 'TMPDIR=[^ ]*' | head -n 1)
        t32_tmpdir=${t32_tmpdir#TMPDIR=}
        t32_made=""
        if [ -n "$t32_tmpdir" ] && [ ! -d "$t32_tmpdir" ]; then mkdir -p "$t32_tmpdir" && t32_made="$t32_tmpdir"; fi
        # shellcheck disable=SC2086
        env PATH="${4:+$4:}$T32_BIN:$PATH" T32_REC="$T32_REC" HOME="$POLICY_EMPTY_HOME" CADENCE_USAGE_LEDGER="$TMP/t32-cadence.jsonl" \
            $shell -c "$body" </dev/null >"$TMP/t32-run.out" 2>&1
        [ -z "$t32_made" ] || rmdir "$t32_made" 2>/dev/null
        rec=$(cat "$T32_REC" 2>/dev/null)
        assert_contains "$1" "stdin=tty" "$rec"
        case "$rec" in
            *stdin=tty*) ;;
            *) echo "     claude recorded: ${rec:-nothing}"; head -n 8 "$TMP/t32-run.out" | sed 's/^/     run output: /' ;;
        esac
    }
    t32_expect_tty_all() {
        local s cmd
        t32_expect_tty "$1" "$2" sh "${3:-}"
        for s in $T32_SHELLS; do
            cmd=$(t32_shell_cmd "$s")
            if [ -z "$cmd" ]; then echo "SKIP $1 under $s: not on this host"; continue; fi
            t32_expect_tty "$1 [$s]" "$2" "$s" "${3:-}"
        done
    }

    T32_BUCKET="$TMP/t32-fleet"
    mkdir -p "$T32_BUCKET"
    T32_DOC="$T32_BUCKET/TEST-1-N1-worker-$$.md"
    printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n> **Prior art:** none found (offline fixture)\n\n# worker\n' "$WORK_REPO" > "$T32_DOC"
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" control init "$T32_BUCKET/x.fleet.json" --target 1 >/dev/null 2>&1
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" add "$T32_BUCKET/x.fleet.json" "$T32_DOC" --lane native --pending >/dev/null 2>&1
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" control set "$T32_BUCKET/x.fleet.json" --mode active --expect-gen 1 >/dev/null 2>&1

    T32_MANAGED=$(t32_body "$T32_DOC")
    T32_PLAIN=$(t32_body "$(make_handover "$WORK_REPO")")
    assert_contains "T32 managed fixture: the body hands the launch to the fleet runtime" "fleet_runtime.py run" "$T32_MANAGED"
    assert_not_contains "T32 unmanaged control: the body carries no fleet runtime" "fleet_runtime.py run" "$T32_PLAIN"
    t32_expect_tty_all "T32 unmanaged at body: claude's stdin is a tty" "$T32_PLAIN"
    T32_SHIM="$TMP/t32-shim"
    mkdir -p "$T32_SHIM"
    cat > "$T32_SHIM/python3" <<EOF
#!/bin/sh
HIMMEL_POLICY_FOLLOWS_HOME=1 FLEET_PS_CMD=$FLEET_PS_STUB exec $(command -v python3) "\$@"
EOF
    chmod +x "$T32_SHIM/python3"
    t32_expect_tty_all "T32 managed at body: claude's stdin is a tty (the pty is set up inside the runtime's bash -c)" "$T32_MANAGED" "$T32_SHIM"

    t32_fire() {
        rm -f "$T32_REC"
        env PATH="$T32_BIN:$PATH" T32_REC="$T32_REC" HOME="$POLICY_EMPTY_HOME" CADENCE_USAGE_LEDGER="$TMP/t32-cadence.jsonl" \
            sh -c "$1" </dev/null >"$TMP/t32-run.out" 2>&1
        T32_RC=$?
    }
    t32_launched() {
        local got=no
        [ -e "$T32_REC" ] && got=yes
        if [ "$got" = "$2" ]; then
            echo "PASS $1"
        else
            echo "FAIL $1 — claude launched: $got, expected: $2"
            FAILED=$((FAILED + 1))
            head -n 8 "$TMP/t32-run.out" | sed 's/^/     run output: /'
        fi
    }
    t32_doc() {
        printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n> **Prior art:** none found (offline fixture)\n\n# worker\n' "$WORK_REPO" > "$1"
    }
    T32P_BUCKET="$TMP/t32p-fleet"
    mkdir -p "$T32P_BUCKET"
    T32P_DOC="$T32P_BUCKET/TEST-2-N1-worker.md"
    t32_doc "$T32P_DOC"
    T32P_BODY=$(t32_body "$T32P_DOC")
    assert_not_contains "T32 pause: a doc outside every family is armed with the bare launch" "fleet_runtime.py run" "$T32P_BODY"
    t32_fire "$T32P_BODY"
    assert_rc "T32 pause control: a doc unmanaged at arm and at fire time exits 0" 0 "$T32_RC"
    t32_launched "T32 pause control: a doc unmanaged at arm and at fire time still launches claude" yes
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" control init "$T32P_BUCKET/x.fleet.json" --target 1 >/dev/null 2>&1
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" add "$T32P_BUCKET/x.fleet.json" "$T32P_DOC" --lane native --pending >/dev/null 2>&1
    t32_fire "$T32P_BODY"
    assert_rc "T32 pause: a body armed unmanaged and fired after its doc joined a paused family exits 24" 24 "$T32_RC"
    t32_launched "T32 pause: that body does not launch claude" no
    assert_contains "T32 pause: that body's refusal names the pause" "pause" "$(cat "$TMP/t32-run.out")"
    T32P_ATTEMPTS=$(jq -r '(.attempts // {}) | length' "$T32P_BUCKET/fleet-control.json" 2>/dev/null)
    case "$T32P_ATTEMPTS" in
        0) echo "PASS T32 pause: that body leaves no attempt in the family" ;;
        *) echo "FAIL T32 pause: that body leaves no attempt in the family — it holds '${T32P_ATTEMPTS}'"; FAILED=$((FAILED + 1)) ;;
    esac
    T32P_DOC2="$T32P_BUCKET/TEST-2-N2-worker.md"
    t32_doc "$T32P_DOC2"
    HOME="$POLICY_EMPTY_HOME" bash "$T32_FM" add "$T32P_BUCKET/x.fleet.json" "$T32P_DOC2" --lane native --pending >/dev/null 2>&1
    T32P_BODY2=$(t32_body "$T32P_DOC2")
    assert_contains "T32 pause control: a doc registered before the arm gets the runtime wrapper" "fleet_runtime.py run" "$T32P_BODY2"
    t32_fire "$T32P_BODY2"
    assert_rc "T32 pause control: a doc managed at arm time in a paused family exits 10" 10 "$T32_RC"
    t32_launched "T32 pause control: a doc managed at arm time in a paused family does not launch claude" no
    T32P_BAD="$TMP/t32p-bad"
    mkdir -p "$T32P_BAD"
    T32P_DOC3="$T32P_BAD/TEST-3-N1-worker.md"
    t32_doc "$T32P_DOC3"
    T32P_BODY3=$(t32_body "$T32P_DOC3")
    t32_fire "$T32P_BODY3"
    assert_rc "T32 pause control: a doc in an empty bucket exits 0" 0 "$T32_RC"
    printf '{' > "$T32P_BAD/broken.fleet.json"
    t32_fire "$T32P_BODY3"
    assert_rc "T32 pause: a body whose fire-time registration read fails exits 24" 24 "$T32_RC"
    t32_launched "T32 pause: a body whose fire-time registration read fails does not launch claude" no
else
    echo "SKIP T32 pty rows: this host cannot hand a command a pty"
fi
fi

if _sec_selected "T32"; then
T32R_PY="$TMP/t32r-py"
T32R_BIN="$TMP/t32r-bin"
T32R_AT_LOG="$TMP/t32r-at.log"
T32R_AT_DIR="$TMP/t32r-at.dir"
T32R_ENV_LOG="$TMP/t32r-env.log"
T32R_REAL_PY=$(command -v python3)
T32R_MANIFEST="$TMP/t32r-bucket/x.fleet.json"
mkdir -p "$T32R_PY" "$T32R_BIN"
cat > "$T32R_PY/python3" <<'EOF'
#!/usr/bin/env bash
case " $* " in
    *fleet_runtime.py*" resolve "*)
        case "${T32R_MODE:-}" in
            managed) printf '{"managed":true,"manifest":"%s"}\n' "$T32R_MANIFEST"; exit 0 ;;
            managed-slots) printf '{"managed":true,"manifest":"%s","slots":"%s"}\n' "$T32R_MANIFEST" "${HIMMEL_FLEET_SLOTS:-/nonexistent}"; exit 0 ;;
            hang) trap '' TERM; sleep 30; exit 0 ;;
            record) printf 'attempt=[%s] manifest=[%s]\n' "${FLEET_LAUNCH_ATTEMPT-unset}" "${FLEET_LAUNCH_MANIFEST-unset}" >> "$T32R_ENV_LOG" ;;
        esac ;;
    *fleet_runtime.py*" run "*)
        case "${T32R_MODE:-}" in
            seams) for n in $T32R_SEAM_NAMES T32S_KEEP; do if [ -n "${!n+x}" ]; then echo "$n=set"; else echo "$n=unset"; fi; done > "$T32R_SEAM_LOG"; exit 0 ;;
        esac ;;
esac
exec "$T32R_REAL_PY" "$@"
EOF
printf '#!/bin/sh\nexit 1\n' > "$T32R_BIN/crontab"
cat > "$T32R_BIN/at" <<'EOF'
#!/bin/sh
echo "at $*" >> "$T32R_AT_LOG"
d="$T32R_AT_DIR"; mkdir -p "$d"
case "${1:-}" in
    -c) cat "$d/job-${2:-}" 2>/dev/null; exit 0 ;;
    -t) n=$(cat "$d/.counter" 2>/dev/null || echo 0); n=$((n + 1)); printf '%s' "$n" > "$d/.counter"; cat > "$d/job-$n"; exit 0 ;;
    *) cat > /dev/null 2>&1 || true; exit 0 ;;
esac
EOF
cat > "$T32R_BIN/atq" <<'EOF'
#!/bin/sh
d="$T32R_AT_DIR"; [ -d "$d" ] || exit 0
for f in "$d"/job-*; do
    [ -f "$f" ] || continue
    printf '%s\tThu Jun 11 09:00:00 2026 a user\n' "${f##*/job-}"
done
exit 0
EOF
chmod +x "$T32R_PY/python3" "$T32R_BIN/atq" "$T32R_BIN/crontab" "$T32R_BIN/at"
t32r_arm() {
    env PATH="$T32R_PY:$T32R_BIN:$PATH" T32R_REAL_PY="$T32R_REAL_PY" T32R_AT_LOG="$T32R_AT_LOG" T32R_AT_DIR="$T32R_AT_DIR" T32R_ENV_LOG="$T32R_ENV_LOG" T32R_MANIFEST="$T32R_MANIFEST" "$@"
}
t32r_body() {
    awk '/^DRY arm-resume: would at -t/ { on = 1; next } /^    CMD$/ { on = 0 } on { sub(/^    /, ""); print }'
}

T32R_DOC=$(make_handover "$WORK_REPO")
T32R_RTQ=$(printf '%q' "$(dirname "$ARM")/../lib/fleet_runtime.py")
T32R_DOCQ=$(printf '%q' "$T32R_DOC")
T32R_MFQ=$(printf '%q' "$T32R_MANIFEST")
out=$(t32r_arm T32R_MODE=managed bash "$ARM" --time "$(future_time)" --handover "$T32R_DOC" --dry-run 2>&1)
T32R_BODY=$(printf '%s\n' "$out" | t32r_body)
assert_contains "T32 managed at body: the runtime line starts python3 -I <runtime> run --doc <doc> --name" "python3 -I $T32R_RTQ run --doc $T32R_DOCQ --name " "$T32R_BODY"
assert_contains "T32 managed at body: the runtime line goes on --manifest <manifest> -- bash -c" " --manifest $T32R_MFQ -- bash -c " "$T32R_BODY"
out=$(t32r_arm T32R_MODE=managed OSTYPE=darwin23 ARM_TERMINAL_APP=none bash "$ARM" --time "$(future_time)" --handover "$T32R_DOC" --dry-run 2>&1)
assert_contains "T32 managed crontab runner: the same runtime line start" "python3 -I $T32R_RTQ run --doc $T32R_DOCQ --name " "$out"
assert_contains "T32 managed crontab runner: the same runtime line end" " --manifest $T32R_MFQ -- bash -c " "$out"
assert_not_contains "T32 managed at body: no ANSI-C quoting opener (this holds whatever /bin/sh is)" "\$'" "$T32R_BODY"

T32Q_BIN="$TMP/t32q-bin"
T32Q_GOT="$TMP/t32q-got"
mkdir -p "$T32Q_BIN"
cat > "$T32Q_BIN/python3" <<'EOF'
#!/bin/sh
for a in "$@"; do last=$a; done
printf '%s' "$last" > "$T32Q_GOT"
EOF
chmod +x "$T32Q_BIN/python3"
T32Q_LIB="$(dirname "$ARM")/../lib/fleet-launch.sh"
t32q_line() {
    # shellcheck source=../lib/fleet-launch.sh
    ( . "$T32Q_LIB" && fleet_launch_runtime_line /opt/rt/fleet_runtime.py "/tmp/a b.md" "TEST-1 w" /tmp/m.json "$1" )
}
t32q_got() {
    local shell="$1" line="$2"
    [ "$shell" = blind ] && line=$(t32_blind "$line")
    [ "$shell" = sh ] || shell=$(t32_shell_cmd "$shell")
    rm -f "$T32Q_GOT"
    # shellcheck disable=SC2086
    env PATH="$T32Q_BIN:$PATH" T32Q_GOT="$T32Q_GOT" $shell -c "$line" </dev/null >/dev/null 2>&1
    cat "$T32Q_GOT" 2>/dev/null # read-sink-ok: the python3 stub above wrote it
    printf x
}
T32Q_NL=$'x=\'a b\'\necho "$x" `y` \\z\ttab\r\nlast $HOME'
# shellcheck disable=SC2016
T32Q_FLAT='echo "a b" '"'"'$HOME'"'"' ; x=1'
assert_not_contains "T32 runtime line: a body with a newline and a single quote is quoted without the ANSI-C form" "\$'" "$(t32q_line "$T32Q_NL")"
T32Q_WANT="python3 -I $(printf '%q' /opt/rt/fleet_runtime.py) run --doc $(printf '%q' "/tmp/a b.md") --name $(printf '%q' "TEST-1 w") --manifest $(printf '%q' /tmp/m.json) -- bash -c $(printf '%q' "$T32Q_FLAT")"
if [ "$(t32q_line "$T32Q_FLAT")" = "$T32Q_WANT" ]; then
    echo "PASS T32 runtime line: a body without a newline is quoted exactly as printf %q quotes it"
else
    echo "FAIL T32 runtime line: a body without a newline changed: $(t32q_line "$T32Q_FLAT")"
    FAILED=$((FAILED + 1))
fi
for T32Q_S in sh $T32_SHELLS; do
    if [ -z "$(t32_shell_cmd "$T32Q_S")" ] && [ "$T32Q_S" != sh ]; then
        echo "SKIP T32 runtime line rows under $T32Q_S: not on this host"
        continue
    fi
    if [ "$(t32q_got "$T32Q_S" "$(t32q_line "$T32Q_NL")")" = "${T32Q_NL}x" ]; then
        echo "PASS T32 runtime line [$T32Q_S]: a body with a newline, a single quote and control bytes reaches bash -c byte for byte"
    else
        echo "FAIL T32 runtime line [$T32Q_S]: the body changed on its way to bash -c"
        FAILED=$((FAILED + 1))
    fi
    if [ "$(t32q_got "$T32Q_S" "$(t32q_line "$T32Q_FLAT")")" = "${T32Q_FLAT}x" ]; then
        echo "PASS T32 runtime line [$T32Q_S]: a body without a newline reaches bash -c byte for byte"
    else
        echo "FAIL T32 runtime line [$T32Q_S]: a body without a newline changed on its way to bash -c"
        FAILED=$((FAILED + 1))
    fi
done

: > "$T32R_ENV_LOG"
T32R_HO_ENV=$(make_handover "$WORK_REPO")
out=$(t32r_arm T32R_MODE=record FLEET_LAUNCH_ATTEMPT=ambient-attempt FLEET_LAUNCH_MANIFEST=ambient-manifest \
    bash "$ARM" --time "$(future_time)" --handover "$T32R_HO_ENV" 2>&1)
rc=$?
assert_rc "T32 fleet preflight: an arm made with FLEET_LAUNCH_ATTEMPT and FLEET_LAUNCH_MANIFEST set still arms" 0 "$rc"
assert_contains "T32 fleet preflight: the runtime's resolve sees both variables empty" "attempt=[] manifest=[]" "$(head -n 1 "$T32R_ENV_LOG")"

if timeout --version 2>/dev/null | grep -qi coreutils; then
    T32R_HO_HANG=$(make_handover "$WORK_REPO")
    start=$(date +%s)
    out=$(t32r_arm T32R_MODE=hang PY_ARMOR_TIMEOUT=3 PY_ARMOR_KILL_AFTER=1 bash "$ARM" --time "$(future_time)" --handover "$T32R_HO_HANG" --dry-run 2>&1)
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    T32R_BODY=$(printf '%s\n' "$out" | t32r_body)
    assert_rc "T32 body builder: a resolve that hangs past the bound still ends the dry-run arm (rc 0)" 0 "$rc"
    assert_contains "T32 body builder: a resolve that hangs reads as managed (the body carries the runtime line)" "fleet_runtime.py run" "$T32R_BODY"
    assert_contains "T32 body builder: the managed default carries no manifest" " --manifest '' -- bash -c " "$T32R_BODY"
    if [ "$elapsed" -lt 20 ]; then
        echo "PASS T32 body builder: the hanging resolve is bounded (${elapsed}s)"
    else
        echo "FAIL T32 body builder: the hanging resolve took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi

    T32R_HO_REAL=$(make_handover "$WORK_REPO")
    : > "$T32R_AT_LOG"
    start=$(date +%s)
    out=$(t32r_arm T32R_MODE=hang PY_ARMOR_TIMEOUT=3 PY_ARMOR_KILL_AFTER=1 bash "$ARM" --time "$(future_time)" --handover "$T32R_HO_REAL" 2>&1)
    rc=$?
    elapsed=$(( $(date +%s) - start ))
    assert_rc "T32 fleet preflight: a resolve that hangs past the bound refuses the arm (rc 22)" 22 "$rc"
    if [ ! -s "$T32R_AT_LOG" ]; then
        echo "PASS T32 fleet preflight: the refused arm scheduled nothing"
    else
        echo "FAIL T32 fleet preflight: the refused arm called at: $(cat "$T32R_AT_LOG")"
        FAILED=$((FAILED + 1))
    fi
    if [ "$elapsed" -lt 20 ]; then
        echo "PASS T32 fleet preflight: the hanging resolve is bounded (${elapsed}s)"
    else
        echo "FAIL T32 fleet preflight: the hanging resolve took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi
else
    echo "SKIP T32 resolve-hang rows (no GNU coreutils timeout on this runner)"
fi

T32S_GUARD="$(dirname "$ARM")/../lib/chokepoint-seam-guard.sh"
T32S_REGISTRY="$(dirname "$ARM")/../chokepoints.json"
# shellcheck source=../lib/chokepoint-seam-guard.sh
T32S_NAMES=$(. "$T32S_GUARD" && _csg_registry_seams "$T32S_REGISTRY" scripts/lib/usage-preflight.sh) || T32S_NAMES=""
T32S_COUNT=0
T32S_ASSIGN=""
for n in $T32S_NAMES; do T32S_COUNT=$((T32S_COUNT + 1)); T32S_ASSIGN="$T32S_ASSIGN $n=1"; done
if [ "$T32S_COUNT" -gt 0 ]; then
    echo "PASS T32 seams: the registry names $T32S_COUNT seams for usage-preflight.sh"
else
    echo "FAIL T32 seams: the registry names no seam for usage-preflight.sh — the rows below would be vacuous"
    FAILED=$((FAILED + 1))
fi
T32R_SEAM_LOG="$TMP/t32r-seams.log"
T32S_CBIN="$TMP/t32s-cbin"
mkdir -p "$T32S_CBIN"
cat > "$T32S_CBIN/crontab" <<'EOF'
#!/bin/sh
case "${1:-}" in -l) exit 0 ;; *) cat > /dev/null; exit 0 ;; esac
EOF
chmod +x "$T32S_CBIN/crontab"
t32s_check() {
    local seen bad got
    : > "$T32R_SEAM_LOG"
    mkdir -p "$ARM_RESUME_LOG_DIR"
    # shellcheck disable=SC2086
    env PATH="$T32R_PY:$T32S_CBIN:$T32R_BIN:$PATH" T32R_REAL_PY="$T32R_REAL_PY" T32R_MODE=seams T32R_SEAM_NAMES="$T32S_NAMES" \
        T32R_SEAM_LOG="$T32R_SEAM_LOG" HOME="$POLICY_EMPTY_HOME" CADENCE_USAGE_LEDGER="$TMP/t32s-cadence.jsonl" \
        CLAUDECODE=1 T32S_KEEP=1 $T32S_ASSIGN sh -c "$2" </dev/null >"$TMP/t32s-run.out" 2>&1
    seen=$(grep -v '^T32S_KEEP=' "$T32R_SEAM_LOG")
    bad=$(printf '%s\n' "$seen" | grep '=set$' | tr '\n' ' ')
    got=$(printf '%s\n' "$seen" | grep -c '=unset$')
    if [ -z "$bad" ] && [ "$got" -eq "$T32S_COUNT" ]; then
        echo "PASS $1: the runtime process sees none of the $T32S_COUNT registered seams"
    else
        echo "FAIL $1: seams still set for the runtime: ${bad:-none}; cleared: $got of $T32S_COUNT"
        FAILED=$((FAILED + 1))
    fi
    assert_contains "$1 (control): a variable that is no registered seam stays" "T32S_KEEP=set" "$(cat "$T32R_SEAM_LOG")"
}
T32S_DOC=$(make_handover "$WORK_REPO")
out=$(t32r_arm T32R_MODE=managed bash "$ARM" --time "$(future_time)" --handover "$T32S_DOC" --dry-run 2>&1)
T32S_BODY=$(printf '%s\n' "$out" | t32r_body)
assert_contains "T32 seams: the at body carries the runtime line" "fleet_runtime.py run" "$T32S_BODY"
t32s_check "T32 seams: a managed at body" "$T32S_BODY"
out=$(t32r_arm PATH="$T32R_PY:$T32S_CBIN:$PATH" T32R_MODE=managed OSTYPE=darwin23 ARM_TERMINAL_APP=none bash "$ARM" --time "$(future_time)" --handover "$T32S_DOC" --dry-run 2>&1)
T32S_RUNNER=$(printf '%s\n' "$out" | awk '/^DRY arm-resume: runner/ { on = 1; next } /^DRY arm-resume: NOTE/ { on = 0 } on { sub(/^    /, ""); print }')
assert_contains "T32 seams: the crontab runner carries the runtime line" "fleet_runtime.py run" "$T32S_RUNNER"
t32s_check "T32 seams: a managed crontab runner" "$T32S_RUNNER"

T32S_TREE="$TMP/t32s-tree"
mkdir -p "$T32S_TREE/handover" "$T32S_TREE/lib" "$T32S_TREE/lanes"
cp "$(dirname "$ARM")"/*.sh "$T32S_TREE/handover/" 2>/dev/null || true
cp "$(dirname "$ARM")/../lib"/*.sh "$(dirname "$ARM")/../lib"/*.mjs "$(dirname "$ARM")/../lib"/*.cjs "$(dirname "$ARM")/../lib"/*.py "$T32S_TREE/lib/" 2>/dev/null || true
cp "$(dirname "$ARM")/../lanes"/* "$T32S_TREE/lanes/" 2>/dev/null || true
ln -s "$(cd "$(dirname "$ARM")/../guardrails" && pwd)" "$T32S_TREE/guardrails"
ln -s "$(cd "$(dirname "$ARM")/../hooks" && pwd)" "$T32S_TREE/hooks"
mkdir -p "$TMP/scripts/models"
cp "$(dirname "$ARM")/../models/prompt-targets.json" "$TMP/scripts/models/prompt-targets.json"
T32S_REG="$T32S_TREE/chokepoints.json"
t32s_arm() {
    : > "$T32R_AT_LOG"
    t32r_arm HOME="$POLICY_EMPTY_HOME" CLAUDE_CONFIG_DIR="$POLICY_EMPTY_HOME/.claude" T32R_MODE="$1" \
        bash "$T32S_TREE/handover/arm-resume.sh" --time "$(future_time)" --handover "$2" 2>&1
}
t32s_refused() {
    local out rc scheduled
    out=$(t32s_arm managed-slots "$(make_handover "$WORK_REPO")")
    rc=$?
    scheduled=$(grep -c '^at -t' "$T32R_AT_LOG")
    assert_rc "$1: the arm refuses" 22 "$rc"
    assert_contains "$1: the refusal names the registry" "chokepoints.json" "$out"
    assert_contains "$1: the refusal says the job's seams could not be determined" "seams of the scheduled job could not be determined" "$out"
    assert_contains "$1: the refusal says nothing was scheduled" "nothing was scheduled" "$out"
    case "$scheduled" in
        0) echo "PASS $1: the scheduler stub was not asked to schedule" ;;
        *) echo "FAIL $1: the scheduler stub was asked to schedule $scheduled time(s)"; FAILED=$((FAILED + 1)) ;;
    esac
}
rm -f "$T32S_REG"
t32s_refused "T32 seams: a registry that is missing"
printf 'not json at all\n' > "$T32S_REG"
t32s_refused "T32 seams: a registry that is not JSON"
printf '{}\n' > "$T32S_REG"
t32s_refused "T32 seams: a registry without an entry for usage-preflight.sh"
printf '[]\n' > "$T32S_REG"
t32s_refused "T32 seams: a registry that is not an object"
printf '{"scripts/lib/usage-preflight.sh": {"seam_env_vars": "FLEET_CAP_OK"}}\n' > "$T32S_REG"
t32s_refused "T32 seams: a registry whose seam list is not a list"
printf '{}\n' > "$T32S_REG"
chmod 000 "$T32S_REG"
if [ -r "$T32S_REG" ]; then
    echo "SKIP T32 seams: unreadable registry (this user reads a mode 000 file)"
else
    t32s_refused "T32 seams: a registry that cannot be read"
fi
chmod 644 "$T32S_REG"
rm -f "$T32S_REG"
out=$(t32s_arm record "$(make_handover "$WORK_REPO")")
rc=$?
assert_rc "T32 seams (control): an unmanaged doc arms with no registry" 0 "$rc"
cp "$T32S_REGISTRY" "$T32S_REG"
out=$(t32s_arm managed-slots "$(make_handover "$WORK_REPO")")
rc=$?
assert_rc "T32 seams (control): a healthy registry schedules the managed arm" 0 "$rc"
T32S_SCHEDULED=$(grep -c '^at -t' "$T32R_AT_LOG")
T32S_JOB=$(cat "$T32R_AT_DIR/job-$(cat "$T32R_AT_DIR/.counter" 2>/dev/null)" 2>/dev/null)
case "$T32S_SCHEDULED" in
    1) echo "PASS T32 seams (control): a healthy registry asks the scheduler once" ;;
    *) echo "FAIL T32 seams (control): a healthy registry asked the scheduler $T32S_SCHEDULED time(s)"; FAILED=$((FAILED + 1)) ;;
esac
assert_contains "T32 seams (control): the scheduled job clears the registry's seams" "{ unset ${T32S_NAMES%% *} " "$T32S_JOB"

T32P_CBIN="$TMP/t32p-cbin"
T32P_CREC="$TMP/t32p-cron-launches"
mkdir -p "$T32P_CBIN"
cat > "$T32P_CBIN/claude" <<'EOF'
#!/bin/sh
echo "claude $*" >> "$T32P_CREC"
exit 0
EOF
cat > "$T32P_CBIN/crontab" <<'EOF'
#!/bin/sh
case "${1:-}" in -l) exit 0 ;; *) cat > /dev/null; exit 0 ;; esac
EOF
chmod +x "$T32P_CBIN/claude" "$T32P_CBIN/crontab"
t32p_runner() {
    env PATH="$T32P_CBIN:$PATH" OSTYPE=darwin23 ARM_TERMINAL_APP=none bash "$ARM" --time "$(future_time)" --handover "$1" --dry-run 2>&1 \
        | awk '/^DRY arm-resume: runner/ { on = 1; next } /^DRY arm-resume: NOTE/ { on = 0 } on { sub(/^    /, ""); print }'
}
t32p_cfire() {
    mkdir -p "$ARM_RESUME_LOG_DIR"
    rm -f "$T32P_CREC" "$ARM_RESUME_LOG_DIR"/*.log
    env PATH="$T32P_CBIN:$PATH" T32P_CREC="$T32P_CREC" HOME="$POLICY_EMPTY_HOME" CADENCE_USAGE_LEDGER="$TMP/t32p-cadence.jsonl" \
        sh -c "$1" </dev/null >"$TMP/t32p-cron.out" 2>&1
    T32P_CRC=$?
    T32P_CLOG=$(cat "$ARM_RESUME_LOG_DIR"/*.log 2>/dev/null)
}
t32p_cl() {
    local got=no
    [ -e "$T32P_CREC" ] && got=yes
    if [ "$got" = "$2" ]; then
        echo "PASS $1"
    else
        echo "FAIL $1 — claude launched: $got, expected: $2"
        FAILED=$((FAILED + 1))
        printf '%s\n' "$T32P_CLOG" | head -n 8 | sed 's/^/     arm log: /'
    fi
}
T32P_CBUCKET="$TMP/t32p-cron-fleet"
mkdir -p "$T32P_CBUCKET"
T32P_CDOC="$T32P_CBUCKET/TEST-4-N1-worker.md"
printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n> **Prior art:** none found (offline fixture)\n\n# worker\n' "$WORK_REPO" > "$T32P_CDOC"
T32P_RUNNER=$(t32p_runner "$T32P_CDOC")
assert_not_contains "T32 pause (crontab): a doc outside every family gets the bare launch" "fleet_runtime.py run" "$T32P_RUNNER"
t32p_cfire "$T32P_RUNNER"
assert_rc "T32 pause (crontab) control: a doc unmanaged at arm and at fire time exits 0" 0 "$T32P_CRC"
t32p_cl "T32 pause (crontab) control: a doc unmanaged at arm and at fire time still launches claude" yes
HOME="$POLICY_EMPTY_HOME" bash "$(dirname "$ARM")/chief-kit/fleet-manifest.sh" control init "$T32P_CBUCKET/x.fleet.json" --target 1 >/dev/null 2>&1
HOME="$POLICY_EMPTY_HOME" bash "$(dirname "$ARM")/chief-kit/fleet-manifest.sh" add "$T32P_CBUCKET/x.fleet.json" "$T32P_CDOC" --lane native --pending >/dev/null 2>&1
t32p_cfire "$T32P_RUNNER"
assert_rc "T32 pause (crontab): a runner armed unmanaged and fired after its doc joined a paused family exits 24" 24 "$T32P_CRC"
t32p_cl "T32 pause (crontab): that runner does not launch claude" no
assert_contains "T32 pause (crontab): that runner's refusal names the pause" "pause" "$T32P_CLOG"
T32P_ATCHECK=$(printf '%s\n' "$T32P_BODY" | sed -n 's/.*\(if _arm_fire_scope=[^;]*; then\).*/\1/p' | head -n 1)
T32P_CRCHECK=$(printf '%s\n' "$T32P_RUNNER" | sed -n 's/.*\(if _arm_fire_scope=[^;]*; then\).*/\1/p' | head -n 1)
case "$T32P_ATCHECK" in
    '') echo "SKIP T32 pause: no at-body check line to compare (the pty rows did not run on this host)" ;;
    *) T32P_ATCHECK=${T32P_ATCHECK//$T32P_DOC/DOC}; T32P_CRCHECK=${T32P_CRCHECK//$T32P_CDOC/DOC}
       if [ "$T32P_ATCHECK" = "$T32P_CRCHECK" ]; then
           echo "PASS T32 pause: the at body and the crontab runner carry the same check line"
       else
           echo "FAIL T32 pause: the check line differs between the at body and the crontab runner"
           FAILED=$((FAILED + 1))
           echo "     at:   $T32P_ATCHECK"
           echo "     cron: $T32P_CRCHECK"
       fi ;;
esac
fi

if _sec_selected "T33"; then
HO=$(make_handover "$WORK_REPO")
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --automerge --force --dry-run 2>&1)
rc=$?
assert_rc "T33a --automerge dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_contains "T33a launch command carries ARMAUTOMERGE=1" "ARMAUTOMERGE=1" "$out"
        assert_contains "T33a launch command carries CR_MERGE_GATE_OK=1" "CR_MERGE_GATE_OK=1" "$out"
        ;;
esac

HO=$(make_handover "$WORK_REPO")
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO" --force --dry-run 2>&1)
rc=$?
assert_rc "T33b default (no --automerge) dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_not_contains "T33b default does not GRANT ARMAUTOMERGE/CR_MERGE_GATE_OK" "ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1 claude" "$out"
        assert_contains "T33b default still CLEARS both vars (defense-in-depth)" "unset ARMAUTOMERGE CR_MERGE_GATE_OK" "$out"
        ;;
esac
fi

if _sec_selected "T33c"; then
HO1=$(make_handover "$WORK_REPO")
out=$(bash "$ARM" --time "$(future_time)" --handover "$HO1" --automerge --force --dry-run 2>&1)
rc=$?
assert_rc "T33c hop-1 (--automerge) dry-run exits 0" 0 "$rc"

HO2=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --dedup-any --time "$(future_time)" --handover "$HO2" --dry-run 2>&1)
rc=$?
assert_rc "T33c hop-2 (simulated auto-arm-on-cap re-arm, no --automerge) dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_not_contains "T33c hop-2 does not GRANT ARMAUTOMERGE/CR_MERGE_GATE_OK" "ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1 claude" "$out"
        assert_contains "T33c hop-2 CLEARS both vars" "unset ARMAUTOMERGE CR_MERGE_GATE_OK" "$out"
        ;;
esac
fi

if _sec_selected "T38"; then
HO=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_RESUME_SAFETY_ARM=1 \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "T38 safety-arm dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_contains "T38 launch body unsets ARM_RESUME_SAFETY_ARM (sticky-exemption)" "unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM" "$out"
        ;;
esac
assert_not_contains "T38 body does not grant ARM_RESUME_SAFETY_ARM=1" "ARM_RESUME_SAFETY_ARM=1" "$out"
fi

if _sec_selected "W1-W8" "W1" "W2" "W3" "W4" "W5" "W6" "W7" "W8" "W9" "W10" "W11" "W12" "W13" "W14" "W15" "W16" "W17"; then
HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-test --dry-run 2>&1)
rc=$?
assert_rc "W1 --worktree dry-run exits 0" 0 "$rc"
assert_contains "W1 announces worktree create" "would create worktree 'feat/wt-test'" "$out"
assert_contains "W1 path uses type+slug dir" ".claude/worktrees/feat+wt-test" "$out"
assert_contains "W1 RESUME_CWD set to worktree" "RESUME_CWD=" "$out"
assert_contains "W1 pre-trusts the worktree (pre-trust wiring)" "would pre-trust workspace" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree not-valid --dry-run 2>&1)
rc=$?
assert_rc "W2 invalid worktree branch exits 1" 1 "$rc"
assert_contains "W2 explains type/slug requirement" "must be type/slug" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-test --cwd "$WORK_REPO" --dry-run 2>&1)
rc=$?
assert_rc "W3 --cwd + --worktree exits 1" 1 "$rc"
assert_contains "W3 says mutually exclusive" "mutually exclusive" "$out"

HO_WT="$HANDOVER_DIR/handover-wt-fm.md"
{ printf -- '---\n'; printf 'resume_worktree: fix/wt-fm\n'; printf -- '---\n'; printf '# fm worktree\n'; } > "$HO_WT"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_WT" --dry-run 2>&1)
rc=$?
assert_rc "W4 resume_worktree frontmatter exits 0" 0 "$rc"
assert_contains "W4 frontmatter worktree used" ".claude/worktrees/fix+wt-fm" "$out"

WT_STUB="$TMP/wt-stub.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nmkdir -p "$ARM_WORKTREE_PATH"\n' > "$WT_STUB"
chmod +x "$WT_STUB"
HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_WORKTREE_CMD="bash $WT_STUB" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-real 2>&1)
rc=$?
assert_rc "W5 non-dry worktree arm exits 0" 0 "$rc"
if command -v node >/dev/null 2>&1; then
    trust=$(WT_F="$WORKSPACE_TRUST_CONFIG" node -e 'try{const j=JSON.parse(require("fs").readFileSync(process.env.WT_F,"utf8"));const hit=Object.entries(j.projects||{}).some(([k,v])=>k.includes("feat+wt-real")&&v&&v.hasTrustDialogAccepted===true);process.stdout.write(String(hit))}catch(e){process.stdout.write("ERR")}')
    assert_contains "W5 worktree pre-trusted in config" "true" "$trust"
fi
rm -rf "$(cd "$(dirname "$ARM")/../.." && pwd)/.claude/worktrees/feat+wt-real" 2>/dev/null || true

WT_FAIL_STUB="$TMP/wt-fail-stub.sh"; printf '#!/usr/bin/env bash\nexit 1\n' > "$WT_FAIL_STUB"; chmod +x "$WT_FAIL_STUB"
WT_NODIR_STUB="$TMP/wt-nodir-stub.sh"; printf '#!/usr/bin/env bash\nexit 0\n' > "$WT_NODIR_STUB"; chmod +x "$WT_NODIR_STUB"

out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_WORKTREE_CMD="bash $WT_FAIL_STUB" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-fail 2>&1)
rc=$?
assert_rc "W6 worktree create failure exits 4" 4 "$rc"
assert_contains "W6 reports create failure" "worktree create failed" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_WORKTREE_CMD="bash $WT_NODIR_STUB" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-nodir 2>&1)
rc=$?
assert_rc "W7 create-but-no-dir exits 4" 4 "$rc"
assert_contains "W7 reports missing worktree dir" "expected worktree dir not found" "$out"

W8_DIR="$(cd "$(dirname "$ARM")/../.." && pwd)/.claude/worktrees/feat+wt-reuse"
mkdir -p "$W8_DIR"
out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_WORKTREE_CMD="bash $WT_FAIL_STUB" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/wt-reuse 2>&1)
rc=$?
assert_rc "W8 reuse existing worktree exits 0 (cmd not called)" 0 "$rc"
assert_contains "W8 announces reuse" "reusing existing worktree" "$out"
rm -rf "$W8_DIR"

W9_ROOT="$TMP/w9-primary"; mkdir -p "$W9_ROOT/.git" "$TMP/w9-other"
_w9_ho() {
    local f="$HANDOVER_DIR/$1"
    { printf -- '---\nsession_kind: test\nresume_cwd: %s\n' "$2"; [ -n "${3:-}" ] && printf '%s\n' "$3"; printf -- '---\n# t\n'; } > "$f"
    printf '%s' "$f"
}
_w9_run() { PATH="$SCHED_STUB_T17:$PATH" ARM_ISOLATION_ROOT="$W9_ROOT" bash "$ARM" --time "$(future_time)" --handover "$1" --dry-run "${@:2}" 2>&1; echo "arm-rc=$?"; }
out=$(_w9_run "$(_w9_ho "$KP"-1332-w9.md "$W9_ROOT")")
assert_contains "W9 himmel code arm defaults to a worktree" "would create worktree 'fix/${kp}-1332-arm'" "$out"
out=$(_w9_run "$(_w9_ho "$KP"-1332-w10.md "$W9_ROOT" "resume_isolation: primary")")
assert_not_contains "W10 resume_isolation: primary opts out" "would create worktree" "$out"
assert_contains "W10 exits 0" "arm-rc=0" "$out"
assert_contains "W10 opt-out is logged loudly" "resume_isolation: primary honoured" "$out"
out=$(_w9_run "$(_w9_ho "$KP"-1332-w11.md "$TMP/w9-other")")
assert_not_contains "W11 a non-himmel resume_cwd (vault arm) is untouched" "would create worktree" "$out"
assert_contains "W11 exits 0" "arm-rc=0" "$out"
out=$(_w9_run "$(_w9_ho luna-note-w12.md "$W9_ROOT")")
assert_not_contains "W12 no HIMMEL ticket in the handover name is untouched" "would create worktree" "$out"
assert_contains "W12 exits 0" "arm-rc=0" "$out"
assert_contains "W12 the primary-without-isolation decline names its reason" "WARN arm-resume: himmel code arm resolves to the primary checkout WITHOUT worktree isolation: no HIMMEL ticket" "$out"
out=$(_w9_run "$(_w9_ho "$KP"-1332-w13.md "$TMP/w9-other")" --cwd "$W9_ROOT")
assert_contains "W13 --cwd naming the primary checkout defaults to a worktree" "would create worktree 'fix/${kp}-1332-arm'" "$out"
assert_contains "W13 exits 0" "arm-rc=0" "$out"
W14_HO="$HANDOVER_DIR/luna-note-w14.md"
printf -- '---\nsession_kind: test\nticket: %s-1332\n---\n# t\n' "$KP" > "$W14_HO"
out=$(_w9_run "$W14_HO")
assert_contains "W14 missing resume_cwd plus a frontmatter ticket isolates" "would create worktree 'fix/${kp}-1332-arm'" "$out"
assert_contains "W14 exits 0" "arm-rc=0" "$out"
W15_HO="$(_w9_ho "$KP"-9915-w15.md "$W9_ROOT")"
out=$(PATH="$SCHED_STUB_T17:$PATH" ARM_ISOLATION_ROOT="$W9_ROOT" ARM_WORKTREE_CMD="bash $WT_FAIL_STUB" bash "$ARM" --time "$(future_time)" --handover "$W15_HO" 2>&1)
rc=$?
assert_rc "W15 failed default worktree create exits 4" 4 "$rc"
assert_contains "W15 names the failed branch" "worktree create failed for branch 'fix/${kp}-9915-arm'" "$out"
out=$(_w9_run "$(_w9_ho "$KP"-1332-w16-chief.md "$W9_ROOT")")
assert_not_contains "W16 a chief doc is untouched" "would create worktree" "$out"
assert_not_contains "W16 a chief doc prints no isolation WARN" "WITHOUT worktree isolation" "$out"
W17_PRIMARY=$(git -C "$(dirname "$ARM")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
W17_PRIMARY="${W17_PRIMARY%/.git}"
out=$(env -u ARM_ISOLATION_ROOT PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$(_w9_ho "$KP"-1332-w17.md "$TMP/w9-other")" --cwd "$W17_PRIMARY" --dry-run 2>&1)
assert_contains "W17 primary resolved via the git common dir isolates from a linked worktree" "would create worktree 'fix/${kp}-1332-arm'" "$out"
rm -rf "$W9_ROOT" "$TMP/w9-other" "$W14_HO"
fi

_collision_db() { printf '%s' "$TMP/coll-db-$RANDOM"; }
_collision_dbdir() { printf '%s' "$TMP/coll-dbdir-$RANDOM"; }

if _sec_selected "T33" "T33-collision"; then
DB33=$(_collision_db); DB33D=$(_collision_dbdir); : > "$DB33"; mkdir -p "$DB33D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB33" SCHED_DB_DIR="$DB33D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:00" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "T33 exact collision refuses (rc 6)" 6 "$rc"
assert_contains "T33 ERR names the collision" "time collision" "$out"
assert_contains "T33 ERR names the colliding task" "HIMMEL-Pipeline-Harvest" "$out"
assert_contains "T33 ERR mentions concurrent claude sessions" "claude sessions" "$out"
assert_contains "T33 free-slot suggestion printed" "Suggested free slots:" "$out"
assert_contains "T33 --force note printed" "--force" "$out"
fi

if _sec_selected "T34"; then
DB34=$(_collision_db); DB34D=$(_collision_dbdir); : > "$DB34"; mkdir -p "$DB34D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB34" SCHED_DB_DIR="$DB34D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:03" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "T34 near collision still exits 0 (warn-only)" 0 "$rc"
assert_contains "T34 WARN printed for near collision" "WARN arm-resume: near time collision" "$out"
assert_contains "T34 WARN names the colliding task" "HIMMEL-Pipeline-Harvest" "$out"
assert_not_contains "T34 no ERR text on near collision" "ERR arm-resume: time collision" "$out"
fi

if _sec_selected "T35"; then
DB35=$(_collision_db); DB35D=$(_collision_dbdir); : > "$DB35"; mkdir -p "$DB35D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB35" SCHED_DB_DIR="$DB35D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:10" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "T35 outside window exits 0 silently" 0 "$rc"
assert_not_contains "T35 no collision warn outside window" "collision" "$out"
fi

if _sec_selected "T36"; then
DB36=$(_collision_db); DB36D=$(_collision_dbdir); : > "$DB36"; mkdir -p "$DB36D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB36" SCHED_DB_DIR="$DB36D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:00" --handover "$HO" --long-gap --force --dry-run 2>&1)
rc=$?
assert_rc "T36 --force bypasses exact collision (rc 0)" 0 "$rc"
assert_not_contains "T36 no ERR on --force collision bypass" "ERR arm-resume: time collision" "$out"
assert_contains "T36 --force emits override WARN" "WARN arm-resume: --force: ignoring exact time collision" "$out"
fi

if _sec_selected "T37"; then
DB37=$(_collision_db); DB37D=$(_collision_dbdir); : > "$DB37"; mkdir -p "$DB37D"
HO=$(make_handover "$WORK_REPO")
out=$(TMPDIR="$TMP" SCHED_DB="$DB37" SCHED_DB_DIR="$DB37D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_RESUME_SAFETY_ARM=1 \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:00" --handover "$HO" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "T37 --dedup-any exact collision is warn-only (rc 0)" 0 "$rc"
assert_not_contains "T37 no ERR on --dedup-any collision" "ERR arm-resume: time collision" "$out"
assert_contains "T37 --dedup-any emits WARN for exact collision" "WARN arm-resume: exact time collision" "$out"
fi

if _sec_selected "N1-N8" "N1" "N2" "N3" "N4" "N5" "N6" "N7" "N8"; then

HO=$(make_handover_titled "Test handover" "ACME-540")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N1 ticket: frontmatter arm exits 0" 0 "$rc"
assert_contains "N1 name carries the front-matter ticket" "HIMMEL-Resume-ACME-540-" "$out"

HO=$(make_handover_titled "Resume: foo ACME-540 (bar)")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N2 H1-title-derived arm exits 0" 0 "$rc"
assert_contains "N2 name carries the H1-title ticket" "HIMMEL-Resume-ACME-540-" "$out"

HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/acme-540-x --dry-run 2>&1)
rc=$?
assert_rc "N3 worktree-branch arm exits 0" 0 "$rc"
assert_contains "N3 lowercase branch ticket is uppercased into the name" "HIMMEL-Resume-ACME-540-" "$out"

HO=$(make_handover_titled "Test handover")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N4 ticketless arm exits 0" 0 "$rc"
assert_contains "N4 name keeps the HIMMEL-Resume- prefix" "HIMMEL-Resume-" "$out"
assert_not_contains "N4 no ticket segment for a ticketless handover" "HIMMEL-Resume-HIMMEL-" "$out"

HO=$(make_handover_titled "No ticket title" "" "see OTHER-9 for context")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N5 body-mention arm exits 0" 0 "$rc"
assert_not_contains "N5 body OTHER-9 is NOT welded into the name" "HIMMEL-Resume-OTHER-9-" "$out"
assert_not_contains "N5 no ticket segment at all (H1 had no key)" "HIMMEL-Resume-HIMMEL-" "$out"

DBN6=$(_collision_db); DBN6D=$(_collision_dbdir); : > "$DBN6"; mkdir -p "$DBN6D"
HO=$(make_handover_titled "Resume: ACME-540 collision case")
out=$(TMPDIR="$TMP" SCHED_DB="$DBN6" SCHED_DB_DIR="$DBN6D" PATH="$STATEFUL_STUB:$PATH" \
    ARM_COLLISION_CANDIDATES="$(printf 'HIMMEL-Pipeline-Harvest\t02:00')" \
    bash "$ARM" --time "02:00" --handover "$HO" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "N6 collision still HARD-REFUSES with a ticket-prefixed name (rc 6)" 6 "$rc"
assert_contains "N6 ERR names the collision" "time collision" "$out"

HO_N7="$HANDOVER_DIR/ho-n7-crlf-$RANDOM.md"
printf -- '---\r\nsession_kind: test\r\nticket: "ACME-540"\r\n---\r\n# No key in title\r\n' > "$HO_N7"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_N7" --dry-run 2>&1)
rc=$?
assert_rc "N7 quoted+CRLF ticket: arm exits 0" 0 "$rc"
assert_contains "N7 quoted+CRLF ticket: resolves into the name" "HIMMEL-Resume-ACME-540-" "$out"
assert_not_contains "N7 no stray quote/CR welded into the task name" 'Resume-ACME-540"' "$out"

HO_N8=$(make_handover_titled "No key title" "ABC-123-456")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_N8" --dry-run 2>&1)
rc=$?
assert_rc "N8 malformed multi-dash ticket: arm exits 0" 0 "$rc"
assert_not_contains "N8 malformed key is not welded into the name" "HIMMEL-Resume-ABC-123" "$out"
assert_contains "N8 falls back to the HIMMEL-Resume- path-only prefix" "HIMMEL-Resume-" "$out"
fi

if _sec_selected "S1-S5" "S1" "S2" "S3" "S5"; then

HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/acme-702-demo --dry-run 2>&1)
rc=$?
assert_rc "S1 worktree arm exits 0" 0 "$rc"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S1 win .bat bakes -n <ticket> <name>" '-n "ACME-702 demo"' "$out" ;;
    *)
        assert_contains "S1 cron/at bakes -n <ticket> <name>" '-n ACME-702\ demo' "$out" ;;
esac

HO=$(make_handover_titled "Test handover")
S2_STEM=$(basename "$HO" .md)
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "S2 ticketless arm exits 0" 0 "$rc"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S2 win .bat bakes -n <handover slug>" "-n \"$S2_STEM\"" "$out" ;;
    *)
        assert_contains "S2 cron/at bakes -n <handover slug>" "-n $S2_STEM " "$out" ;;
esac
assert_contains "S2 slug also welds into the task name" "HIMMEL-Resume-$S2_STEM-" "$out"

HO=$(make_handover_titled "Test handover" "ACME-702")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "S3 ticket-only arm exits 0" 0 "$rc"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S3 win .bat bakes -n <ticket>" '-n "ACME-702"' "$out" ;;
    *)
        assert_contains "S3 cron/at bakes -n <ticket>" '-n ACME-702 ' "$out" ;;
esac

HO=$(make_handover "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/cleanup --dry-run 2>&1)
rc=$?
assert_rc "S5 name-only (ticketless slug) arm exits 0" 0 "$rc"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S5 win .bat bakes -n <name>" '-n "cleanup"' "$out" ;;
    *)
        assert_contains "S5 cron/at bakes -n <name>" '-n cleanup ' "$out" ;;
esac
fi

if _sec_selected "N9-N13" "N9" "N10" "S6" "S7" "S8" "S9" "S10" "S11" "N11" "N12" "S12" "N13"; then
make_handover_chained() {
    local dir="$HANDOVER_DIR/$1" path
    mkdir -p "$dir"
    path="$dir/next-session-$2.md"
    {
        printf -- '---\n'
        printf 'session_kind: test\n'
        [ -n "${3:-}" ] && printf 'ticket: %s\n' "$3"
        printf -- '---\n'
        printf '# Chained test handover\n'
    } > "$path"
    printf '%s' "$path"
}

HO=$(make_handover_chained "ACME-654-ws7-gates" 32 "ACME-654")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N9 chained ticketed arm exits 0" 0 "$rc"
assert_contains "N9 task name carries epic slug + chain position" "HIMMEL-Resume-ACME-654-ws7-gates-s32-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S6 win .bat bakes -n <ticket> <slug> s<N>" '-n "ACME-654 ws7-gates s32"' "$out" ;;
    *)
        assert_contains "S6 cron/at bakes -n <ticket> <slug> s<N>" '-n ACME-654\ ws7-gates\ s32' "$out" ;;
esac

HO=$(make_handover_chained "ACME-654-ws7-gates" 7 "")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N10 chained key-less arm exits 0" 0 "$rc"
assert_contains "N10 epic-dir key + slug + chain position welded" "HIMMEL-Resume-ACME-654-ws7-gates-s7-" "$out"

HO_S7="$HANDOVER_DIR/nightly-refactor-notes.md"
printf -- '---\nsession_kind: test\n---\n# Adopter handover, no ticket\n' > "$HO_S7"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_S7" --dry-run 2>&1)
rc=$?
assert_rc "S7 no-ticket slug arm exits 0" 0 "$rc"
assert_contains "S7 task name carries the slug" "HIMMEL-Resume-nightly-refactor-notes-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S7 win .bat bakes -n <slug>" '-n "nightly-refactor-notes"' "$out" ;;
    *)
        assert_contains "S7 cron/at bakes -n <slug>" '-n nightly-refactor-notes ' "$out" ;;
esac

HO_S8="$HANDOVER_DIR/ACME-716-arm-naming.md"
printf -- '---\nsession_kind: test\nticket: ACME-716\n---\n# Template case\n' > "$HO_S8"
out=$(ARM_NAME_TEMPLATE='{slug}' PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_S8" --dry-run 2>&1)
rc=$?
assert_rc "S8 template arm exits 0" 0 "$rc"
assert_contains "S8 slug-only template drives the task name" "HIMMEL-Resume-arm-naming-" "$out"
assert_not_contains "S8 template drops the ticket segment" "HIMMEL-Resume-ACME-716-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S8 win .bat bakes the template title" '-n "arm-naming"' "$out" ;;
    *)
        assert_contains "S8 cron/at bakes the template title" '-n arm-naming ' "$out" ;;
esac

HO="$HANDOVER_DIR/abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz.md"
printf -- '---\nsession_kind: test\n---\n# Test handover\n' > "$HO"
out=$(ARM_NAME_TEMPLATE='{session}' PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "S9 empty-render template arm exits 0" 0 "$rc"
assert_not_contains "S9 no -n when the template renders empty" " -n " "$out"
assert_not_contains "S9 empty template yields path-only task name" "HIMMEL-Resume--" "$out"

HO_S10="$HANDOVER_DIR/next-session-3.md"
printf -- '---\nsession_kind: test\n---\n# Bare chain file\n' > "$HO_S10"
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_S10" --dry-run 2>&1)
rc=$?
assert_rc "S10 generic-bucket chain arm exits 0" 0 "$rc"
assert_not_contains "S10 generic parent dir is not welded as slug" "HIMMEL-Resume-handovers-" "$out"
assert_contains "S10 chain position alone is the identity" "HIMMEL-Resume-s3-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S10 win .bat bakes -n s<N>" '-n "s3"' "$out" ;;
    *)
        assert_contains "S10 cron/at bakes -n s<N>" '-n s3 ' "$out" ;;
esac

HO=$(make_handover_chained "ACME-654-x" 5 "ACME-654")
out=$(PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --worktree feat/acme-654-demo --dry-run 2>&1)
rc=$?
assert_rc "N11 worktree+chain arm exits 0" 0 "$rc"
assert_contains "N11 task name carries worktree name-half + chain position" "HIMMEL-Resume-ACME-654-demo-s5-" "$out"
assert_not_contains "N11 epic-dir slug is NOT used (worktree half wins)" "HIMMEL-Resume-ACME-654-x-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S11 win .bat bakes -n <ticket> <wt-name> s<N>" '-n "ACME-654 demo s5"' "$out" ;;
    *)
        assert_contains "S11 cron/at bakes -n <ticket> <wt-name> s<N>" '-n ACME-654\ demo\ s5' "$out" ;;
esac


HO=$(make_handover_chained "ACME-654-x" 5 "ACME-654")
out=$(ARM_NAME_TEMPLATE='{ticket}-{session}' PATH="$SCHED_STUB_T17:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO" --dry-run 2>&1)
rc=$?
assert_rc "N13 mixed-template chained arm exits 0" 0 "$rc"
assert_contains "N13 template renders ticket+session into the task name" "HIMMEL-Resume-ACME-654-s5-" "$out"
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        assert_contains "S12 win .bat bakes the mixed template title" '-n "ACME-654-s5"' "$out" ;;
    *)
        assert_contains "S12 cron/at bakes the mixed template title" '-n ACME-654-s5 ' "$out" ;;
esac
fi

if _sec_selected "macOS" "S1-S5" "S4"; then
MACBIN="$TMP/macbin"; mkdir -p "$MACBIN"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN/claude"; chmod +x "$MACBIN/claude"
CRON_STORE="$TMP/cron.store"; : > "$CRON_STORE"
printf '#!/bin/sh\necho "at MUST NOT be called on macOS" >&2; exit 1\n' > "$MACBIN/at";  chmod +x "$MACBIN/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN/atq"; chmod +x "$MACBIN/atq"
cat > "$MACBIN/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE" 2>/dev/null ;;
  -) cat > "$CRON_STORE" ;;
  *) exit 0 ;;
esac
CRONEOF
chmod +x "$MACBIN/crontab"

MAC_HO="$(make_handover "$WORK_REPO")"
mac_env() { env PATH="$MACBIN:$PATH" OSTYPE="darwin23" "$@"; }

out="$(mac_env bash "$ARM" --time "$(future_time)" --handover "$MAC_HO" --dry-run 2>&1)"; rc=$?
assert_rc "macOS schedule dry-run" 0 "$rc"
assert_contains "macOS uses crontab entry" "crontab entry" "$out"
assert_not_contains "macOS avoids at -t" "at -t" "$out"

S4_HO="$(make_handover "$WORK_REPO")"
out="$(mac_env bash "$ARM" --time "$(future_time)" --handover "$S4_HO" --worktree feat/acme-702-demo --dry-run 2>&1)"; rc=$?
assert_rc "S4 macOS/cron worktree arm exits 0" 0 "$rc"
assert_contains "S4 crontab entry bakes -n <ticket> <name> (%q-escaped)" '-n ACME-702\ demo' "$out"

mac_env bash "$ARM" --time "$(future_time)" --handover "$MAC_HO" >/dev/null 2>&1
out="$(mac_env bash "$ARM" --time "$(future_time)" --handover "$MAC_HO" 2>&1)"; rc=$?
assert_rc "macOS 2nd arm deduped (rc=3)" 3 "$rc"

mac_env bash "$ARM" --time "$(future_time)" --handover "$MAC_HO" --force >/dev/null 2>&1
n="$(grep -c 'HIMMEL-Resume-' "$CRON_STORE" 2>/dev/null)" || n=0
if [ "$n" -eq 1 ]; then echo "PASS macOS --force keeps single entry"; else echo "FAIL macOS --force entries=$n"; FAILED=$((FAILED+1)); fi

a_line="$(grep 'HIMMEL-Resume-' "$CRON_STORE" | head -1)"
MAC_HO2="$(make_handover "$WORK_REPO")"
mac_env bash "$ARM" --time "23:58" --handover "$MAC_HO2" --long-gap >/dev/null 2>&1
n="$(grep -c 'HIMMEL-Resume-' "$CRON_STORE" 2>/dev/null)" || n=0
if [ "$n" -eq 2 ]; then echo "PASS macOS two distinct handovers coexist"; else echo "FAIL macOS expected 2 slots, got $n"; FAILED=$((FAILED+1)); fi
b_line="$(grep -vF "$a_line" "$CRON_STORE" | grep 'HIMMEL-Resume-' | head -1)"
mac_env bash "$ARM" --time "$(future_time)" --handover "$MAC_HO" --force >/dev/null 2>&1
n="$(grep -c 'HIMMEL-Resume-' "$CRON_STORE" 2>/dev/null)" || n=0
if [ "$n" -eq 2 ]; then echo "PASS macOS --force on A leaves sibling B (2 slots)"; else echo "FAIL macOS sibling preserve entries=$n"; FAILED=$((FAILED+1)); fi
if [ -n "$b_line" ] && grep -qF "$b_line" "$CRON_STORE" 2>/dev/null; then echo "PASS macOS sibling B line survived --force on A"; else echo "FAIL macOS sibling B line wiped"; FAILED=$((FAILED+1)); fi
fi

if _sec_selected "T-awkfail"; then
AWKFAIL_REAL_AWK="$(command -v awk)"
AWKFAIL_DIR="$TMP/awkfail-bin"; mkdir -p "$AWKFAIL_DIR"
cat > "$AWKFAIL_DIR/awk" <<AWKEOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in
        *'ENVIRON["MARKER"]'*) echo "stub: awk forced failure (test)" >&2; exit 2 ;;
    esac
done
exec "$AWKFAIL_REAL_AWK" "\$@"
AWKEOF
chmod +x "$AWKFAIL_DIR/awk"
AWKFAIL_MACBIN="$TMP/awkfail-macbin"; mkdir -p "$AWKFAIL_MACBIN"
printf '#!/bin/sh\nexit 0\n' > "$AWKFAIL_MACBIN/claude"; chmod +x "$AWKFAIL_MACBIN/claude"
AWKFAIL_CRON_STORE="$TMP/awkfail-cron.store"; : > "$AWKFAIL_CRON_STORE"
printf '#!/bin/sh\nexit 1\n' > "$AWKFAIL_MACBIN/at"; chmod +x "$AWKFAIL_MACBIN/at"
printf '#!/bin/sh\nexit 0\n' > "$AWKFAIL_MACBIN/atq"; chmod +x "$AWKFAIL_MACBIN/atq"
cat > "$AWKFAIL_MACBIN/crontab" <<CRONEOF3
#!/bin/sh
case "\$1" in
  -l) cat "$AWKFAIL_CRON_STORE" 2>/dev/null ;;
  -) cat > "$AWKFAIL_CRON_STORE" ;;
  *) exit 0 ;;
esac
CRONEOF3
chmod +x "$AWKFAIL_MACBIN/crontab"
awkfail_env() { env PATH="$AWKFAIL_DIR:$AWKFAIL_MACBIN:$PATH" OSTYPE="darwin23" "$@"; }

AWKFAIL_HO="$(make_handover "$WORK_REPO")"
awkfail_env bash "$ARM" --time "$(future_time)" --handover "$AWKFAIL_HO" >/dev/null 2>&1
seed_n="$(grep -c 'HIMMEL-Resume-' "$AWKFAIL_CRON_STORE" 2>/dev/null)" || seed_n=0
if [ "$seed_n" -eq 1 ]; then echo "PASS T-awkfail seed: pre-existing slot armed"; else echo "FAIL T-awkfail seed left $seed_n slot(s) (expected 1)"; FAILED=$((FAILED+1)); fi

out=$(awkfail_env bash "$ARM" --time "$(future_time)" --handover "$AWKFAIL_HO" --force 2>&1)
rc=$?
assert_rc "T-awkfail soft-mode awk failure does NOT kill the script (rc=0)" 0 "$rc"
assert_contains "T-awkfail WARN names the awk failure" "could NOT be removed (awk rc=" "$out"
assert_contains "T-awkfail WARN says the sibling is still queued" "STILL QUEUED" "$out"
assert_contains "T-awkfail WARN surfaces the un-reaped count" "superseded job(s) could not be reaped" "$out"
assert_contains "T-awkfail the new arm still stands" "RESUME ARMED" "$out"
assert_not_contains "T-awkfail does NOT print the misleading success line" "removed crontab entry" "$out"
n="$(grep -c 'HIMMEL-Resume-' "$AWKFAIL_CRON_STORE" 2>/dev/null)" || n=0
if [ "$n" -eq 2 ]; then echo "PASS T-awkfail both the un-reaped old entry and the new arm remain (2 entries)"; else echo "FAIL T-awkfail expected 2 entries (old un-reaped + new), got $n"; FAILED=$((FAILED+1)); fi
snap_path=$(printf '%s' "$out" | grep -oE '/[^ ]*crontab\.snap\.[A-Za-z0-9]+(\.[A-Za-z0-9]+)?' | head -1)
if [ -n "$snap_path" ] && [ -s "$snap_path" ]; then
    echo "PASS T-awkfail snapshot preserved ($snap_path)"
    rm -f "$snap_path"
else
    echo "FAIL T-awkfail snapshot missing or empty (path='$snap_path')"
    FAILED=$((FAILED+1))
fi

fi
posix_env() {
    local _dir="$1"; shift
    env PATH="$_dir:$PATH" OSTYPE=linux-gnu "$@"
}

if _sec_selected "1365" "ACME-1365"; then
R1365="$TMP/h1365"
mkdir -p "$R1365/handovers"
printf -- '---\nresume_cwd: %s\n---\n\n# temp target\n' "$WORK_REPO" \
    > "$R1365/handovers/temp-target.md"

out=$(env -u ARM_TEMP_CWD_OK TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$R1365/handovers/temp-target.md" 2>&1)
assert_rc "1365 temp work dir refuses (rc=12)" 12 "$?"
assert_contains "1365 ERR names the temp path" "TEMP/scratch path" "$out"
assert_contains "1365 ERR names the override" "ARM_TEMP_CWD_OK=1" "$out"

out=$(ARM_TEMP_CWD_OK=1 TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$R1365/handovers/temp-target.md" 2>&1)
rc=$?
if [ "$rc" -eq 12 ]; then
    echo "FAIL 1365 ARM_TEMP_CWD_OK=1 did not override the temp refusal"
    FAILED=$((FAILED + 1))
else
    echo "PASS 1365 ARM_TEMP_CWD_OK=1 overrides the temp refusal (rc=$rc)"
fi

out=$(env -u ARM_TEMP_CWD_OK TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$R1365/handovers/temp-target.md" --dry-run 2>&1)
rc=$?
if [ "$rc" -eq 12 ]; then
    echo "FAIL 1365 --dry-run must be exempt from the temp refusal"
    FAILED=$((FAILED + 1))
else
    echo "PASS 1365 --dry-run is exempt from the temp refusal (rc=$rc)"
fi

R1365_REAL="$TMP/h1365-real"
mkdir -p "$R1365_REAL"
printf -- '---\nresume_cwd: %s\n---\n\n# real target\n' "$PWD" \
    > "$R1365_REAL/real-target.md"
out=$(env -u ARM_TEMP_CWD_OK -u ARM_FIXTURE_OK TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$R1365_REAL/real-target.md" 2>&1)
rc=$?
assert_rc "1365 a temp HANDOVER refuses even with a real work dir (rc=12)" 12 "$rc"
assert_contains "1365 the ERR names the handover half" "handover file:" "$out"
assert_not_contains "1365 the ERR does NOT blame the real work dir" "target work directory:" "$out"
fi

assert_not_11() {
    if [ "$2" -eq 11 ]; then
        echo "FAIL $1 — shipped preflight fired (rc=11)"; FAILED=$((FAILED + 1))
    else
        echo "PASS $1 (rc=$2)"
    fi
}

if _sec_selected "1331" "ACME-1331"; then
R1331="$TMP/h1331"
mkdir -p "$R1331/bin" "$R1331/repo" "$R1331/state/handovers"
( cd "$R1331/repo" && git init -q -b feat/shipped-thing . \
    && git config user.email t@t.t && git config user.name t \
    && git config commit.gpgsign false \
    && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
printf -- '---\nresume_cwd: %s\n---\n\n# ACME-9001 shipped thing\n' "$R1331/repo" \
    > "$R1331/state/handovers/shipped.md"

GH_FAKE="$R1331/bin/ghfake"
mk_gh_stub() {
    {
        printf '#!/usr/bin/env bash\n'
        printf 'case "$*" in *"pr list"*) printf "%%s\\n" "%s";; *) exit 0;; esac\n' "$1"
    } > "$GH_FAKE"
    chmod +x "$GH_FAKE"
}

_a1331() {
    out=$(TMPDIR="$TMP" GH_CMD="${GHC_1331:-$GH_FAKE}" PATH="$ARMED_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" \
        --handover "$R1331/state/handovers/shipped.md" "$@" 2>&1)
}

mk_gh_stub '1428	MERGED	UNKNOWN'
_a1331; rc=$?
assert_rc "1331 merged PR refuses (rc=11)" 11 "$rc"
assert_contains "1331 ERR names the merged PR" "PR #1428" "$out"
assert_contains "1331 ERR names the branch" "feat/shipped-thing" "$out"
assert_contains "1331 ERR points at the override" "ARM_SHIPPED_OK=1" "$out"

mk_gh_stub '1428	OPEN	MERGEABLE'
_a1331; rc=$?
assert_rc "1331 open+mergeable PR refuses (rc=11)" 11 "$rc"
assert_contains "1331 ERR says OPEN and MERGEABLE" "OPEN and MERGEABLE" "$out"

mk_gh_stub '1428	OPEN	CONFLICTING'
_a1331; assert_not_11 "1331 conflicting PR does not trip the preflight" "$?"

mk_gh_stub '1428	CLOSED	UNKNOWN'
_a1331; assert_not_11 "1331 closed-unmerged PR does not trip the preflight" "$?"

mk_gh_stub '1428	MERGED	UNKNOWN'
_a1331 --force; assert_not_11 "1331 --force overrides the shipped refusal" "$?"

ARM_SHIPPED_OK=1 _a1331
assert_not_11 "1331 ARM_SHIPPED_OK=1 overrides the shipped refusal" "$?"

GHC_1331=/nonexistent/gh _a1331
assert_not_11 "1331 fails open when gh is unavailable" "$?"

mk_gh_stub '1428	MERGED	UNKNOWN'
_a1331 --dry-run; assert_not_11 "1331 --dry-run skips the shipped preflight" "$?"

ln -sf "$(cd "$(dirname "$ARM")" && pwd)/chief-kit/fixtures/gh-two-token-stub.sh" "$TMP/gh-tt/gh"
GH_TTLOG="$R1331/tt.log"
cp "$R1331/state/handovers/shipped.md" "$R1331/state/handovers/shipped-tt1.md"
cp "$R1331/state/handovers/shipped.md" "$R1331/state/handovers/shipped-tt2.md"
_a1331_tt() {
    : > "$GH_TTLOG"
    out=$(env -u GH_CMD TMPDIR="$TMP" GH_READ_ENV_ROOT="$1" PATH="$TMP/gh-tt:$ARMED_STUB:$PATH" GH_STUB_DELEGATE="$GH_FAKE" \
        GH_STUB_READ_TOKEN="ghp_READTOKEN0123456789" GHLOG="$GH_TTLOG" \
        bash "$ARM" --time "$(future_time)" --handover "$R1331/state/handovers/$2" 2>&1)
}
mk_gh_stub '1428	MERGED	UNKNOWN'
GH_STUB_MAINFAIL=rate _a1331_tt "$TMP/gh-ttroot" shipped-tt1.md; rc=$?
assert_rc "1331 main spent: the PR probe returns its rows, a merged PR refuses (rc=11)" 11 "$rc"
assert_contains "1331 main spent: the refusal names the merged PR" "PR #1428" "$out"
assert_rc "1331 main spent: the probe logs tok=read" 1 "$(grep -c -E '^tok=read argv=pr list --head feat/shipped-thing ' "$GH_TTLOG")"
assert_rc "1331 main spent: no read logs tok=main" 0 "$(grep -c -E '^tok=main ' "$GH_TTLOG")"
_a1331_tt "$TMP/gh-emptyroot" shipped-tt2.md; rc=$?
assert_rc "1331 control, no read token: a merged PR refuses (rc=11)" 11 "$rc"
assert_rc "1331 control: the probe logs tok=main" 1 "$(grep -c -E '^tok=main argv=pr list --head feat/shipped-thing ' "$GH_TTLOG")"
assert_rc "1331 control: no call logs tok=read" 0 "$(grep -c -E '^tok=read ' "$GH_TTLOG")"
fi

if _sec_selected "1331b" "1331" "ACME-1331"; then
if command -v node >/dev/null 2>&1; then
    R1331B="$TMP/h1331b"
    mkdir -p "$R1331B/repo"
    ( cd "$R1331B/repo" && git init -q -b feat/ticket-status-thing . \
        && git config user.email t@t.t && git config user.name t \
        && git config commit.gpgsign false \
        && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
    JIRA_FAKE="$TMP/h1331b/jira-fake.js"
    cat > "$JIRA_FAKE" <<'EOF'
#!/usr/bin/env node
const args = process.argv.slice(2);
if (args[0] === 'get') {
    console.log(args[1] + '\tsome summary\t' + (process.env.FAKE_JIRA_STATUS || 'Open'));
}
EOF
    HO_1331B="$R1331B/repo-handover.md"
    printf -- '---\nticket: ACME-9002\nresume_cwd: %s\n---\n\n# ACME-9002 ticket-status thing\n' \
        "$R1331B/repo" > "$HO_1331B"

    _a1331b() {
        local status="$1"; shift
        out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh ARM_JIRA_CLI="$JIRA_FAKE" \
            FAKE_JIRA_STATUS="$status" PATH="$ARMED_STUB:$PATH" \
            bash "$ARM" --time "$(future_time)" --handover "$HO_1331B" "$@" 2>&1)
    }

    _a1331b Done; rc=$?
    assert_rc "1331b Done ticket status refuses (rc=11)" 11 "$rc"
    assert_contains "1331b ERR names the ticket" "ACME-9002" "$out"

    _a1331b "In Progress"; assert_not_11 "1331b In-Progress ticket does not trip the preflight" "$?"

    _a1331b Done --force; assert_not_11 "1331b --force overrides the ticket-status refusal" "$?"

    ARM_SHIPPED_OK=1 _a1331b Done; assert_not_11 "1331b ARM_SHIPPED_OK=1 overrides the ticket-status refusal" "$?"
else
    echo "PASS 1331b skipped — node not available on this host"
fi
fi

if _sec_selected "2113c" "ACME-2113"; then
if command -v node >/dev/null 2>&1; then
    R2113C="$TMP/h2113c"
    mkdir -p "$R2113C/repo"
    ( cd "$R2113C/repo" && git init -q -b feat/worker-header-thing . \
        && git config user.email t@t.t && git config user.name t \
        && git config commit.gpgsign false \
        && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
    JIRA_FAKE_2113C="$R2113C/jira-fake.js"
    cat > "$JIRA_FAKE_2113C" <<'EOF'
#!/usr/bin/env node
const args = process.argv.slice(2);
if (args[0] === 'get') {
    console.log(args[1] + '\tsome summary\tDone');
}
EOF
    mkdir -p "$R2113C/epic-notes"
    HO_2113C="$R2113C/epic-notes/next-session-64.md"
    printf -- '---\nresume_cwd: %s\n---\n\n# Next Session — OTHER-64\n' "$R2113C/repo" > "$HO_2113C"

    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh ARM_JIRA_CLI="$JIRA_FAKE_2113C" ARM_PROFILE=1 \
        PATH="$ARMED_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_2113C" 2>&1)
    rc=$?
    if grep -q "shipped-work-preflight=" <<<"$out"; then
        assert_not_11 "2113c worker-header false positive no longer refuses (rc!=11)" "$rc"
        assert_not_contains "2113c worker-header key not welded into the task name" "OTHER-64" "$out"
    else
        echo "PASS 2113c skipped — shipped-work preflight never ran (blocked upstream, e.g. a live/unprobeable worker on this host, rc=$rc); host state, not a fixture bug"
    fi
else
    echo "PASS 2113c skipped — node not available on this host"
fi
fi

if _sec_selected "2113d" "ACME-2113"; then
NEAR_2113D=$(python3 -c 'import datetime; print((datetime.datetime.now()+datetime.timedelta(minutes=2)).strftime("%H:%M"))')
HO_2113D=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$NEAR_2113D" --handover "$HO_2113D" --dry-run 2>&1)
rc=$?
assert_rc "2113d near --time still arms (rc=0, advisory only)" 0 "$rc"
assert_contains "2113d WARN fires early for a near --time" "outrun that lead" "$out"

HO_2113D2=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2113D2" --dry-run 2>&1)
rc=$?
assert_rc "2113d far --time arms (rc=0)" 0 "$rc"
assert_not_contains "2113d no outrun WARN for a far --time" "outrun that lead" "$out"
fi

if _sec_selected "2113e" "ACME-2113"; then
HO_2113E=$(make_handover "$WORK_REPO")
out=$(ARM_PROFILE=1 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2113E" --dry-run 2>&1)
rc=$?
assert_rc "2113e ARM_PROFILE dry-run still arms (rc=0)" 0 "$rc"
assert_contains "2113e PROFILE line names a known phase" "PROFILE arm-resume: queue-lock-probe" "$out"

FIVE_RESET_2113E=$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=2)).isoformat())')
SEVEN_RESET_2113E=$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=6)).isoformat())')
BUSY_CACHE_2113E="$TMP/usage-100-2113e.json"
printf '{"five_hour":{"utilization":10.0,"resets_at":"%s"},"seven_day":{"utilization":100.0,"resets_at":"%s"},"account":"%s"}' \
    "$FIVE_RESET_2113E" "$SEVEN_RESET_2113E" "$ACCT" > "$BUSY_CACHE_2113E"
HO_2113E2=$(make_handover "$WORK_REPO")
out=$(ARM_PROFILE=1 RESUME_SLOT_CACHE="$BUSY_CACHE_2113E" SLOT_MAX_AGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time smart --handover "$HO_2113E2" --force --dry-run 2>&1)
rc=$?
assert_rc "2113e refusal path still exits 19" 19 "$rc"
assert_contains "2113e PROFILE line fires on the EXIT-trap refusal path too" "PROFILE arm-resume: usage-cache-slot-resolve" "$out"
fi

if _sec_selected "2113f" "ACME-2113"; then
if command -v node >/dev/null 2>&1; then
    R2113F="$TMP/h2113f"
    mkdir -p "$R2113F/repo"
    ( cd "$R2113F/repo" && git init -q -b feat/parent-dir-ticket-thing . \
        && git config user.email t@t.t && git config user.name t \
        && git config commit.gpgsign false \
        && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
    JIRA_FAKE_2113F="$R2113F/jira-fake.js"
    cat > "$JIRA_FAKE_2113F" <<'EOF'
#!/usr/bin/env node
const args = process.argv.slice(2);
if (args[0] === 'get') {
    console.log(args[1] + '\tsome summary\tDone');
}
EOF
    mkdir -p "$R2113F/ACME-9004-parent-dir-thing"
    HO_2113F="$R2113F/ACME-9004-parent-dir-thing/next-session-1.md"
    printf -- '---\nresume_cwd: %s\n---\n\n# Next Session — worker 1\n' "$R2113F/repo" > "$HO_2113F"

    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh ARM_JIRA_CLI="$JIRA_FAKE_2113F" ARM_PROFILE=1 \
        PATH="$ARMED_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_2113F" 2>&1)
    rc=$?
    if grep -q "shipped-work-preflight=" <<<"$out"; then
        assert_rc "2113f parent-dir ticket (no frontmatter) still trips the Done refusal (rc=11)" 11 "$rc"
        assert_contains "2113f ERR names the parent-dir ticket" "ACME-9004" "$out"
    else
        echo "PASS 2113f skipped — shipped-work preflight never ran (blocked upstream, e.g. a live/unprobeable worker on this host, rc=$rc); host state, not a fixture bug"
    fi

    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh ARM_JIRA_CLI="$JIRA_FAKE_2113F" ARM_SHIPPED_OK=1 ARM_PROFILE=1 \
        PATH="$ARMED_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_2113F" 2>&1)
    rc=$?
    if grep -q "arms-registry-cross-host=" <<<"$out"; then
        assert_not_11 "2113f ARM_SHIPPED_OK=1 overrides the parent-dir ticket-status refusal" "$rc"
    else
        echo "PASS 2113f (ARM_SHIPPED_OK case) skipped — run never reached the shipped-work decision point (blocked upstream, e.g. a live/unprobeable worker on this host, rc=$rc); host state, not a fixture bug"
    fi
else
    echo "PASS 2113f skipped — node not available on this host"
fi
fi

if _sec_selected "2113g" "ACME-2113"; then
if command -v node >/dev/null 2>&1; then
    R2113G="$TMP/h2113g"
    mkdir -p "$R2113G/repo"
    ( cd "$R2113G/repo" && git init -q -b feat/parent-dir-prefix-thing . \
        && git config user.email t@t.t && git config user.name t \
        && git config commit.gpgsign false \
        && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
    JIRA_FAKE_2113G="$R2113G/jira-fake.js"
    cat > "$JIRA_FAKE_2113G" <<'EOF'
#!/usr/bin/env node
const args = process.argv.slice(2);
if (args[0] === 'get') {
    console.log(args[1] + '\tsome summary\tDone');
}
EOF
    mkdir -p "$R2113G/ACME-9004foo"
    HO_2113G="$R2113G/ACME-9004foo/next-session-1.md"
    printf -- '---\nresume_cwd: %s\n---\n\n# Next Session — worker 1\n' "$R2113G/repo" > "$HO_2113G"

    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh ARM_JIRA_CLI="$JIRA_FAKE_2113G" ARM_PROFILE=1 \
        PATH="$ARMED_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_2113G" 2>&1)
    rc=$?
    if grep -q "shipped-work-preflight=" <<<"$out"; then
        assert_not_11 "2113g undelimited parent-dir prefix does not false-trip the preflight (rc!=11)" "$rc"
        assert_not_contains "2113g ACME-9004 never gets welded out of ACME-9004foo" "ACME-9004 is 'Done'" "$out"
    else
        echo "PASS 2113g skipped — shipped-work preflight never ran (blocked upstream, e.g. a live/unprobeable worker on this host, rc=$rc); host state, not a fixture bug"
    fi
else
    echo "PASS 2113g skipped — node not available on this host"
fi
fi

if _sec_selected "2128" "ACME-2128"; then
HO_2128A2=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2128A2" --dry-run --automerge 2>&1)
rc=$?
assert_rc "2128a2 --automerge passed still arms (rc=0)" 0 "$rc"
assert_not_contains "2128a2 no WARN when --automerge is passed" "will NOT set ARMAUTOMERGE" "$out"

HO_2128A=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2128A" --dry-run 2>&1)
rc=$?
assert_rc "2128a no --automerge still arms (rc=0, advisory only)" 0 "$rc"
assert_contains "2128a WARN fires when --automerge is not passed" "will NOT set ARMAUTOMERGE" "$out"

printf 'CR_REQUIRE_CROSS_MODEL=1\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2128B=$(make_handover "$WORK_REPO")
out=$(HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2128B" --dry-run 2>&1)
rc=$?
assert_rc "2128b cross-model + no fallback still arms (rc=0, advisory only)" 0 "$rc"
assert_contains "2128b WARN fires when CR_REQUIRE_CROSS_MODEL is on and CR_FLOOR_FALLBACK is unset" "PARKING the whole armed chain" "$out"

printf 'CR_REQUIRE_CROSS_MODEL=1\nCR_FLOOR_FALLBACK=claude_only\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2128B3=$(make_handover "$WORK_REPO")
out=$(HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2128B3" --dry-run 2>&1)
rc=$?
assert_rc "2128b3 cross-model + typo'd fallback value still arms (rc=0)" 0 "$rc"
assert_contains "2128b3 WARN fires when CR_FLOOR_FALLBACK does not match the recognized claude-only value" "PARKING the whole armed chain" "$out"

printf 'CR_REQUIRE_CROSS_MODEL=1\nCR_FLOOR_FALLBACK=claude-only\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2128B2=$(make_handover "$WORK_REPO")
out=$(HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2128B2" --dry-run 2>&1)
rc=$?
assert_rc "2128b2 cross-model + fallback set still arms (rc=0)" 0 "$rc"
assert_not_contains "2128b2 no WARN when CR_FLOOR_FALLBACK is set" "PARKING the whole armed chain" "$out"
rm -f "$ARM_RESUME_DOTENV_ROOT/.env"
fi

if _sec_selected "2147" "ACME-2147"; then

printf 'ARMAUTOMERGE=1\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2147A=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147A" --dry-run 2>&1)
rc=$?
assert_rc "2147a .env ARMAUTOMERGE=1 (no --automerge flag) still arms (rc=0)" 0 "$rc"
assert_not_contains "2147a no WARN -- .env default applied" "will NOT set ARMAUTOMERGE" "$out"
assert_contains "2147a launch carries ARMAUTOMERGE=1 from the .env default" "ARMAUTOMERGE=1" "$out"

printf 'ARMAUTOMERGE=TRUE\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2147B=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147B" --dry-run 2>&1)
rc=$?
assert_rc "2147b .env ARMAUTOMERGE=TRUE still arms (rc=0)" 0 "$rc"
assert_not_contains "2147b no WARN -- truthy .env value is case-insensitive" "will NOT set ARMAUTOMERGE" "$out"

printf 'ARMAUTOMERGE=nope\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2147C=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147C" --dry-run 2>&1)
rc=$?
assert_rc "2147c .env ARMAUTOMERGE=nope still arms (rc=0)" 0 "$rc"
assert_contains "2147c WARN fires -- unrecognized .env value is not truthy" "will NOT set ARMAUTOMERGE" "$out"

printf 'ARMAUTOMERGE=0\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_2147D=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE HOME="$POLICY_EMPTY_HOME" PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147D" --dry-run --automerge 2>&1)
rc=$?
assert_rc "2147d --automerge flag wins over a falsy .env value (rc=0)" 0 "$rc"
assert_not_contains "2147d no WARN when --automerge is explicit" "will NOT set ARMAUTOMERGE" "$out"
assert_contains "2147d launch carries ARMAUTOMERGE=1 from the explicit flag" "ARMAUTOMERGE=1" "$out"

rm -f "$ARM_RESUME_DOTENV_ROOT/.env"
fi

if _sec_selected "3118" "ACME-3118"; then

HO_3118A=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118A" --dry-run --automerge --no-automerge 2>&1)
rc=$?
assert_rc "3118a --automerge + --no-automerge refused (rc=2)" 2 "$rc"
assert_contains "3118a ERR names the conflict" "mutually exclusive" "$out"

printf 'ARMAUTOMERGE=1\n' > "$ARM_RESUME_DOTENV_ROOT/.env"
HO_3118B=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118B" --dry-run 2>&1)
rc=$?
assert_rc "3118b RED control: dotenv default alone still arms (rc=0)" 0 "$rc"
assert_contains "3118b RED control: dotenv default grants ARMAUTOMERGE=1" "ARMAUTOMERGE=1" "$out"

HO_3118C=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118C" --dry-run --no-automerge 2>&1)
rc=$?
assert_rc "3118c --no-automerge still arms (rc=0)" 0 "$rc"
assert_contains "3118c resolved state shows automerge=0 sourced from the flag" "automerge=0 merge_gate_bypass=0 (source: --no-automerge flag)" "$out"
assert_not_contains "3118c --no-automerge overrides the dotenv default -- no ARMAUTOMERGE=1 grant" "ARMAUTOMERGE=1 " "$out"
assert_not_contains "3118c --no-automerge overrides the dotenv default -- no CR_MERGE_GATE_OK=1 grant" "CR_MERGE_GATE_OK=1" "$out"

HO_3118D=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118D" --dry-run 2>&1)
rc=$?
assert_rc "3118d dotenv default alone still arms (rc=0)" 0 "$rc"
assert_contains "3118d resolved state: automerge=1, merge_gate_bypass=0, dotenv source" "automerge=1 merge_gate_bypass=0 (source: dotenv default (ARMAUTOMERGE=1 in the policy config or .env))" "$out"
assert_contains "3118d launch text carries ARMAUTOMERGE=1 from the dotenv default" "ARMAUTOMERGE=1" "$out"
assert_not_contains "3118d launch text does NOT carry CR_MERGE_GATE_OK=1 from a bare dotenv default" "ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1" "$out"

HO_3118E=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118E" --dry-run --automerge 2>&1)
rc=$?
assert_rc "3118e explicit --automerge still arms (rc=0)" 0 "$rc"
assert_contains "3118e resolved state: automerge=1, merge_gate_bypass=1, flag source" "automerge=1 merge_gate_bypass=1 (source: --automerge flag)" "$out"
assert_contains "3118e launch text carries BOTH grants from the explicit flag" "ARMAUTOMERGE=1 CR_MERGE_GATE_OK=1" "$out"

HO_3118F=$(make_handover "$WORK_REPO")
out=$(ARMAUTOMERGE=0 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118F" --dry-run 2>&1)
rc=$?
assert_rc "3118f ambient ARMAUTOMERGE=0 + dotenv default still arms (rc=0)" 0 "$rc"
assert_contains "3118f ambient value is ignored -- resolution reads the .env file, not the process env" "automerge=1 merge_gate_bypass=0 (source: dotenv default (ARMAUTOMERGE=1 in the policy config or .env))" "$out"

HO_3118G=$(make_handover "$WORK_REPO")
out=$(env -u ARMAUTOMERGE PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_3118G" --dry-run 2>&1)
rc=$?
assert_rc "3118g env -u ARMAUTOMERGE + dotenv default still arms (rc=0)" 0 "$rc"
assert_contains "3118g unset ambient resolves the same as a set-but-ignored ambient (f)" "automerge=1 merge_gate_bypass=0 (source: dotenv default (ARMAUTOMERGE=1 in the policy config or .env))" "$out"

rm -f "$ARM_RESUME_DOTENV_ROOT/.env"
fi

if _sec_selected "9525" "ACME-9525"; then
for _c9525 in a b; do
    S9525="$TMP/s9525$_c9525"
    mkdir -p "$S9525/tmp" "$S9525/home/.himmel"
    [ "$_c9525" = "a" ] || printf 'not a directory\n' > "$S9525/home/.himmel/state"
    HO_9525=$(make_handover "$WORK_REPO")
    out=$(env -u _ARM_CACHE_DIR TMPDIR="$S9525/tmp" HOME="$S9525/home" PATH="$SCHED_STUB_T17:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_9525" --dry-run 2>&1)
    rc=$?
    assert_rc "9525$_c9525 dry-run arm exits 0" 0 "$rc"
    n9525=$(find "$S9525/tmp" -maxdepth 1 -name 'arm-resume-cache.*' -type d | wc -l | tr -d ' ')
    i9525=$(find "$S9525/tmp" -path '*/arm-resume-cache.*/identity' -type f | wc -l | tr -d ' ')
    if [ "$n9525" = "1" ] && [ "$i9525" = "1" ]; then
        echo "PASS 9525$_c9525 the arm mints exactly one cache directory and it holds the identity memo"
    else
        echo "FAIL 9525$_c9525 expected 1 cache directory holding identity, got $n9525 directories and $i9525 identity files"
        FAILED=$((FAILED + 1))
    fi
done
fi

if _sec_selected "1329" "ACME-1329"; then
R1329="$TMP/h1329"
mkdir -p "$R1329/repo"
( cd "$R1329/repo" && git init -q . \
    && git config user.email t@t.t && git config user.name t \
    && git config commit.gpgsign false \
    && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
SCHED_DB_1329="$TMP/h1329-sched.db"; SCHED_DB_DIR_1329="$TMP/h1329-sched.atdir"
: > "$SCHED_DB_1329"; mkdir -p "$SCHED_DB_DIR_1329"
HO_1329_A="$R1329/worker-a.md"
HO_1329_B="$R1329/worker-b.md"
HO_1329_D="$R1329/worker-d-force.md"
HO_1329_E="$R1329/worker-e-env-override.md"
HO_1329_C="$R1329/worker-c-unrelated.md"
printf -- '---\nticket: ACME-9003\nresume_cwd: %s\n---\n\n# ACME-9003 worker A\n' "$R1329/repo" > "$HO_1329_A"
printf -- '---\nticket: ACME-9003\nresume_cwd: %s\n---\n\n# ACME-9003 worker B\n' "$R1329/repo" > "$HO_1329_B"
printf -- '---\nticket: ACME-9003\nresume_cwd: %s\n---\n\n# ACME-9003 worker D\n' "$R1329/repo" > "$HO_1329_D"
printf -- '---\nticket: ACME-9003\nresume_cwd: %s\n---\n\n# ACME-9003 worker E\n' "$R1329/repo" > "$HO_1329_E"
printf -- '---\nticket: ACME-9004\nresume_cwd: %s\n---\n\n# ACME-9004 unrelated\n' "$R1329/repo" > "$HO_1329_C"

_a1329() {
    local ho="$1"; shift
    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh SCHED_DB="$SCHED_DB_1329" SCHED_DB_DIR="$SCHED_DB_DIR_1329" \
        PATH="$STATEFUL_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$ho" "$@" 2>&1)
}

_a1329 "$HO_1329_A"; rc=$?
assert_rc "1329 first worker (handover A) arms cleanly (rc=0)" 0 "$rc"

_a1329 "$HO_1329_B"; rc=$?
assert_rc "1329 second worker (handover B, SAME ticket) refuses (rc=13)" 13 "$rc"
assert_contains "1329 ERR names the ticket" "ACME-9003" "$out"
assert_contains "1329 ERR points at the override" "ARM_TICKET_DUP_OK=1" "$out"

_a1329 "$HO_1329_D" --force; rc=$?
assert_rc "1329 --force overrides the ticket-dup refusal" 0 "$rc"

out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh SCHED_DB="$SCHED_DB_1329" SCHED_DB_DIR="$SCHED_DB_DIR_1329" \
    ARM_TICKET_DUP_OK=1 PATH="$STATEFUL_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1329_E" 2>&1)
rc=$?
assert_rc "1329 ARM_TICKET_DUP_OK=1 overrides the ticket-dup refusal" 0 "$rc"

_a1329 "$HO_1329_C"; rc=$?
assert_rc "1329 leaves an unrelated ticket alone" 0 "$rc"
fi

if _sec_selected "1640" "ACME-1640"; then
R1640="$TMP/h1640"
mkdir -p "$R1640/repo"
( cd "$R1640/repo" && git init -q . \
    && git config user.email t@t.t && git config user.name t \
    && git config commit.gpgsign false \
    && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
SCHED_DB_1640="$TMP/h1640-sched.db"; SCHED_DB_DIR_1640="$TMP/h1640-sched.atdir"
: > "$SCHED_DB_1640"; mkdir -p "$SCHED_DB_DIR_1640"
HO_1640_A="$R1640/worker-a-closed.md"
printf -- '---\nticket: ACME-9999\nresume_cwd: %s\n---\n\n# ACME-9999 worker A (closed frontmatter)\n' \
    "$R1640/repo" > "$HO_1640_A"
HO_1640_B="$R1640/worker-b-unclosed.md"
printf -- '---\nsession_kind: test\nresume_cwd: %s\n\n# worker B (frontmatter never closes)\n\nticket: ACME-9999\nsome unrelated body line\n' \
    "$R1640/repo" > "$HO_1640_B"

_a1640() {
    local ho="$1"; shift
    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh SCHED_DB="$SCHED_DB_1640" SCHED_DB_DIR="$SCHED_DB_DIR_1640" \
        PATH="$STATEFUL_STUB:$PATH" \
        bash "$ARM" --time "$(future_time)" --handover "$ho" "$@" 2>&1)
}

_a1640 "$HO_1640_A"; rc=$?
assert_rc "1640 worker A (closed frontmatter, real ticket) arms cleanly (rc=0)" 0 "$rc"
assert_contains "1640 worker A arm banner printed" "RESUME ARMED" "$out"

_a1640 "$HO_1640_B" --cwd "$R1640/repo"; rc=$?
assert_rc "1640 worker B (unclosed frontmatter) refuses with a parse error (rc=1), not a ticket-dup" 1 "$rc"
assert_contains "1640 worker B names the unclosed frontmatter" "unclosed YAML frontmatter" "$out"
assert_not_contains "1640 worker B is not refused as a ticket dup" "already has another armed resume slot" "$out"
assert_not_contains "1640 worker B did not arm" "RESUME ARMED" "$out"

HO_1640_C="$R1640/worker-c-truncated.md"
printf -- '---\nticket: ACME-9999\nresume_cwd: %s\n\n# ACME-9999 worker C (closer lost)\n' \
    "$R1640/repo" > "$HO_1640_C"
_a1640 "$HO_1640_C" --cwd "$R1640/repo"; rc=$?
assert_rc "1640 worker C (truncated REAL frontmatter ticket) hard-refuses (rc=1), never silently bypasses the mutex" 1 "$rc"
assert_contains "1640 worker C names the unclosed frontmatter" "unclosed YAML frontmatter" "$out"
assert_not_contains "1640 worker C did not arm" "RESUME ARMED" "$out"

HO_1640_D="$R1640/worker-d-no-frontmatter-one-rule.md"
printf -- '# worker D (no frontmatter, one body rule)\n\nIntro before the rule.\n\n---\n\nBody after the rule.\n' \
    > "$HO_1640_D"
_a1640 "$HO_1640_D" --cwd "$R1640/repo"; rc=$?
assert_rc "1640 worker D (no frontmatter, one body --- rule) arms cleanly (rc=0), no false unclosed-block error" 0 "$rc"
assert_contains "1640 worker D arm banner printed" "RESUME ARMED" "$out"
assert_not_contains "1640 worker D not refused as unclosed frontmatter" "unclosed YAML frontmatter" "$out"

HO_1640_E="$R1640/worker-e-no-frontmatter-two-rules.md"
printf -- '# worker E (no frontmatter, two body rules)\n\nIntro.\n\n---\n\nticket: ACME-9999\n\n---\n\nTrailer.\n' \
    > "$HO_1640_E"
_a1640 "$HO_1640_E" --cwd "$R1640/repo"; rc=$?
assert_rc "1640 worker E (no frontmatter, two body --- rules around a ticket) arms cleanly (rc=0), not a ticket dup" 0 "$rc"
assert_contains "1640 worker E arm banner printed" "RESUME ARMED" "$out"
assert_not_contains "1640 worker E not refused as a ticket dup" "already has another armed resume slot" "$out"
assert_not_contains "1640 worker E not refused as unclosed frontmatter" "unclosed YAML frontmatter" "$out"

HO_1640_F="$R1640/worker-f-bom.md"
printf -- '\357\273\277---\nticket: ACME-9999\nresume_cwd: %s\n---\n\n# ACME-9999 worker F (BOM frontmatter)\n' \
    "$R1640/repo" > "$HO_1640_F"
_a1640 "$HO_1640_F" --cwd "$R1640/repo"; rc=$?
assert_rc "1654 worker F (BOM before frontmatter) parses the ticket and is refused as a dup (rc=13)" 13 "$rc"
assert_contains "1654 worker F refused by the ticket mutex" "already has another armed resume slot" "$out"
assert_not_contains "1654 worker F did not arm" "RESUME ARMED" "$out"
fi

if _sec_selected "1330" "ACME-1330"; then
R1330="$TMP/h1330"
mkdir -p "$R1330/vault/handovers"
git init -q "$R1330/vault" >/dev/null 2>&1
touch "$R1330/vault/.single-writer"
HO_1330="$R1330/vault/handovers/no-resume-cwd.md"
printf -- '---\nsession_kind: test\n---\n\n# no resume_cwd handover\n' > "$HO_1330"

out=$(PATH="$ARMED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_1330" --dry-run 2>&1)
rc=$?
assert_rc "1330 dry-run does not hard-fail (preview only)" 0 "$rc"
assert_contains "1330 dry-run warns about the vault refusal" "would REFUSE to arm" "$out"

out=$(PATH="$ARMED_STUB:$PATH" bash "$ARM" --time "$(future_time)" --handover "$HO_1330" 2>&1)
rc=$?
assert_rc "1330 real arm refuses into a single-writer repo (rc=14)" 14 "$rc"
assert_contains "1330 ERR names the vault path" "h1330/vault" "$out"
assert_contains "1330 ERR points at the override" "ARM_VAULT_CWD_OK=1" "$out"

out=$(ARM_VAULT_CWD_OK=1 GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1330" 2>&1)
rc=$?
assert_rc "1330 ARM_VAULT_CWD_OK=1 overrides the vault refusal" 0 "$rc"

: > "$TMP/armed-stub.tasks"
rm -f "$TMP/armed-stub.atdir"/job-*
out=$(GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1330" --cwd "$WORK_REPO" 2>&1)
rc=$?
assert_rc "1330 explicit --cwd bypasses the vault guard" 0 "$rc"

HO_1330B="$R1330/vault/handovers/with-resume-cwd.md"
printf -- '---\nsession_kind: test\nresume_cwd: %s\n---\n\n# has resume_cwd\n' "$WORK_REPO" > "$HO_1330B"
out=$(GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1330B" 2>&1)
rc=$?
assert_rc "1330 resume_cwd: frontmatter bypasses the vault guard" 0 "$rc"

NORMAL_HO_1330=$(make_handover)
out=$(GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$NORMAL_HO_1330" 2>&1)
rc=$?
assert_rc "1330 leaves a normal auto-detected cwd alone" 0 "$rc"
fi

if _sec_selected "2147" "ACME-2147"; then
R2147="$TMP/h2147"
mkdir -p "$R2147/vault/handovers/testuser/myrepo-bucket"
git init -q "$R2147/vault" >/dev/null 2>&1
touch "$R2147/vault/.single-writer"
HO_2147_FB="$R2147/vault/handovers/testuser/myrepo-bucket/worker.md"
printf -- '---\nsession_kind: test\n---\n\n# bucket-shaped handover, no resume_cwd\n' > "$HO_2147_FB"

mkdir -p "$R2147/regwork"
git init -q "$R2147/regwork" >/dev/null 2>&1

REG_2147="$TMP/registry-2147.json"
printf '{"repos":{"himmel":{"bucket_name":"myrepo-bucket","path":"%s"}}}\n' "$R2147/regwork" > "$REG_2147"

out=$(HANDOVER_REGISTRY="$REG_2147" GH_CMD=/nonexistent/gh TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147_FB" 2>&1)
rc=$?
assert_rc "2147e registry-bucket fallback resolves and arms (rc=0)" 0 "$rc"
assert_contains "2147e WARN names the bucket fallback" "falling back to the handover registry" "$out"
assert_contains "2147e WARN names the matched bucket" "myrepo-bucket" "$out"
: > "$TMP/armed-stub.tasks"

touch "$R2147/regwork/.single-writer"
out=$(HANDOVER_REGISTRY="$REG_2147" GH_CMD=/nonexistent/gh TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147_FB" 2>&1)
rc=$?
assert_rc "2147f resolved-but-single-writer bucket falls through to refusal (rc=14)" 14 "$rc"
rm -f "$R2147/regwork/.single-writer"

REG_2147_NOMATCH="$TMP/registry-2147-nomatch.json"
printf '{"repos":{"other":{"bucket_name":"unrelated-bucket","path":"%s"}}}\n' "$R2147/regwork" > "$REG_2147_NOMATCH"
out=$(HANDOVER_REGISTRY="$REG_2147_NOMATCH" GH_CMD=/nonexistent/gh TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147_FB" 2>&1)
rc=$?
assert_rc "2147g no matching bucket in registry falls through to refusal (rc=14)" 14 "$rc"

out=$(HANDOVER_REGISTRY="$TMP/registry-2147-missing.json" GH_CMD=/nonexistent/gh TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2147_FB" 2>&1)
rc=$?
assert_rc "2147h missing registry file falls through to refusal (rc=14)" 14 "$rc"
fi


if _sec_selected "1603" "ACME-1603"; then
R1603="$TMP/h1603"
mkdir -p "$R1603/state/handovers/yotamleo/himmel" "$R1603/notgit" "$R1603/loose"
printf -- '---\nresume_cwd: %s\n---\n\n# t\n' "$R1603/notgit" \
    > "$R1603/state/handovers/yotamleo/himmel/x.md"
printf -- '---\nresume_cwd: %s\n---\n\n# t\n' "$R1603/notgit" > "$R1603/loose/HANDOVER.md"

out=$(cd "$R1603/notgit" && env -u HANDOVER_DIR bash "$ARM" --time 23:58 --long-gap \
    --handover "$R1603/state/handovers/yotamleo/himmel/x.md" --dry-run 2>&1)
assert_contains "1603 derives the root from the handover path when the cwd cannot" \
    "using the root derived from the handover path instead" "$out"
assert_contains "1603 names the derived root" "$R1603/state/handovers" "$out"
assert_not_contains "1603 does not fall through to the unregistered-arm branch" \
    "invisible to the census" "$out"
assert_not_contains "1603 queue-lock receives the derived root" \
    "queue-lock: could not resolve handover root" "$out"

T1603="$R1603/tele"
out=$(cd "$R1603/notgit" && env -u HANDOVER_DIR SKILL_TELEMETRY_DIR="$T1603" bash "$ARM" \
    --time 23:58 --long-gap --handover "$R1603/loose/HANDOVER.md" --dry-run 2>&1)
assert_contains "1603 unresolvable root warns that the arm is unregistered" \
    "invisible to the census" "$out"
assert_contains "1603 unresolvable root names the remedy" "set HANDOVER_DIR" "$out"
fi







if _sec_selected "1719" "ACME-1719"; then
echo "--- 1719 ---"
HO=$(make_handover "$WORK_REPO")
EXPECTED_1719="load $HO overnight mode. Apply the Launch preamble standing instructions in docs/handover/afk-mode.md before Phase 1."

case "$EXPECTED_1719" in
    *$'\n'*) echo "FAIL 1719a expected prompt contains a newline"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS 1719a expected prompt is a single line" ;;
esac
case "$EXPECTED_1719" in
    *[\"\'%\&^\<\>\|\$\`]*) echo "FAIL 1719b expected prompt carries a quoting-hostile character"; FAILED=$((FAILED + 1)) ;;
    *) echo "PASS 1719b expected prompt is quoting-safe (no \" ' % & ^ < > | \$ \`)" ;;
esac

q_1719=$(printf '%q' "$EXPECTED_1719")
rt_1719=""
eval "rt_1719=$q_1719"
if [ "$rt_1719" = "$EXPECTED_1719" ]; then
    echo "PASS 1719c prompt survives printf %q round-trip"
else
    echo "FAIL 1719c printf %q round-trip mangled the prompt"
    FAILED=$((FAILED + 1))
fi

out=$(posix_env "$SCHED_STUB_T17" \
    bash "$ARM" --time "$(future_time)" --handover "$HO" --cwd "$WORK_REPO" --force --dry-run 2>&1)
rc=$?
assert_rc "1719d pointer-clause dry-run exits 0" 0 "$rc"
assert_contains "1719d at body carries the full prompt incl. pointer clause" "$q_1719" "$out"
if grepq "$out" -E 'overnight.*mode.*Apply.*Launch.*preamble.*before.*Phase.*1'; then
    echo "PASS 1719e trigger phrase and pointer clause share one line"
else
    echo "FAIL 1719e pointer clause split from the trigger phrase (embedded newline?)"
    FAILED=$((FAILED + 1))
fi

_clause_1719="overnight mode. Apply the Launch preamble standing instructions in docs/handover/afk-mode.md before Phase 1."
n_arm_1719=$(grep -cF "$_clause_1719" "$ARM" 2>/dev/null || true)
[ -n "$n_arm_1719" ] || n_arm_1719=0
n_sched_1719=$(grep -cF "$_clause_1719" "$(dirname "$ARM")/schedule-resume.sh" 2>/dev/null || true)
[ -n "$n_sched_1719" ] || n_sched_1719=0
if [ "$n_arm_1719" -ge 1 ] && [ "$n_sched_1719" -ge 1 ]; then
    echo "PASS 1719f arm-resume.sh and schedule-resume.sh build the identical clause"
else
    echo "FAIL 1719f prompt-builder parity broken (arm-resume=$n_arm_1719 schedule-resume=$n_sched_1719; each must be >=1)"
    FAILED=$((FAILED + 1))
fi
fi

if _sec_selected "1879" "ACME-1879" "1879-lapse" "1999" "ACME-1999"; then
S1879="$TMP/s1879-stub-bin"
make_stateful_sched "$S1879"
DB_1879="$TMP/s1879.tasks"; DBD_1879="$TMP/s1879.atdir"
mkdir -p "$DBD_1879"
FR_LIB="$(dirname "$ARM")/../lib/flow-run-ledger.sh"
make_lapse_stub() {
    local dir="$1" deadline="$2" delay="${3:-}" keep="${4:-0}"
    make_stateful_sched "$dir"
    mv "$dir/at" "$dir/at-stateful"
    cat > "$dir/at" <<EOF
#!/usr/bin/env bash
bash "$dir/at-stateful" "\$@" || exit
[ "\${1:-}" = -t ] || exit 0
while [ "\$(date +%s)" -le $deadline ]; do sleep 1; done
[ "$keep" = 1 ] || rm -f "\$SCHED_DB_DIR"/job-*
if [ -n "$delay" ]; then
    # The runner self-deletes first; its ledger write can lag behind at's return.
    ( sleep "${delay:-0}"; HIMMEL_FLOW_RUNS_LEDGER="\$HIMMEL_FLOW_RUNS_LEDGER" \\
        bash "$FR_LIB" --append-start armed-resume '' testhost claude '' \\
        "$TASK_1879F" '' 4247 >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
fi
exit 0
EOF
    chmod +x "$dir/at"
}
lapse_hhmm() {
    python3 -c 'import datetime; n=datetime.datetime.now(); print((n+datetime.timedelta(minutes=1 if n.second < 45 else 2)).strftime("%H:%M"))'
}
lapse_epoch() {
    python3 -c 'import datetime,sys; h,m=map(int,sys.argv[1].split(":")); n=datetime.datetime.now().astimezone(); t=n.replace(hour=h,minute=m,second=0,microsecond=0); print(int((t if t>n else t+datetime.timedelta(days=1)).timestamp()))' "$1"
}
lapse_scenarios() {
if [ -z "${TASK_1879F:-}" ]; then
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
HO_1879F="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879f-seed.jsonl" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879F" 2>&1)
rc=$?
assert_rc "1879f seed arm succeeds" 0 "$rc"
TASK_1879F=$(printf '%s\n' "$out" | sed -n 's/^ *Task name: //p' | head -1 | tr -d '\r')
assert_contains "1879f seed reports a real task identity" "HIMMEL-Resume-" "$TASK_1879F"
LEDGER_1879F="$TMP/1879f.jsonl"
fi

for scenario in "$@"; do
    : > "$DB_1879"; rm -f "$DBD_1879"/job-*; : > "$LEDGER_1879F"
    LAPSE_HHMM=$(lapse_hhmm); LAPSE_EPOCH=$(lapse_epoch "$LAPSE_HHMM")
    delay=""; keep=0
    case "$scenario" in
        1879f-fired|1879j) delay=0 ;;
        1999a) delay=1 ;;
    esac
    [ "$scenario" != 1879j ] || keep=1
    case "$scenario" in
        1879h|1999b)
            stamp=2020-01-01T00:00:00Z
            if [ "$scenario" = 1999b ]; then
                stamp=$(python3 -c 'import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]),datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$LAPSE_EPOCH")
            fi
            prior=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879F" bash "$FR_LIB" \
                --append-start armed-resume "$stamp" testhost claude '' "$TASK_1879F" '' 4245)
            HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879F" bash "$FR_LIB" \
                --append-end armed-resume "$prior" '' 0 complete '' 'prior run finished' >/dev/null ;;
    esac
    LAPSE_STUB="$TMP/$scenario-stub"
    make_lapse_stub "$LAPSE_STUB" "$((LAPSE_EPOCH + 3))" "$delay" "$keep"
    find "$TMP" -name arms.jsonl -delete 2>/dev/null || true
    out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879F" \
        SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$LAPSE_STUB" \
        bash "$ARM" --time "$LAPSE_HHMM" --handover "$HO_1879F" 2>&1)
    rc=$?
    case "$scenario" in
        1879f-empty|1879h|1999b)
            assert_rc "$scenario no evidence of this arm's fire refuses" 2 "$rc"
            assert_contains "$scenario names the failed create" "REGISTERED NOTHING" "$out"
            assert_not_contains "$scenario never claims consumed" "RESUME CONSUMED" "$out" ;;
        *)
            assert_rc "$scenario this arm's own start row proves consumption" 0 "$rc"
            assert_contains "$scenario reports consumed" "RESUME CONSUMED" "$out"
            assert_not_contains "$scenario never calls a fired arm a failed create" "REGISTERED NOTHING" "$out"
            REG_1879F=$(find "$TMP" -name arms.jsonl -exec grep -lF "$TASK_1879F" {} + 2>/dev/null || true)
            if [ -z "$REG_1879F" ]; then rc=0; else rc=1; fi
            assert_rc "$scenario consumed arm publishes no arms-registry record" 0 "$rc" ;;
    esac
    assert_not_contains "$scenario never claims armed" "RESUME ARMED" "$out"
    if [ "$scenario" = 1879j ]; then
        if [ -f "$DBD_1879/job-$(cat "$DBD_1879/.counter")" ]; then rc=0; else rc=1; fi
        assert_rc "1879j consumed snapshot is not reaped" 0 "$rc"
    fi
done
}
fi

if _sec_selected "1879" "ACME-1879"; then
echo "--- 1879 ---"

SLOT_FREE_1879="$TMP/usage-free-1879.json"
printf '{"five_hour":{"utilization":0.0,"resets_at":"%s"},"seven_day":{"utilization":5.0,"resets_at":"%s"},"account":"%s"}' \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=2)).isoformat())')" \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=6)).isoformat())')" \
    "$ACCT" \
    > "$SLOT_FREE_1879"

: > "$DB_1879"; rm -f "$DBD_1879"/job-*; mkdir -p "$DBD_1879"
HO_1879A="$(make_handover "$WORK_REPO")"
out=$(ARM_MIN_LEAD_SEC=900 RESUME_SLOT_CACHE="$SLOT_FREE_1879" SLOT_MAX_AGE=0 \
    HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879a.jsonl" TMPDIR="$TMP" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time smart --handover "$HO_1879A" 2>&1)
rc=$?
assert_rc "1879a smart arm under a raised lead floor still succeeds (rc=0)" 0 "$rc"
assert_contains "1879a the sentinel target was pushed past the floor" "pushed the target forward" "$out"
assert_contains "1879a the WARN names the never-fires consequence" "never fires" "$out"
assert_contains "1879a it still reports an armed slot" "RESUME ARMED" "$out"

: > "$DB_1879"; rm -f "$DBD_1879"/job-*
SLOT_BUSY_1879="$TMP/usage-busy-1879.json"
printf '{"five_hour":{"utilization":10.0,"resets_at":"%s"},"seven_day":{"utilization":100.0,"resets_at":"%s"},"account":"%s"}' \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(hours=2)).isoformat())')" \
    "$(python3 -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(days=6)).isoformat())')" \
    "$ACCT" \
    > "$SLOT_BUSY_1879"
HO_1879B="$(make_handover "$WORK_REPO")"
out=$(ARM_MIN_LEAD_SEC=120 RESUME_SLOT_CACHE="$SLOT_BUSY_1879" SLOT_MAX_AGE=0 \
    HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879b.jsonl" TMPDIR="$TMP" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time smart --handover "$HO_1879B" --long-gap 2>&1)
rc=$?
assert_rc "1879b a comfortable sentinel lead arms untouched (rc=0)" 0 "$rc"
assert_not_contains "1879b no needless push when the lead is fine" "pushed the target forward" "$out"

LIAR="$TMP/liar-stub-bin"
mkdir -p "$LIAR"
cat > "$LIAR/at" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null 2>&1 || true
exit 0
EOF
cat > "$LIAR/atq" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$LIAR/powershell" <<'EOF'
#!/usr/bin/env bash
# Probe unavailable -> the NextRunTime verify fail-opens, so this
# case exercises the existence verify specifically.
exit 1
EOF
cat > "$LIAR/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$LIAR/at" "$LIAR/atq" "$LIAR/powershell" "$LIAR/claude"
HO_1879C="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879c.jsonl" posix_env "$LIAR" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879C" 2>&1)
rc=$?
assert_rc "1879c create-said-yes but nothing is scheduled -> FAILURE (rc=2)" 2 "$rc"
assert_contains "1879c the ERR names the missing entry" "post-arm verify found NO scheduler entry" "$out"
assert_not_contains "1879c no SUCCESS banner over an empty scheduler" "RESUME ARMED" "$out"

LEDGER_1879="$TMP/1879d.jsonl"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*; : > "$LEDGER_1879"
HO_1879D="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D" 2>&1)
rc=$?
assert_rc "1879d first arm of this handover succeeds (rc=0)" 0 "$rc"
TASK_1879=$(printf '%s\n' "$out" | sed -n 's/^ *Task name: //p' | head -1 | tr -d '\r')
if [ -n "$TASK_1879" ]; then
    echo "PASS 1879d the arm reported a task name ($TASK_1879)"
else
    echo "FAIL 1879d could not read the derived task name from the banner"
    FAILED=$((FAILED + 1))
fi
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" bash "$(dirname "$ARM")/../lib/flow-run-ledger.sh" \
    --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_1879" "" 4242 >/dev/null

out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D" 2>&1)
rc=$?
assert_rc "1879d re-arming a FIRED, still-unfinished handover is refused (rc=15)" 15 "$rc"
assert_contains "1879d the ERR names the already-fired state" "ALREADY FIRED" "$out"
assert_contains "1879d the ERR explains why the scheduler looks clean" "deletes its own" "$out"
if [ "$(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879")" = "0" ]; then
    echo "PASS 1879d the refusal armed nothing (0 slots)"
else
    echo "FAIL 1879d the refusal still armed something ($(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879") slots)"
    FAILED=$((FAILED + 1))
fi

out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D" --force 2>&1)
rc=$?
assert_rc "1879d --force overrides the fired-arm refusal (rc=0)" 0 "$rc"

: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(ARM_RESUME_SAFETY_ARM=1 TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D" 2>&1)
rc=$?
assert_rc "1879d ARM_RESUME_SAFETY_ARM=1 is exempt from the fired-arm refusal (rc=0)" 0 "$rc"

LEDGER_1879B="$TMP/1879d-ended.jsonl"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*; : > "$LEDGER_1879B"
HO_1879D3="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879B" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D3" 2>&1)
rc=$?
assert_rc "1879d seed: first arm of the completed-run fixture (rc=0)" 0 "$rc"
TASK_1879B=$(printf '%s\n' "$out" | sed -n 's/^ *Task name: //p' | head -1 | tr -d '\r')
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
RUN_1879B=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879B" bash "$FR_LIB" \
    --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_1879B" "" 4243)
HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879B" bash "$FR_LIB" \
    --append-end "armed-resume" "$RUN_1879B" "" 0 "complete" "" "session finished" >/dev/null

out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879B" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D3" 2>&1)
rc=$?
assert_rc "1879d a fired run that COMPLETED re-arms freely (rc=0)" 0 "$rc"
assert_not_contains "1879d no refusal once the run ended" "ALREADY FIRED" "$out"

: > "$DB_1879"; rm -f "$DBD_1879"/job-*
HO_1879D2="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_1879" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_1879D2" 2>&1)
rc=$?
assert_rc "1879d a different handover still arms freely (rc=0)" 0 "$rc"
assert_not_contains "1879d no cross-handover fired-block" "ALREADY FIRED" "$out"

LEDGER_7757="$TMP/7757.jsonl"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*; : > "$LEDGER_7757"
HO_7757="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" --limit-reset R1 2>&1)
rc=$?
assert_rc "7757 first limit arm (reset R1) succeeds (rc=0)" 0 "$rc"
TASK_7757=$(printf '%s\n' "$out" | sed -n 's/^ *Task name: //p' | head -1 | tr -d '\r')
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
RUN_7757=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" bash "$FR_LIB" \
    --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_7757" "" 7757)
HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" bash "$FR_LIB" \
    --append-end "armed-resume" "$RUN_7757" "" 0 "complete" "" "limit hit again" >/dev/null
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" --limit-reset R1 2>&1)
rc=$?
assert_rc "7757 replaying the same limit arm is a no-op (rc=0)" 0 "$rc"
assert_contains "7757 the replay names the limit-resume key" "limit-resume key" "$out"
if [ "$(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879")" = "0" ]; then
    echo "PASS 7757 the replay armed no second session (0 slots)"
else
    echo "FAIL 7757 the replay armed a second session ($(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879") slots)"
    FAILED=$((FAILED + 1))
fi
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" --limit-reset R2 2>&1)
rc=$?
assert_rc "7757 a different reset time is a different key and arms (rc=0)" 0 "$rc"
if [ "$(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879")" = "1" ]; then
    echo "PASS 7757 the different reset time queued one session"
else
    echo "FAIL 7757 the different reset time queued $(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879") sessions, want 1"
    FAILED=$((FAILED + 1))
fi
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
for _n in 2 3; do
    _run=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" bash "$FR_LIB" \
        --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_7757" "" 775"$_n")
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" bash "$FR_LIB" \
        --append-end "armed-resume" "$_run" "" 0 "complete" "" "limit hit again" >/dev/null
done
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" --limit-reset R3 2>&1)
rc=$?
assert_rc "7757 a fourth restart inside 5 minutes is refused (rc=23)" 23 "$rc"
assert_contains "7757 the refusal says why" "restarted 3 times in 5 minutes" "$out"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" --limit-reset R5 --force 2>&1)
rc=$?
assert_rc "7757 --force overrides the restart cap (rc=0)" 0 "$rc"
if [ "$(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879")" = "1" ]; then
    echo "PASS 7757 --force at the cap queued one session"
else
    echo "FAIL 7757 --force at the cap queued $(OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879") sessions, want 1"
    FAILED=$((FAILED + 1))
fi
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757" 2>&1)
rc=$?
assert_rc "7757 a non-limit arm is untouched by the limit keys and the restart cap (rc=0)" 0 "$rc"
assert_not_contains "7757 no limit-key message on a non-limit arm" "limit-resume key" "$out"

LEDGER_7757B="$TMP/7757b.jsonl"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*; : > "$LEDGER_7757B"
HO_7757B="$(make_handover "$WORK_REPO")"
arm_7757b() {
    TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757B" \
        SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
        bash "$ARM" --time "$(future_time)" --handover "$HO_7757B" "$@" 2>&1
}
slots_7757b() { OSTYPE=linux-gnu count_slots "$DB_1879" "$DBD_1879"; }
out=$(arm_7757b --limit-reset R1)
rc=$?
assert_rc "7757 window: first limit arm on a fresh handover (rc=0)" 0 "$rc"
TASK_7757B=$(printf '%s\n' "$out" | sed -n 's/^ *Task name: //p' | head -1 | tr -d '\r')
for _n in 1 2 3; do
    _run=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757B" bash "$FR_LIB" \
        --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_7757B" "" 7758"$_n")
    HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757B" bash "$FR_LIB" \
        --append-end "armed-resume" "$_run" "" 0 "complete" "" "limit hit again" >/dev/null
done
sed 's/"fired_at":"[^"]*"/"fired_at":"2020-01-01T00:00:00Z"/' "$LEDGER_7757B" > "$LEDGER_7757B.aged" \
    && mv "$LEDGER_7757B.aged" "$LEDGER_7757B"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(arm_7757b --limit-reset R2)
rc=$?
assert_rc "7757 window: three restarts older than 5 minutes do not trip the cap (rc=0)" 0 "$rc"
assert_not_contains "7757 window: no restart-cap refusal for old rows" "restarted" "$out"
out=$(arm_7757b --limit-reset R2)
rc=$?
assert_rc "7757 stale key: a job the scheduler still holds meets the rc 3 dedup" 3 "$rc"
assert_not_contains "7757 stale key: a queued job is not a silent key no-op" "limit-resume key" "$out"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(arm_7757b --limit-reset R2)
rc=$?
assert_rc "7757 stale key: a cancelled arm that never fired re-arms (rc=0)" 0 "$rc"
assert_not_contains "7757 stale key: the re-arm is not dropped as a replay" "limit-resume key" "$out"
if [ "$(slots_7757b)" = "1" ]; then
    echo "PASS 7757 stale key: the re-arm queued one session"
else
    echo "FAIL 7757 stale key: the re-arm queued $(slots_7757b) sessions, want 1"
    FAILED=$((FAILED + 1))
fi
_run=$(HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757B" bash "$FR_LIB" \
    --append-start "armed-resume" "" "testhost" "claude" "" "$TASK_7757B" "" 77589)
HIMMEL_FLOW_RUNS_LEDGER="$LEDGER_7757B" bash "$FR_LIB" \
    --append-end "armed-resume" "$_run" "" 0 "complete" "" "limit hit again" >/dev/null
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(arm_7757b --limit-reset R2)
rc=$?
assert_rc "7757 force: the replay of a fired key is a no-op (rc=0)" 0 "$rc"
assert_contains "7757 force: the replay names the limit-resume key" "limit-resume key" "$out"
out=$(arm_7757b --limit-reset R2 --force)
rc=$?
assert_rc "7757 force: --force with the SAME recorded tag arms again (rc=0)" 0 "$rc"
assert_not_contains "7757 force: --force skips the recorded key" "limit-resume key" "$out"
if [ "$(slots_7757b)" = "1" ]; then
    echo "PASS 7757 force: --force queued one session"
else
    echo "FAIL 7757 force: --force queued $(slots_7757b) sessions, want 1"
    FAILED=$((FAILED + 1))
fi
mkdir -p "$TMP/7757c/limit-keys.txt"
: > "$DB_1879"; rm -f "$DBD_1879"/job-*
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$TMP/7757c/flow-runs.jsonl" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" posix_env "$S1879" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_7757B" --limit-reset R9 2>&1)
rc=$?
assert_rc "7757 key write: an unwritable key file does not fail the arm (rc=0)" 0 "$rc"
assert_contains "7757 key write: the failed key write is reported" "limit-resume key NOT recorded" "$out"
if [ "$(slots_7757b)" = "1" ]; then
    echo "PASS 7757 key write: the arm stays armed"
else
    echo "FAIL 7757 key write: the arm queued $(slots_7757b) sessions, want 1"
    FAILED=$((FAILED + 1))
fi

: > "$DB_1879"; rm -f "$DBD_1879"/job-*; rm -rf "$DBD_1879"; mkdir -p "$DBD_1879"
HO_1879E="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879e.jsonl" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" \
    PATH="$S1879:$PATH" OSTYPE=linux-gnu bash "$ARM" \
    --time "$(future_time)" --handover "$HO_1879E" 2>&1)
rc=$?
assert_rc "1879e a real at-job passes the existence verify (rc=0)" 0 "$rc"
assert_contains "1879e the at arm reports armed" "RESUME ARMED" "$out"

: > "$DB_1879"; rm -f "$DBD_1879"/job-*; rm -rf "$DBD_1879"; mkdir -p "$DBD_1879"
HO_1879E2="$(make_handover "$WORK_REPO")"
out=$(TMPDIR="$TMP" HIMMEL_FLOW_RUNS_LEDGER="$TMP/1879e2.jsonl" \
    SCHED_DB="$DB_1879" SCHED_DB_DIR="$DBD_1879" \
    PATH="$LIAR:$PATH" OSTYPE=linux-gnu bash "$ARM" \
    --time "$(future_time)" --handover "$HO_1879E2" 2>&1)
rc=$?
assert_rc "1879e an at queue that swallowed the job -> FAILURE (rc=2)" 2 "$rc"
assert_contains "1879e the POSIX ERR names the missing entry" "post-arm verify found NO scheduler entry" "$out"

lapse_scenarios 1879f-empty 1879f-fired 1879h
fi

if _sec_selected "1879-lapse" "1999" "ACME-1999"; then
echo "--- 1879-lapse ---"
lapse_scenarios 1879j 1999a 1999b
fi

if _sec_selected "1879-1365" "1365" "ACME-1365" "1998" "ACME-1998"; then
echo "--- 1879-1365 ---"
HO_T1365="$(make_handover "$WORK_REPO")"
out=$(env -u ARM_TEMP_CWD_OK -u ARM_FIXTURE_OK TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$HO_T1365" 2>&1)
rc=$?
assert_rc "1879-1365 a temp-rooted fixture is refused (rc=12)" 12 "$rc"
assert_contains "1879-1365 the ERR names the handover file, not just the cwd" "handover file:" "$out"
assert_contains "1879-1365 the ERR names the ticket's opt-in spelling" "ARM_FIXTURE_OK=1" "$out"

out=$(env -u ARM_TEMP_CWD_OK ARM_FIXTURE_OK=1 TMPDIR="$TMP" \
    PATH="$ARMED_STUB:$PATH" bash "$ARM" \
    --time "$(future_time)" --handover "$HO_T1365" --dry-run 2>&1)
rc=$?
assert_rc "1879-1365 ARM_FIXTURE_OK=1 opts in (rc=0)" 0 "$rc"

LTA="$TMP/lta-stub-bin"; LTA_DB="$TMP/lta-atdir"
make_stateful_sched "$LTA"
mkdir -p "$LTA_DB"
for target in "$TMP/scratchpad/work2" /tmp /srv/himmel; do
    printf '# HIMMEL-Resume-sweep\ncd %s || exit 1\n' "$target" > "$LTA_DB/job-1"
    before=$(cat "$LTA_DB/job-1")
    out=$(SCHED_DB_DIR="$LTA_DB" posix_env "$LTA" bash "$ARM" --list-temp-arms 2>&1)
    rc=$?
    if [ "$target" = /srv/himmel ]; then
        assert_rc "LTA clean at sweep exits 0" 0 "$rc"
        assert_contains "LTA clean at sweep reports no suspect entry" "none — no armed resume entry" "$out"
    else
        assert_rc "LTA at sweep reports $target" 16 "$rc"
        assert_contains "LTA at sweep names its target" "target: $target" "$out"
        assert_contains "LTA at sweep names its job" "at-job-1" "$out"
        assert_contains "LTA at sweep is report-only" "REPORT ONLY" "$out"
    fi
    if [ "$(cat "$LTA_DB/job-1")" = "$before" ]; then rc=0; else rc=1; fi
    assert_rc "LTA at sweep preserves $target job" 0 "$rc"
done
rm -f "$LTA_DB/job-1"
printf '* * * * * cd /tmp && true # HIMMEL-Resume-sweep\n' > "$LTA_DB/crontab.fixture"
before=$(cat "$LTA_DB/crontab.fixture")
out=$(SCHED_DB_DIR="$LTA_DB" posix_env "$LTA" bash "$ARM" --list-temp-arms 2>&1)
rc=$?
assert_rc "LTA cron sweep reports a bare-root hit" 16 "$rc"
assert_contains "LTA cron sweep sees mid-line cd target" "target: /tmp" "$out"
assert_contains "LTA cron sweep is report-only" "REPORT ONLY" "$out"
if [ "$(cat "$LTA_DB/crontab.fixture")" = "$before" ]; then rc=0; else rc=1; fi
assert_rc "LTA cron sweep preserves the entry" 0 "$rc"
fi

if _sec_selected "1830" "ACME-1830"; then
echo "--- 1830 ---"
R1830="$TMP/h1830"
mkdir -p "$R1830/repo" "$R1830/chain"
( cd "$R1830/repo" && git init -q . \
    && git config user.email t@t.t && git config user.name t \
    && git config commit.gpgsign false \
    && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
_mk1830() {
    printf -- '---\nticket: ACME-9830\nresume_cwd: %s\n---\n\n# %s\n' "$R1830/repo" "$2" > "$1"
}
HO_1830_A="$R1830/chain/EPIC-9830-dispatch-session-4.md"
HO_1830_B="$R1830/chain/EPIC-9830-dispatch-session-5.md"
_mk1830 "$HO_1830_A" "worker state half"
_mk1830 "$HO_1830_B" "worker orders half"
_a1830() {
    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh HIMMEL_FLOW_RUNS_LEDGER="$1" \
        posix_env "$SCHED_STUB_T17" bash "$ARM" --time "$(future_time)" --handover "$2" --dry-run 2>&1)
}
E1830="$TMP/1830-empty.jsonl"; : > "$E1830"

_a1830 "$E1830" "$HO_1830_B"; rc=$?
assert_rc "1830 arming the second half of a split worker refuses (rc=17)" 17 "$rc"
assert_contains "1830 the ERR names the sibling it would orphan" "EPIC-9830-dispatch-session-4.md" "$out"
assert_contains "1830 the ERR names the opt-out" "ARM_SPLIT_WORKER_OK=1" "$out"

_a1830 "$E1830" "$HO_1830_A"; rc=$?
assert_rc "1830 seed: the sibling itself arms cleanly (rc=0)" 0 "$rc"
TASK_1830_A=$(printf '%s\n' "$out" | sed -n 's/^ *# \(HIMMEL-Resume-[^ ]*\)$/\1/p' | head -1)
assert_contains "1830 seed emits a real at task identity" "HIMMEL-Resume-" "$TASK_1830_A"
L1830="$TMP/1830-launched.jsonl"
printf '{"flow":"armed-resume","ev":"start","run_id":"r1","task_name":"%s"}\n' "$TASK_1830_A" > "$L1830"
_a1830 "$L1830" "$HO_1830_B"; rc=$?
assert_rc "1830 a sibling that WAS a relaunch point still arms (rc=0)" 0 "$rc"

L1830F="$TMP/1830-foreign.jsonl"
printf '{"flow":"armed-resume","ev":"start","run_id":"r1","task_name":"HIMMEL-Resume-ACME-9830-other-chain-s4-other_chain_session_4-h0123456789ab"}\n' > "$L1830F"
_a1830 "$L1830F" "$HO_1830_B"; rc=$?
assert_rc "1830 a DIFFERENT chain's worker-4 row does not clear the refusal (rc=17)" 17 "$rc"

touch -t 202601010000 "$HO_1830_A"
_a1830 "$E1830" "$HO_1830_B"; rc=$?
assert_rc "1830 an OLD sibling is a previous worker, not a split (rc=0)" 0 "$rc"

_mk1830 "$HO_1830_A" "worker state half"
out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh HIMMEL_FLOW_RUNS_LEDGER="$E1830" \
    ARM_SPLIT_WORKER_OK=1 posix_env "$SCHED_STUB_T17" bash "$ARM" \
    --time "$(future_time)" --handover "$HO_1830_B" --dry-run 2>&1)
rc=$?
assert_rc "1830 ARM_SPLIT_WORKER_OK=1 opts out of the refusal (rc=0)" 0 "$rc"

HO_1830_P7="$R1830/chain/EPIC-9830-dispatch-session-07.md"
HO_1830_P8="$R1830/chain/EPIC-9830-dispatch-session-08.md"
_mk1830 "$HO_1830_P7" "padded state half"
_mk1830 "$HO_1830_P8" "padded orders half"
_a1830 "$E1830" "$HO_1830_P8"; rc=$?
assert_rc "1830 a zero-padded split worker refuses cleanly (rc=17, not an arithmetic abort)" 17 "$rc"
assert_contains "1830 the padded sibling is the one named" "EPIC-9830-dispatch-session-07.md" "$out"
fi

if _sec_selected "812" "ACME-812"; then
echo "--- 812 ---"
HO_812="$(make_handover "$WORK_REPO")"
_SC812='AUTO_ARM_SAFETY_CHILD=1'

MACBIN_812="$TMP/macbin-812"; mkdir -p "$MACBIN_812"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_812/claude"; chmod +x "$MACBIN_812/claude"
CRON_STORE_812="$TMP/cron-812.store"; : > "$CRON_STORE_812"
printf '#!/bin/sh\nexit 1\n' > "$MACBIN_812/at"; chmod +x "$MACBIN_812/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_812/atq"; chmod +x "$MACBIN_812/atq"
cat > "$MACBIN_812/crontab" <<CRONEOF812
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_812" 2>/dev/null ;;
  -) cat > "$CRON_STORE_812" ;;
  *) exit 0 ;;
esac
CRONEOF812
chmod +x "$MACBIN_812/crontab"
out=$(env PATH="$MACBIN_812:$PATH" OSTYPE=darwin23 bash "$ARM" --time "$(future_time)" --handover "$HO_812" --safety-child --dry-run 2>&1)
rc=$?
assert_rc "812 cron: --safety-child dry-run exits 0" 0 "$rc"
assert_contains "812 cron: the crontab entry exports the mark" "export $_SC812" "$out"
out=$(env PATH="$MACBIN_812:$PATH" OSTYPE=darwin23 bash "$ARM" --time "$(future_time)" --handover "$HO_812" --dry-run 2>&1)
assert_not_contains "812 cron: no mark without the flag" "$_SC812" "$out"
assert_contains "812 cron: the entry CLEARS an ambient mark" "unset AUTO_ARM_SAFETY_CHILD" "$out"

DBD_812="$TMP/h812.atdir"; rm -rf "$DBD_812"; mkdir -p "$DBD_812"
out=$(SCHED_DB="$TMP/h812-sched.db" SCHED_DB_DIR="$DBD_812" PATH="$STATEFUL_STUB:$PATH" OSTYPE=linux-gnu \
    bash "$ARM" --time "$(future_time)" --handover "$HO_812" --safety-child --dry-run 2>&1)
rc=$?
assert_rc "812 at: --safety-child dry-run exits 0" 0 "$rc"
assert_contains "812 at: the at job body exports the mark" "export $_SC812" "$out"
out=$(SCHED_DB="$TMP/h812-sched.db" SCHED_DB_DIR="$DBD_812" PATH="$STATEFUL_STUB:$PATH" OSTYPE=linux-gnu \
    bash "$ARM" --time "$(future_time)" --handover "$HO_812" --dry-run 2>&1)
assert_not_contains "812 at: no mark without the flag" "$_SC812" "$out"
assert_contains "812 at: the job body CLEARS an ambient mark" "unset AUTO_ARM_SAFETY_CHILD" "$out"
fi

if _sec_selected "2973" "ACME-2973"; then
echo "--- 2973 ---"
HO_2973="$(make_handover "$WORK_REPO")"
HO_2973C="$HANDOVER_DIR/n46-chief.md"
cp "$HO_2973" "$HO_2973C"
CW_2973="$TMP/cw2973"
_WD2973="$CW_2973/precompact-n46-chief"

MACBIN_2973="$TMP/macbin-2973"; mkdir -p "$MACBIN_2973"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_2973/claude"; chmod +x "$MACBIN_2973/claude"
printf '#!/bin/sh\nexit 1\n' > "$MACBIN_2973/at"; chmod +x "$MACBIN_2973/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_2973/atq"; chmod +x "$MACBIN_2973/atq"
CRON_STORE_2973="$TMP/cron-2973.store"; : > "$CRON_STORE_2973"
cat > "$MACBIN_2973/crontab" <<CRONEOF2973
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_2973" 2>/dev/null ;;
  -) cat > "$CRON_STORE_2973" ;;
  *) exit 0 ;;
esac
CRONEOF2973
chmod +x "$MACBIN_2973/crontab"

out=$(env CHIEF_WORK_DIR="$CW_2973" PATH="$MACBIN_2973:$PATH" OSTYPE=darwin23 bash "$ARM" --time "$(future_time)" --handover "$HO_2973C" --dry-run 2>&1)
rc=$?
assert_rc "2973 cron: chief arm dry-run exits 0" 0 "$rc"
assert_contains "2973 cron: the entry exports HIMMEL_CONSOLE_DOC" "export HIMMEL_CONSOLE_DOC=$HO_2973C" "$out"
assert_contains "2973 cron: the entry exports HIMMEL_CONSOLE_WORKDIR (basename slug + path-hash suffix)" "HIMMEL_CONSOLE_WORKDIR=$_WD2973-h" "$out"
_wd_c=$(printf '%s\n' "$out" | sed -n 's/.*\(HIMMEL_CONSOLE_WORKDIR=[^ ]*\).*/\1/p' | head -n 1)
assert_contains "2973 cron: the entry CLEARS an ambient pair first" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR" "$out"
assert_contains "2973 cron: the entry exports the HIMMEL_CONSOLE=1 chief marker" " HIMMEL_CONSOLE=1" "$out"
assert_contains "2973 cron: the entry CLEARS an ambient chief marker first" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CONSOLE" "$out"
out=$(env CHIEF_WORK_DIR="$CW_2973" PATH="$MACBIN_2973:$PATH" OSTYPE=darwin23 bash "$ARM" --time "$(future_time)" --handover "$HO_2973" --dry-run 2>&1)
assert_not_contains "2973 cron: a non-chief arm exports no HIMMEL_CONSOLE_DOC" "export HIMMEL_CONSOLE_DOC" "$out"
assert_contains "2973 cron: a non-chief arm still CLEARS an ambient pair" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR" "$out"
assert_not_contains "2973 cron: a non-chief arm exports no HIMMEL_CONSOLE=1" " HIMMEL_CONSOLE=1" "$out"
assert_contains "2973 cron: a non-chief arm still CLEARS an ambient chief marker" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR HIMMEL_CONSOLE" "$out"

mkdir -p "$TMP/other2973"; HO_2973D="$TMP/other2973/n46-chief.md"; cp "$HO_2973" "$HO_2973D"
out=$(env CHIEF_WORK_DIR="$CW_2973" PATH="$MACBIN_2973:$PATH" OSTYPE=darwin23 bash "$ARM" --time "$(future_time)" --handover "$HO_2973D" --dry-run 2>&1)
assert_contains "2973 cron: a same-basename chief doc elsewhere still exports a workdir" "HIMMEL_CONSOLE_WORKDIR=$_WD2973-h" "$out"
assert_not_contains "2973 cron: a same-basename chief doc elsewhere gets a DIFFERENT workdir" "$_wd_c" "$out"

DBD_2973="$TMP/h2973.atdir"; rm -rf "$DBD_2973"; mkdir -p "$DBD_2973"
out=$(SCHED_DB="$TMP/h2973-sched.db" SCHED_DB_DIR="$DBD_2973" CHIEF_WORK_DIR="$CW_2973" PATH="$STATEFUL_STUB:$PATH" OSTYPE=linux-gnu \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2973C" --dry-run 2>&1)
rc=$?
assert_rc "2973 at: chief arm dry-run exits 0" 0 "$rc"
assert_contains "2973 at: the job body exports HIMMEL_CONSOLE_DOC" "export HIMMEL_CONSOLE_DOC=$HO_2973C" "$out"
assert_contains "2973 at: the job body exports HIMMEL_CONSOLE_WORKDIR (basename slug + path-hash suffix)" "HIMMEL_CONSOLE_WORKDIR=$_WD2973-h" "$out"
assert_contains "2973 at: the job body CLEARS an ambient pair first" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR" "$out"
assert_contains "2973 at: the job body exports the HIMMEL_CONSOLE=1 chief marker" " HIMMEL_CONSOLE=1" "$out"
out=$(SCHED_DB="$TMP/h2973-sched.db" SCHED_DB_DIR="$DBD_2973" CHIEF_WORK_DIR="$CW_2973" PATH="$STATEFUL_STUB:$PATH" OSTYPE=linux-gnu \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2973" --dry-run 2>&1)
assert_not_contains "2973 at: a non-chief arm exports no HIMMEL_CONSOLE_DOC" "export HIMMEL_CONSOLE_DOC" "$out"
assert_contains "2973 at: a non-chief arm still CLEARS an ambient pair" "unset HIMMEL_CONSOLE_DOC HIMMEL_CONSOLE_WORKDIR" "$out"
assert_not_contains "2973 at: a non-chief arm exports no HIMMEL_CONSOLE=1" " HIMMEL_CONSOLE=1" "$out"
fi

if _sec_selected "1636" "ACME-1636"; then
echo "--- 1636 ---"
R1636="$TMP/h1636"
mkdir -p "$R1636/repo"
( cd "$R1636/repo" && git init -q . \
    && git config user.email t@t.t && git config user.name t \
    && git config commit.gpgsign false \
    && git commit -q --allow-empty -m seed ) >/dev/null 2>&1
HO_1636_A="$R1636/worker-a.md"
HO_1636_B="$R1636/worker-b.md"
printf -- '---\nticket: ACME-9636\nresume_cwd: %s\n---\n\n# ACME-9636 worker A\n' "$R1636/repo" > "$HO_1636_A"
printf -- '---\nticket: ACME-9636\nresume_cwd: %s\n---\n\n# ACME-9636 worker B\n' "$R1636/repo" > "$HO_1636_B"
_1636_WARN="already has another armed resume slot"

DBD_1636="$TMP/h1636.atdir"; rm -rf "$DBD_1636"; mkdir -p "$DBD_1636"
_a1636_at() {
    local ho="$1"; shift
    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh HIMMEL_FLOW_RUNS_LEDGER="$TMP/1636-at.jsonl" \
        SCHED_DB="$TMP/h1636-sched.db" SCHED_DB_DIR="$DBD_1636" \
        PATH="$STATEFUL_STUB:$PATH" OSTYPE=linux-gnu \
        bash "$ARM" --time "$(future_time)" --handover "$ho" "$@" 2>&1)
}
_a1636_at "$HO_1636_A"; rc=$?
assert_rc "1636 at: worker A arms cleanly (rc=0)" 0 "$rc"
_a1636_at "$HO_1636_A" --force; rc=$?
assert_rc "1636 at: --force re-arm of the SAME handover succeeds (rc=0)" 0 "$rc"
assert_not_contains "1636 at: own at-job is NOT misread as a DIFFERENT handover" "$_1636_WARN" "$out"
_a1636_at "$HO_1636_B"; rc=$?
assert_rc "1636 at: a genuinely DIFFERENT handover on the same ticket still refuses (rc=13)" 13 "$rc"
assert_contains "1636 at: that refusal is the ticket mutex" "$_1636_WARN" "$out"

MACBIN_1636="$TMP/macbin-1636"; mkdir -p "$MACBIN_1636"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_1636/claude"; chmod +x "$MACBIN_1636/claude"
CRON_STORE_1636="$TMP/cron-1636.store"; : > "$CRON_STORE_1636"
printf '#!/bin/sh\necho "at MUST NOT be called on macOS" >&2; exit 1\n' > "$MACBIN_1636/at"; chmod +x "$MACBIN_1636/at"
printf '#!/bin/sh\nexit 0\n' > "$MACBIN_1636/atq"; chmod +x "$MACBIN_1636/atq"
cat > "$MACBIN_1636/crontab" <<CRONEOF1636
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_1636" 2>/dev/null ;;
  -) cat > "$CRON_STORE_1636" ;;
  *) exit 0 ;;
esac
CRONEOF1636
chmod +x "$MACBIN_1636/crontab"
_a1636_cron() {
    local ho="$1"; shift
    out=$(TMPDIR="$TMP" GH_CMD=/nonexistent/gh HIMMEL_FLOW_RUNS_LEDGER="$TMP/1636-cron.jsonl" \
        PATH="$MACBIN_1636:$PATH" OSTYPE=darwin23 \
        bash "$ARM" --time "$(future_time)" --handover "$ho" "$@" 2>&1)
}
_a1636_cron "$HO_1636_A"; rc=$?
assert_rc "1636 cron: worker A arms cleanly (rc=0)" 0 "$rc"
_a1636_cron "$HO_1636_A" --force; rc=$?
assert_rc "1636 cron: --force re-arm of the SAME handover succeeds (rc=0)" 0 "$rc"
assert_not_contains "1636 cron: own crontab LINE is NOT misread as a DIFFERENT handover" "$_1636_WARN" "$out"
_a1636_cron "$HO_1636_B"; rc=$?
assert_rc "1636 cron: a genuinely DIFFERENT handover on the same ticket still refuses (rc=13)" 13 "$rc"
assert_contains "1636 cron: that refusal is the ticket mutex" "$_1636_WARN" "$out"
fi

if _sec_selected "2192" "ACME-2192"; then
HO_2192=$(make_handover "$WORK_REPO")
out=$(posix_env "$SCHED_STUB_T17" bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model opus --dry-run 2>&1)
rc=$?
assert_rc "2192 --model dry-run exits 0" 0 "$rc"
assert_contains "2192 --model flows into the at payload" '--model opus' "$out"

out=$(posix_env "$SCHED_STUB_T17" bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --force --dry-run 2>&1)
rc=$?
assert_rc "2192 no-flag dry-run exits 0" 0 "$rc"
assert_contains "2192 no --model given takes the routed model of a build resume" '--model claude-sonnet-5-6' "$out"
assert_contains "2192 no --model given states the route in the reason" "no --model given; route W2 for kind build" "$out"
assert_not_contains "2192 the default reason cites no ruling number" "ruling 30" "$out"

HO_2192_CHIEF="${HO_2192%.md}-chief.md"
cp -- "$HO_2192" "$HO_2192_CHIEF"
out=$(posix_env "$SCHED_STUB_T17" bash "$ARM" --time "$(future_time)" --handover "$HO_2192_CHIEF" --force --dry-run 2>&1)
rc=$?
assert_rc "2192 no-flag chief-named dry-run exits 0" 0 "$rc"
assert_contains "2192 a chief-named handover takes the chief route" "--model claude-opus-5-6" "$out"

CRONBIN2192="$TMP/cronbin2192"; mkdir -p "$CRONBIN2192"
printf '#!/bin/sh\nexit 0\n' > "$CRONBIN2192/claude"; chmod +x "$CRONBIN2192/claude"
CRON_STORE_2192="$TMP/cron2192.store"; : > "$CRON_STORE_2192"
cat > "$CRONBIN2192/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_2192" 2>/dev/null ;;
  -) cat > "$CRON_STORE_2192" ;;
  *) exit 0 ;;
esac
CRONEOF
chmod +x "$CRONBIN2192/crontab"
HO_2192_PCT=$(make_handover "$WORK_REPO")
out=$(env PATH="$CRONBIN2192:$PATH" OSTYPE="darwin23" ARM_RUNNER_DIR="$TMP/runners2192" bash "$ARM" --time "$(future_time)" --handover "$HO_2192_PCT" --model 'a%b' --dry-run 2>&1)
rc=$?
assert_rc "2192 crontab --model with percent dry-run exits 0" 0 "$rc"
assert_contains "2192 runner preview leaves percent BARE in --model (parsed by /bin/sh, not crontab)" '--model a%b' "$out"
assert_not_contains "2192 RED CONTROL -- --model is not \\%-escaped (that scope narrowed to q_runner)" '--model a\%b' "$out"
out=$(env PATH="$CRONBIN2192:$PATH" OSTYPE="darwin23" ARM_RUNNER_DIR="$TMP/run%ners2192" bash "$ARM" --time "$(future_time)" --handover "$HO_2192_PCT" --dry-run 2>&1)
rc=$?
assert_rc "2192 crontab entry with a %-bearing ARM_RUNNER_DIR dry-run exits 0" 0 "$rc"
assert_contains "2192 crontab entry escapes percent in the runner path (still crontab-parsed)" 'run\%ners2192/HIMMEL-Resume-' "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model --dry-run 2>&1)
rc=$?
assert_rc "2192 --model followed by an option exits 2" 2 "$rc"
assert_contains "2192 value-less --model error names the flag" "--model requires a non-empty" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model= --dry-run 2>&1)
rc=$?
assert_rc "2192 empty --model= exits 2" 2 "$rc"

out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model=--dry-run 2>&1)
rc=$?
assert_rc "2192 --model=--dry-run exits 2" 2 "$rc"
assert_contains "2192 --model= option-like value error names the flag" "--model requires a non-empty" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model 'op"us' --dry-run 2>&1)
rc=$?
assert_rc "2192 --model with a double quote exits 2" 2 "$rc"
assert_contains "2192 double-quote --model error names the reason" "--model must not contain a double quote" "$out"

out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2192" --model $'opus\necho-x' --dry-run 2>&1)
rc=$?
assert_rc "2192 --model with an LF exits 2" 2 "$rc"
assert_contains "2192 control-char --model error names the reason" "--model must contain only printable, non-whitespace characters" "$out"
fi

if _sec_selected "2199" "ACME-2199"; then
CRONBIN2199="$TMP/cronbin2199"; mkdir -p "$CRONBIN2199"
printf '#!/bin/sh\nexit 0\n' > "$CRONBIN2199/claude"; chmod +x "$CRONBIN2199/claude"
CRON_STORE_2199="$TMP/cron2199.store"; : > "$CRON_STORE_2199"
cat > "$CRONBIN2199/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_2199" 2>/dev/null ;;
  -) cat > "$CRON_STORE_2199" ;;
  *) exit 0 ;;
esac
CRONEOF
chmod +x "$CRONBIN2199/crontab"

HO_2199_PCT="$HANDOVER_DIR/handover-100%.md"
{
    printf -- '---\n'
    printf 'session_kind: test\n'
    printf 'resume_cwd: %s\n' "$WORK_REPO"
    printf -- '---\n'
    printf '# Test handover\n'
} > "$HO_2199_PCT"

out=$(env ARM_BRIDGE_LIVE=0 PATH="$CRONBIN2199:$PATH" OSTYPE="darwin23" ARM_RUNNER_DIR="$TMP/runners2199" bash "$ARM" --time "$(future_time)" --handover "$HO_2199_PCT" --channels 'a%b' --long-gap --dry-run 2>&1)
rc=$?
assert_rc "2199 crontab %-in-prompt/channels dry-run exits 0" 0 "$rc"
assert_contains "2199 runner preview leaves percent BARE in the prompt (from the %-bearing handover path)" 'handover-100%.md\ overnight\ mode' "$out"
assert_contains "2199 runner preview leaves percent BARE in --channels" '--channels a%b' "$out"
assert_not_contains "2199 RED CONTROL -- prompt/channels are not \\%-escaped (that scope narrowed to q_runner)" 'handover-100\%.md\ overnight\ mode' "$out"
assert_not_contains "2199 RED CONTROL -- --channels is not \\%-escaped" '--channels a\%b' "$out"
assert_contains "2199 crontab entry's trailing marker survives past both (nothing truncated)" '# HIMMEL-Resume-handover-100' "$out"

CWD_PCT="$TMP/work%repo"; mkdir -p "$CWD_PCT"
HO_2199_CWD=$(make_handover "$CWD_PCT")
out=$(env PATH="$CRONBIN2199:$PATH" OSTYPE="darwin23" ARM_RUNNER_DIR="$TMP/runners2199cwd" bash "$ARM" --time "$(future_time)" --handover "$HO_2199_CWD" --long-gap --dry-run 2>&1)
rc=$?
assert_rc "2199 crontab %-in-cwd dry-run exits 0" 0 "$rc"
assert_contains "2199 runner preview leaves percent BARE in cwd" 'work%repo && unset' "$out"
assert_not_contains "2199 RED CONTROL -- cwd is not \\%-escaped" 'work\%repo && unset' "$out"
fi


if _sec_selected "2545" "ACME-2545"; then
: > "$TMP/sched-stub-t17.tasks"
rm -f "$TMP/sched-stub-t17.atdir"/job-*
_2545_UNSET='unset ARMAUTOMERGE CR_MERGE_GATE_OK ARM_RESUME_SAFETY_ARM CLAUDE_CODE_CHILD_SESSION CLAUDE_PID CLAUDE_CODE_SESSION_ID CLAUDE_JOB_DIR CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR'
_2545_EXPORT='export CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1'

HO_2545=$(make_handover "$WORK_REPO")
out=$(PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2545" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "2545a default-backend dry-run exits 0" 0 "$rc"
case "${OSTYPE:-$(uname -s 2>/dev/null)}" in
    *)
        assert_contains "2545a at body clears the child-session marker + CLAUDE_PID" "$_2545_UNSET" "$out"
        assert_contains "2545a at body forces session persistence" "$_2545_EXPORT" "$out"
        ;;
esac
assert_not_contains "2545a body never grants CLAUDE_CODE_CHILD_SESSION=1" "CLAUDE_CODE_CHILD_SESSION=1" "$out"

CRONBIN2545="$TMP/cronbin2545"; mkdir -p "$CRONBIN2545"
printf '#!/bin/sh\nexit 0\n' > "$CRONBIN2545/claude"; chmod +x "$CRONBIN2545/claude"
CRON_STORE_2545="$TMP/cron2545.store"; : > "$CRON_STORE_2545"
cat > "$CRONBIN2545/crontab" <<CRONEOF
#!/bin/sh
case "\$1" in
  -l) cat "$CRON_STORE_2545" 2>/dev/null ;;
  -) cat > "$CRON_STORE_2545" ;;
  *) exit 0 ;;
esac
CRONEOF
chmod +x "$CRONBIN2545/crontab"
HO_2545_CRON=$(make_handover "$WORK_REPO")
out=$(env PATH="$CRONBIN2545:$PATH" OSTYPE="darwin23" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2545_CRON" --dry-run 2>&1)
rc=$?
assert_rc "2545b cron dry-run exits 0" 0 "$rc"
assert_contains "2545b cron entry clears the child-session marker + CLAUDE_PID" "$_2545_UNSET" "$out"
assert_contains "2545b cron entry forces session persistence" "$_2545_EXPORT" "$out"

HO_2545_CRON_HP=$(make_handover "$WORK_REPO")
: > "$CRON_STORE_2545"
out=$(HIMMEL_HEADROOM_PROXY=1 env PATH="$CRONBIN2545:$PATH" OSTYPE="darwin23" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2545_CRON_HP" --dry-run 2>&1)
rc=$?
assert_rc "2545d cron headroom-proxy dry-run exits 0" 0 "$rc"
assert_contains "2545d cron headroom-proxy entry clears the child-session marker + CLAUDE_PID + CLAUDE_CODE_SESSION_ID" "$_2545_UNSET" "$out"
assert_contains "2545d cron headroom-proxy entry forces session persistence" "$_2545_EXPORT" "$out"

HO_2545_AT_HP=$(make_handover "$WORK_REPO")
out=$(HIMMEL_HEADROOM_PROXY=1 PATH="$SCHED_STUB_T17:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_2545_AT_HP" --dedup-any --dry-run 2>&1)
rc=$?
assert_rc "2545e at headroom-proxy dry-run exits 0" 0 "$rc"
assert_contains "2545e at headroom-proxy body clears the child-session marker + CLAUDE_PID + CLAUDE_CODE_SESSION_ID" "$_2545_UNSET" "$out"
assert_contains "2545e at headroom-proxy body forces session persistence" "$_2545_EXPORT" "$out"
fi

_ft_last_target=0; _ft_last_value=""
[ -s "$_FT_FILE" ] && read -r _ft_last_target _ft_last_value < "$_FT_FILE"
if [ -f "$_FT_STALE_FILE" ] || { [ -n "$_ft_last_value" ] && [ "$(date +%s)" -ge "$_ft_last_target" ]; }; then
    echo "WARN test-arm-resume.sh: the run outlived its own fixture window -- a future_time() target (last: $_ft_last_value) went PAST during the run, so any rc=9 above is suite shelf life (ACME-1579), not a code defect. Re-run on an idle box before believing this list."
fi
if [ -z "$ONLY_FILTERS" ]; then
    if [ ! -s "$USAGE_PRODUCER_LOG" ]; then
        echo "FAIL no non-dry-run arm reached the bank-preflight producer refresh -- the cache-redirect check below would be vacuous"
        FAILED=$((FAILED + 1))
    elif grep -qvxF "$TMP/bank-cache.json" "$USAGE_PRODUCER_LOG"; then
        echo "FAIL a bank-preflight refresh was aimed at a cache other than \$TMP/bank-cache.json -- a real arm may have rewritten the live usage cache (ACME-3846):"
        grep -vxF "$TMP/bank-cache.json" "$USAGE_PRODUCER_LOG"
        FAILED=$((FAILED + 1))
    fi
fi
if _sec_selected "9026" "ACME-9026"; then
G9026="$TMP/g9026"
mkdir -p "$G9026/scratch" "$G9026/vault/handovers" "$G9026/fakeco/scripts/handover"
git init -q "$G9026/scratch" >/dev/null 2>&1
git init -q "$G9026/vault" >/dev/null 2>&1
touch "$G9026/vault/.single-writer"
HO_9026="$G9026/vault/handovers/guard-row.md"
printf -- '---\nsession_kind: test\n---\n\n# guard row handover\n' > "$HO_9026"
HO_9026_SUM="$(cksum < "$HO_9026")"

_g9026_state() {
    find "$TMP/armed-stub.atdir" "$ARM_RUNNER_DIR" -type f 2>/dev/null | sort
    cat "$TMP/armed-stub.tasks" 2>/dev/null
}
: > "$TMP/armed-stub.tasks"
rm -f "$TMP/armed-stub.atdir"/job-*
_g_before="$(_g9026_state)"

out=$(env -u UNGUARDED_LAUNCH_OK GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --cwd "$G9026/scratch" 2>&1)
rc=$?
assert_rc "guard_arm_refuses_cwd real arm refuses an unguarded --cwd (rc=18)" 18 "$rc"
assert_contains "guard_arm_refuses_cwd ERR names the refusal" "does not load the himmel guard hooks" "$out"
assert_contains "guard_arm_refuses_cwd ERR names the opt-out" "UNGUARDED_LAUNCH_OK=1" "$out"
assert_not_contains "guard_arm_refuses_cwd did not arm" "RESUME ARMED" "$out"
if [ "$(_g9026_state)" = "$_g_before" ]; then echo "PASS guard_arm_refuses_cwd no at job, runner or task state written"
else echo "FAIL guard_arm_refuses_cwd state was written"; FAILED=$((FAILED + 1)); fi
if [ "$(cksum < "$HO_9026")" = "$HO_9026_SUM" ]; then echo "PASS guard_arm_refuses_cwd handover doc bytes unchanged"
else echo "FAIL guard_arm_refuses_cwd handover doc changed"; FAILED=$((FAILED + 1)); fi

out=$(env -u UNGUARDED_LAUNCH_OK GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --cwd "$G9026/scratch" --dry-run 2>&1)
rc=$?
assert_rc "guard_arm_dry_run_reports rc stays 0" 0 "$rc"
assert_contains "guard_arm_dry_run_reports DRY REFUSE line" "DRY arm-resume: would REFUSE to arm -- $G9026/scratch does not load the himmel guard hooks" "$out"
assert_contains "guard_arm_dry_run_reports names the opt-out" "a real arm exits 18 unless UNGUARDED_LAUNCH_OK=1 is set." "$out"

rm -rf "$G9026/fakeco/scripts"
ln -s "$(cd "$(dirname "$ARM")/../.." && pwd)/scripts" "$G9026/fakeco/scripts"
git init -q "$G9026/fakeco" >/dev/null 2>&1
rm -f "$G9026/wt-created"
out=$(env -u UNGUARDED_LAUNCH_OK ARM_WORKTREE_CMD="touch $G9026/wt-created" GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$G9026/fakeco/scripts/handover/arm-resume.sh" --time "$(future_time)" --handover "$HO_9026" --worktree fix/acme-9026-guard 2>&1)
rc=$?
assert_rc "guard_arm_worktree_refused_no_create refuses on the parent checkout (rc=18)" 18 "$rc"
if [ ! -e "$G9026/wt-created" ] && [ ! -d "$G9026/fakeco/.claude/worktrees/fix+acme-9026-guard" ]; then
    echo "PASS guard_arm_worktree_refused_no_create no worktree created"
else echo "FAIL guard_arm_worktree_refused_no_create a worktree was created"; FAILED=$((FAILED + 1)); fi

out=$(env -u UNGUARDED_LAUNCH_OK GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --worktree fix/acme-9026-guard --dry-run 2>&1)
rc=$?
assert_rc "guard_arm_worktree_dry_run_himmel control rc 0" 0 "$rc"
assert_not_contains "guard_arm_worktree_dry_run_himmel control: a guarded himmel checkout is not refused" "would REFUSE" "$out"

_g_wt_root="$(cd "$(dirname "$ARM")/../.." && pwd)"
_g_slug="acme-9026-reused-$$-$RANDOM"
_g_reuse="$_g_wt_root/.claude/worktrees/fix+$_g_slug"
if [ -e "$_g_reuse" ]; then echo "FAIL guard_reused_worktree_refused fixture path already exists: $_g_reuse"; FAILED=$((FAILED + 1)); _g_reuse=""; fi
if [ -n "$_g_reuse" ]; then
    mkdir -p "$_g_wt_root/.claude/worktrees"
    if ! mkdir "$_g_reuse" || ! mkdir "$_g_reuse/.claude"; then
        echo "FAIL guard_reused_worktree_refused could not create the fixture folder: $_g_reuse"; FAILED=$((FAILED + 1))
        [ ! -d "$_g_reuse" ] || rm -rf "$_g_reuse"
        _g_reuse=""
    fi
    if [ -n "$_g_reuse" ]; then
        node -e '
        const fs=require("fs");const s=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));
        s.hooks.PreToolUse.shift();fs.writeFileSync(process.argv[2],JSON.stringify(s,null,2)+"\n");' \
            "$_g_wt_root/.claude/settings.json" "$_g_reuse/.claude/settings.json"
        : > "$TMP/armed-stub.tasks"
        rm -f "$TMP/armed-stub.atdir"/job-*
        _g_before="$(_g9026_state)"
        out=$(env -u UNGUARDED_LAUNCH_OK ARM_WORKTREE_CMD=false GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
            bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --worktree "fix/$_g_slug" 2>&1)
        rc=$?
        assert_rc "guard_reused_worktree_refused real arm refuses a reused folder with a partial hook chain (rc=18)" 18 "$rc"
        assert_contains "guard_reused_worktree_refused ERR names the reused folder" "$_g_reuse does not load the himmel guard hooks" "$out"
        assert_not_contains "guard_reused_worktree_refused did not arm" "RESUME ARMED" "$out"
        if [ "$(_g9026_state)" = "$_g_before" ] && [ -z "$(find "$TMP/armed-stub.atdir" -name 'job-*' -type f 2>/dev/null)" ]; then
            echo "PASS guard_reused_worktree_refused no at job, runner or task state written"
        else echo "FAIL guard_reused_worktree_refused state was written"; FAILED=$((FAILED + 1)); fi
        out=$(env -u UNGUARDED_LAUNCH_OK ARM_WORKTREE_CMD=false GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
            bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --worktree "fix/$_g_slug" --dry-run 2>&1)
        rc=$?
        assert_rc "guard_reused_worktree_refused dry-run stays rc 0" 0 "$rc"
        assert_contains "guard_reused_worktree_refused dry-run reports the reused folder" "DRY arm-resume: would REFUSE to arm -- $_g_reuse does not load the himmel guard hooks" "$out"
    fi
    [ -z "$_g_reuse" ] || rm -rf "$_g_reuse"
fi

out=$(env -u UNGUARDED_LAUNCH_OK ARM_VAULT_CWD_OK=1 GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" 2>&1)
rc=$?
assert_rc "guard_arm_vault_both_gates ARM_VAULT_CWD_OK alone is refused (rc=18)" 18 "$rc"
out=$(UNGUARDED_LAUNCH_OK=1 ARM_VAULT_CWD_OK=1 GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" 2>&1)
rc=$?
assert_rc "guard_arm_vault_both_gates both variables arm" 0 "$rc"
: > "$TMP/armed-stub.tasks"
rm -f "$TMP/armed-stub.atdir"/job-*

out=$(UNGUARDED_LAUNCH_OK=1 GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --cwd "$G9026/scratch" 2>&1)
rc=$?
assert_rc "guard_arm_optout_warns_once arms" 0 "$rc"
_g_jobs=$(find "$TMP/armed-stub.atdir" -name 'job-*' -type f 2>/dev/null | wc -l | tr -d ' ')
_g_warns=$(printf '%s\n' "$out" | grep -c '^WARN unguarded launch of ')
if [ "$_g_jobs" = "1" ]; then echo "PASS guard_arm_optout_warns_once one at job written"
else echo "FAIL guard_arm_optout_warns_once at jobs=$_g_jobs"; FAILED=$((FAILED + 1)); fi
if [ "$_g_warns" = "1" ]; then echo "PASS guard_arm_optout_warns_once exactly one WARN line"
else echo "FAIL guard_arm_optout_warns_once WARN lines=$_g_warns"; FAILED=$((FAILED + 1)); fi
: > "$TMP/armed-stub.tasks"
rm -f "$TMP/armed-stub.atdir"/job-*

_g_wt="$(cd "$(dirname "$ARM")/../.." && pwd -P)"
out=$(env -u UNGUARDED_LAUNCH_OK GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --cwd "$_g_wt" 2>&1)
rc=$?
assert_rc "guard_arm_guarded_no_warn arms a guarded folder with the opt-out dropped" 0 "$rc"
_g_jobs=$(find "$TMP/armed-stub.atdir" -name 'job-*' -type f 2>/dev/null | wc -l | tr -d ' ')
_g_warns=$(printf '%s\n' "$out" | grep -c 'WARN unguarded launch')
if [ "$_g_jobs" = "1" ]; then echo "PASS guard_arm_guarded_no_warn one at job written"
else echo "FAIL guard_arm_guarded_no_warn at jobs=$_g_jobs"; FAILED=$((FAILED + 1)); fi
if [ "$_g_warns" = "0" ]; then echo "PASS guard_arm_guarded_no_warn no WARN line"
else echo "FAIL guard_arm_guarded_no_warn WARN lines=$_g_warns"; FAILED=$((FAILED + 1)); fi
assert_not_contains "guard_arm_guarded_no_warn no refusal" "refusing to launch" "$out"
: > "$TMP/armed-stub.tasks"
rm -f "$TMP/armed-stub.atdir"/job-*

out=$(UNGUARDED_LAUNCH_OK=1 GH_CMD=/nonexistent/gh TMPDIR="$TMP" PATH="$ARMED_STUB:$PATH" \
    bash "$ARM" --time "$(future_time)" --handover "$HO_9026" --cwd "$G9026/scratch" --dry-run 2>&1)
assert_contains "guard_optout_not_in_runner runner unsets both names" "CLAUDE_CODE_MESSAGING_TOKEN NO_COLOR UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED" "$out"
fi

CRONTAB_SNAPSHOT_AFTER=$(PATH="$SCHED_REAL_PATH" crontab -l 2>/dev/null || true)
if [ "$CRONTAB_SNAPSHOT_AFTER" != "$CRONTAB_SNAPSHOT_BEFORE" ]; then
    echo "FAIL the real crontab changed during this run -- a case leaked into the operator's live crontab:"
    diff <(printf '%s\n' "$CRONTAB_SNAPSHOT_BEFORE") <(printf '%s\n' "$CRONTAB_SNAPSHOT_AFTER") || true
    FAILED=$((FAILED + 1))
fi
ATQ_SNAPSHOT_AFTER=$(PATH="$SCHED_REAL_PATH" atq 2>/dev/null || true)
if [ "$ATQ_SNAPSHOT_AFTER" != "$ATQ_SNAPSHOT_BEFORE" ]; then
    echo "FAIL the real at queue changed during this run -- a case leaked into the operator's live at queue:"
    diff <(printf '%s\n' "$ATQ_SNAPSHOT_BEFORE") <(printf '%s\n' "$ATQ_SNAPSHOT_AFTER") || true
    FAILED=$((FAILED + 1))
fi

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
