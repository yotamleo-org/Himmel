#!/usr/bin/env bash
# agy-history-clean.sh - opt-in retention for the T3 Antigravity provider homes. Usage: agy-history-clean.sh run [--dry-run] [--older-than <days>] [--keep-recent <n>] [--apply --copy-confirmed] | arm [--dry-run] [age and count flags] | status | disarm [--dry-run]
# DRY RUN unless --apply AND --copy-confirmed (the compressed history copy comes first, then this). Per provider home <home>/antigravity-acp it removes conversation databases (with -wal and -shm) and their work folders (brain/<id>) older than --older-than days (default 180, and --apply refuses less), keeps the --keep-recent newest conversations (default 5), skips a conversation a live process names or holds open, skips symlinks, and keeps the top-level *.md artifact files of a work folder.
# It never calls agy, never writes a harness setting, and never touches a Codex, Claude or Gemini store. arm installs a daily systemd user timer: a dry-run schedule only. Exit: 0 done; 1 inventory, removal or unit operation failed; 2 usage error, refused flags or no systemd user manager for arm.
set -uo pipefail
unset GLOBIGNORE
set +f
shopt -s nullglob dotglob
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 2

UNIT_BASE="himmel-agy-history-clean"
PROV="${AGYCLEAN_PROVIDERS_DIR:-${T3CODE_HOME:-${HOME:-}/.t3}/userdata/providers/antigravity}"
UNIT_DIR="${AGYCLEAN_UNIT_DIR:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/systemd/user}"
SC="${AGYCLEAN_SYSTEMCTL:-systemctl}"
PATH_RE='^/[A-Za-z0-9._/@+-]+$'

usage() { echo "Usage: agy-history-clean.sh run [--dry-run] [--older-than <days>] [--keep-recent <n>] [--apply --copy-confirmed] | arm [--dry-run] [--older-than <days>] [--keep-recent <n>] | status | disarm [--dry-run]" >&2; exit 2; }
die() { echo "agy-history-clean: $1" >&2; exit "${2:-2}"; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
is_nonneg_int() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

sub="${1:-}"
[ $# -gt 0 ] && shift
case "$sub" in run|arm|status|disarm) ;; *) usage ;; esac

DAYS=180
KEEP=5
APPLY=0
CONFIRMED=0
DRY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --older-than) needs_value $# "${2:-}" || usage; DAYS="$2"; shift 2 ;;
        --keep-recent) needs_value $# "${2:-}" || usage; KEEP="$2"; shift 2 ;;
        --apply) APPLY=1; shift ;;
        --copy-confirmed) CONFIRMED=1; shift ;;
        --dry-run) DRY=1; shift ;;
        *) usage ;;
    esac
done
is_pos_int "$DAYS" || die "--older-than needs a whole number of days, 1 or more"
is_nonneg_int "$KEEP" || die "--keep-recent needs a whole number, 0 or more"
[[ $sub != run || $DRY != 1 ]] || APPLY=0
if [[ $sub == arm && ( $APPLY == 1 || $CONFIRMED == 1 ) ]]; then
    die "arm schedules previews only; verify a fresh copy before each manual apply"
fi
if [ "$APPLY" -eq 1 ] && [ "$CONFIRMED" -eq 0 ]; then
    die "--apply needs --copy-confirmed: take and verify the history copy first (docs/setup/session-history.md), then clean"
fi
if [ "$APPLY" -eq 1 ] && [ "$DAYS" -lt 180 ]; then
    die "--apply needs --older-than 180 or more: history stays for 180 days (a preview may use less)"
fi

stat_time=(-c %Y)
stat "${stat_time[@]}" "$HERE" >/dev/null 2>&1 || stat_time=(-f %m)

newest_of() {
    local work="$1" f
    shift
    {
        for f in "$@"; do
            [[ -e $f && ! -L $f ]] || continue
            stat "${stat_time[@]}" "$f" || exit 1
        done
        if [[ -e $work && ! -L $work ]]; then
            find "$work" ! -type l -exec stat "${stat_time[@]}" {} +
        fi
    } | awk 'BEGIN { best = 0 } $1 > best { best = $1 } END { print best }'
}

check_inventory() {
    [[ -d $1 && -r $1 && -x $1 ]] || die "cannot inventory $1" 1
    find "$1" -maxdepth 1 -print >/dev/null ||
        die "cannot inventory $1" 1
}
kib_of() { du -sk "$@" 2>/dev/null | awk '{s += $1} END {print s + 0}'; }
ps_args() {
    local args
    if [ -n "${AGYCLEAN_PS:-}" ]; then
        args="$("$AGYCLEAN_PS")" || return 1
    else
        args="$(ps -axww -o args= 2>/dev/null)" || return 1
    fi
    [[ $args =~ [^[:space:]] ]] || return 1
    printf '%s\n' "$args"
}

is_live() {
    local id="$1" PS_OUT
    PS_OUT="$(ps_args)" || die "cannot inspect live processes" 1
    grep -qF -- "$id" <<<"$PS_OUT" && return 0
    if [[ -e $2 || -e $2-wal || -e $2-shm ]] && command -v lsof >/dev/null 2>&1; then
        [ -z "$(lsof -t -- "$2" "$2-wal" "$2-shm" 2>/dev/null)" ] || return 0
    fi
    PS_OUT="$(ps_args)" || die "cannot refresh live processes" 1
    grep -qF -- "$id" <<<"$PS_OUT"
}

N_ITEMS=0
N_KIB=0
N_FAIL=0

take() {
    local kind="$1" id="$2" stamp="$3" db="$4" kib current
    local age=$(((NOW - stamp) / 86400)) work="${db%/conversations/*}/brain/$id"
    shift 4
    kib="$(kib_of "$@")"
    if is_live "$id" "$db"; then
        printf '  skip    live  %s\n' "$id"
        return 1
    fi
    if [ "$APPLY" -eq 1 ]; then
        [[ ! -L ${db%/*} && ! -L ${work%/*} && ! -L $work ]] || return 1
        if [ "$kind" = conv ]; then
            [[ -f $db && ! -L $db && ! -L $db-wal && ! -L $db-shm ]] || return 1
            current="$(newest_of "$work" "$@")" || die "cannot inventory $id" 1
            [[ $current == "$stamp" ]] || return 1
        else
            [[ ! -e $db && ! -L $db && ! -e $db-wal && ! -e $db-shm && ! -L $1 ]] || return 1
            current="$(newest_of "$1")" || die "cannot inventory $1" 1
            [ "$current" -le "$stamp" ] || return 1
        fi
    fi
    if [ "$APPLY" -eq 0 ]; then
        printf '  remove  %s  %s  %s KiB  %sd\n' "$kind" "$id" "$kib" "$age"
    elif rm -rf -- "$@"; then
        printf '  removed %s  %s  %s KiB  %sd\n' "$kind" "$id" "$kib" "$age"
    else
        printf '  FAILED  %s  %s\n' "$kind" "$id"
        N_FAIL=$((N_FAIL + 1))
        return 1
    fi
    N_ITEMS=$((N_ITEMS + 1))
    N_KIB=$((N_KIB + kib))
}

take_entries() {
    local dir="$1" id="$2" stamp="$3" db="$4" p
    [[ -d $dir && ! -L $dir && ! -L ${dir%/*} ]] || return 0
    for p in "$dir"/*; do
        [[ -L $p || ( -f $p && $p == *.md ) ]] && continue
        [[ ! -e $db && ! -L $db || $APPLY == 0 ]] || break
        take work "$id" "$stamp" "$db" "$p" || break
    done
}

clean_home() {
    local acp="$1" cutoff="$2" db id m rank=0 p convs
    local conversations="$acp/conversations" brain="$acp/brain"
    [[ ! -L $conversations && ! -L $brain ]] || return 0
    convs="$(
        for db in "$conversations"/*.db; do
            [[ -f $db && ! -L $db ]] || continue
            id=${db##*/}; id=${id%.db}
            [[ $id =~ ^[a-zA-Z0-9_-]+$ ]] || continue
            m="$(newest_of "$brain/$id" "$db" "$db-wal" "$db-shm")" || exit 1
            printf '%s\t%s\n' "$m" "$id"
        done | LC_ALL=C sort -rn
    )" || die "cannot rank conversations" 1
    while IFS=$'\t' read -r m id; do
        [ -n "$id" ] || continue
        rank=$((rank + 1))
        db="$conversations/$id.db"
        if [ "$rank" -le "$KEEP" ]; then
            printf '  keep    recent  %s\n' "$id"
            continue
        fi
        [ "$m" -lt "$cutoff" ] || continue
        [[ ! -L $brain/$id && ! -L $conversations && ! -L $brain ]] || continue
        for p in "$db" "$db-wal" "$db-shm"; do
            [[ ! -L $p && ( ! -e $p || -f $p ) ]] || continue 2
        done
        take conv "$id" "$m" "$db" "$db" "$db-wal" "$db-shm" || continue
        take_entries "$brain/$id" "$id" "$m" "$db"
    done <<< "$convs"
    for p in "$brain"/*; do
        [[ -d $p && ! -L $p && ! -L $brain ]] || continue
        id=${p##*/}
        [[ $id =~ ^[a-zA-Z0-9_-]+$ ]] || continue
        db="$conversations/$id.db"
        [[ ! -e $db && ! -L $db && ! -e $db-wal && ! -e $db-shm ]] || continue
        m="$(newest_of "$p")" || die "cannot inventory $p" 1
        [ "$m" -lt "$cutoff" ] || continue
        take_entries "$p" "$id" "$m" "$db"
    done
}

cmd_run() {
    local cutoff home acp p n=0
    NOW="$(date +%s)"
    cutoff=$((NOW - DAYS * 86400))
    ps_args >/dev/null || die "cannot inspect live processes" 1
    if [ "$APPLY" -eq 1 ]; then
        echo "agy-history-clean: REAL RUN, older than $DAYS days, keeping the newest $KEEP conversations per home"
    else
        echo "agy-history-clean: DRY RUN, nothing is deleted (older than $DAYS days, newest $KEEP conversations per home kept)"
    fi
    if [ -d "$PROV" ] && [ ! -L "$PROV" ]; then
        check_inventory "$PROV"
        for home in "$PROV"/*; do
            [[ -d $home && ! -L $home ]] || continue
            check_inventory "$home"
            acp="$home/antigravity-acp"
            [[ -d $acp && ! -L $acp ]] || continue
            check_inventory "$acp"
            for p in "$acp/conversations" "$acp/brain"; do
                [[ -e $p && ! -L $p ]] || continue
                check_inventory "$p"
            done
            if [[ -d $acp/brain && ! -L $acp/brain ]]; then
                find "$acp/brain" -print >/dev/null || die "cannot inventory $acp/brain" 1
            fi
        done
        for home in "$PROV"/*; do
            acp="$home/antigravity-acp"
            [ -d "$home" ] && [ ! -L "$home" ] && [ -d "$acp" ] && [ ! -L "$acp" ] || continue
            n=$((n + 1))
            echo "home $(basename "$home")"
            clean_home "$acp" "$cutoff"
        done
    fi
    if [ "$APPLY" -eq 1 ]; then
        echo "total: $n homes, $N_ITEMS items deleted, $N_KIB KiB, $N_FAIL failed"
    else
        echo "total: $n homes, $N_ITEMS items, $N_KIB KiB to delete with --apply --copy-confirmed"
    fi
    [ "$N_FAIL" -eq 0 ]
}

resolve_root() {
    local common
    if [ -n "${AGYCLEAN_ROOT:-}" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] || { echo "agy-history-clean: AGYCLEAN_ROOT is honoured only under HIMMEL_TEST_FIXTURE=1" >&2; return 1; }
        printf '%s' "$AGYCLEAN_ROOT"; return 0
    fi
    common="$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE; git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

unit_active() { command -v "$SC" >/dev/null 2>&1 && "$SC" --user show-environment >/dev/null 2>&1; }
timer_enabled() { unit_active && "$SC" --user is-enabled "$UNIT_BASE.timer" >/dev/null 2>&1; }

render_unit() {
    local root="$2" args="$3" src
    case "$1" in service|timer) src="$HERE/../station-ops/units/$UNIT_BASE.$1" ;; *) return 1 ;; esac
    [ -f "$src" ] && [ ! -L "$src" ] || return 1
    sed -e "s|@RUN_ARGS@|$args|g" -e "s|@HIMMEL_ROOT@|$root|g" -e "s|@PROVIDERS@|$PROV|g" "$src"
}

cmd_arm() {
    local root args svc tmr
    root="$(resolve_root)" || die "cannot resolve the primary checkout" 2
    [[ "$root" =~ $PATH_RE ]] || die "the checkout path '$root' holds a character a unit cannot carry" 2
    args=" --older-than $DAYS --keep-recent $KEEP"
    [[ -f $root/scripts/t3/agy-history-clean.sh && -r $root/scripts/t3/agy-history-clean.sh ]] || die "cleanup script missing in primary checkout"
    [[ $PROV =~ $PATH_RE ]] || die "unsupported provider path for timer"
    unit_active || die "arm needs a working systemctl --user (a systemd user manager)" 2
    svc="$(render_unit service "$root" "$args")" && [ -n "$svc" ] || die "the service unit did not render, nothing was written" 2
    tmr="$(render_unit timer "$root" "$args")" && [ -n "$tmr" ] || die "the timer unit did not render, nothing was written" 2
    if [ "$DRY" -eq 1 ]; then
        echo "DRY agy-history-clean: would install $UNIT_BASE.service and .timer in $UNIT_DIR and enable the timer (run$args)"
        return 0
    fi
    mkdir -p "$UNIT_DIR" || return 1
    printf '%s' "$svc" | atomic_write "$UNIT_DIR/$UNIT_BASE.service" || return 1
    printf '%s' "$tmr" | atomic_write "$UNIT_DIR/$UNIT_BASE.timer" || return 1
    "$SC" --user daemon-reload || die "unit reload failed" 1 # t13b-ok: reload user units after explicit arm
    "$SC" --user enable --now "$UNIT_BASE.timer" || die "enabling the timer failed" 1
    echo "agy-history-clean ARMED: daily timer (run$args)"
}

cmd_status() {
    if timer_enabled; then
        echo "ARMED  $UNIT_BASE.timer"
        grep -h '^ExecStart=' "$UNIT_DIR/$UNIT_BASE.service" 2>/dev/null | sed 's/^/  /'
    else
        echo "not armed  $UNIT_BASE.timer"
    fi
}

cmd_disarm() {
    if ! { [ -f "$UNIT_DIR/$UNIT_BASE.timer" ] || [ -f "$UNIT_DIR/$UNIT_BASE.service" ] || timer_enabled; }; then
        echo "agy-history-clean: nothing armed, disarm is a no-op"
        return 0
    fi
    if [ "$DRY" -eq 1 ]; then
        echo "DRY agy-history-clean: would disable the timer and remove its units"
        return 0
    fi
    if unit_active; then
        "$SC" --user disable --now "$UNIT_BASE.timer" >/dev/null 2>&1
        ! timer_enabled || die "disabling the timer failed, nothing was removed" 1
    fi
    rm -f "$UNIT_DIR/$UNIT_BASE.service" "$UNIT_DIR/$UNIT_BASE.timer" || die "cannot remove the unit files in $UNIT_DIR" 1
    if unit_active; then "$SC" --user daemon-reload >/dev/null 2>&1 || die "systemctl --user daemon-reload failed" 1; fi # t13b-ok: reload user units after explicit disarm
    echo "agy-history-clean: disarmed"
}

case "$sub" in
    run) cmd_run ;;
    arm) cmd_arm ;;
    status) cmd_status ;;
    disarm) cmd_disarm ;;
esac
