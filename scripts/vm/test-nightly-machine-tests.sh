#!/usr/bin/env bash
# Platform guard (linux-only): the nightly run is a cron job of the Linux station and takes flock.
# Promise: a red, unreached or skipped night of the two real-machine tests is reported once and never reads as green.
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/git-clean.sh
. "$REPO/scripts/lib/git-clean.sh" && git_env_scrub || exit 1
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || exit 1
command -v jq >/dev/null 2>&1 && command -v flock >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || { echo "SKIP nightly-machine-tests: needs jq, flock and timeout"; exit 0; }
WORK="$(himmel_tmp_mkdir nightly-machine-test)" || exit 1
trap 'rm -rf "$WORK"' EXIT
SCRIPT="$HERE/nightly-machine-tests.sh"
T1=test-install-symmetry-vm.sh T2=test-luna-upgrade-vm.sh
TASK=HIMMEL-NightlyMachineTests

FAILED=0 PASSED=0
check() {
    local label="$CASE_NAME: $1"
    shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "PASS $label"; else
        FAILED=$((FAILED + 1))
        echo "FAIL $label (rc=${rc:-}) $(tail -c 900 "$CASE/out" 2>/dev/null)"
    fi
}
tool() {
    local path="$CASE/$1/$2"
    printf '#!/usr/bin/env bash\ncase_dir=%q\n%s\n' "$CASE" "$3" >"$path" && chmod +x "$path"
}

new_case() {
    CASE_NAME="$1" CASE="$WORK/$1" rc=""
    STATE="$CASE/home/.himmel/state/nightly-machine-tests"
    FAR="$CASE/far"
    mkdir -p "$CASE/bin" "$CASE/farbin" "$CASE/home/.himmel/state" "$FAR/users" "$FAR/scratch" "$CASE/leases" "$CASE/src/scripts" || exit 1
    echo station-id >"$CASE/station-id"
    echo machine-id >"$FAR/machine-id"
    local t
    for t in "$T1" "$T2"; do
        printf '#!/usr/bin/env bash\necho "ran %s with $*"\nexit "$(cat %q 2>/dev/null || echo 0)"\n' "$t" "$FAR/rc-$t" >"$CASE/src/scripts/$t"
    done
    git -C "$CASE/src" init -q -b main && git -C "$CASE/src" add -A &&
        git -C "$CASE/src" -c user.email=t@example.invalid -c user.name=t -c core.hooksPath=/dev/null commit -qm seed || exit 1
    git clone -q "$CASE/src" "$CASE/repo" || exit 1
    HEAD_SHA="$(git -C "$CASE/repo" rev-parse origin/main)"

    tool bin pool 'echo "$*" >>"$case_dir/pool.log"
while [ "$1" != -- ]; do [ "$1" != --payload ] || payload=$2; shift; done
shift
[ ! -e "$case_dir/far/down" ] || { echo "google-pool: no machine of Google is left" >&2; exit 125; }
run="$case_dir/far/run.$$"
mkdir -p "$run" && cp -R "$payload/." "$run/" && cd "$run" || exit 90
PATH="$case_dir/farbin:$PATH" NIGHTLY_FAR_ID_FILE="$case_dir/far/machine-id" TMPDIR="$case_dir/far/scratch" exec "$@"'
    tool bin sender 'echo "$1" >>"$case_dir/sent"'
    tool farbin sudo 'while :; do case "${1:-}" in -n | -H) shift ;; -u) shift 2 ;; *) break ;; esac; done
exec "$@"'
    tool farbin id '[ -e "$case_dir/far/users/$1" ]'
    tool farbin useradd 'mark="" name=${!#}
while [ $# -gt 1 ]; do [ "$1" != -c ] || mark=$2; shift; done
mkdir -p "$case_dir/far/home/$name" && echo "$name:x:1:1:$mark:$case_dir/far/home/$name:/bin/bash" >"$case_dir/far/users/$name"
echo "$name" >>"$case_dir/far/made"'
    tool farbin getent 'cat "$case_dir/far/users/$2"'
    tool farbin userdel 'name=${!#}; echo "$name" >>"$case_dir/far/removed"; rm -rf "$case_dir/far/users/$name" "$case_dir/far/home/$name"'
    tool farbin pkill 'exit 0'
    tool farbin find 'exit 0'
    tool farbin sshd 'exit 0'
    tool farbin apt-get 'echo "$*" >>"$case_dir/apt.log"'
    tool farbin ssh-keygen 'file=${!#}; echo key >"$file"; echo pub >"$file.pub"'
    tool bin crontab 'f="$case_dir/cron"
case "${1:-}" in
    -l) [ -s "$f" ] || { echo "no crontab for test" >&2; exit 1; }; cat "$f" ;;
    -) cat >"$f" ;;
esac'
    tool bin gcloud 'echo "$*" >>"$case_dir/gcloud.log"
case "$3" in
    describe) cat "$case_dir/vm-status" ;;
    start) echo RUNNING >"$case_dir/vm-status" ;;
    stop) echo TERMINATED >"$case_dir/vm-status" ;;
esac'
    jq -n --arg c "$CASE" '{lease_dir: ($c + "/leases")}' >"$CASE/home/.himmel/state/google-pool.json"
}

run() {
    env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE" \
        NIGHTLY_REPO="$CASE/repo" NIGHTLY_POOL="$CASE/bin/pool" NIGHTLY_MACHINE_ID_FILE="$CASE/station-id" \
        NIGHTLY_CRONTAB="$CASE/bin/crontab" NIGHTLY_PRIMARY="$REPO" NIGHTLY_NOW="${NOW:-1000000}" \
        NIGHTLY_BOOT_SLEEP=0 GCLOUD="$CASE/bin/gcloud" CADENCE_ALERT_SEND_CMD="$CASE/bin/sender" \
        bash "$SCRIPT" "$@" >"$CASE/out" 2>&1
    rc=$?
}
sent() { if [ -f "$CASE/sent" ]; then grep -c . "$CASE/sent"; else echo 0; fi; }
lines() { grep -c '^- ' "$STATE/report-$1.md" 2>/dev/null || echo 0; }
logs() { cat "$STATE"/logs/*.log; }

new_case green
run run
check "exit 0" [ "$rc" = 0 ]
check "the log names the commit" grep -q "^commit $HEAD_SHA\$" <(logs)
check "the log holds the result" grep -q '^result green ' <(logs)
check "both tests ran as the new account over ssh" [ "$(logs | grep -c 'with himmel-nightly@localhost 22 ')" = 2 ]
check "the account is removed afterwards" [ ! -e "$FAR/users/himmel-nightly" ]
check "no report" [ ! -e "$STATE/report-red.md" ] && check "nothing sent" [ "$(sent)" = 0 ]

new_case red
echo 1 >"$FAR/rc-$T2"
run run
check "exit 1" [ "$rc" = 1 ]
check "the result is red" grep -q "^result red $T1=0 $T2=1\$" <(logs)
check "one report line" [ "$(lines red)" = 1 ]
check "one message" [ "$(sent)" = 1 ]
NOW=1086400 run run
check "a second night adds to the report" [ "$(lines red)" = 2 ]
check "a second night sends nothing new" [ "$(sent)" = 1 ]
rm "$FAR/rc-$T2"
run run "$HEAD_SHA"
check "a green run at a named commit leaves the report open" [ -e "$STATE/report-red.md" ]
run run
check "a green run closes the report" [ ! -e "$STATE/report-red.md" ]
echo 1 >"$FAR/rc-$T2"
run run
check "a red run after that is reported again" [ "$(sent)" = 2 ]

new_case unreached
touch "$FAR/down"
run run
check "exit 3" [ "$rc" = 3 ]
check "the result is missing" grep -q "^result missing $T1=not-run $T2=not-run\$" <(logs)
check "reported as missing" [ "$(lines missing)" = 1 ]
check "one message" [ "$(sent)" = 1 ]
rm "$FAR/down"
echo 3 >"$FAR/rc-$T1"
run run
check "exit 3 of a test is missing, not green" [ "$rc" = 3 ]
check "it adds to the same report" [ "$(lines missing)" = 2 ] && check "no second message" [ "$(sent)" = 1 ]
echo 1 >"$FAR/rc-$T2"
run run
check "one red and one unreached is red" [ "$rc" = 1 ]
check "and both reports hold it" [ "$(lines red)" = 1 ] && check "missing too" [ "$(lines missing)" = 3 ]

new_case same-machine
echo station-id >"$FAR/machine-id"
run run
check "exit 3" [ "$rc" = 3 ]
check "it says why" grep -q 'is the computer that started the run' <(logs)
check "no account was made" [ ! -e "$FAR/made" ]
check "no test ran" [ "$(logs | grep -c '^ran ')" = 0 ]

new_case foreign-account
echo "himmel-nightly:x:1:1:someone:$FAR/home/x:/bin/bash" >"$FAR/users/himmel-nightly"
run run
check "exit 3" [ "$rc" = 3 ]
check "an account the run did not make is left alone" [ ! -e "$FAR/removed" ]

new_case no-run
NOW=1000000 run check
check "nothing before arming" [ "$rc" = 0 ]
NOW=1000000 run arm
check "arm exit 0" [ "$rc" = 0 ]
NOW=1025000 run check
check "quiet in the first hours" [ "$rc" = 0 ]
NOW=1090000 run check
check "a night without a run is reported" [ "$rc" = 3 ] && check "in its report" [ "$(lines no-run)" = 1 ]
NOW=1176400 run check
check "a second night adds to it" [ "$(lines no-run)" = 2 ] && check "with one message" [ "$(sent)" = 1 ]
NOW=1180000 run run --night
check "a night run is green" [ "$rc" = 0 ] && check "it closes the report" [ ! -e "$STATE/report-no-run.md" ]
NOW=1205000 run check
check "quiet after the night run" [ "$rc" = 0 ]
NOW=1270000 run run
NOW=1280000 run check
check "a run by hand does not stand for the night" [ "$rc" = 3 ]

new_case skipped-night
mkdir -p "$STATE" && echo 1000000 >"$STATE/last-night"
echo 1 >"$FAR/rc-$T1"
NOW=1172800 run run --night
check "a night run reports the night that was skipped" [ "$(lines no-run)" = 1 ]

new_case machine-off
echo TERMINATED >"$CASE/vm-status"
run run --machine vm1:zone-a:project-a
check "exit 0" [ "$rc" = 0 ]
check "started" grep -q 'instances start vm1 ' "$CASE/gcloud.log"
check "stopped again" grep -q 'instances stop vm1 ' "$CASE/gcloud.log"

new_case machine-on
echo RUNNING >"$CASE/vm-status"
run run --machine vm1:zone-a:project-a
check "a running machine is not stopped" [ "$(grep -c 'instances st' "$CASE/gcloud.log")" = 0 ]

new_case schedule
run arm --dry-run
check "dry run writes nothing" [ ! -e "$CASE/cron" ]
run arm --machine vm1:zone-a:project-a
check "arm writes the run row" grep -q "^10 2 .*run --night --machine vm1:zone-a:project-a .*# $TASK\$" "$CASE/cron"
check "and the check row" grep -q "^10 9 .* check .*# $TASK-Check\$" "$CASE/cron"
run arm
check "a second arm is refused" [ "$rc" = 3 ]
run status
check "status says armed" grep -q "^ARMED" "$CASE/out"
run disarm
check "disarm removes both rows" [ "$(grep -c "$TASK" "$CASE/cron")" = 0 ]
run arm --time 25:00
check "a bad time is refused" [ "$rc" = 2 ]

echo "RESULT: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
