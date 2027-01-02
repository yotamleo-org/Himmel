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
[ "$(uname -s)" = Linux ] && command -v jq >/dev/null 2>&1 && command -v flock >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || { echo "SKIP nightly-machine-tests: needs Linux, jq, flock and timeout (HIMMEL-14340)"; exit 0; }
WORK="$(himmel_tmp_mkdir nightly-machine-test)" || exit 1
trap 'rm -rf "$WORK"' EXIT
SCRIPT="$HERE/nightly-machine-tests.sh"
T1=test-install-symmetry-vm.sh T2=test-luna-upgrade-vm.sh
TASK=HIMMEL-NightlyMachineTests
REAL_GREP="$(command -v grep)"
REAL_FIND="$(command -v find)" ME="$(id -un)"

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
    mkdir -p "$CASE/bin" "$CASE/farbin" "$CASE/home/.himmel/state" "$FAR/users" "$FAR/scratch" "$CASE/src/scripts" || exit 1
    echo machine-id >"$FAR/machine-id"
    local t
    for t in "$T1" "$T2"; do
        printf '#!/usr/bin/env bash\necho "ran %s with $*"\n[ ! -e "$(dirname "$0")/session.jsonl" ] || echo "a transcript travelled"\nexit "$(cat %q 2>/dev/null || echo 0)"\n' "$t" "$FAR/rc-$t" >"$CASE/src/scripts/$t"
    done
    echo "{}" >"$CASE/src/scripts/session.jsonl"
    git -C "$CASE/src" init -q -b main && git -C "$CASE/src" add -A &&
        git -C "$CASE/src" -c user.email=t@example.invalid -c user.name=t -c core.hooksPath=/dev/null commit -qm seed || exit 1
    git clone -q "$CASE/src" "$CASE/repo" || exit 1
    HEAD_SHA="$(git -C "$CASE/repo" rev-parse origin/main)"

    tool bin pool 'echo "$*" >>"$case_dir/pool.log"
while [ "$1" != -- ]; do [ "$1" != --payload ] || payload=$2; shift; done
shift
[ ! -e "$case_dir/far/down" ] || { echo "pool: no test machine is left" >&2; exit 125; }
run="$case_dir/far/run.$$"
mkdir -p "$run" && cp -R "$payload/." "$run/" && cd "$run" || exit 90
PATH="$case_dir/farbin:$PATH" NIGHTLY_FAR_ID="$(cat "$case_dir/far/machine-id")" TMPDIR="$case_dir/far/scratch" exec "$@"'
    tool bin sender '[ ! -e "$case_dir/sender-down" ] || exit 1
[ ! -e "$case_dir/sender-slow" ] || sleep 2
echo "$1" >>"$case_dir/sent"'
    tool farbin sudo 'while :; do case "${1:-}" in -n | -H) shift ;; -u) shift 2 ;; *) break ;; esac; done
exec "$@"'
    tool farbin id '[ -e "$case_dir/far/users/$1" ]'
    tool farbin useradd 'mark="" name=${!#}
while [ $# -gt 1 ]; do [ "$1" != -c ] || mark=$2; shift; done
mkdir -p "$case_dir/far/home/$name" && echo "$name:x:1:1:$mark:$case_dir/far/home/$name:/bin/bash" >"$case_dir/far/users/$name"
echo "$name" >>"$case_dir/far/made"'
    tool farbin getent 'cat "$case_dir/far/users/$2"'
    tool farbin userdel '[ ! -e "$case_dir/far/stuck" ] || exit 1
name=${!#}; echo "$name" >>"$case_dir/far/removed"; rm -rf "$case_dir/far/users/$name" "$case_dir/far/home/$name"'
    tool farbin pkill 'exit 0'
    tool farbin find "args=(); while [ \$# -gt 0 ]; do args+=(\"\$1\"); [ \"\$1\" != -user ] || { args+=($(printf '%q' "$ME")); shift; }; shift; done
exec $(printf '%q' "$REAL_FIND") \"\${args[@]}\""
    tool farbin sshd 'echo "$*" >>"$case_dir/sshd.log"'
    tool farbin ssh-keyscan '[ -e "$case_dir/no-sshd" ] || echo key'
    tool farbin install 'exit 0'
    tool farbin apt-get 'echo "$*" >>"$case_dir/apt.log"'
    tool farbin ssh-keygen 'file=${!#}; echo key >"$file"; echo pub >"$file.pub"'
    tool bin crontab 'f="$case_dir/cron"
case "${1:-}" in
    -l) [ -s "$f" ] || { echo "no crontab for test" >&2; exit 1; }; cat "$f" ;;
    -) cat >"$f" ;;
esac'
}

run() {
    case "${1:-}" in run | arm) [ -n "${NO_POOL:-}" ] || set -- "$@" --pool "$CASE/bin/pool" ;; esac
    env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE" TZ=UTC0 \
        NIGHTLY_REPO="$CASE/repo" NIGHTLY_MACHINE_ID=station-id \
        NIGHTLY_CRONTAB="$CASE/bin/crontab" NIGHTLY_PRIMARY="$REPO" NIGHTLY_NOW="${NOW:-1000000}" \
        CADENCE_ALERT_SEND_CMD="$CASE/bin/sender" \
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

check "no recorded session travels to the test machine" [ "$(logs | grep -c 'a transcript travelled')" = 0 ]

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

new_case red-and-stuck
echo 1 >"$FAR/rc-$T2"
touch "$FAR/stuck"
run run
check "a red night stays red" [ "$rc" = 1 ]
check "and the account left behind is reported too" [ "$(lines missing)" = 1 ]

new_case unreadable-cron-path
cp "$CASE/bin/pool" "$CASE/bin/po$(printf '\t')ol"
NO_POOL=1 run arm --pool "$CASE/bin/po$(printf '\t')ol"
check "a path cron's shell cannot read is refused" [ "$rc" = 2 ]
check "and no row is written" [ ! -s "$CASE/cron" ]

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
mkdir -p "$STATE" && echo 1000000 >"$STATE/first-night" && echo 1000000 >"$STATE/last-night"
echo 1 >"$FAR/rc-$T1"
NOW=1172800 run run --night
check "a night run reports the night that was skipped" [ "$(lines no-run)" = 1 ]

new_case evening-arming
NOW=8712000 run arm
NOW=8737000 run check
check "quiet while the first night may still be running" [ "$rc" = 0 ]
NOW=8759400 run check
check "the first night missed is reported at the morning check" [ "$rc" = 3 ] && check "once" [ "$(lines no-run)" = 1 ]
NOW=8760000 run check
check "a second look at the same night is quiet" [ "$rc" = 0 ] && check "and adds nothing" [ "$(lines no-run)" = 1 ]

new_case armed-after-the-run-time
NOW=8650800 run arm
NOW=8674000 run check
check "no night was due yet" [ "$rc" = 0 ] && check "nothing sent" [ "$(sent)" = 0 ]

new_case reported-night
NOW=8712000 run arm
NOW=8820600 run run --night
NOW=8931800 run check
check "the missed night is reported by the morning check" [ "$(lines no-run)" = 1 ]
touch "$FAR/down"
NOW=8993400 run run --night
check "the next run does not report it again" [ "$(lines no-run)" = 1 ]

new_case sender-down
touch "$CASE/sender-down" "$FAR/down"
run run --night
check "a failed alert ends the run red" [ "$rc" = 1 ]
check "and the night is not marked as run" [ ! -e "$STATE/last-night" ]
rm "$CASE/sender-down"
run run --night
check "the next run sends it" [ "$(sent)" = 1 ] && check "and marks the night" [ -e "$STATE/last-night" ]

new_case report-unwritable
touch "$FAR/down"
mkdir -p "$STATE/report-missing.md"
run run --night
check "a report that cannot be written ends the run red" [ "$rc" = 1 ]
check "and the night is not marked as run" [ ! -e "$STATE/last-night" ]

new_case check-sender-down
NOW=8712000 run arm
touch "$CASE/sender-down"
NOW=8759400 run check
check "a failed alert of the morning check ends red" [ "$rc" = 1 ]
rm "$CASE/sender-down"
NOW=8760000 run check
check "and the night is reported once the sender is back" [ "$rc" = 3 ] && check "with one message" [ "$(sent)" = 1 ]
check "and one entry in the report" [ "$(lines no-run)" = 1 ]

new_case several-nights
NOW=8712000 run arm
NOW=8925000 run check
check "each missed night is reported" [ "$(lines no-run)" = 3 ] && check "with one message" [ "$(sent)" = 1 ]

new_case many-nights
NOW=8712000 run arm
NOW=11344200 run check
check "no more than a week of missed nights" [ "$(lines no-run)" = 7 ]

new_case two-checks
NOW=8712000 run arm
touch "$CASE/sender-slow"
NOW=8759400 run check &
NOW=8759400 run check &
wait
check "two checks at once report once" [ "$(lines no-run)" = 1 ] && check "with one message" [ "$(sent)" = 1 ]

new_case first-night-unwritable
mkdir -p "$STATE/first-night"
run arm
check "arm ends red" [ "$rc" = 4 ]
check "and says so" grep -q 'the first night is not written' "$CASE/out"

new_case last-night-unwritable
mkdir -p "$STATE/last-night"
run run --night
check "a green night that cannot be recorded ends red" [ "$rc" = 1 ]
check "and says so" grep -q 'cannot write .*last-night' "$CASE/out"

new_case filter-fails
printf '%s\n' '0 1 * * * /usr/bin/true # another job' '*/5 * * * * /usr/bin/false' >"$CASE/cron"
cp "$CASE/cron" "$CASE/cron.before"
tool bin grep "[ \"\${1:-}\" != -vE ] || exit 2
exec $(printf '%q' "$REAL_GREP") \"\$@\""
run arm
check "arm fails" [ "$rc" = 4 ]
check "the old crontab is left byte for byte" cmp -s "$CASE/cron.before" "$CASE/cron"

new_case half-armed
run arm
"$REAL_GREP" -v -- "# $TASK-Check\$" "$CASE/cron" >"$CASE/cron.run-only"
"$REAL_GREP" -- "# $TASK-Check\$" "$CASE/cron" >"$CASE/cron.check-only"
cp "$CASE/cron.run-only" "$CASE/cron"
run status
check "without the check row it is not ARMED" [ "$("$REAL_GREP" -c '^ARMED' "$CASE/out")" = 0 ]
check "and the check row is named" grep -q 'the missed-run check row is missing' "$CASE/out"
cp "$CASE/cron.check-only" "$CASE/cron"
run status
check "without the run row it is not ARMED" [ "$("$REAL_GREP" -c '^ARMED' "$CASE/out")" = 0 ]
check "and the run row is named" grep -q 'the nightly run row is missing' "$CASE/out"

new_case sshd-off
touch "$CASE/no-sshd"
run run
check "exit 0" [ "$rc" = 0 ]
check "sshd is started where nothing answers" [ -e "$CASE/sshd.log" ]

new_case leftover-folder
mkdir -p "$FAR/scratch/himmel-symmetry-vm" && touch "$FAR/scratch/himmel-symmetry-vm/kept" "$FAR/scratch/vm-test-other.log"
run run
check "exit 3" [ "$rc" = 3 ]
check "a folder the run did not make is left" [ -e "$FAR/scratch/himmel-symmetry-vm/kept" ]
check "and a log it did not make" [ -e "$FAR/scratch/vm-test-other.log" ]

new_case account-not-removed
tool farbin userdel 'exit 1'
run run
check "a green test with an account left is not green" [ "$rc" = 3 ]
check "and is reported" [ "$(lines missing)" = 1 ]

new_case no-scratch
tool bin mktemp 'exit 1'
run run --night
check "exit 3" [ "$rc" = 3 ]
check "reported as missing" [ "$(lines missing)" = 1 ]
check "and the night counts as reported" [ -e "$STATE/last-night" ]

new_case cleanup
touch "$FAR/scratch/unrelated" "$FAR/scratch/vm-test-old.log"
run run
check "a file of another name stays" [ -e "$FAR/scratch/unrelated" ]
check "a test log of the account goes" [ ! -e "$FAR/scratch/vm-test-old.log" ]

new_case cleanup-fails
tool farbin find 'exit 1'
run run
check "a folder that could not be removed is not green" [ "$rc" = 3 ]
check "and the account stays for the next run to clean" [ ! -e "$FAR/removed" ]

new_case fetch-stalls
tool bin timeout 'exit 124'
run run
check "a fetch that was cut off is missing" [ "$rc" = 3 ]
check "and says why" grep -q 'origin/main could not be fetched' <(logs)

new_case close-fails
echo 1 >"$FAR/rc-$T2"
run run
rm "$FAR/rc-$T2"
tool bin mv 'exit 1'
run run
check "a green run that cannot close the report ends red" [ "$rc" = 1 ]

new_case schedule
run arm --dry-run
check "dry run writes nothing" [ ! -e "$CASE/cron" ]
run arm
check "arm writes the run row" grep -q "^10 2 .*run --night --pool .*# $TASK\$" "$CASE/cron"
check "and the check row" grep -q "^10 9 .* check .*# $TASK-Check\$" "$CASE/cron"
run arm
check "a second arm is refused" [ "$rc" = 3 ]
run status
check "status says armed" grep -q "^ARMED" "$CASE/out"
run disarm
check "disarm removes both rows" [ "$(grep -c "$TASK" "$CASE/cron")" = 0 ]
run arm --billed
check "the armed row names the pool" grep -q -- "run --night --pool $CASE/bin/pool --billed .*# $TASK\$" "$CASE/cron"
run disarm
NO_POOL=1 run arm
check "arming without a pool is refused" [ "$rc" = 2 ]
check "and writes no row" [ "$(grep -c "$TASK" "$CASE/cron")" = 0 ]
NO_POOL=1 run run
check "a run without a pool is refused" [ "$rc" = 2 ]
run arm --time 25:00
check "a bad time is refused" [ "$rc" = 2 ]

echo "RESULT: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
