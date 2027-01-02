#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
# Promise: the state-feed cadence feeds observe with the open PRs and no chief doc, releases holds even when the feed fails, and arm/disarm manage exactly one */5 entry.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/portable-time.sh
. "$HERE/../lib/portable-time.sh" || exit 1
CAD="$HERE/state-feed-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:?}/state-feed-cadence-test.XXXXXX")" || { echo "test-state-feed-cadence: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

[ -f "$CAD" ] || { fail "state-feed-cadence.sh is present"; echo "state-feed-cadence: $PASS passed, $FAIL failed"; exit 1; }

STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/home" "$TMP/runner" "$TMP/handover"
export HOME="$TMP/home"
unset HIMMEL_CONFIG_DIR DOCTORCAD_WORKTREE_PRUNE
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
export STATE_FEED_DIGEST="$STUB/digest.ts"
printf 'console.log("digest", process.argv[2]);\n' >"$STATE_FEED_DIGEST"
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
        if [ "\${STUB_PRUNE_LOCKED:-0}" = 1 ]; then
            echo "clean-garden: another prune holds the lock — skipped"
            exit 0
        fi
        echo "clean-garden: prune summary — \${STUB_REMOVED:-0} pruned, \${STUB_PARTIAL:-0} partial, 1 skipped, 0 failed"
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
printf '#!/usr/bin/env bash\necho pass >>"%s/pass.calls"\nexit "${STUB_PASS_RC:-0}"\n' "$TMP" >"$STUB/line-pass"
export STATE_FEED_LINE_PASS="$STUB/line-pass"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/red.calls"\nexit "${STUB_RED_RC:-0}"\n' "$TMP" >"$STUB/red-main"
export STATE_FEED_RED_MAIN="$STUB/red-main"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/watch.calls"\nexit 1\n' "$TMP" >"$STUB/phase-watch"
export STATE_FEED_PHASE_WATCH="$STUB/phase-watch"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/lost.calls"\necho "$T3_SEND_PROJECT" >"%s/lost.project"\nexit "${STUB_LOST_RC:-0}"\n' "$TMP" "$TMP" >"$STUB/lost-runs"
export STATE_FEED_LOST_RUNS="$STUB/lost-runs" T3_SEND_DB="$TMP/t3.sqlite" CP_STATE_DIR="$TMP/cp"
mkdir -p "$TMP/cp"
: >"$T3_SEND_DB"
printf '{"v":1,"chiefs":{"old":{"state":"retired","mode":"t3","primary":true,"nwo":"o/r","registered_epoch":9,"threadId":"gone"},"side":{"state":"active","mode":"t3","primary":false,"nwo":"o/r","registered_epoch":8,"threadId":"side-1"},"far":{"state":"active","mode":"t3","primary":true,"nwo":"o/other","registered_epoch":7,"threadId":"far-1"},"c":{"state":"active","mode":"t3","primary":true,"nwo":"O/R","registered_epoch":1,"threadId":"chief-1"}}}\n' >"$TMP/cp/chief-target.json"
chmod +x "$STUB"/*
mkdir -p "$TMP/plan"
export STATE_FEED_STATE_DIR="$TMP/state" STATE_FEED_WORKTREE="$STUB/worktree" STATE_FEED_PLAN_INDEX="$STUB/plan-index" \
    STATE_FEED_PLAN_DIR="$TMP/plan" STATE_FEED_MIRROR_DIR="$TMP/mirror"
printf 'require("fs").appendFileSync(process.env.STUB_WORK_CALLS, process.argv.slice(2).join(" ") + "\\n");\nprocess.exit(Number(process.env.STUB_WORK_RC || 0));\n' >"$STUB/import-work.js"
export STATE_FEED_IMPORT_WORK="$STUB/import-work.js" STUB_WORK_CALLS="$TMP/work.calls"
printf 'require("fs").appendFileSync(process.env.STUB_RUNS_CALLS, process.argv.slice(2).join(" ") + "\\n");\nprocess.exit(Number(process.env.STUB_RUNS_RC || 0));\n' >"$STUB/import-runs.js"
printf 'require("fs").appendFileSync(process.env.STUB_TREE_CALLS, process.argv.slice(2).join(" ") + "\\n");\nprocess.exit(Number(process.env.STUB_TREE_RC || 0));\n' >"$STUB/tree-rows.js"
export STATE_FEED_TREE_ROWS="$STUB/tree-rows.js" STUB_TREE_CALLS="$TMP/tree.calls"
export STATE_FEED_IMPORT_RUNS="$STUB/import-runs.js" STUB_RUNS_CALLS="$TMP/runs.calls" STATE_FEED_RUNS_DIR=
export CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/alert-sent" CADENCE_ALERT_SEND_CMD="$STUB/notify"
unset GCP_WORKER_PROJECT GCP_RUNNERS_PROJECT GCP_RUNNERS_SA STATE_FEED_ALARM_AFTER HIMMEL_MERGE_QUEUE_DIR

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

HANDOVER_DIR="$TMP/handover" USER_SLUG=me bash "$CAD" run --repo "$TMP" >"$TMP/run0.out" 2>&1; rc=$?
check "run exits 0 and reads PRs through the read-only wrapper" '[ "$rc" = 0 ] && grep -q "^pr list --limit 200 --json " "$TMP/gh.args"'
check "run feeds observe with --ingest-now, read-ok 1, and no --doc" 'grep -q -- "--ingest-now" "$TMP/observe.args" && grep -q -- "--read-ok 1" "$TMP/observe.args" && ! grep -q -- "--doc" "$TMP/observe.args"'
check "the PR rows reach observe on stdin" 'grep -q "^7	feat/x	" "$TMP/observe.stdin"'
check "run imports the work lists of the handover bucket named after the repo" '[ "$(cat "$TMP/work.calls")" = "$TMP/handover/me/${TMP##*/}/specs/status" ]'
check "run batches operator asks once for the same bucket" '[ "$(grep -Fxc "digest $TMP/handover/me/${TMP##*/}" "$TMP/run0.out")" = 1 ]'
check "run releases expired holds" '[ "$(wc -l <"$TMP/hold.calls")" = 1 ]'
git init -q "$TMP/origin" && git -C "$TMP/origin" remote add origin https://example.invalid/o/r.git
: >"$TMP/lost.calls"
HANDOVER_DIR="$TMP/handover" USER_SLUG=me bash "$CAD" run --repo "$TMP/origin" >/dev/null 2>&1
check "run looks for threads that stand still and names the repo's active primary chief" 'grep -q -- "^--report $TMP/state/waiting-threads.json --wake --off-file $TMP/cp/off.wake-threads --chief-thread chief-1$" "$TMP/lost.calls"'
check "the look reads the project of the repo it was given" '[ "$(cat "$TMP/lost.project")" = "$TMP/origin" ]'
: >"$TMP/lost.calls"
: >"$TMP/cp/off.wake-threads"
HANDOVER_DIR="$TMP/handover" USER_SLUG=me bash "$CAD" run --repo "$TMP/origin" >/dev/null 2>&1
rm -f "$TMP/cp/off.wake-threads"
check "with off.wake-threads it looks and reports and wakes nobody" '[ "$(cat "$TMP/lost.calls")" = "--report $TMP/state/waiting-threads.json --chief-thread chief-1" ]'
: >"$TMP/lost.calls"
STUB_LOST_RC=3 HANDOVER_DIR="$TMP/handover" USER_SLUG=me bash "$CAD" run --repo "$TMP" >"$TMP/lost1.out" 2>&1; lost_rc=$?
check "a failed look is a warning and not a failed run" '[ "$lost_rc" = "$rc" ] && grep -q "WARN state-feed: the look for threads" "$TMP/lost1.out"'
: >"$TMP/lost.calls"
T3_SEND_DB="$TMP/no-t3" HANDOVER_DIR="$TMP/handover" USER_SLUG=me bash "$CAD" run --repo "$TMP" >/dev/null 2>&1
check "a machine without T3 does not look" '[ ! -s "$TMP/lost.calls" ]'
STATE_FEED_WORK_DIR="$TMP/bucket/specs/status/" bash "$CAD" run --repo "$TMP" >"$TMP/slash.out" 2>&1
check "a trailing slash still sends the bucket to the digest" 'grep -Fxq "digest $TMP/bucket" "$TMP/slash.out"'
bash "$CAD" run --repo "$TMP" --doc /x/doc.md >/dev/null 2>&1
check "a named doc is passed to observe" 'grep -q -- "--doc /x/doc.md" "$TMP/observe.args"'

STUB_GH_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/run1.out" 2>&1; rc=$?
check "a failed PR read feeds read-ok 0 and fails the run" '[ "$rc" = 1 ] && grep -q -- "--read-ok 0" "$TMP/observe.args"'
STUB_OBSERVE_RC=3 bash "$CAD" run --repo "$TMP" >"$TMP/run2.out" 2>&1; rc=$?
check "a failing feed exits 1 and raises an alert" '[ "$rc" = 1 ] && grep -q "the state database feed failed" "$CADENCE_ALERT_FILE"'
: >"$TMP/hold.calls"
STUB_OBSERVE_RC=3 bash "$CAD" run --repo "$TMP" >/dev/null 2>&1
check "a failing feed does not stop the hold release" '[ "$(wc -l <"$TMP/hold.calls")" = 1 ]'
: >"$TMP/hold.calls"
STUB_WORK_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/run3.out" 2>&1; rc=$?
check "work lists that were not imported whole fail the run, and the hold release still runs" '[ "$rc" = 1 ] && grep -q "the work lists were not imported whole" "$TMP/run3.out" && [ "$(wc -l <"$TMP/hold.calls")" = 1 ]'
: >"$TMP/pass.calls"
STUB_PASS_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/run3.out" 2>&1; rc=$?
check "run calls the line pass once; a failing one only warns" '[ "$rc" = 0 ] && [ "$(wc -l <"$TMP/pass.calls")" = 1 ] && grep -q "WARN state-feed: line-pass failed" "$TMP/run3.out"'
: >"$TMP/red.calls"
: >"$TMP/watch.calls"
STUB_RED_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/run4.out" 2>&1; rc=$?
check "run looks once for a red main; a failed look only warns" '[ "$rc" = 0 ] && [ "$(cat "$TMP/red.calls")" = look ] && grep -q "WARN state-feed: the look for a red main failed" "$TMP/run4.out"'
check "run looks once at the safety program; a failed look only warns" '[ "$rc" = 0 ] && [ "$(cat "$TMP/watch.calls")" = look ] && grep -q "WARN state-feed: the look at the safety program failed" "$TMP/run4.out"'
STUB_HOLD_RC=1 bash "$CAD" run --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing hold release exits 1" '[ "$rc" = 1 ]'
printf 'console.log("state-cli", process.argv.slice(2).join(" "), process.env.JIRA_PROJECT_KEY);\nprocess.exit(1);\n' >"$STUB/state-cli.js"
mkdir -p "$HOME/.himmel" && printf 'JIRA_PROJECT_KEY=ACME\n' >"$HOME/.himmel/himmel.conf"
STATE_FEED_STATE_CLI="$STUB/state-cli.js" bash "$CAD" run --repo "$TMP" >"$TMP/run5.out" 2>&1; rc=$?
rm "$HOME/.himmel/himmel.conf"
check "run hands the Jira project to the step that sets the tickets" 'grep -q "^state-cli import github-merges .* ACME$" "$TMP/run5.out"'
check "run records merged PRs once; a failed record only warns" '[ "$rc" = 0 ] && [ "$(grep -c "^state-cli import github-merges $TMP " "$TMP/run5.out")" = 1 ] && grep -q "WARN state-feed: merged pull requests were not recorded" "$TMP/run5.out"'
check "run updates pull rows once; a failed update only warns" '[ "$rc" = 0 ] && [ "$(grep -c "^state-cli import github-pulls $TMP " "$TMP/run5.out")" = 1 ] && grep -q "WARN state-feed: pull request rows were not updated" "$TMP/run5.out"'
KL="$TMP/kitless"
mkdir -p "$KL/scripts/state" "$KL/scripts/handover" "$KL/scripts/luna"
cp "$CAD" "$KL/scripts/state/state-feed-cadence.sh"
ln -s "$HERE/../lib" "$KL/scripts/lib"
printf '#!/usr/bin/env bash\nexit 0\n' >"$KL/scripts/luna/cadence-alert.sh"
printf '#!/usr/bin/env bash\necho "kl-line-pass" >>"%s/kl.calls"\n' "$TMP" >"$KL/scripts/handover/line-pass.sh"
printf '#!/usr/bin/env bash\necho "kl-red-main $*" >>"%s/kl.calls"\n' "$TMP" >"$KL/scripts/handover/red-main.sh"
printf 'if (process.argv[2] === "version-count") console.log("no");\n' >"$KL/scripts/state/himmel-state.mjs"
chmod +x "$KL/scripts/luna/cadence-alert.sh" "$KL/scripts/handover/line-pass.sh" "$KL/scripts/handover/red-main.sh"
: >"$TMP/kl.calls"
check "kitless copy has no chief-kit folder" '[ ! -e "$KL/scripts/handover/chief-kit" ]'
STATE_FEED_LINE_PASS='' STATE_FEED_RED_MAIN='' bash "$KL/scripts/state/state-feed-cadence.sh" run --repo "$TMP" >"$TMP/kl.out" 2>&1; rc=$?
check "with chief-kit absent state-feed runs line-pass.sh and red-main.sh from scripts/handover without warning" '[ "$rc" = 0 ] && grep -qx "kl-line-pass" "$TMP/kl.calls" && grep -qx "kl-red-main look" "$TMP/kl.calls" && ! grep -q "No such file" "$TMP/kl.out" && ! grep -q "WARN state-feed: line-pass failed" "$TMP/kl.out" && ! grep -q "WARN state-feed: the look for a red main failed" "$TMP/kl.out"'
bash "$CAD" run --bogus >/dev/null 2>&1; rc=$?
check "run with an unknown argument exits 1" '[ "$rc" = 1 ]'

mkdir -p "$TMP/ghbin" "$TMP/noenv"
cat >"$TMP/ghbin/gh" <<EOF
#!/usr/bin/env bash
echo "\$*" >>"$TMP/gh.calls"
n="\$(wc -l <"$TMP/gh.calls")"
mode="\$(sed -n "\$((n))p" "$TMP/gh.plan")"
case "\$mode" in
    cut) echo "unexpected end of JSON input" >&2; exit 1 ;;
    504) echo "HTTP 504: 504 Gateway Timeout (https://api.github.com/graphql)" >&2; exit 1 ;;
    slow) exec sleep 20 ;;
esac
while [ \$# -gt 0 ]; do [ "\$1" != --jq ] || break; shift; done
exec jq -r "\$2" "$TMP/gh.json"
EOF
printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "$HIMMEL_ALERT_KIND" "$1" >>"%s/sent.log"\n' "$TMP" >"$STUB/notify-log"
chmod +x "$TMP/ghbin/gh" "$STUB/notify-log"
jq -n '[range(1; 101) | {number: ., headRefName: "feat/b\(.)", isDraft: false, author: {login: "bot"}, isCrossRepository: false, updatedAt: "2026-12-22T10:00:00Z", headRefOid: ("a" * 40), createdAt: "2026-12-22T09:00:00Z", labels: [], mergeable: "MERGEABLE", statusCheckRollup: []}]' >"$TMP/gh.json"

feed() {
    : >"$TMP/gh.calls"; printf '%s\n' "$@" >"$TMP/gh.plan"
    env -u STATE_FEED_GH_READ PATH="$TMP/ghbin:$PATH" GH_READ_ENV_ROOT="$TMP/noenv" GH_READ_QUIET=1 STATE_FEED_STATE_DIR="$TMP/feed-state" \
        STATE_FEED_READ_TIMEOUT=5 CADENCE_ALERT_SEND_CMD="$STUB/notify-log" CADENCE_ALERT_DEDUPE_DIR="$TMP/feed-sent" \
        bash "$CAD" run --repo "$TMP" >"$TMP/feed.out" 2>&1
}
sent() { [ -f "$TMP/sent.log" ] && wc -l <"$TMP/sent.log" || echo 0; }

for first in cut 504 slow; do
    feed "$first" ok; rc=$?
    check "a $first answer is asked again in the same run: all 100 rows, read-ok 1, no alarm" '[ "$rc" = 0 ] && [ "$(wc -l <"$TMP/gh.calls")" = 2 ] && [ "$(grep -c . "$TMP/observe.stdin")" = 100 ] && grep -q -- "--read-ok 1" "$TMP/observe.args" && [ "$(sent)" = 0 ]'
done
check "no question asks for checks, merge state or labels" '! grep -qE "statusCheckRollup|mergeable|labels" "$TMP/gh.calls"'

rm -rf "$TMP/feed-state"
feed cut cut; rc=$?
check "two bad answers with no earlier one: read-ok 0, no rows, run fails, no alarm yet" '[ "$rc" = 1 ] && grep -q -- "--read-ok 0" "$TMP/observe.args" && ! grep -q . "$TMP/observe.stdin" && [ "$(sent)" = 0 ]'
feed 504 504
check "a second miss in a row is still quiet" '[ "$(sent)" = 0 ]'
feed cut 504
check "the third miss in a row rings once, with the cause and that there is no good answer" '[ "$(sent)" = 1 ] && grep -q "^cadence:state-feed state-feed-read: .*3 runs in a row without one, no good answer yet; last error: HTTP 504" "$TMP/sent.log"'
feed cut cut
check "a fourth miss does not ring again" '[ "$(sent)" = 1 ]'
feed ok
feed cut cut; feed cut cut
check "a good run resets the count" '[ "$(sent)" = 1 ]'
printf '%s\n' "$(($(date +%s) - 1200))" >"$TMP/feed-state/read-good"
feed slow slow
check "a good run clears the alarm, and the next one names the age and the timeout" '[ "$(sent)" = 2 ] && tail -n 1 "$TMP/sent.log" | grep -q "last good answer 20 min ago; last error: no answer within 5s"'
feed ok
: >"$TMP/sent.log"
STATE_FEED_ALARM_AFTER=1 feed cut cut
check "the number of misses before the alarm is a setting" '[ "$(sent)" = 1 ]'
STATE_FEED_ALARM_AFTER=5 bash "$CAD" arm --force >/dev/null 2>&1
check "the armed runner carries the alarm setting" 'grep -q "^STATE_FEED_ALARM_AFTER=5$" "$TMP/runner/state-feed-cadence.sh"'
GCP_WORKER_PROJECT="a b" bash "$CAD" arm --force >/dev/null 2>&1
rm -f "$TMP/runner/state-checks-cadence.sh"
bash "$CAD" arm --force >"$TMP/kept.out" 2>&1
check "arm --force keeps the values the shell does not name, in every runner" '[ "$(grep -lx "GCP_WORKER_PROJECT=a\\\\ b" "$TMP"/runner/*.sh | wc -l)" = 3 ] && [ "$(grep -lx "STATE_FEED_ALARM_AFTER=5" "$TMP"/runner/*.sh | wc -l)" = 3 ]'
check "arm --force says which values it kept" 'grep -qx "state-feed: kept from the runner before: GCP_WORKER_PROJECT STATE_FEED_ALARM_AFTER" "$TMP/kept.out"'
bash "$CAD" arm --force --dry-run >"$TMP/keptdry.out" 2>&1
check "arm --force --dry-run says what it would keep, not that it kept it" 'grep -qx "DRY state-feed: would keep from the runner before: GCP_WORKER_PROJECT STATE_FEED_ALARM_AFTER" "$TMP/keptdry.out" && ! grep -q "kept from" "$TMP/keptdry.out"'
cp "$TMP/tab" "$TMP/tab.unpaused"
sed '/# HIMMEL-StateChores/s/^/#2520# /' "$TMP/tab.unpaused" >"$TMP/tab"
GCP_WORKER_PROJECT='' bash "$CAD" arm --force >/dev/null 2>&1
bash "$CAD" arm --force >/dev/null 2>&1
check "the runner of a paused job gives no value back" 'grep -q "^GCP_WORKER_PROJECT=" "$TMP/runner/state-chores-cadence.sh" && ! grep -q "^GCP_WORKER_PROJECT=" "$TMP/runner/state-feed-cadence.sh" "$TMP/runner/state-checks-cadence.sh"'
cp "$TMP/tab.unpaused" "$TMP/tab"
STATE_FEED_ALARM_AFTER=7 GCP_WORKER_PROJECT='' bash "$CAD" arm --force >"$TMP/named.out" 2>&1
check "a value the shell names wins, and an empty one takes it out" '[ "$(grep -h "^STATE_FEED_ALARM_AFTER=" "$TMP/runner/state-feed-cadence.sh")" = STATE_FEED_ALARM_AFTER=7 ] && ! grep -q "^GCP_WORKER_PROJECT=" "$TMP"/runner/*.sh && ! grep -q "kept from" "$TMP/named.out"'
STATE_FEED_ALARM_AFTER='' bash "$CAD" arm --force >/dev/null 2>&1

printf 'require("fs").appendFileSync(process.env.STUB_STATE_CALLS, process.argv.slice(2).join(" ") + "\\n");\nprocess.exit(Number(process.env.STUB_STATE_RC || 0));\n' >"$STUB/state.js"
export STATE_FEED_STATE_CLI="$STUB/state.js" STUB_STATE_CALLS="$TMP/state.calls" STATE_FEED_MIGRATE_SWITCH="$TMP/on.state-migrate"
: >"$STUB_STATE_CALLS"
bash "$CAD" run --repo "$TMP" >/dev/null 2>&1
check "without the switch file the feed migrates nothing" '! grep -q "^migrate" "$STUB_STATE_CALLS"'
: >"$STATE_FEED_MIGRATE_SWITCH"
bash "$CAD" run --repo "$TMP" >/dev/null 2>&1; rc=$?
check "with the switch file the feed asks for the pending migration" '[ "$rc" = 0 ] && grep -qx "migrate pending" "$STUB_STATE_CALLS"'
: >"$TMP/observe.args"
STUB_STATE_RC=1 bash "$CAD" run --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failed migration fails the run and the feed still runs" '[ "$rc" = 1 ] && grep -q -- "--ingest-now" "$TMP/observe.args"'
rm -f "$STATE_FEED_MIGRATE_SWITCH"
: >"$TMP/tree.calls"
STUB_TREE_RC=1 bash "$CAD" run --repo "$TMP" >"$TMP/tree.out" 2>&1; rc=$?
check "the feed brings the filled branch rows up to date and a failed pass only warns" '[ "$rc" = 0 ] && [ "$(cat "$TMP/tree.calls")" = "sync --repo $TMP --kept" ] && grep -q "WARN state-feed: the branch rows" "$TMP/tree.out"'

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
git init -q -b main "$TMP" || exit 1
git -C "$TMP" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m start || exit 1
export HIMMEL_WORKTREE_ALARM=2 HIMMEL_CONFIG_DIR="$TMP/home/.himmel"
bash "$CAD" run-hourly --repo "$TMP" >"$TMP/h0.out" 2>&1; rc=$?
check "run-hourly builds the PR cache, then prunes worktrees with it" '[ "$rc" = 0 ] && sed -n 1p "$TMP/worktree.calls" | grep -q "^pr-cache" && sed -n 2p "$TMP/worktree.calls" | grep -q "^prune --time-budget 240 --no-accounting --pr-cache $TMP/state/wt-prs$"'
check "the daily report runs as its own accounting-only step" 'sed -n 3p "$TMP/worktree.calls" | grep -q "^prune --accounting-only --pr-cache $TMP/state/wt-prs$"'
check "run-hourly refreshes the plan index when the check reads stale" 'grep -q "^--refresh --plan-dir $TMP/plan " "$TMP/plan.calls"'
: >"$TMP/worktree.calls"; : >"$TMP/plan.calls"
STUB_PLAN_CHECK_RC=0 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1
check "a fresh PR cache is reused and a fresh plan index is left alone" '! grep -q "^pr-cache" "$TMP/worktree.calls" && grep -q "^prune " "$TMP/worktree.calls" && ! grep -q "^--refresh" "$TMP/plan.calls"'
STATE_FEED_RUNS_DIR="$TMP/run rows" bash "$CAD" run-hourly --repo "$TMP" >"$TMP/runs.out" 2>&1; rc=$?
check "run-hourly imports the test runs from the set directory" '[ "$rc" = 0 ] && [ "$(cat "$TMP/runs.calls")" = "$TMP/run rows" ]'
: >"$TMP/worktree.calls"
STUB_RUNS_RC=1 STATE_FEED_RUNS_DIR="$TMP/run rows" bash "$CAD" run-hourly --repo "$TMP" >"$TMP/runs.out" 2>&1; rc=$?
check "a run import that skipped lines warns and the chores still run" '[ "$rc" = 0 ] && grep -q "WARN state-feed: test runs were not imported whole" "$TMP/runs.out" && grep -q "^prune " "$TMP/worktree.calls"'
: >"$TMP/runs.calls"
bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1
check "with no runs directory set, run-hourly imports no runs" '[ ! -s "$TMP/runs.calls" ]'
hour() { bash "$CAD" run-hourly --repo "$TMP" >"$TMP/hour.out" 2>&1; rc=$?; }
grow() { git -C "$TMP" worktree add -q --detach "$TMP/unusual place/$1" main || exit 1; }
grow one; hour
check "growth below the alarm passes" '[ "$rc" = 0 ]'
grow two; hour
check "the primary checkout does not count towards growth above the alarm" '[ "$rc" = 0 ]'
git init -q -b main "$TMP/other-repo" || exit 1
git -C "$TMP/other-repo" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m start || exit 1
for name in a b c d; do
    git -C "$TMP/other-repo" worktree add -q --detach "$TMP/other-$name" main || exit 1
done
bash "$CAD" run-hourly --repo "$TMP/other-repo" >"$TMP/other.out" 2>&1; rc=$?
check "a different repository starts with its own count" '[ "$rc" = 0 ]'
grow three; CADENCE_ALERT_SEND_CMD="$STUB/notify-log" hour
check "growth elsewhere above the alarm with no removal fails and alerts" '[ "$rc" = 1 ] && grep -q "worktrees grew from 2 to 3" "$TMP/hour.out" && grep -q "worktree count grew" "$CADENCE_ALERT_FILE"'
check "the growth alert uses the monitoring kind" 'grep -q "^cadence:state-chores state-chores-pile: " "$TMP/sent.log"'
hour
check "an unchanged count passes after a growth alert" '[ "$rc" = 0 ]'
grow four; STUB_PRUNE_LOCKED=1 hour
check "growth while another prune holds the lock passes" '[ "$rc" = 0 ] && grep -q "another prune holds the lock" "$TMP/hour.out"'
hour
check "the skipped prune left the previous count intact" '[ "$rc" = 1 ] && grep -q "worktrees grew from 3 to 4" "$TMP/hour.out"'
grow five; STUB_REMOVED=1 hour
check "growth with a removal passes" '[ "$rc" = 0 ]'
grow six; STUB_PARTIAL=1 hour
check "a removed checkout with its branch left behind counts as a removal" '[ "$rc" = 0 ]'
rm -f "$TMP/state/wt-prs"
STUB_PRCACHE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failed PR cache read exits 1 and skips the prune" '[ "$rc" = 1 ] && ! tail -n 1 "$TMP/worktree.calls" | grep -q "^prune"'
printf '{}' >"$TMP/state/wt-prs"; portable_touch_ago 120 "$TMP/state/wt-prs"; : >"$TMP/worktree.calls"
STUB_PRCACHE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a stale PR cache after a failed refresh is never handed to prune" '[ "$rc" = 1 ] && ! grep -q "^prune" "$TMP/worktree.calls"'
STUB_PRUNE_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing prune exits 1 and raises an alert" '[ "$rc" = 1 ] && grep -q "the hourly state chores failed" "$CADENCE_ALERT_FILE"'
STUB_PLAN_REFRESH_RC=1 bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
check "a failing plan index refresh exits 1" '[ "$rc" = 1 ]'
: >"$TMP/worktree.calls"; : >"$TMP/work.calls"
STUB_WORK_RC=1 bash "$CAD" run-hourly --repo "$TMP" >"$TMP/no-inventory.out" 2>&1; rc=$?
grep -q "^prune" "$TMP/worktree.calls"; prune_match=$?
check "inventory runs even with a warm cache and failure stops the prune" '[ "$rc" = 1 ] && grep -Fq " $TMP $TMP/state/wt-prs" "$TMP/work.calls" && [ "$prune_match" = 1 ]'
rm -f "$TMP/state/wt-prs"; : >"$TMP/worktree.calls"; : >"$TMP/work.calls"
DOCTORCAD_WORKTREE_PRUNE=off bash "$CAD" run-hourly --repo "$TMP" >"$TMP/off.out" 2>&1; rc=$?
grep -q "^prune" "$TMP/worktree.calls"; prune_match=$?
check "DOCTORCAD_WORKTREE_PRUNE=off stops the hourly worktree clean-up, not the inventory" '[ "$rc" = 0 ] && [ "$prune_match" = 1 ] && [ -s "$TMP/work.calls" ] && grep -q "clean-up is off" "$TMP/off.out"'
mkdir -p "$HOME/.himmel"
printf '%s\n' '{"policy":{"DOCTORCAD_WORKTREE_PRUNE":"off"}}' >"$HOME/.himmel/config.json"
: >"$TMP/worktree.calls"; : >"$TMP/plan.calls"
bash "$CAD" run-hourly --repo "$TMP" >/dev/null 2>&1; rc=$?
grep -q "^prune" "$TMP/worktree.calls"; prune_match=$?
check "the config switch stops the clean-up with no env set, and the plan index still refreshes" '[ "$rc" = 0 ] && [ "$prune_match" = 1 ] && grep -q "^--refresh " "$TMP/plan.calls"'
rm -f "$HOME/.himmel/config.json"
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
room() { : >"$CADENCE_ALERT_FILE"; env "$@" PATH="$TMP/room:$PATH" STATE_FEED_CHECKS="$STUB/checks" bash "$CAD" run-checks --repo "$TMP" >/dev/null 2>&1; }
mkdir -p "$TMP/room"
printf '#!/usr/bin/env bash\n[ -z "${STUB_FAILED:-}" ] || echo "$STUB_FAILED loaded failed failed Copy"\n' >"$TMP/room/systemctl"; chmod +x "$TMP/room/systemctl"
printf 'MemTotal: 1000 kB\nMemAvailable: 500 kB\n' >"$TMP/mem.ok"; printf 'MemTotal: 1000 kB\nMemAvailable: 30 kB\n' >"$TMP/mem.low"
room STATE_FEED_DISK_LIMIT=101 STATE_FEED_MEMINFO="$TMP/mem.ok"
check "with room on the disks and in memory and no failed backup nothing is raised" '! grep -qE "disk-full|memory-full|backup-failed" "$CADENCE_ALERT_FILE"'
room STATE_FEED_DISK_LIMIT=0 STATE_FEED_MEMINFO="$TMP/mem.low" STUB_FAILED=drive-backup.service
check "a full disk, full memory and a failed backup job are each an alert" 'grep -q "disk-full / is .* % full" "$CADENCE_ALERT_FILE" && grep -q "memory-full only 3 % of the memory is free" "$CADENCE_ALERT_FILE" && grep -q "backup-failed a backup job failed: drive-backup.service" "$CADENCE_ALERT_FILE"'

room -u TMPDIR STATE_FEED_DISK_LIMIT=0 STATE_FEED_MEMINFO="$TMP/mem.ok"
check "the system's scratch folder is looked at without TMPDIR too" 'grep -qF "$(env -u TMPDIR node -p "require(\"os\").tmpdir()") is " "$CADENCE_ALERT_FILE"'

printf '#!/usr/bin/env bash\nexit 1\n' >"$TMP/room/systemctl"
: >"$CADENCE_ALERT_FILE"
PATH="$TMP/room:$PATH" STATE_FEED_MEMINFO="$TMP/none" STATE_FEED_DISK_LIMIT=101 STATE_FEED_CHECKS="$STUB/checks" bash "$CAD" run-checks --repo "$TMP" >"$TMP/unread.out" 2>&1
check "what cannot be read is neither an alert nor good" 'grep -q "memory-full could not be read" "$TMP/unread.out" && grep -q "backup-failed could not be read" "$TMP/unread.out" && ! grep -qE "memory-full|backup-failed" "$CADENCE_ALERT_FILE"'

hourly() { PATH="$TMP/shim:$PATH" STUB_TIMEOUT=5 STUB_PLAN_CHECK_RC=0 bash "$CAD" run-hourly --repo "$TMP" >"$TMP/hr.out" 2>&1; rc=$?; }
next_day() { [ ! -e "$TMP/state/report-last" ] || portable_touch_ago 1500 "$TMP/state/report-last"; }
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
portable_touch_ago 1380 "$TMP/state/report-last"; hourly
check "the report does not run after 23 hours" '[ "$(reports)" = 1 ]'
portable_touch_ago 1440 "$TMP/state/report-last"; hourly
check "the report runs again after 24 hours" '[ "$(reports)" = 2 ]'

fresh; STUB_REPORT_RC=1 hourly
check "a report that fails outright fails the job and names the step" '[ "$rc" = 1 ] && grep -q "step: report" "$TMP/hr.out"'

rm -f "$TMP/observe.args"
check "negative control: with nothing running, observe is never called" '[ ! -e "$TMP/observe.args" ]'

bash "$CAD" disarm --dryrun >/dev/null 2>&1; rc=$?
check "disarm with a mistyped flag exits 1 and keeps the entry" '[ "$rc" = 1 ] && grep -q "# HIMMEL-StateFeed" "$TMP/tab"'
cp "$TMP/tab" "$TMP/tab.live"; sed 's/^/#/' "$TMP/tab.live" >"$TMP/tab"
bash "$CAD" status >"$TMP/st3.out" 2>&1
check "a commented-out entry reads paused" 'grep -q "^paused     HIMMEL-StateFeed" "$TMP/st3.out"'
cp "$TMP/tab.live" "$TMP/tab"
STATE_FEED_ROOT="$TMP/empty" bash "$CAD" arm --force >/dev/null 2>&1; rc=$?
check "arm from a root without the script exits 2 and leaves the entry alone" '[ "$rc" = 2 ] && [ "$(grep -c "# HIMMEL-StateFeed" "$TMP/tab")" = 1 ]'
check "the script answers the question arm asks" '[ "$(bash "$CAD" knows run-checks)" = yes ]'
mkdir -p "$TMP/oldroot/scripts/state"
printf 'echo "Usage: state-feed-cadence.sh <run|arm>" >&2\nexit 1\n' >"$TMP/oldroot/scripts/state/state-feed-cadence.sh"
cp "$TMP/tab" "$TMP/tab.before"
STATE_FEED_ROOT="$TMP/oldroot" bash "$CAD" arm --force >"$TMP/old.out" 2>&1; rc=$?
check "arm refuses a checkout whose script does not know run-checks" '[ "$rc" = 2 ] && grep -q "does not know run-checks" "$TMP/old.out" && cmp -s "$TMP/tab" "$TMP/tab.before"'
sed '/# HIMMEL-StateChores/s/^/#2520# /' "$TMP/tab" >"$TMP/tab.paused"; cp "$TMP/tab.paused" "$TMP/tab"
bash "$CAD" arm --force >"$TMP/paused.out" 2>&1; rc=$?
check "arm --force leaves a paused job paused" '[ "$rc" = 0 ] && [ "$(grep -c "# HIMMEL-StateChores" "$TMP/tab")" = 1 ] && grep -q "^#2520# .*# HIMMEL-StateChores" "$TMP/tab" && grep -q "HIMMEL-StateChores is paused" "$TMP/paused.out"'
bash "$CAD" status >"$TMP/st4.out" 2>&1
check "status says paused" 'grep -q "^paused     HIMMEL-StateChores" "$TMP/st4.out"'
cp "$TMP/tab" "$TMP/tab.kept"
sed '/# HIMMEL-StateChores/s/$/ off during maintenance/' "$TMP/tab.kept" >"$TMP/tab"; cp "$TMP/tab" "$TMP/tab.noted"
bash "$CAD" arm --force >/dev/null 2>&1; rc=$?
bash "$CAD" status >"$TMP/st7.out" 2>&1
check "a paused entry with a note after its marker stays paused" '[ "$rc" = 0 ] && grep -q "^paused     HIMMEL-StateChores" "$TMP/st7.out" && [ "$(grep -F "# HIMMEL-StateChores" "$TMP/tab")" = "$(grep -F "# HIMMEL-StateChores" "$TMP/tab.noted")" ]'
{ grep -v "HIMMEL-StateChores" "$TMP/tab.kept"; echo "# HIMMEL-StateChores runs hourly";echo "# Hourly chores use the marker # HIMMEL-StateChores"; } >"$TMP/tab"
bash "$CAD" status >"$TMP/st5.out" 2>&1
check "a plain comment naming a job does not read paused" 'grep -q "^not armed  HIMMEL-StateChores" "$TMP/st5.out"'
cp "$TMP/tab.kept" "$TMP/tab"
{ grep -v "HIMMEL-StateChores" "$TMP/tab.kept"; echo '#0~10 * * * * "runner" # HIMMEL-StateChores'; } >"$TMP/tab"
bash "$CAD" status >"$TMP/st6.out" 2>&1
check "a paused entry with a random minute range reads paused" 'grep -q "^paused     HIMMEL-StateChores" "$TMP/st6.out"'
cp "$TMP/tab.kept" "$TMP/tab"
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
