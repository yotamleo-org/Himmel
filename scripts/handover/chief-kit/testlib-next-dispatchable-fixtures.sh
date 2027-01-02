# shellcheck shell=bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines

# shellcheck source=scripts/lib/result.sh
. "$HERE/../../lib/result.sh" || return 1
# shellcheck source=scripts/handover/chief-kit/tests/next-dispatchable-mirror.sh
. "$HERE/tests/next-dispatchable-mirror.sh" || return 1
# shellcheck source=scripts/handover/chief-kit/testlib-kp-fixtures.sh
. "$HERE/testlib-kp-fixtures.sh" || return 1
MIRROR_JIRA="$HERE/fixtures/jira-from-mirror.sh"

grep_matches() {
    local rc=0
    grep "$@" || rc=$?
    [ "$rc" -le 1 ] || return "$rc"
}

hold_file_count() {
    python3 -I - "$1" "$2" <<'PY'
import os
import subprocess
import sys

directory, needle = sys.argv[1:]
try:
    os.lstat(directory)
except FileNotFoundError:
    print(0)
else:
    result = subprocess.run(["grep", "-rlF", "--", needle, directory], stdout=subprocess.PIPE)
    if result.returncode not in (0, 1):
        print(f"cannot scan {directory}: grep returned {result.returncode}", file=sys.stderr)
        sys.exit(result.returncode if result.returncode > 0 else 128 - result.returncode)
    print(result.stdout.count(b"\n"))
PY
}

pass() { printf 'PASS: %s\n' "$1"; }

fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

has() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac
}

lacks() {
    case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac
}

check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

seed() {
    local d="$3"; shift 3
    case "$d" in "$WORK"/*) printf '> **Writes:** %s\n' "$*" >> "$d" ;; esac
}

ago() {
    python3 -I -c 'import os, sys, time
t = time.time() - float(sys.argv[2]) * 3600
os.utime(sys.argv[1], (t, t))' "$1" "$2" || fail "could not backdate $1"
}

runs() {
    local mir="$1" flag="$2"; shift 2
    HIMMEL_FLAG_STACKED_SERIES="$flag" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_JIRA_CMD="${NEXT_DISPATCH_JIRA_CMD:-$MIRROR_JIRA}" bash "$SUT" "$@" 2>/dev/null
}

mkdoc() {
    {
        printf '# live\n'
        if [ "$2" -gt 0 ]; then
            printf '> **Series:**\n'
            local k=1
            while [ "$k" -le "$2" ]; do printf '> %d. HIMMEL-79%d branch=feat/x-s%d base=main completes-ticket=no\n' "$k" "$k" "$k"; k=$((k + 1)); done
        fi
        printf '> **Writes:** scripts/config-ui/app.js %s\n' "$3"
    } > "$1"
}

mkfleet() {
    local f="$1" first=1; shift
    printf '{"schema":1,"workers":[' > "$f"
    for p in "$@"; do [ "$first" = 1 ] || printf ',' >> "$f"; first=0; printf '{"doc":"%s","label":"%s"}' "${p#*:}" "${p%%:*}" >> "$f"; done
    printf ']}\n' >> "$f"
}

runcg() {
    runcg_with_cli "$WORK/cg-stub/index.js" "$@"
}

runcg_with_cli() {
    local cli="$1" mir="$2"; shift 2
    NEXT_DISPATCH_JIRA_CLI="$cli" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_JIRA_CMD="${NEXT_DISPATCH_JIRA_CMD:-$MIRROR_JIRA}" bash "$SUT" "$@" 2>/dev/null
}

check_fill_order_override() {
    local mirror=$1 record=$2 rp inv plain overridden absent
    local -a fo_args
    if [ -f "$HERE/priority.sh" ]; then
        require_ok rp env -u HIMMEL_FILL_ORDER USER_SLUG=tester bash "$HERE/priority.sh" path || return 1
        rp=$RESULT_OUT
        if [ -n "$rp" ]; then
            mkdir -p "$(dirname "$rp")" && cp "$record" "$rp" || return 1
        fi
    fi
    for inv in "--top 20 --owners $KP-999" "--top 20 --owners $KP-999 --priority-pool-only" "--owners $KP-999 --resume-only" "--owners $KP-999 --priority-pool-only --resume-only"; do
        read -r -a fo_args <<< "$inv" || return 1
        plain=$(unset HIMMEL_FILL_ORDER && fo_run "$mirror" "${fo_args[@]}") || return 1
        overridden=$(HIMMEL_FILL_ORDER="$record" fo_run "$mirror" "${fo_args[@]}") || return 1
        check "fill-order-default: the record at the resolved path ranks with no line or flag, as HIMMEL_FILL_ORDER does ($inv)" "$(printf '%s\n' "$overridden" | grep -v '^# fill-order ')" "$(printf '%s\n' "$plain" | grep -v '^# fill-order ')"
        check "fill-order-default: the header names the record at the resolved path ($inv)" "# fill-order r2 $rp overlay=none" "$(printf '%s\n' "$plain" | grep '^# fill-order ')"
        mv "$rp" "$rp.off" || return 1
        absent=$(unset HIMMEL_FILL_ORDER && fo_run "$mirror" "${fo_args[@]}")
        mv "$rp.off" "$rp" || return 1
        [ "$(printf '%s\n' "$plain" | grep -v '^# fill-order ')" != "$(printf '%s\n' "$absent" | grep -v '^# fill-order ')" ] \
            && pass "fill-order-default: the record really moves the order, with no line or flag ($inv)" \
            || fail "fill-order-default: the record really moves the order, with no line or flag ($inv)"
    done
}

finish() {
    require_ok real_hits hold_file_count "$REAL_HOME/.himmel/state/holds" "$WORK" || exit 1
    real_hits=$RESULT_OUT
    [ "$real_hits" = 0 ] && pass "no row of this run reached the real ~/.himmel/state/holds" || fail "$real_hits file(s) of the real ~/.himmel/state/holds name this run's temp path"

    printf '\n%d failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]
}
