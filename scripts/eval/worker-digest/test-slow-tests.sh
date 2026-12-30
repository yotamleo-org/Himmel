#!/usr/bin/env bash
# test-slow-tests.sh - hermetic suite for the speed ticket of a slow test file.
# Promise: a slow test file of our own branches gets one ticket, and only its name and two numbers leave this computer.
# shellcheck disable=SC2016,SC2034  # check() evals single-quoted asserts that read these vars
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ST="$HERE/slow_tests.py"
CAD="$HERE/failure-review-cadence.sh"
TMP="$(. "$HERE/../../lib/himmel-tmp.sh" && himmel_tmp_mkdir slow-tests-test)" || { echo "test-slow-tests: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/disk"
export HIMMEL_TMP_ROOT="$TMP/disk"
export JIRA_PROJECT_KEY=ACME
export CADENCE_ALERT_FILE="$TMP/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/alert-sent" CADENCE_ALERT_STREAK_DIR="$TMP/streak"
export CADENCE_ALERT_SEND_FAILED_MARK="$TMP/send-failed" CADENCE_ALERT_SEND_CMD="$TMP/alert-send"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
lines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >>"%s"\n' "$TMP/alert-sent.log" >"$TMP/alert-send"
chmod +x "$TMP/alert-send"

REPO="$TMP/repo"
mkdir -p "$REPO/scripts/a" "$REPO/scripts/b" "$REPO/scripts/c"
git -C "$REPO" init -q
for f in a/test-one.sh a/test-two.sh a/test-three.sh a/test-four.sh a/test-five.sh a/test-six.sh a/test-twice.sh b/test-twice.sh c/plain.sh; do
    : >"$REPO/scripts/$f"
done
git -C "$REPO" add scripts
git -C "$REPO" -c user.name=t -c user.email=t@example.invalid commit -qm fixture
git -C "$REPO" update-ref refs/remotes/origin/main HEAD

BIN="$TMP/bin"; mkdir -p "$BIN"
cat >"$BIN/gh" <<'EOF'
#!/usr/bin/env python3
import json, os, re, sys, zipfile
d = os.environ["S"]
a = sys.argv[1:]
with open(d + "/gh.log", "a") as fh:
    fh.write(" ".join(a) + "\n")
if os.path.exists(d + "/gh.fail"):
    sys.exit("gh: HTTP 500")
runs = []
if os.path.exists(d + "/runs"):
    with open(d + "/runs") as fh:
        runs = [line.split() for line in fh]
if a[0] == "api":
    url = a[-1]
    m = re.search(r"/workflows/ci\.yml/runs\?.*created=(\d{4}-\d\d-\d\d)", url)
    if m:
        print(json.dumps([{"workflow_runs": [
            {"id": int(i), "run_attempt": int(n), "status": "completed", "created_at": c,
             "head_repository": {"full_name": head}, "repository": {"full_name": "o/r"}}
            for i, n, head, c in runs if c[:10] == m.group(1)]}]))
        sys.exit(0)
    m = re.search(r"/actions/runs/(\d+)/artifacts", url)
    if m:
        top = "%s/dl/%s" % (d, m.group(1))
        arts = []
        for i, n in enumerate(sorted(os.listdir(top)) if os.path.isdir(top) else []):
            aid = int(m.group(1)) * 100 + i
            z = "%s/%d.zip" % (d, aid)
            with zipfile.ZipFile(z, "w", zipfile.ZIP_DEFLATED) as out:
                for f in os.listdir(os.path.join(top, n)):
                    out.write(os.path.join(top, n, f), f)
            if os.path.exists("%s/encrypt.%s" % (d, m.group(1))):
                with open(z, "rb") as fh:
                    raw = bytearray(fh.read())
                raw[raw.find(b"PK\x01\x02") + 8] |= 1
                with open(z, "wb") as fh:
                    fh.write(raw)
            arts.append({"id": aid, "name": n, "expired": False, "size_in_bytes": os.path.getsize(z)})
        print(json.dumps([{"artifacts": arts}]))
        sys.exit(0)
    m = re.search(r"/actions/artifacts/(\d+)/zip$", url)
    if m:
        with open("%s/%s.zip" % (d, m.group(1)), "rb") as fh:
            sys.stdout.buffer.write(fh.read())
        sys.exit(0)
sys.exit("gh stub: unexpected " + " ".join(a))
EOF
cat >"$BIN/jira" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$S/calls.log"
[ ! -f "$S/jira.fail" ] || { echo "HTTP 503" >&2; exit 1; }
op="$1"; shift
case "$op" in
  list) lbl="$(printf '%s' "$*" | sed -n 's/.*labels = "\([^"]*\)".*/\1/p')"
    [ ! -f "$S/fail.$lbl" ] || { echo "HTTP 503" >&2; exit 1; }
    [ ! -f "$S/kill.$lbl" ] || { kill -KILL "$PPID"; exit 1; }
    [ ! -f "$S/list.$lbl" ] || cat "$S/list.$lbl" ;;
  create|comment)
    if [ "$op" = create ] && [ -s "$S/create.log" ] && [[ " $* " != *" --new-reason "* ]]; then
      echo "jira create refused, nothing was filed: an open ticket already holds this topic; pass --new-reason <why>" >&2; exit 1
    fi
    n=$(( $(cat "$S/n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$S/n"
    all="$op $*"
    while [ $# -gt 0 ]; do case "$1" in --desc-file|--comment-file) cp "$2" "$S/body.$n"; shift 2 ;; *) shift ;; esac; done
    printf '%s\n' "$all" >>"$S/$op.log"
    if [ "$op" = create ]; then
      [ ! -f "$S/answer.lost" ] || exit 1
      echo "Created ACME-$((9000 + n))"
      [ ! -f "$S/move.fail" ] || { echo "jira: --new-reason: stand-in" >&2; echo "GATE ACME-$((9000 + n)) stand-in" >&2; echo "jira: PARTIAL: Created ACME-$((9000 + n)) but transition to Backlog failed: HTTP 503 made-up-answer-text" >&2; exit 1; }
    else echo "Comment added"; fi ;;
  *) exit 9 ;;
esac
EOF
cat >"$BIN/notify" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$S/notify.log"
EOF
chmod +x "$BIN/gh" "$BIN/jira" "$BIN/notify"
export FAILURE_ROUTER_NOTIFY_CMD="$BIN/notify"

new_case() { export S="$TMP/case-$1"; mkdir -p "$S"; }
run() { printf '%s %s %s %sT01:00:00Z\n' "$1" "$2" "${4:-o/r}" "$3" >>"$S/runs"; }
rec() { mkdir -p "$S/dl/$1/slow-tests-shard$2-attempt$3"; printf '%b\n' "$4" >>"$S/dl/$1/slow-tests-shard$2-attempt$3/slow-tests.tsv"; }
man() { mkdir -p "$S/dl/$1/shell-unit-manifest-ubuntu-latest-shard$2"; printf '%s\n' "$3" >>"$S/dl/$1/shell-unit-manifest-ubuntu-latest-shard$2/manifest-shard$2.txt"; }
collect() {
    local day="$1" mode="${2:---live}"
    shift
    [ $# -eq 0 ] || shift
    python3 "$ST" collect "$mode" --repo "$REPO" --state "$S/state.json" --now "${day}T06:00:00Z" \
        --gh-bin "$BIN/gh" --jira-bin "$BIN/jira" ${1+"$@"} >"$S/out.log" 2>&1
}
creates() { lines "$S/create.log"; }

echo "B1. two runs, three records of one file: one ticket"
new_case b1
run 101 1 2026-10-05; run 102 1 2026-10-06
rec 101 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 101 1 'ran 0 scripts/a/test-one.sh'
rec 102 1 1 'suite\tscripts/a/test-one.sh\t650\t600'; rec 102 1 1 'row\tscripts/a/test-one.sh\t4000\t3000'; man 102 1 'ran 0 scripts/a/test-one.sh'
collect 2026-10-07 --dry-run; rc=$?
check "a dry run names the file and its numbers" '[ "$rc" = 0 ] && grep -q "would file slow/test-one.sh: slowest 700 s, cap 600 s, slowest 4000 ms, cap 3000 ms, runs 2" "$S/out.log"'
check "a dry run makes no Jira call and keeps no state" '[ ! -f "$S/calls.log" ] && [ ! -f "$S/state.json" ]'
collect 2026-10-07; rc=$?
check "one ticket" '[ "$rc" = 0 ] && [ "$(creates)" = 1 ]'
check "its labels are failure-loop and the file label" 'grep -q -- "--labels failure-loop,fl-slow-test-one-sh,standalone" "$S/create.log"'
printf '%s\n' "Slow test file (speed ticket)." "" "## Impact" "A test file runs longer than its time limit, so every pull request that runs it waits." \
    "## What" "CI found this test file slower than its limit." "## Why" "A slow test is not a fault, so it does not turn CI red. It needs its own ticket." \
    "## Plan" "1. Find where the time goes and make the test file faster." "## DoD" "- The test file stays under its limit in the next CI runs." \
    "## Proof" "The next CI runs write no slow record for this file." "## Agent detail" "- class: slow/test-one.sh" "- slowest time: 700 s" "- cap: 600 s" \
    "- slowest time: 4000 ms" "- cap: 3000 ms" "- runs: 2" >"$TMP/want.body"
check "the body is the fixed text, the file name and the numbers" 'cmp -s "$TMP/want.body" "$S/body.1"'
check "the filed ticket goes to intake" 'grep -q "^intake ACME-9001 " "$S/notify.log"'
collect 2026-10-07; rc=$?
check "the next call downloads and files nothing again" '[ "$rc" = 0 ] && [ "$(creates)" = 1 ] && [ ! -f "$S/comment.log" ] && [ "$(grep -c "artifacts/101[0-9][0-9]/zip" "$S/gh.log")" = 4 ]'

echo "B2. a record that is not a known test file and two numbers files nothing"
new_case b2
run 201 1 2026-10-06
rec 201 1 1 'suite\tscripts/a/test-none.sh\t700\t600'
rec 201 1 1 'suite\tscripts/c/plain.sh\t700\t600'
rec 201 1 1 'suite\tscripts/a/test-twice.sh\t700\t600'
rec 201 1 1 'suite\telsewhere/test-one.sh\t700\t600'
rec 201 1 1 'suite\tscripts/a/test-one.sh;id\t700\t600'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t700$(id)\t600'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t700\t600\textra'
rec 201 1 1 'other\tscripts/a/test-one.sh\t700\t600'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t700\nsuite\tscripts/a/test-two.sh'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t700\t600\r'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t0\t600'
rec 201 1 1 'suite\tscripts/a/test-one.sh\t600\t600'
for p in scripts/a/test-none.sh scripts/c/plain.sh scripts/a/test-twice.sh elsewhere/test-one.sh 'scripts/a/test-one.sh;id' scripts/a/test-one.sh scripts/a/test-two.sh; do man 201 1 "ran 0 $p"; done
rec 201 2 1 "$(printf 'suite\\tscripts/a/test-three.sh\\t700\\t600\\n%.0s' $(seq 1 2000))"; man 201 2 'ran 0 scripts/a/test-three.sh'
collect 2026-10-07; rc=$?
check "nothing is filed" '[ "$rc" = 0 ] && [ "$(creates)" = 0 ]'
check "the log counts the refused lines and the file over 64 KiB" 'grep -q "run 201 attempt 1: refused 13 lines" "$S/out.log" && grep -q "slow-tests-shard2-attempt1 is over 64 KiB" "$S/out.log"'
check "the log carries none of the record text" '! grep -q "test-none\|;id\|extra" "$S/out.log"'
check "the run is read" 'grep -q "201/1" "$S/state.json"'

echo "B3. a Jira failure leaves the run unread; old runs and second attempts are read"
new_case b3
run 301 1 2026-10-05
rec 301 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 301 1 'ran 0 scripts/a/test-one.sh'
: >"$S/jira.fail"
collect 2026-10-07; rc=$?
check "exit is not 0 and the run stays unread" '[ "$rc" != 0 ] && ! grep -q "301/1" "$S/state.json"'
collect 2026-10-08; collect 2026-10-08
check "two failed days send no alert" '[ "$(lines "$TMP/alert-sent.log")" = 0 ]'
collect 2026-10-09
check "the third failed day sends one alert" '[ "$(lines "$TMP/alert-sent.log")" = 1 ]'
collect 2026-10-10
check "a fourth sends no second one" '[ "$(lines "$TMP/alert-sent.log")" = 1 ]'
rm -f "$S/jira.fail"
collect 2026-10-10; rc=$?
check "the next call files it once and reads the run" '[ "$rc" = 0 ] && [ "$(creates)" = 1 ] && grep -q "301/1" "$S/state.json"'
check "a good run clears the alert" '! ls "$CADENCE_ALERT_DEDUPE_DIR"/slow-tests.* >/dev/null 2>&1'
printf 'ACME-9001\tTask\tBacklog\tx\n' >"$S/list.fl-slow-test-one-sh"
run 300 1 2026-10-04
rec 300 1 1 'suite\tscripts/a/test-one.sh\t900\t600'; man 300 1 'ran 0 scripts/a/test-one.sh'
collect 2026-10-11; rc=$?
check "an older run that ends later is read: one comment" '[ "$rc" = 0 ] && [ "$(creates)" = 1 ] && [ "$(lines "$S/comment.log")" = 1 ] && grep -q "300/1" "$S/state.json"'
: >"$S/runs"; run 301 2 2026-10-05
rec 301 1 2 'suite\tscripts/a/test-one.sh\t800\t600'
collect 2026-10-12; rc=$?
check "a second attempt of a read run is read" '[ "$rc" = 0 ] && [ "$(lines "$S/comment.log")" = 2 ] && grep -q "301/2" "$S/state.json"'
collect 2026-10-30; rc=$?
check "a pair older than 14 days is dropped from the state" '[ "$rc" = 0 ] && ! grep -q "301/1" "$S/state.json"'
new_case b3part
run 303 1 2026-10-06
rec 303 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 303 1 'ran 0 scripts/a/test-one.sh'
rec 303 1 1 'suite\tscripts/a/test-two.sh\t700\t600'; man 303 1 'ran 0 scripts/a/test-two.sh'
: >"$S/fail.fl-slow-test-two-sh"
collect 2026-10-07; rc=$?
check "one of two files fails: the other is filed, the run stays unread" '[ "$rc" != 0 ] && [ "$(creates)" = 1 ] && ! grep -q "\"303/1\": \"" "$S/state.json"'
rm -f "$S/fail.fl-slow-test-two-sh"
collect 2026-10-08; rc=$?
check "the next day files the rest and says nothing more on the first" '[ "$rc" = 0 ] && [ "$(creates)" = 2 ] && [ ! -f "$S/comment.log" ]'
new_case b3killed
mkdir -p "$S"; printf '{"v":1,"classes":{},"failed_days":["2026-10-01","2026-10-02","2026-10-03"]}\n' >"$S/state.json"
before="$(lines "$TMP/alert-sent.log")"
collect 2026-10-07; rc=$?
check "three days that never reached their end are alerted at the next start" '[ "$rc" = 0 ] && [ "$(lines "$TMP/alert-sent.log")" = "$((before + 1))" ]'
new_case b3time
run 304 1 2026-10-06
rec 304 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 304 1 'ran 0 scripts/a/test-one.sh'
collect 2026-10-07 --live --budget-seconds 0; rc=$?
check "out of time: the run waits for the next call, and that is no failure" '[ "$rc" = 0 ] && [ "$(creates)" = 0 ] && ! grep -q "304/1" "$S/state.json"'
new_case b3cut
run 305 1 2026-10-06
rec 305 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 305 1 'ran 0 scripts/a/test-one.sh'
rec 305 1 1 'suite\tscripts/a/test-two.sh\t700\t600'; man 305 1 'ran 0 scripts/a/test-two.sh'
: >"$S/kill.fl-slow-test-two-sh"
collect 2026-10-07; rc=$?
check "killed between two files: the first is filed" '[ "$rc" != 0 ] && [ "$(creates)" = 1 ]'
rm -f "$S/kill.fl-slow-test-two-sh"
printf 'ACME-9001\tTask\tBacklog\tx\n' >"$S/list.fl-slow-test-one-sh"
collect 2026-10-08; rc=$?
check "the next day files the second and says nothing more on the first" '[ "$rc" = 0 ] && [ "$(creates)" = 2 ] && [ ! -f "$S/comment.log" ]'
new_case b3zip
run 306 1 2026-10-05; run 307 1 2026-10-06
rec 306 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 306 1 'ran 0 scripts/a/test-one.sh'
rec 307 1 1 'suite\tscripts/a/test-two.sh\t700\t600'; man 307 1 'ran 0 scripts/a/test-two.sh'
: >"$S/encrypt.306"
collect 2026-10-07; rc=$?
check "an unreadable artifact stops its own run only" '[ "$rc" != 0 ] && [ "$(creates)" = 1 ] && ! grep -q "306/1" "$S/state.json" && grep -q "307/1" "$S/state.json"'
new_case b3alert
HERE="$HERE" python3 -I - >"$S/out.log" 2>&1 <<'EOF'
import argparse, os, subprocess, sys
sys.path.insert(0, os.environ["HERE"])
import slow_tests as st
def late(*a, **k):
    raise subprocess.TimeoutExpired("cadence-alert", 1)
st.subprocess.run = late
st.alert(argparse.Namespace(), "fail", "x")
EOF
rc=$?
check "an alert that hangs does not stop the step" '[ "$rc" = 0 ]'
new_case b2members
run 208 1 2026-10-06
rec 208 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 208 1 'ran 0 scripts/a/test-one.sh'
head -c 600000 /dev/zero | tr '\0' x >>"$S/dl/208/shell-unit-manifest-ubuntu-latest-shard1/manifest-shard1.txt"
head -c 600000 /dev/zero | tr '\0' x >"$S/dl/208/shell-unit-manifest-ubuntu-latest-shard1/manifest-shard1a.txt"
collect 2026-10-07; rc=$?
check "files of one artifact are held to one limit together" '[ "$rc" = 0 ] && [ "$(creates)" = 0 ]'
new_case b3gh
: >"$S/gh.fail"
collect 2026-10-07; rc=$?
check "a GitHub failure is an exit not 0" '[ "$rc" != 0 ] && [ "$(creates)" = 0 ]'
new_case b3done
run 302 1 2026-10-06
rec 302 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 302 1 'ran 0 scripts/a/test-one.sh'
printf 'ACME-7\tTask\tDone\tx\n' >"$S/list.fl-slow-test-one-sh"
collect 2026-10-07; rc=$?
check "a done ticket: no second one, one line to the chief" '[ "$rc" = 0 ] && [ "$(creates)" = 0 ] && [ ! -f "$S/comment.log" ] && [ "$(grep -c "^chief .*ACME-7" "$S/notify.log")" = 1 ]'

echo "B4. forks, files that did not run, and more than five new files"
new_case b4
run 401 1 2026-10-06 stranger/r; run 402 1 2026-10-06
rec 401 1 1 'suite\tscripts/a/test-one.sh\t700\t600'; man 401 1 'ran 0 scripts/a/test-one.sh'
rec 402 1 1 'suite\tscripts/a/test-two.sh\t700\t600'; man 402 1 'skip scripts/a/test-two.sh'
rec 402 1 1 'suite\tscripts/a/test-three.sh\t700\t600'; man 402 1 'unrun scripts/a/test-three.sh'
rec 402 1 1 'suite\tscripts/a/test-four.sh\t700\t600'
collect 2026-10-07; rc=$?
check "a fork and a file the manifest does not show as run file nothing" '[ "$rc" = 0 ] && [ "$(creates)" = 0 ] && ! grep -q "runs/401/" "$S/gh.log"'
new_case b4six
run 403 1 2026-10-06
for n in one two three four five six; do
    rec 403 1 1 "suite\\tscripts/a/test-$n.sh\\t700\\t600"; man 403 1 "ran 0 scripts/a/test-$n.sh"
done
collect 2026-10-07; rc=$?
check "six files at once: five tickets" '[ "$rc" = 0 ] && [ "$(creates)" = 5 ]'
check "and one line to the chief" '[ "$(grep -c "^chief " "$S/notify.log")" = 1 ] && grep -q "403/1" "$S/state.json"'
collect 2026-10-07
check "the same day files no more" '[ "$(creates)" = 5 ]'
rm -rf "$S/dl"
collect 2026-10-08; rc=$?
check "the next day files the sixth from the state" '[ "$rc" = 0 ] && [ "$(creates)" = 6 ]'
new_case b4move
run 404 1 2026-10-06
for n in one two three four five six; do
    rec 404 1 1 "suite\\tscripts/a/test-$n.sh\\t700\\t600"; man 404 1 "ran 0 scripts/a/test-$n.sh"
done
: >"$S/move.fail"
collect 2026-10-07; rc=$?
check "a ticket whose move fails still counts: five, not six" '[ "$rc" = 0 ] && [ "$(creates)" = 5 ]'
check "intake hears of each in fixed words, none of Jira's answer" '[ "$(grep -c "^intake ACME-.*a later step of the create failed, see the daily log" "$S/notify.log")" = 5 ] && ! grep -q "made-up-answer-text\|HTTP 503\|GATE\|transition" "$S/notify.log"'
check "the log names the step that failed, not an earlier line or the reason for the new ticket" 'grep -q "PARTIAL" "$S/out.log" && ! grep -q "GATE" "$S/out.log" && ! grep -q "jira: --new-reason:" "$S/out.log"'
rm -f "$S/move.fail"
n=9000
grep -o 'fl-slow-test-[a-z]*-sh' "$S/create.log" | while read -r lbl; do n=$((n + 1)); printf 'ACME-%s\tTask\tBacklog\tx\n' "$n" >"$S/list.$lbl"; done
run 405 1 2026-10-07
rec 405 1 1 'suite\tscripts/a/test-one.sh\t800\t600'; man 405 1 'ran 0 scripts/a/test-one.sh'
collect 2026-10-08; rc=$?
check "the next day files the sixth, none of the five again, and comments the one seen slow" '[ "$rc" = 0 ] && [ "$(creates)" = 6 ] && [ "$(lines "$S/comment.log")" = 1 ] && grep -q "^comment $(cut -f1 "$S/list.fl-slow-test-one-sh") " "$S/comment.log"'
new_case b4lost
run 406 1 2026-10-06
for n in one two three four five six; do
    rec 406 1 1 "suite\\tscripts/a/test-$n.sh\\t700\\t600"; man 406 1 "ran 0 scripts/a/test-$n.sh"
done
: >"$S/answer.lost"
collect 2026-10-07; rc=$?
check "a create with no answer counts too: five tries, not six" '[ "$rc" != 0 ] && [ "$(creates)" = 5 ]'

echo "the cadence runs the step before the usage check"
new_case cad
cat >"$BIN/step" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$S/step.log"
exit "$(cat "$S/step.rc" 2>/dev/null || echo 0)"
EOF
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' >"$BIN/preflight"
chmod +x "$BIN/step" "$BIN/preflight"
cad() { FAILURE_REVIEW_SLOW_TESTS="$BIN/step" FAILURE_REVIEW_PREFLIGHT="$BIN/preflight" FAILREV_RUNNER_DIR="$S" bash "$CAD" run "$@" >"$S/out.log" 2>&1; }
cad --vault "$S"; rc=$?
check "a skipped review still runs the step, dry" '[ "$rc" = 0 ] && grep -q "^collect --dry-run " "$S/step.log"'
echo 1 >"$S/step.rc"
cad --vault "$S" --live; rc=$?
check "a live cadence runs it live, and its failure does not fail the run" '[ "$rc" = 0 ] && grep -q "^collect --live " "$S/step.log" && grep -q "slow-test step failed (exit 1)" "$S/out.log"'

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
