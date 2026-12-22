#!/usr/bin/env bash
# evidence: check-ci.sh --no-wait reads the checks once and answers at once with no sleep, exit 7 for a pending check, 0 for green, and still refuses a red check or a moved PR head (https://github.com/yotamleo-org/Himmel).
# verify: feature
# mutate: scripts/check-ci.sh::[ -z "$pend" ] || _no_wait_pending "$pend"
# not-shown: the --max-wait spent inside a --grace window exit, which scripts/test-check-ci.sh cases GB-a to GB-c cover (https://github.com/yotamleo-org/Himmel)
# not-shown: the T3 v2 merge callers of --no-wait, which land in the second slice of this ticket (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/check-ci.sh ] || fail "no check-ci.sh at this ref"
[ -f scripts/test-check-ci.sh ] || fail "no check-ci test suite at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-12948.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

awk '/^cat > "\$STUBDIR\/gh" <<.EOF.$/ { f = 1; next } f && /^EOF$/ { exit } f' scripts/test-check-ci.sh > "$w/gh"
[ -s "$w/gh" ] || fail "no gh stub in the test suite"
cat > "$w/sleep" <<'SLEEP_EOF'
#!/usr/bin/env bash
echo "sleep $*" >> "$(dirname "$0")/sleepcount"
exit 0
SLEEP_EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/alert-sender"
chmod +x "$w/gh" "$w/sleep" "$w/alert-sender"
printf '{}\n' > "$w/access.json"

ci() {
    local rows="$1" head="$2"; shift 2
    local f
    for f in args count watch api headc statuses reviews freshness-reads comments claims reqrows-count msc rules-reads producers-seq-count sleepcount alerts.log; do : > "$w/$f"; done
    rm -f "$w/watch-started" "$w/watch-ran"
    env -u GH_TOKEN -u GITHUB_TOKEN PATH="$w:$PATH" \
        CHECK_CI_CACHE=0 \
        GH_STUB_MODE=except-ctx GH_STUB_ARGS="$w/args" GH_STUB_COUNT="$w/count" GH_STUB_WATCH="$w/watch" \
        GH_STUB_API="$w/api" GH_STUB_HEADC="$w/headc" GH_STUB_STATUSES="$w/statuses" GH_STUB_REVIEWS="$w/reviews" \
        GH_STUB_FRESHNESS_READS="$w/freshness-reads" GH_STUB_COMMENTS="$w/comments" GH_STUB_CLAIMS="$w/claims" \
        GH_STUB_MSC="$w/msc" GH_STUB_HEAD="$head" GH_STUB_DECISION=null GH_STUB_THREADS=0 GH_STUB_FRESHNESS=fresh \
        GH_STUB_FILES=README.md GH_STUB_MPR=none GH_STUB_RULES=none GH_STUB_CLASSIC=none GH_STUB_PRODUCERS=none \
        GH_STUB_STATUSCTX=none GH_STUB_RUNS=none GH_STUB_CHECKS="$rows" GH_STUB_MERGE_STATE=CLEAN GH_STUB_MERGE_HEAD=sha1 \
        HIMMEL_CONSOLE_LEG=0 MERGE_BLOCK_ALERT_DIR="$w/alert-sentinels" MERGE_BLOCK_ALERT_CMD="$w/alert-sender" \
        TELEGRAM_ACCESS_PATH="$w/access.json" HIMMEL_TEST_FIXTURE=1 MERGE_WATCH_ALERT_BRIDGE_ROOT="$w/chief-bridge" \
        CHECK_CI_POLL_INTERVAL=0 CHECK_CI_SETTLE=0 CHECK_CI_SLEEP_CMD="$w/sleep" CHECK_CI_PROBE_INTERVAL=1 \
        GH_BUDGET_PREFLIGHT=0 GH_BUDGET_JITTER_MAX=0 HIMMEL_QUOTA_DIR="$w/quota" CR_APP=1 \
        bash scripts/check-ci.sh "$@" > "$w/out" 2> "$w/err"
    rc=$?
    sleeps="$(wc -l < "$w/sleepcount" | tr -d ' ')"
}

echo "1. a pending check under --no-wait answers at once with exit 7 and no sleep"
ci $'pass:unit-tests\npending:shard-1' stable --no-wait
cat "$w/out"
echo "exit=$rc sleeps=$sleeps"
[ "$rc" -eq 7 ] || fail "a pending check did not exit 7 (exit $rc)"
[ "$sleeps" -eq 0 ] || fail "a pending check slept $sleeps time(s)"
grep -qF "no-wait state=pending" "$w/out" || fail "no structured pending state"

echo "2. green CI under --no-wait exits 0"
ci "pass:unit-tests" stable --no-wait
echo "exit=$rc sleeps=$sleeps"
[ "$rc" -eq 0 ] || fail "green CI did not exit 0 (exit $rc)"
[ "$sleeps" -eq 0 ] || fail "green CI slept $sleeps time(s)"

echo "3. control: a red check still exits 1 under --no-wait"
ci $'fail:unit-tests\npending:shard-1' stable --no-wait
echo "exit=$rc sleeps=$sleeps"
[ "$rc" -eq 1 ] || fail "a red check did not exit 1 (exit $rc)"

echo "4. control: a PR head that moves during the run still refuses"
ci "pass:unit-tests" moving --no-wait
echo "exit=$rc sleeps=$sleeps"
[ "$rc" -eq 2 ] || fail "a moved head did not exit 2 (exit $rc)"

echo "EVIDENCE-CLAIM holds"
exit 0
