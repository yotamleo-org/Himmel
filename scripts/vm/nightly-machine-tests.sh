#!/usr/bin/env bash
# Platform guard (linux-only): the Linux station's cron runs it against one of our Google machines.
# Usage: nightly-machine-tests.sh run [--night] [--machine NAME:ZONE:PROJECT] [<commit>] | check | arm [--time HH:MM] [--machine ...] [--force] [--dry-run] | status | disarm [--dry-run]
# Exit: run 0 green, 1 red, a report not delivered or a state file not written, 3 missing, 75 another run is on; check 0 quiet, 3 reported, 1 not delivered or not recorded; arm 0, 3 already armed, 4 crontab or first night not written; 2 bad argument, or a missing tool or checkout.
# shellcheck disable=SC2015
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/git-clean.sh
. "$ROOT/scripts/lib/git-clean.sh" && git_env_scrub || exit 2
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$ROOT/scripts/lib/crontab-locked-rmw.sh" || exit 2

REPO="${NIGHTLY_REPO:-$ROOT}"
POOL="${NIGHTLY_POOL:-$ROOT/scripts/vm/google/google-pool.sh}"
ALERT="${NIGHTLY_ALERT:-$ROOT/scripts/luna/cadence-alert.sh}"
STATE_DIR="${NIGHTLY_STATE_DIR:-${HOME:?}/.himmel/state/nightly-machine-tests}"
CRONTAB_BIN="${NIGHTLY_CRONTAB:-crontab}"
GCLOUD_BIN="${GCLOUD:-gcloud}"
WORKER=nightly-machine-tests
TASK=HIMMEL-NightlyMachineTests
TESTS="test-install-symmetry-vm.sh test-luna-upgrade-vm.sh"
RUN_GRACE=$((5 * 3600))
CLOCK_SLACK=$((3 * 3600))
MISSED_MAX=7
STARTED=0 SCRATCH="" machine=""

say() { echo "$WORKER: $*"; }
now() { printf '%s\n' "${NIGHTLY_NOW:-$(date +%s)}"; }
usage() {
    echo "usage: nightly-machine-tests.sh run [--night] [--machine NAME:ZONE:PROJECT] [<commit>] | check | arm [--time HH:MM] [--machine NAME:ZONE:PROJECT] [--force] [--dry-run] | status | disarm [--dry-run]" >&2
    exit 2
}
good_machine() { [[ "$1" =~ ^[a-z][a-z0-9-]*:[a-z0-9-]+:[a-z][a-z0-9-]*$ ]]; }

report() {
    local kind="$1" line="$2" page="$STATE_DIR/report-$1.md" title todo
    case "$kind" in
        red) title="a test failed" todo="read the report and the log it names, then fix the commit" ;;
        missing) title="a test did not run" todo="check the test machine and Google's pool settings, then run it by hand" ;;
        no-run) title="a night without a run" todo="run bash scripts/vm/nightly-machine-tests.sh status on the station" ;;
    esac
    [ -f "$page" ] || printf '# Nightly machine tests: %s\n\n' "$title" >>"$page" || return 1
    grep -qsF -- " $line" "$page" || printf -- '- %s %s\n' "$(date '+%F %T')" "$line" >>"$page" || return 1
    CADENCE_ALERT_EXIT_ON_SEND_FAIL=1 bash "$ALERT" fail "$WORKER" "$kind" "$page" "$title" "$todo"
}

close_reports() {
    local kind stamp
    stamp="$(date +%Y%m%d-%H%M%S)-$$"
    for kind in red missing no-run; do
        [ ! -f "$STATE_DIR/report-$kind.md" ] || mv "$STATE_DIR/report-$kind.md" "$STATE_DIR/closed-$stamp-$kind.md" # prim-ok: a rename inside the state directory, under the run lock
    done
    bash "$ALERT" clear "$WORKER"
}

stamp() {
    local value=""
    [ ! -f "$STATE_DIR/$1" ] || value="$(head -n 1 "$STATE_DIR/$1")"
    case "$value" in '' | *[!0-9]*) value=0 ;; esac
    printf '%s\n' "$value"
}

first_night() {
    local at h m s due
    at="${3:-$(now)}"
    read -r h m s <<<"$(date -d "@$at" '+%H %M %S' 2>/dev/null || date -r "$at" '+%H %M %S')"
    due=$((at - 10#$h * 3600 - 10#$m * 60 - 10#$s + $1 * 3600 + $2 * 60))
    [ "$due" -gt "$at" ] || due=$((due + 86400))
    printf '%s\n' "$due"
}

adopt_armed() {
    local armed m h
    armed="$(stamp armed)"
    [ "$(stamp first-night)" = 0 ] && [ "$armed" -gt 0 ] || return 0
    cron_read || return 1
    read -r m h _ <<<"$(our_rows | grep "# $TASK\$")"
    [ -n "$h" ] && first_night "$h" "$m" "$armed" >"$STATE_DIR/first-night" ||
        { say "the first night of the schedule armed earlier is not recorded; run arm --force"; return 1; }
}

report_missed() {
    local first="$1" latest="$2" last back due found=0
    last="$(stamp last-night)"
    for ((back = MISSED_MAX - 1; back >= 0; back--)); do
        due=$((latest - back * 86400))
        [ "$due" -ge "$first" ] && [ "$last" -lt $((due - CLOCK_SLACK)) ] && [ ! -e "$STATE_DIR/reported-$due" ] || continue
        report no-run "no nightly run finished for the run due $(date -d "@$due" '+%F %H:%M' 2>/dev/null || date -r "$due" '+%F %H:%M')" &&
            : >"$STATE_DIR/reported-$due" || return 1
        found=3
    done
    return "$found"
}

check_missed() {
    local first past
    adopt_armed || return 1
    first="$(stamp first-night)"
    past=$(($(now) - RUN_GRACE - first))
    [ "$first" -gt 0 ] && [ "$past" -ge 0 ] || return 0
    with_lock "$STATE_DIR/check.lock" report_missed "$first" $((first + past / 86400 * 86400))
}

far_script() {
    cat <<'FAR'
#!/usr/bin/env bash
set -uo pipefail
commit=$1 station=$2
user=himmel-nightly
mark="himmel nightly throwaway"
here=$PWD
miss() { echo "nightly-far: $*" >&2; exit 3; }

mine="${NIGHTLY_FAR_ID:-$(cat /etc/machine-id 2>/dev/null)}"
[ -n "$mine" ] || miss "this machine has no id, so it cannot be told from the station"
[ "$mine" != "$station" ] || miss "refused: the test machine is the computer that started the run"
sudo -n true || miss "no sudo without a password"
umask 022

scrub() {
    id "$user" >/dev/null 2>&1 || return 0
    case "$(getent passwd "$user")" in
        *":$mark:"*) ;;
        *) echo "nightly-far: a user $user that this run did not make is there, left alone" >&2; return 1 ;;
    esac
    sudo -n pkill -KILL -u "$user"
    sleep 1
    sudo -n find "$scratch" -mindepth 1 -maxdepth 1 -user "$user" -exec rm -rf {} +
    sudo -n userdel -r "$user"
}

need=""
for tool in git jq python3 rsync; do command -v "$tool" >/dev/null 2>&1 || need="$need $tool"; done
command -v sshd >/dev/null 2>&1 || [ -x /usr/sbin/sshd ] || need="$need openssh-server"
if [ -n "$need" ]; then
    sudo -n apt-get update -qq </dev/null
    # shellcheck disable=SC2086
    sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -q $need </dev/null || miss "could not install$need"
fi

scratch=$(python3 -c 'import tempfile; print(tempfile.gettempdir())') || miss "no temp directory"
scrub || miss "the test account of an earlier run is in the way"
! id "$user" >/dev/null 2>&1 || miss "the old test account could not be removed"
sudo -n rm -rf "$scratch/himmel-symmetry-vm" "$scratch/himmel-luna-upgrade-vm"
sudo -n rm -f "$scratch"/vm-test-*.log "$scratch"/luna-upgrade-*.log
sudo -n useradd -m -s /bin/bash -c "$mark" "$user" || miss "could not make the test account"
trap scrub EXIT
home=$(getent passwd "$user" | cut -d: -f6)
[ -n "$home" ] || miss "the test account has no home"

as_user() { sudo -n -H -u "$user" "$@"; }
as_user mkdir -p -m 700 "$home/.ssh" &&
    as_user mkdir -p "$home/tree" &&
    as_user ssh-keygen -q -t ed25519 -N '' -f "$home/.ssh/id_ed25519" &&
    as_user cp "$home/.ssh/id_ed25519.pub" "$home/.ssh/authorized_keys" || miss "could not set up the test account's key"
as_user tar -xf - -C "$home/tree" <"$here/tree.tar" || miss "the commit did not unpack"
cd / || miss "no root directory"

for test in test-install-symmetry-vm.sh test-luna-upgrade-vm.sh; do
    as_user timeout -k 30 1500 bash "$home/tree/scripts/$test" "$user@localhost" 22 "$home/.ssh/id_ed25519" </dev/null
    rc=$?
    echo "NIGHTLY-TEST $commit $test $rc"
    [ "$rc" = 0 ] || as_user find "$scratch" -maxdepth 1 -name '*.log' -user "$user" -exec tail -n 60 {} +
done
exit 0
FAR
}

machine_up() {
    local name zone project state
    IFS=: read -r name zone project <<<"$1"
    state="$("$GCLOUD_BIN" compute instances describe "$name" --zone="$zone" --project="$project" '--format=value(status)' </dev/null)" || return 0
    case "$state" in
        TERMINATED | STOPPED)
            "$GCLOUD_BIN" compute instances start "$name" --zone="$zone" --project="$project" </dev/null && STARTED=1 ;;
    esac
}

machine_down() {
    local name zone project leases
    [ "$STARTED" = 1 ] || return 0
    STARTED=0
    IFS=: read -r name zone project <<<"$1"
    leases="$(jq -r '.lease_dir // empty' "$HOME/.himmel/state/google-pool.json")" || leases=""
    [ -n "$leases" ] || { say "no lease folder is known, so $name is left on"; return 0; }
    # prim-ok: a try-lock on the pool's own lease, so a machine another run holds is left on; with_lock would wait for it
    flock -n "$leases/$name.lease" "$GCLOUD_BIN" compute instances stop "$name" --zone="$zone" --project="$project" </dev/null ||
        say "$name is left on: another run holds it, or the stop failed"
}

judge() {
    local log="$1" commit="$2" test rc
    ANY_RED=0 ANY_MISSING=0 SUMMARY=""
    for test in $TESTS; do
        rc="$(sed -n "s/^NIGHTLY-TEST $commit $test \([0-9]*\)\$/\1/p" "$log" | tail -n 1)"
        case "$rc" in
            0) ;;
            '' | 3 | 255) ANY_MISSING=1 ;;
            *) ANY_RED=1 ;;
        esac
        SUMMARY="$SUMMARY $test=${rc:-not-run}"
    done
}

cmd_run() {
    local night=0 ref="" commit="" station="" log tries=0 pool_rc=0 result line undelivered=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --night) night=1 ;;
            --machine) [ $# -ge 2 ] && good_machine "$2" || usage; machine="$2"; shift ;;
            -*) usage ;;
            *) [ -z "$ref" ] || usage; ref="$1" ;;
        esac
        shift
    done
    mkdir -p "$STATE_DIR/logs" || exit 3
    exec 8>"$STATE_DIR/lock" || exit 3
    # prim-ok: a try-lock held for the whole run; with_lock would queue a second run behind the first
    flock -n 8 || { say "another run is in progress"; exit 75; }
    [ "$night" = 0 ] || check_missed || [ $? = 3 ] || undelivered=1

    if [ -n "$ref" ]; then
        commit="$(git -C "$REPO" rev-parse --verify --quiet "$ref^{commit}")" || { echo "$WORKER: no such commit: $ref" >&2; exit 2; }
    elif git -C "$REPO" fetch -q origin main; then
        commit="$(git -C "$REPO" rev-parse --verify --quiet 'origin/main^{commit}')" || commit=""
    fi
    log="$STATE_DIR/logs/$(date +%Y%m%d-%H%M%S)-$$-${commit:0:12}.log"
    printf 'commit %s\nstart %s\n' "${commit:-unknown}" "$(date '+%F %T')" >"$log" || exit 3
    say "log $log"

    SCRATCH="$(TMPDIR="$STATE_DIR" tmpdir)" || exit 3
    trap '[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"; machine_down "$machine"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    station="${NIGHTLY_MACHINE_ID:-$(head -n 1 /etc/machine-id)}"

    if [ -z "$commit" ]; then
        echo "$WORKER: origin/main could not be fetched" >>"$log"
    elif [ -z "$station" ]; then
        echo "$WORKER: this computer has no machine id, so it cannot be told from the test machine" >>"$log"
    elif mkdir "$SCRATCH/payload" && far_script >"$SCRATCH/payload/far.sh" &&
        git -C "$REPO" archive --format=tar -o "$SCRATCH/payload/tree.tar" "$commit" 2>>"$log"; then
        [ -z "$machine" ] || machine_up "$machine" >>"$log" 2>&1
        while :; do
            pool_rc=0
            bash "$POOL" run --payload "$SCRATCH/payload" --timeout 3600 --wait-secs 1800 -- bash far.sh "$commit" "$station" >>"$log" 2>&1 || pool_rc=$?
            [ "$pool_rc" = 125 ] && [ "$STARTED" = 1 ] && [ "$tries" -lt 6 ] || break
            tries=$((tries + 1))
            sleep "${NIGHTLY_BOOT_SLEEP:-30}"
        done
        machine_down "$machine" >>"$log" 2>&1
    else
        echo "$WORKER: the commit could not be packed" >>"$log"
    fi

    judge "$log" "${commit:-unknown}"
    [ "$pool_rc" = 0 ] || [ "$ANY_RED" = 1 ] || ANY_MISSING=1
    result=green
    [ "$ANY_MISSING" = 0 ] || result=missing
    [ "$ANY_RED" = 0 ] || result=red
    echo "result $result$SUMMARY" >>"$log"
    line="commit ${commit:-unknown}$SUMMARY log $log"
    say "result $result, $line"
    [ "$ANY_RED" = 0 ] || report red "$line" || undelivered=1
    [ "$ANY_MISSING" = 0 ] || report missing "$line" || undelivered=1
    [ "$undelivered" = 0 ] || { say "a report or its alert did not go out"; exit 1; }
    [ "$night" = 0 ] || now >"$STATE_DIR/last-night" || { say "cannot write $STATE_DIR/last-night, so this night will read as missed"; exit 1; }
    case "$result" in
        green) [ -n "$ref" ] || close_reports; exit 0 ;;
        red) exit 1 ;;
        *) exit 3 ;;
    esac
}

cron_read() {
    local err
    CRON_TAB=""
    if CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB" CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR $WORKER: cannot read the crontab: $err" >&2; return 1 ;;
    esac
}
our_rows() { printf '%s\n' "$CRON_TAB" | grep -E "# $TASK(-Check)?\$"; }
other_rows() { printf '%s\n' "$CRON_TAB" | grep -vE "# $TASK(-Check)?\$"; }

arm_edit() {
    if our_rows >/dev/null && [ "$FORCE" = 0 ]; then
        echo "ERR $WORKER: already armed (use --force to replace)" >&2
        return 3
    fi
    [ -z "$CRON_TAB" ] || other_rows || [ $? = 1 ] || return 1
    printf '%s\n%s\n' "$RUN_ROW" "$CHECK_ROW"
}
disarm_edit() { [ -z "$CRON_TAB" ] || other_rows || [ $? = 1 ]; }

primary() {
    local common
    [ -z "${NIGHTLY_PRIMARY:-}" ] || { printf '%s\n' "$NIGHTLY_PRIMARY"; return 0; }
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)" || return 1
    cd "$(dirname "$common")" && pwd
}

cmd_arm() {
    local time=02:10 machine="" dry=0 root script log env_part hour minute extra=""
    FORCE=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --time) [ $# -ge 2 ] || usage; time="$2"; shift ;;
            --machine) [ $# -ge 2 ] && good_machine "$2" || usage; machine="$2"; shift ;;
            --force) FORCE=1 ;;
            --dry-run) dry=1 ;;
            *) usage ;;
        esac
        shift
    done
    [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || usage
    hour=$((10#${time%:*})) minute=$((10#${time#*:}))
    local tool
    command -v flock >/dev/null 2>&1 || { echo "ERR $WORKER: this computer has no flock" >&2; exit 2; }
    for tool in git jq "$CRONTAB_BIN" ${machine:+"$GCLOUD_BIN"}; do
        command -v "$tool" >/dev/null 2>&1 || { echo "ERR $WORKER: $tool is not on PATH" >&2; exit 2; }
    done
    root="$(primary)" || { echo "ERR $WORKER: cannot resolve the primary checkout" >&2; exit 2; }
    script="$root/scripts/vm/nightly-machine-tests.sh"
    [ -f "$script" ] || { echo "ERR $WORKER: $script is not there; merge and pull first" >&2; exit 2; }
    log="$STATE_DIR/cron.log"
    env_part="PATH=$(printf '%q' "$PATH")"
    if [ -n "$machine" ]; then
        env_part="$env_part GCLOUD=$(printf '%q' "$(command -v "$GCLOUD_BIN")")"
        extra=" --machine $machine"
    fi
    case "$env_part$script$log" in *%*) echo "ERR $WORKER: a path holds a % that cron reads as a newline" >&2; exit 2 ;; esac
    RUN_ROW="$minute $hour * * * $env_part $(printf '%q' "$BASH") $(printf '%q' "$script") run --night$extra >>$(printf '%q' "$log") 2>&1 # $TASK"
    CHECK_ROW="$minute $(((hour + 7) % 24)) * * * $env_part $(printf '%q' "$BASH") $(printf '%q' "$script") check >>$(printf '%q' "$log") 2>&1 # $TASK-Check"
    if [ "$dry" = 1 ]; then
        printf 'DRY %s: would add\n%s\n%s\n' "$WORKER" "$RUN_ROW" "$CHECK_ROW"
        return 0
    fi
    mkdir -p "$STATE_DIR" || exit 4
    local rc=0
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || rc=$?
    [ "$rc" != 3 ] || exit 3
    [ "$rc" = 0 ] || exit 4
    first_night "$hour" "$minute" >"$STATE_DIR/first-night" ||
        { echo "ERR $WORKER: the rows are armed but the first night is not written, so a missed night is not seen; fix $STATE_DIR and run arm --force" >&2; exit 4; }
    say "armed: the run at $time, the missed-run check 7 hours later"
}

cmd_status() {
    local page missing=""
    cron_read || exit 4
    if our_rows >/dev/null; then
        grep -qE "# $TASK\$" <<<"$CRON_TAB" || missing="the nightly run"
        grep -qE "# $TASK-Check\$" <<<"$CRON_TAB" || missing="the missed-run check"
        if [ -z "$missing" ]; then echo "ARMED"; else echo "PARTLY ARMED: $missing row is missing"; fi
        our_rows | awk '{print "  " $1, $2, $3, $4, $5, $NF}'
    else
        echo "not armed"
    fi
    [ ! -f "$STATE_DIR/last-night" ] || echo "last night run finished $((($(now) - $(head -n 1 "$STATE_DIR/last-night")) / 3600)) h ago"
    for page in "$STATE_DIR"/report-*.md; do
        [ ! -f "$page" ] || echo "open report $page"
    done
}

cmd_disarm() {
    cron_read || exit 4
    if [ "${1:-}" = --dry-run ]; then
        our_rows || say "not armed"
        return 0
    fi
    [ $# = 0 ] || usage
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || exit 4
    rm -f "$STATE_DIR/armed" "$STATE_DIR/first-night" "$STATE_DIR/last-night" "$STATE_DIR"/reported-*
    say "disarmed, the logs and reports stay in $STATE_DIR"
}

sub="${1:-}"
[ $# -eq 0 ] || shift
case "$sub" in
    run) cmd_run "$@" ;;
    check) mkdir -p "$STATE_DIR" || exit 1; check_missed ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) usage ;;
esac
