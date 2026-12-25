#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# Promise: the state-feed cadence feeds observe with the open PRs and no chief doc, releases holds even when the feed fails, and arm/disarm manage exactly one */5 entry.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
CAD="$HERE/state-feed-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:?}/state-feed-cadence-test.XXXXXX")" || { echo "test-state-feed-cadence: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

[ -f "$CAD" ] || { fail "state-feed-cadence.sh is present"; echo "state-feed-cadence: $PASS passed, $FAIL failed"; exit 1; }

STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/home" "$TMP/runner"
export HOME="$TMP/home"
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/notify"; chmod +x "$STUB/notify"
cat >"$STUB/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -s "$TMP/tab" ] && { cat "$TMP/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat >"$TMP/tab"
EOF
cat >"$STUB/gh-read" <<EOF
#!/usr/bin/env bash
echo "\$*" >"$TMP/gh.args"
[ "\${STUB_GH_RC:-0}" = 0 ] || exit "\$STUB_GH_RC"
printf '7\tfeat/x\tfalse\tbot\tfalse\t2026-12-22T10:00:00Z\t0\tabc\t2026-12-22T09:00:00Z\t\n'
EOF
cat >"$STUB/observe" <<EOF
#!/usr/bin/env bash
echo "\$*" >"$TMP/observe.args"
cat >"$TMP/observe.stdin"
exit "\${STUB_OBSERVE_RC:-0}"
EOF
printf '#!/usr/bin/env bash\necho held >>"%s/hold.calls"\nexit "${STUB_HOLD_RC:-0}"\n' "$TMP" >"$STUB/hold"
printf 'console.log("alert stub");\n' >"$STUB/alert.ts"
chmod +x "$STUB"/*
mkdir -p "$TMP/root/scripts/state" && printf 'echo yes\n' >"$TMP/root/scripts/state/state-feed-cadence.sh"
unset STATE_FEED_DOC STUB_GH_RC STUB_OBSERVE_RC STUB_HOLD_RC STUB_PRCACHE_RC STUB_PRUNE_RC STUB_PLAN_CHECK_RC STUB_PLAN_REFRESH_RC STUB_CHECKS_RC
export STATE_FEED_ROOT="$TMP/root" STATE_FEED_CRONTAB="$STUB/crontab" STATE_FEED_RUNNER_DIR="$TMP/runner" STATE_FEED_GH_READ="$STUB/gh-read" \
    STATE_FEED_OBSERVE="$STUB/observe" STATE_FEED_HOLD_RELEASE="$STUB/hold" STATE_FEED_RESET_ALERT="$STUB/alert.ts"
cat >"$STUB/worktree" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$TMP/worktree.calls"
case "\$1" in
    pr-cache) [ "\${STUB_PRCACHE_RC:-0}" = 0 ] || exit "\$STUB_PRCACHE_RC"; echo '{"prs":[]}' ;;
    prune)
        case " \$* " in
            *" --accounting-only "*)
                [ -z "\${STUB_REPORT_HANG:-}" ] || exec sleep 60
                echo "clean-garden: full accounting — kept worktrees"
                exit "\${STUB_REPORT_RC:-0}" ;;
        esac
        [ -z "\${STUB_PRUNE_HANG:-}" ] || exec sleep 60
        echo "clean-garden: prune summary — 1 pruned, 0 partial, 0 skipped, 0 failed"
        case " \$* " in *" --no-accounting "*) ;; *) [ -z "\${STUB_REPORT_HANG:-}" ] || exec sleep 60 ;; esac
        exit "\${STUB_PRUNE_RC:-0}" ;;
esac
EOF
mkdir -p "$TMP/shim"
cat >"$TMP/shim/timeout" <<EOF
#!/usr/bin/env bash
[ "\$1" != -k ] || shift 2
dur=\$1; shift
exec "$(command -v timeout)" -k 1 "\${STUB_TIMEOUT:-\$dur}" "\$@"
EOF
chmod +x "$TMP/shim/timeout"
cat >"$STUB/plan-index" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$TMP/plan.calls"
case "\$1" in
    --check) exit "\${STUB_PLAN_CHECK_RC:-1}" ;;
    --refresh) exit "\${STUB_PLAN_REFRESH_RC:-0}" ;;
esac
EOF
chmod +x "$STUB"/*
mkdir -p "$TMP/plan"
export STATE_FEED_STATE_DIR="$TMP/state" STATE_FEED_WORKTREE="$STUB/worktree" STATE_FEED_PLAN_INDEX="$STUB/plan-index" \
    STATE_FEED_PLAN_DIR="$TMP/plan" STATE_FEED_MIRROR_DIR="$TMP/mirror"
export CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/alert-sent" CADENCE_ALERT_SEND_CMD="$STUB/notify"

bash "$CAD" status >"$TMP/st0.out" 2>&1
check "status before arming reads not armed" 'grep -q "^not armed  HIMMEL-StateFeed" "$TMP/st0.out"'
bash "$CAD" arm --dry-run >"$TMP/dry.out" 2>&1; rc=$?
check "arm --dry-run writes nothing" '[ "$rc" = 0 ] && [ ! -s "$TMP/tab" ] && [ ! -e "$TMP/runner/state-feed-cadence.sh" ] && grep -q "DRY state-feed" "$TMP/dry.out"'
bash "$CAD" arm >"$TMP/arm0.out" 2>&1
check "arm defaults to every 5 minutes" '[ "$(grep -c "# HIMMEL-StateFeed" "$TMP/tab")" = 1 ] && grep -q "^\*/5 \* \* \* \* " "$TMP/tab"'
check "the runner is executable, serialised by a lock and carries no --doc" '[ -x "$TMP/runner/state-feed-cadence.sh" ] && grep -q "flock -n" "$TMP/runner/state-feed-cadence.sh" && ! grep -q -- "--doc" "$TMP/runner/state-feed-cadence.sh"'
bash "$CAD" status >"$TMP/st1.out" 2>&1
check "status after arming reads ARMED with the cron fields" 'grep -q "^ARMED      HIMMEL-StateFeed (\*/5 \* \* \* \*)" "$TMP/st1.out"'
bash "$CAD" arm >/dev/null 2>&1; rc=$?
check "a second arm exits 3 and leaves one entry" '[ "$rc" = 3 ] && [ "$(grep -c "# HIMMEL-StateFeed" "$TMP/tab")" = 1 ]'
bash "$CAD" arm --force --every-min 10 --doc /x/doc.md >/dev/null 2>&1
check "arm --force replaces the entry and a named doc reaches the runner" '[ "$(grep -c "# HIMMEL-StateFeed" "$TMP/tab")" = 1 ] && grep -q "^\*/10 " "$TMP/tab" && grep -q -- "--doc /x/doc.md" "$TMP/runner/state-feed-cadence.sh"'
bash "$CAD" arm --every-min 0 >/dev/null 2>&1; rc=$?
check "arm --every-min 0 exits 1" '[ "$rc" = 1 ]'
bash "$CAD" arm --doc relative.md --force >/dev/null 2>&1; rc=$?
check "arm with a relative --doc exits 1" '[ "$rc" = 1 ]'

bash "$CAD" run --repo "$TMP" >"$TMP/run0.out" 2>&1; rc=$?
check "run exits 0 and reads PRs through the read-only wrapper" '[ "$rc" = 0 ] && grep -q "^pr list --limit 200 --json " "$TMP/gh.args"'
check "run feeds observe with --ingest-now, read-ok 1, and no --doc" 'grep -q -- "--ingest-now" "$TMP/observe.args" && grep -q -- "--read-ok 1" "$TMP/observe.args" && ! grep -q -- "--doc" "$TMP/observe.args"'
check "the PR rows reach observe on stdin" 'grep -q "^7	feat/x	" "$TMP/observe.stdin"'
check "run releases expired holds" '[ "$(wc -l <"$TMP/hold.calls")" = 1 ]'
bash "$CAD" run --repo "$TMP" --doc /x/doc.md >/dev/null 2>&1
check "a named doc is passed to observe" 'grep -q -- "--doc /x/doc.md" "$TMP/observe.args"'

STUB_GH_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/run1.out" 2>&1; rc=$?
check "a failed PR read feeds read-ok 0 and fails the run" '[ "$rc" = 1 ] && grep -q -- "--read-ok 0" "$TMP/observe.args"'
STUB_OBSERVE_RC=3 bash "$CAD" run --repo "$TMP" >"$TMP/run2.out" 2>&1; rc=$?
check "a failing feed exits 1 and raises an alert" '[ "$rc" = 1 ] && grep -q "the state database feed failed" "$CADENCE_ALERT_FILE"'
: >"$TMP/hold.calls"
STUB_OBSERVE_RC=3 bash "$CAD" run --repo "$TMP" >/dev/null 2>&1
check "a failing feed does not stop the hold release" '[ "$(wc -l <"$TMP/hold.calls")" = 1 ]'
STUB_HOLD_RC=1 bash "$CAD" run --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing hold release exits 1" '[ "$rc" = 1 ]'
bash "$CAD" run --bogus >/dev/null 2>&1; rc=$?
check "run with an unknown argument exits 1" '[ "$rc" = 1 ]'

bash "$CAD" run-hourly --repo "$TMP" >"$TMP/h0.out" 2>&1; rc=$?
check "run-hourly builds the PR cache, then prunes worktrees with it" '[ "$rc" = 0 ] && sed -n 1p "$TMP/worktree.calls" | grep -q "^pr-cache" && sed -n 2p "$TMP/worktree.calls" | grep -q "^prune --time-budget 240 --no-accounting --pr-cache $TMP/state/wt-prs$"'
check "the daily report runs as its own accounting-only step" 'sed -n 3p "$TMP/worktree.calls" | grep -q "^prune --accounting-only --pr-cache $TMP/state/wt-prs$"'
check "run-hourly refreshes the plan index when the check reads stale" 'grep -q "^--refresh --plan-dir $TMP/plan " "$TMP/plan.calls"'
: >"$TMP/worktree.calls"; : >"$TMP/plan.calls"
STUB_PLAN_CHECK_RC=0 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1
check "a fresh PR cache is reused and a fresh plan index is left alone" '! grep -q "^pr-cache" "$TMP/worktree.calls" && grep -q "^prune " "$TMP/worktree.calls" && ! grep -q "^--refresh" "$TMP/plan.calls"'
rm -f "$TMP/state/wt-prs"
STUB_PRCACHE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failed PR cache read exits 1 and skips the prune" '[ "$rc" = 1 ] && ! tail -n 1 "$TMP/worktree.calls" | grep -q "^prune"'
printf '{}' >"$TMP/state/wt-prs"; touch -d '2 hours ago' "$TMP/state/wt-prs"; : >"$TMP/worktree.calls"
STUB_PRCACHE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a stale PR cache after a failed refresh is never handed to prune" '[ "$rc" = 1 ] && ! grep -q "^prune" "$TMP/worktree.calls"'
STUB_PRUNE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing prune exits 1 and raises an alert" '[ "$rc" = 1 ] && grep -q "the hourly state chores failed" "$CADENCE_ALERT_FILE"'
STUB_PLAN_REFRESH_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing plan index refresh exits 1" '[ "$rc" = 1 ]'
STATE_FEED_PLAN_DIR="$TMP/no-plan" bash "$CAD" run-hourly --repo "$TMP" >"$TMP/h1.out" 2>&1; rc=$?
check "no plan directory skips the index with a warning and exits 0" '[ "$rc" = 0 ] && grep -q "plan index skipped" "$TMP/h1.out"'
check "arm installed the hourly chores entry beside the feed" 'grep -q "^17 \* \* \* \* .*# HIMMEL-StateChores" "$TMP/tab"'
check "arm installed the station checks entry, every 15 minutes" 'grep -q "^\*/15 \* \* \* \* .*state-checks-cadence.sh.*# HIMMEL-StateChecks" "$TMP/tab"'
bash "$CAD" arm --force >/dev/null 2>&1; rc=$?
check "a forced second arm does not double the checks entry" '[ "$rc" = 0 ] && [ "$(grep -c "# HIMMEL-StateChecks" "$TMP/tab")" = 1 ]'
bash "$CAD" status >"$TMP/st2.out" 2>&1
check "status reads the checks entry" 'grep -q "^ARMED      HIMMEL-StateChecks (\*/15 " "$TMP/st2.out"'
printf '#!/usr/bin/env bash\necho "$*" >>"%s/checks.calls"\nexit "${STUB_CHECKS_RC:-0}"\n' "$TMP" >"$STUB/checks"
STATE_FEED_CHECKS="$STUB/checks" bash "$CAD" run-checks --repo "$TMP" >/dev/null 2>&1; rc=$?
check "run-checks runs the station checks on the repo" '[ "$rc" = 0 ] && grep -q "^run --repo $TMP$" "$TMP/checks.calls"'
STUB_CHECKS_RC=1 STATE_FEED_CHECKS="$STUB/checks" bash "$CAD" run-checks --repo "$TMP" >/dev/null 2>&1; rc=$?
check "failing station checks exit 1 and raise an alert" '[ "$rc" = 1 ] && grep -q "the station checks failed" "$CADENCE_ALERT_FILE"'

hourly() { PATH="$TMP/shim:$PATH" STUB_TIMEOUT=5 STUB_PLAN_CHECK_RC=0 bash "$CAD" run-hourly --repo "$TMP" >"$TMP/hr.out" 2>&1; rc=$?; }
next_day() { [ ! -e "$TMP/state/report-last" ] || touch -d '25 hours ago' "$TMP/state/report-last"; }
fresh() { rm -rf "$TMP/state" "$TMP/alert-sent"; : >"$TMP/alerts.log"; : >"$TMP/worktree.calls"; }
reports() { grep -c -- "--accounting-only" "$TMP/worktree.calls"; }

fresh; STUB_REPORT_HANG=1 hourly
check "a hanging report leaves the hourly job green with the cleanup summary and a warning" '[ "$rc" = 0 ] && grep -q "prune summary" "$TMP/hr.out" && grep -q "^WARN state-feed: .*report" "$TMP/hr.out" && ! grep -q "worktree prune failed" "$TMP/hr.out" && [ ! -s "$TMP/alerts.log" ]'
fresh; STUB_PRUNE_HANG=1 hourly
check "a hanging cleanup still fails, names the step and alerts" '[ "$rc" = 1 ] && grep -q "worktree prune failed (step: cleanup, cut off" "$TMP/hr.out" && grep -q "cleanup" "$TMP/alerts.log"'

fresh; STUB_REPORT_HANG=1 hourly; next_day; STUB_REPORT_HANG=1 hourly
check "two timed-out reports in a row do not alarm" '[ "$(reports)" = 2 ] && [ ! -s "$TMP/alerts.log" ]'
next_day; STUB_REPORT_HANG=1 hourly
check "the third timed-out report in a row alarms and the job stays green" '[ "$rc" = 0 ] && grep -q "state-chores-report" "$TMP/alerts.log"'
hourly
check "an hourly run without a report keeps the report alarm set" 'ls "$TMP/alert-sent"/state-chores-report.* >/dev/null 2>&1'
next_day; hourly
check "a good report clears the report alarm" '! ls "$TMP/alert-sent"/state-chores-report.* >/dev/null 2>&1'

fresh; STUB_REPORT_HANG=1 hourly; next_day; STUB_REPORT_HANG=1 hourly; next_day; hourly; next_day; STUB_REPORT_HANG=1 hourly; next_day; STUB_REPORT_HANG=1 hourly
check "a good report between timeouts sets the count back" '[ "$(reports)" = 5 ] && [ ! -s "$TMP/alerts.log" ]'

fresh; STUB_REPORT_HANG=1 hourly; next_day; STUB_REPORT_HANG=1 hourly; next_day; STUB_REPORT_RC=1 hourly; : >"$TMP/alerts.log"; next_day; STUB_REPORT_HANG=1 hourly
check "a report that fails outright between timeouts sets the count back" '! grep -q "state-chores-report" "$TMP/alerts.log"'

fresh; hourly; hourly
check "the report does not run again within the day" '[ "$(reports)" = 1 ]'
touch -d '23 hours ago' "$TMP/state/report-last"; hourly
check "the report does not run after 23 hours" '[ "$(reports)" = 1 ]'
touch -d '24 hours ago' "$TMP/state/report-last"; hourly
check "the report runs again after 24 hours" '[ "$(reports)" = 2 ]'

fresh; STUB_REPORT_RC=1 hourly
check "a report that fails outright fails the job and names the step" '[ "$rc" = 1 ] && grep -q "step: report" "$TMP/hr.out"'

rm -f "$TMP/observe.args"
check "negative control: with nothing running, observe is never called" '[ ! -e "$TMP/observe.args" ]'

bash "$CAD" disarm --dryrun >/dev/null 2>&1; rc=$?
check "disarm with a mistyped flag exits 1 and keeps the entry" '[ "$rc" = 1 ] && grep -q "# HIMMEL-StateFeed" "$TMP/tab"'
cp "$TMP/tab" "$TMP/tab.live"; sed 's/^/#/' "$TMP/tab.live" >"$TMP/tab"
bash "$CAD" status >"$TMP/st3.out" 2>&1
check "a commented-out entry reads not armed" 'grep -q "^not armed  HIMMEL-StateFeed" "$TMP/st3.out"'
cp "$TMP/tab.live" "$TMP/tab"
STATE_FEED_ROOT="$TMP/empty" bash "$CAD" arm --force >/dev/null 2>&1; rc=$?
check "arm from a root without the script exits 2 and leaves the entry alone" '[ "$rc" = 2 ] && [ "$(grep -c "# HIMMEL-StateFeed" "$TMP/tab")" = 1 ]'
check "the script answers the question arm asks" '[ "$(bash "$CAD" knows run-checks)" = yes ]'
mkdir -p "$TMP/oldroot/scripts/state"
printf 'echo "Usage: state-feed-cadence.sh <run|arm>" >&2\nexit 1\n' >"$TMP/oldroot/scripts/state/state-feed-cadence.sh"
cp "$TMP/tab" "$TMP/tab.before"
STATE_FEED_ROOT="$TMP/oldroot" bash "$CAD" arm --force >"$TMP/old.out" 2>&1; rc=$?
check "arm refuses a checkout whose script does not know run-checks" '[ "$rc" = 2 ] && grep -q "does not know run-checks" "$TMP/old.out" && cmp -s "$TMP/tab" "$TMP/tab.before"'
bash "$CAD" disarm --dry-run >/dev/null 2>&1; rc=$?
check "disarm --dry-run keeps the entry" '[ "$rc" = 0 ] && grep -q "# HIMMEL-StateFeed" "$TMP/tab"'
bash "$CAD" disarm >/dev/null 2>&1; rc=$?
check "disarm removes the checks entry and its runner" '! grep -q "# HIMMEL-StateChecks" "$TMP/tab" && [ ! -e "$TMP/runner/state-checks-cadence.sh" ]'
check "disarm removes the entry and the runner" '[ "$rc" = 0 ] && ! grep -q "# HIMMEL-StateFeed" "$TMP/tab" && [ ! -e "$TMP/runner/state-feed-cadence.sh" ]'
bash "$CAD" disarm >"$TMP/dis1.out" 2>&1; rc=$?
check "disarm with nothing armed is a no-op that exits 0" '[ "$rc" = 0 ] && grep -q "nothing armed" "$TMP/dis1.out"'
bash "$CAD" bogus >/dev/null 2>&1; rc=$?
check "an unknown verb exits 1" '[ "$rc" = 1 ]'

echo "state-feed-cadence: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
