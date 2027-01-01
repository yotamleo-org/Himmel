#!/usr/bin/env bash
# test-crontab-locked-rmw.sh — scripts/lib/crontab-locked-rmw.sh.
# Hermetic: temp HOME, a stub crontab whose -l read is slow on demand. Never touches the real crontab.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

W="$(mktemp -d "${TMPDIR:-/tmp}/crmw-test.XXXXXX")" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
unset HIMMEL_CRONTAB_LOCK

# shellcheck source=crontab-locked-rmw.sh
. "$DIR/crontab-locked-rmw.sh" || { echo "FAIL source crontab-locked-rmw.sh"; exit 1; }

TAB="$W/tab"; export TAB
export W
cat > "$W/crontab" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then
    [ -f "$W/fail-read" ] && { echo "crontab: Permission denied" >&2; exit 1; }
    [ -f "$W/none" ] && { echo "no crontab for tester" >&2; exit 1; }
    out="$(cat "$TAB")"
    [ -z "${STUB_READ_DELAY:-}" ] || sleep "$STUB_READ_DELAY"
    printf '%s\n' "$out"
else
    [ -f "$W/fail-write" ] && exit 1
    [ ! -f "$W/hang-write" ] || exec sleep 30
    cat > "$TAB"
fi
SH
chmod +x "$W/crontab"
STUB="$W/crontab"

seed() { printf '0 1 * * * /other/job # HIMMEL-Other\n30 2 * * * /keep/me # HIMMEL-Keep\n' > "$TAB"; }
has() { grep -cxF -- "$1" "$TAB"; }

add_a() { { printf '%s\n' "$CRON_TAB"; echo "1 1 * * * a # HIMMEL-A"; } | sed '/^$/d'; }
add_b() { { printf '%s\n' "$CRON_TAB"; echo "2 2 * * * b # HIMMEL-B"; } | sed '/^$/d'; }
drop_keep() { printf '%s\n' "$CRON_TAB" | { grep -vF "# HIMMEL-Keep" || true; }; }
touch_marker() { : > "$W/edit-ran"; printf '%s\n' "$CRON_TAB"; }
refuse3() { echo "already armed" >&2; return 3; }

unlocked() {
    CRON_TAB="$("$STUB" -l)"
    "$1" | "$STUB" -
}
seed
STUB_READ_DELAY=0.4 unlocked add_a & p1=$!
STUB_READ_DELAY=0.4 unlocked add_b & p2=$!
wait "$p1" "$p2"
lost=$(( 2 - $(has '1 1 * * * a # HIMMEL-A') - $(has '2 2 * * * b # HIMMEL-B') ))
check "control: the unlocked read-edit-write loses one of two concurrent changes" 1 "$lost"

seed
STUB_READ_DELAY=0.4 crontab_locked_rmw "$STUB" add_a & p1=$!
STUB_READ_DELAY=0.4 crontab_locked_rmw "$STUB" add_b & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
check "two concurrent runs both return 0" "0 0" "$r1 $r2"
check "concurrent add: change A kept" 1 "$(has '1 1 * * * a # HIMMEL-A')"
check "concurrent add: change B kept" 1 "$(has '2 2 * * * b # HIMMEL-B')"
check "concurrent add: unrelated line 1 kept" 1 "$(has '0 1 * * * /other/job # HIMMEL-Other')"
check "concurrent add: unrelated line 2 kept" 1 "$(has '30 2 * * * /keep/me # HIMMEL-Keep')"

seed
STUB_READ_DELAY=0.4 crontab_locked_rmw "$STUB" add_a & p1=$!
STUB_READ_DELAY=0.4 crontab_locked_rmw "$STUB" drop_keep & p2=$!
wait "$p1" "$p2"
check "add with remove: the add is kept" 1 "$(has '1 1 * * * a # HIMMEL-A')"
check "add with remove: the removed line is gone" 0 "$(has '30 2 * * * /keep/me # HIMMEL-Keep')"
check "add with remove: the unrelated line is kept" 1 "$(has '0 1 * * * /other/job # HIMMEL-Other')"

seed; rm -f "$W/edit-ran"; touch "$W/fail-read"
crontab_locked_rmw "$STUB" touch_marker 2>/dev/null; rc=$?
rm -f "$W/fail-read"
check "failed read returns 4" 4 "$rc"
check "failed read leaves the table as it was" 2 "$(wc -l < "$TAB" | tr -d ' ')"
[ ! -e "$W/edit-ran" ] && pass "failed read never runs the edit" || fail "failed read never runs the edit"
crontab_locked_rmw "$STUB" add_a; check "the lock was released after the failed read" 0 "$?"

: > "$TAB"; touch "$W/none"
crontab_locked_rmw "$STUB" add_a; rc=$?
rm -f "$W/none"
check "no-crontab read still installs (rc 0)" 0 "$rc"
check "no-crontab read installs onto an empty table" 1 "$(has '1 1 * * * a # HIMMEL-A')"

seed; touch "$W/fail-write"
crontab_locked_rmw "$STUB" add_a 2>/dev/null; rc=$?
rm -f "$W/fail-write"
check "failed write returns 4" 4 "$rc"
crontab_locked_rmw "$STUB" add_b; check "the lock was released after the failed write" 0 "$?"

seed; cp "$TAB" "$W/before"; touch "$W/hang-write"
start=$SECONDS
CRONTAB_WRITE_TIMEOUT=1 crontab_locked_rmw "$STUB" add_a 2>"$W/err"; rc=$?
CRONTAB_WRITE_TIMEOUT=1 crontab_write "$STUB" < "$TAB" 2>/dev/null; rc_direct=$?
rm -f "$W/hang-write"
check "a write that never answers returns 4" 4 "$rc"
check "a direct write that never answers returns 124" 124 "$rc_direct"
[ $((SECONDS - start)) -lt 15 ] && pass "both stopped long before the stub ended" || fail "both stopped long before the stub ended"
grep -qF 'no answer within 1s' "$W/err" && pass "the reason is printed" || fail "the reason is printed"
check "the stopped write left the table as it was" "$(cat "$W/before")" "$(cat "$TAB")"
cat > "$W/late" <<'SH'
#!/usr/bin/env bash
table="$(cat)"
trap 'printf "%s\n" "$table" > "$TAB"; exit 0' TERM
sleep 5 >/dev/null 2>&1 & wait $!
exit 1
SH
chmod +x "$W/late"
printf '5 5 * * * e # HIMMEL-E\n' | CRONTAB_WRITE_TIMEOUT=1 crontab_write "$W/late" 2>/dev/null; rc=$?
check "a write that succeeds as the limit is reached returns 0" 0 "$rc"
check "and its table is the installed one" "5 5 * * * e # HIMMEL-E" "$(cat "$TAB")"
printf '3 3 * * * c # HIMMEL-C\n' | crontab_write "$STUB"
check "a piped table reaches crontab" 1 "$(has '3 3 * * * c # HIMMEL-C')"

seed
crontab_locked_rmw "$STUB" refuse3 2>/dev/null; rc=$?
check "edit refusal code is passed back" 3 "$rc"
check "edit refusal writes nothing" 2 "$(wc -l < "$TAB" | tr -d ' ')"

cat > "$W/read-once" <<'SH'
. "$1" || exit 1
refuse() { return 3; }
crontab_locked_rmw "$2" refuse
SH
cat > "$W/switch-locale" <<'SH'
x=$(LC_ALL=C true)
SH
LC_ALL=xx_NONE "$BASH" "$W/switch-locale" 2>"$W/err"
if grep -q 'switch-locale: .*setlocale' "$W/err"; then
    seed
    LC_ALL=xx_NONE "$BASH" "$W/read-once" "$DIR/crontab-locked-rmw.sh" "$STUB" 2>"$W/err"; rc=$?
    check "a read with an unknown locale still reaches the edit" 3 "$rc"
    check "the read never switches the locale of bash itself" 0 "$(grep -c 'crontab-locked-rmw.sh: .*setlocale' "$W/err")"
else
    echo "SKIP locale switch: this bash does not report it"
fi
if [ "$(uname -s)" = Darwin ]; then
    seed
    lost=0
    for ((i = 0; i < 128; i++)); do
        env -u LC_ALL -u LANG "$BASH" "$W/read-once" "$DIR/crontab-locked-rmw.sh" "$STUB" 2>/dev/null
        [ "$?" -eq 3 ] || lost=$((lost + 1))
    done
    check "128 processes without a locale on macOS all read the table" 0 "$lost"
fi

seed
mkdir -p "$HOME/.himmel/state"
with_lock "$HOME/.himmel/state/crontab.lock" sleep 1 & holder=$!
sleep 0.3
crontab_locked_rmw "$STUB" add_a & waiter=$!
sleep 0.3
if kill -0 "$waiter" 2>/dev/null; then pass "second run is still waiting while the lock is held"; else fail "second run is still waiting while the lock is held"; fi
check "second run has not written while the lock is held" 0 "$(has '1 1 * * * a # HIMMEL-A')"
n=0
while kill -0 "$waiter" 2>/dev/null && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
wait "$waiter"; rc=$?
wait "$holder"
check "waiting run finishes once the lock frees (rc 0)" 0 "$rc"
check "waiting run then wrote its change" 1 "$(has '1 1 * * * a # HIMMEL-A')"

printf '4 4 * * * d # HIMMEL-D\n' | CRONTAB_WRITE_UNAME=Darwin crontab_write "$STUB" 2>"$W/err"
if { : >/dev/tty; } 2>/dev/null; then
    echo "SKIP macOS sentence on stderr (a terminal is attached, so it went there)"
elif grep -qF "choose Don't Allow" "$W/err"; then
    pass "macOS gets the sentence before the write"
else
    fail "macOS gets the sentence before the write"
fi
printf '#!/usr/bin/env bash\nkill -INT $$\nexit 0\n' > "$W/interrupted"
chmod +x "$W/interrupted"
crontab_write "$W/interrupted" < /dev/null >/dev/null 2>&1; rc=$?
check "Ctrl-C reaches the running write" 130 "$rc"

for t in SteeringCull FailureReview Pipeline-Harvest Qmd-Reindex TmpReap DriftFix UpstreamWatch; do
    echo "0 1 * * * /bin/true # HIMMEL-$t"
done > "$W/jobs"
cat > "$W/hang" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then cat "$W/jobs"; else exec sleep 30; fi
SH
chmod +x "$W/hang"
while read -r seam script; do
    mkdir -p "$W/job-home"
    env HOME="$W/job-home" "$seam=$W/hang" CRONTAB_WRITE_TIMEOUT=1 bash "$DIR/../$script" disarm >"$W/out" 2>&1 < /dev/null
    if grep -qF 'no answer within 1s' "$W/out"; then
        pass "$script stops a write that never answers"
    else
        fail "$script stops a write that never answers: $(cat "$W/out")"
    fi
done <<'JOBS'
STEERING_CULL_CRONTAB cleanup/steering-cull-cadence.sh
FAILREV_CRONTAB eval/worker-digest/failure-review-cadence.sh
PIPELINE_CRONTAB luna/pipeline-cadence.sh
QMD_CADENCE_CRONTAB luna/qmd-cadence.sh
TMP_REAP_CADENCE_CRONTAB luna/tmp-reap-cadence.sh
DRIFTFIX_CRONTAB upstreams/drift-fix-cadence.sh
UPSTREAMWATCH_CRONTAB upstreams/upstream-watch-cadence.sh
JOBS

echo
[ "$FAILED" -eq 0 ] && echo "all passed" || echo "$FAILED failed"
[ "$FAILED" -eq 0 ]
