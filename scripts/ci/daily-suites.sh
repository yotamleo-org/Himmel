#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/git-clean.sh
. "$SCRIPT_DIR/../lib/git-clean.sh" && git_env_scrub
# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2

LIST=scripts/ci/full-run-leaves-out.txt
STATE="${HOME:-}/.himmel/state/daily-suites.tsv"
RUNNER_DIR="${HOME:-}/.claude/daily-suites-cadence"
CRONTAB_BIN="${DAILY_SUITES_CRONTAB:-crontab}"
LOG="$RUNNER_DIR/cron.log"
TASK_NAME=HIMMEL-DailySuites
MAX_AGE=93600

usage() {
    echo "usage: daily-suites.sh run --runner <path> --ticket <key> | check | arm --runner <path> --ticket <key> [--time HH:MM] | disarm" >&2
    exit 1
}

now() { local n="${DAILY_SUITES_NOW:-}"; case "$n" in ''|*[!0-9]*) date +%s ;; *) printf '%s\n' "$n" ;; esac; }

alert() { bash "$SCRIPT_DIR/../luna/cadence-alert.sh" "$@"; }

repo_root() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)" || return 1
    dirname "$common"
}

listed() {
    local text
    text="$(git -C "$1" show "$2:$LIST")" || return 1
    grep -vE '^[[:space:]]*(#|$)' <<<"$text"
}

short_names() {
    local s out=""
    for s in "$@"; do out="$out ${s##*/}"; done
    printf '%s' "${out# }"
}

parse_options() {
    runner="" ticket="" at="02:40"
    while [ "$#" -gt 0 ]; do
        [ "$#" -ge 2 ] || usage
        case "$1" in
            --runner) runner="$2" ;;
            --ticket) ticket="$2" ;;
            --time) at="$2" ;;
            *) usage ;;
        esac
        shift 2
    done
    [[ "$ticket" =~ ^[A-Z][A-Z0-9]*-[1-9][0-9]*$ ]] || usage
}

no_run() {
    echo "daily-suites: $1" >&2
    alert fail daily-suites "no run: $1" "$LOG" "$1" "read the log, then run the job again"
    return 2
}

write_state() {
    local text="$1"
    [ -z "$text" ] || text+=$'\n'
    printf '%s' "$text" | atomic_write "$STATE"
}

drop_old_greens() {
    local kept
    [ -f "$STATE" ] || return 0
    kept="$(awk -F'\t' '$2 != "pass"' "$STATE")" || return 1
    write_state "$kept"
}

cmd_run() {
    parse_options "$@"
    if ! mkdir -p "$RUNNER_DIR" "$(dirname "$STATE")" || ! : >>"$RUNNER_DIR/run.lock"; then
        no_run "the job's folders cannot be written"
        return
    fi
    with_lock "$RUNNER_DIR/run.lock" run_locked
}

run_locked() {
    local root sha list rc prior merged kept suite verdict red=() missing=() reason=""
    local -a suites=()
    drop_old_greens || { no_run "the old results cannot be set aside"; return; }
    [ -f "$runner" ] || { no_run "no runner at $runner"; return; }
    LOG="$(mktemp "$RUNNER_DIR/run-log.XXXXXX")" || { LOG="$RUNNER_DIR/cron.log"; no_run "no log can be written"; return; }
    root="$(repo_root)" || { no_run "the checkout cannot be found"; return; }
    git -C "$root" fetch --quiet --no-tags origin +refs/heads/main:refs/remotes/origin/main || { no_run "origin main cannot be fetched"; return; }
    sha="$(git -C "$root" rev-parse --verify origin/main)" || { no_run "origin main cannot be read"; return; }
    list="$(listed "$root" "$sha")" || { no_run "the list of suites cannot be read"; return; }
    while IFS= read -r suite; do suites+=("$suite"); done <<<"$list"
    bash "$runner" --for "daily: the suites the full run leaves out" --ticket "$ticket" --commit "$sha" "${suites[@]}" </dev/null >"$LOG" 2>&1
    rc=$?
    prior="$STATE"
    [ -f "$prior" ] || prior=/dev/null
    merged="$(awk -F'\t' -v OFS='\t' -v at="$(now)" -v sha="$sha" -v rc="$rc" '
        function mark(s, v) { if (got[s] != "red") got[s] = v }
        FILENAME == ARGV[1] { order[++total] = $0; next }
        FILENAME == ARGV[2] { old[$1] = $0; next }
        rc != 0 && rc != 1 { next }
        /^\[(PASS|FLAKE)\] / { split($0, w, " "); mark(w[2], "pass") }
        /^\[(FAIL|TIMEOUT)\] / { split($0, w, " "); mark(w[2], "red") }
        index($0, "ALREADY GREEN at " sha ",") == 1 && match($0, /not started again: [^,]+/) { mark(substr($0, RSTART + 19, RLENGTH - 19), "pass") }
        END {
            for (i = 1; i <= total; i++) {
                s = order[i]
                if (s in got) print s, got[s], at, sha, "new"
                else if (s in old) { split(old[s], o, "\t"); print s, o[2], o[3], o[4], "old" }
                else print s, "none", 0, "-", "old"
            }
        }
    ' <(printf '%s\n' "$list") "$prior" "$LOG")" || { no_run "the results cannot be read"; return; }
    while IFS=$'\t' read -r suite verdict _ _ reason; do
        if [ "$reason" != new ]; then missing+=("$suite"); elif [ "$verdict" = red ]; then red+=("$suite"); fi
    done <<<"$merged"
    { kept="$(awk -F'\t' -v OFS='\t' '$2 != "none" { print $1, $2, $3, $4 }' <<<"$merged")" && write_state "$kept"; } ||
        { no_run "the results cannot be written"; return; }
    reason=""
    [ "${#red[@]}" -eq 0 ] || reason="${#red[@]} red: $(short_names "${red[@]}")"
    [ "${#missing[@]}" -eq 0 ] || reason="${reason:+$reason; }${#missing[@]} without a result (runner exit $rc): $(short_names "${missing[@]}")"
    [ -n "$reason" ] || [ "$rc" = 0 ] || reason="the runner ended with $rc and named no red suite"
    if [ -z "$reason" ]; then
        echo "daily-suites: ${#suites[@]} suites green at $sha"
        alert clear daily-suites
        return 0
    fi
    echo "daily-suites: $reason at $sha"
    alert fail daily-suites "$reason" "$LOG" "a slow suite of the daily job, commit ${sha:0:12}" "read the log and repair main"
    [ "${#red[@]}" -eq 0 ] || return 1
    return 2
}

fmt_at() { date -d "@$1" "$2" 2>/dev/null || date -r "$1" "$2"; }

since_due() {
    local due hour minute second
    due="$("$CRONTAB_BIN" -l | awk -v t=" # $TASK_NAME" '$1 !~ /^#/ && index($0 "\n", t "\n") { print $2 * 3600 + $1 * 60; exit }')"
    [[ "$due" =~ ^[0-9]+$ ]] || return 1
    read -r hour minute second <<<"$(fmt_at "$(now)" '+%H %M %S')"
    echo $(((10#$hour * 3600 + 10#$minute * 60 + 10#$second - due + 86400) % 86400))
}

cmd_check() {
    local root list suite seen limit elapsed stale=()
    if ! root="$(repo_root)" || ! list="$(listed "$root" origin/main)"; then
        alert fail daily-suites-missed "the list of suites cannot be read" "$LOG"
        return 2
    fi
    limit=$(($(now) - MAX_AGE))
    if elapsed="$(since_due)"; then
        limit=$(($(now) - elapsed))
        [ "$(fmt_at $((limit - 3600)) +%z)" -le "$(fmt_at "$(now)" +%z)" ] || limit=$((limit - 3600))
    fi
    while IFS= read -r suite; do
        seen=""
        [ ! -f "$STATE" ] || seen="$(awk -F'\t' -v s="$suite" '$1 == s { print $3 }' "$STATE")"
        [[ "$seen" =~ ^[0-9]+$ ]] && [ "$seen" -ge "$limit" ] || stale+=("$suite")
    done <<<"$list"
    if [ "${#stale[@]}" -eq 0 ]; then
        alert clear daily-suites-missed
        return 0
    fi
    echo "daily-suites: no result in a day for $(short_names "${stale[@]}")"
    alert fail daily-suites-missed "no result in a day for ${#stale[@]} suites: $(short_names "${stale[@]}")" "$LOG" \
        "the daily job did not run or gave no result" "read the log, then run the job again"
    return 1
}

without_ours() { printf '%s\n' "$CRON_TAB" | awk -v t="# $TASK_NAME" 'NF && !index($0, t)'; }

arm_edit() { without_ours; printf '%s\n%s\n' "$run_line" "$check_line"; }

cmd_arm() {
    local root script hour minute
    parse_options "$@"
    [[ "$at" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || usage
    hour=$((10#${at%:*})) minute=$((10#${at#*:}))
    runner="$(CDPATH='' cd -- "$(dirname "$runner")" && pwd -P)/${runner##*/}" || return 2
    [ -f "$runner" ] || { echo "daily-suites: arm refused, no runner at $runner" >&2; return 1; }
    root="$(repo_root)" || return 2
    [ -f "$root/scripts/ci/daily-suites.sh" ] ||
        { echo "daily-suites: arm refused, the checkout the schedule runs has no scripts/ci/daily-suites.sh, bring it up to date first: $root" >&2; return 1; }
    script="$RUNNER_DIR/daily-suites.sh"
    run_line="$minute $hour * * * \"$script\" run --runner \"$runner\" --ticket $ticket # $TASK_NAME"
    check_line="$minute $(((hour + 6) % 24)) * * * \"$script\" check # ${TASK_NAME}Check"
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" daily-suites-arm "$RUNNER_DIR" || return $?
    mkdir -p "$RUNNER_DIR" || return 4
    {
        printf '#!/usr/bin/env bash\nPATH=%q\nexport PATH\n' "$PATH"
        printf 'exec %q %q "$@" >>%q 2>&1\n' "$(command -v bash)" "$root/scripts/ci/daily-suites.sh" "$RUNNER_DIR/cron.log"
    } >"$script" && chmod 700 "$script" || return 4
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || return $?
    echo "daily-suites: armed, run at $at, missed-day check six hours later"
}

cmd_disarm() {
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" daily-suites-disarm "$RUNNER_DIR" || return $?
    crontab_locked_rmw "$CRONTAB_BIN" without_ours || return $?
    rm -f "$RUNNER_DIR/daily-suites.sh"
    echo "daily-suites: disarmed"
}

sub="${1:-}"
[ "$#" -eq 0 ] || shift
case "$sub" in
    run) cmd_run "$@" ;;
    check) [ "$#" -eq 0 ] || usage; cmd_check ;;
    arm|disarm)
        # shellcheck source=../lib/crontab-locked-rmw.sh
        . "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh"
        "cmd_$sub" "$@"
        ;;
    *) usage ;;
esac
