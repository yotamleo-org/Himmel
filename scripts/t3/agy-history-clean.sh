#!/usr/bin/env bash
# agy-history-clean.sh - opt-in retention for the T3 Antigravity provider homes. Usage: agy-history-clean.sh run [--older-than <days>] [--keep-recent <n>] [--apply --copy-confirmed] | arm [--dry-run] [same run flags] | status | disarm [--dry-run]
# DRY RUN unless --apply AND --copy-confirmed (the compressed history copy comes first, then this). Per provider home <home>/antigravity-acp it removes conversation databases (with -wal and -shm) and their work folders (brain/<id>) older than --older-than days (default 30), keeps the --keep-recent newest conversations (default 5), skips a conversation a live process names or holds open, skips symlinks, and keeps the top-level *.md artifact files of a work folder.
# It never calls agy, never writes a harness setting, and never touches a Codex, Claude or Gemini store. arm installs a daily systemd user timer: a dry-run schedule unless armed with --apply --copy-confirmed. Exit: 0 done; 1 a removal failed; 2 usage error, refused flags or no systemd user manager for arm.
set -uo pipefail
set -f
umask 077

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 2
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 2

UNIT_BASE="himmel-agy-history-clean"
PROV="${AGYCLEAN_PROVIDERS_DIR:-${T3CODE_HOME:-${HOME:-}/.t3}/userdata/providers/antigravity}"
UNIT_DIR="${AGYCLEAN_UNIT_DIR:-${HOME:-}/.config/systemd/user}"
SC="${AGYCLEAN_SYSTEMCTL:-systemctl}"
PATH_RE='^/[A-Za-z0-9._/@+-]+$'

usage() { echo "Usage: agy-history-clean.sh run [--older-than <days>] [--keep-recent <n>] [--apply --copy-confirmed] | arm [--dry-run] [run flags] | status | disarm [--dry-run]" >&2; exit 2; }
die() { echo "agy-history-clean: $1" >&2; exit "${2:-2}"; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
is_nonneg_int() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

sub="${1:-}"
[ $# -gt 0 ] && shift
case "$sub" in run|arm|status|disarm) ;; *) usage ;; esac

DAYS=30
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
if [ "$APPLY" -eq 1 ] && [ "$CONFIRMED" -eq 0 ]; then
    die "--apply needs --copy-confirmed: take and verify the history copy first (docs/setup/session-history.md), then clean"
fi

mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
newest_of() {
    local f m best=0
    for f in "$@"; do
        [ -e "$f" ] || continue
        m="$(mtime_of "$f")" || continue
        [ "$m" -le "$best" ] || best="$m"
    done
    printf '%s' "$best"
}
kib_of() { du -sk "$@" 2>/dev/null | awk '{s += $1} END {print s + 0}'; }
ps_args() { if [ -n "${AGYCLEAN_PS:-}" ]; then "$AGYCLEAN_PS"; else ps -axo args= 2>/dev/null; fi; }

PS_OUT=""
is_live() {
    local id="$1" f
    grep -qF -- "$id" <<<"$PS_OUT" && return 0
    if command -v lsof >/dev/null 2>&1; then
        for f in "$2" "$2-wal" "$2-shm"; do
            [ -e "$f" ] || continue
            [ -z "$(lsof -t -- "$f" 2>/dev/null)" ] || return 0
        done
    fi
    return 1
}

removable_entries() {
    find "$1" -mindepth 1 -maxdepth 1 ! \( -type f -name '*.md' \) -print 2>/dev/null
}

N_ITEMS=0
N_KIB=0
N_FAIL=0

take() {
    local kind="$1" id="$2" age="$3" kib="$4"
    shift 4
    N_ITEMS=$((N_ITEMS + 1))
    N_KIB=$((N_KIB + kib))
    if [ "$APPLY" -eq 0 ]; then
        printf '  remove  %s  %s  %s KiB  %sd\n' "$kind" "$id" "$kib" "$age"
        return 0
    fi
    if rm -rf -- "$@"; then
        printf '  removed %s  %s  %s KiB  %sd\n' "$kind" "$id" "$kib" "$age"
    else
        printf '  FAILED  %s  %s\n' "$kind" "$id"
        N_FAIL=$((N_FAIL + 1))
    fi
}

take_entries() {
    local id="$1" age="$2" entries="$3" p kib
    [ -n "$entries" ] || return 0
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        kib="$(kib_of "$p")"
        take work "$id" "$age" "$kib" "$p"
    done <<EOF
$entries
EOF
}

clean_home() {
    local acp="$1" cutoff="$2" now="$3" db id m rank=0 age kib p convs
    local seen=""
    convs="$(
        find "$acp/conversations" -maxdepth 1 -name '*.db' -type f -print 2>/dev/null | while IFS= read -r db; do
            printf '%s\t%s\n' "$(newest_of "$db" "$db-wal" "$db-shm")" "$(basename "$db" .db)"
        done | LC_ALL=C sort -rn
    )"
    while IFS="$(printf '\t')" read -r m id; do
        [ -n "$id" ] || continue
        seen="$seen $id "
        rank=$((rank + 1))
        db="$acp/conversations/$id.db"
        if [ "$rank" -le "$KEEP" ]; then
            printf '  keep    recent  %s\n' "$id"
            continue
        fi
        [ "$m" -lt "$cutoff" ] || continue
        if [ -L "$acp/brain/$id" ]; then
            printf '  skip    symlink  %s\n' "$id"
            continue
        fi
        if is_live "$id" "$db"; then
            printf '  skip    live  %s\n' "$id"
            continue
        fi
        age=$(((now - m) / 86400))
        kib="$(kib_of "$db" "$db-wal" "$db-shm")"
        take conv "$id" "$age" "$kib" "$db" "$db-wal" "$db-shm"
        [ ! -d "$acp/brain/$id" ] || take_entries "$id" "$age" "$(removable_entries "$acp/brain/$id")"
    done <<EOF
$convs
EOF
    [ -d "$acp/brain" ] || return 0
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        id="$(basename "$p")"
        case "$seen" in *" $id "*) continue ;; esac
        if [ -L "$p" ]; then
            printf '  skip    symlink  %s\n' "$id"
            continue
        fi
        [ -d "$p" ] || continue
        [ -z "$(find "$p" -mtime "-$DAYS" -print 2>/dev/null | head -n 1)" ] || continue
        if is_live "$id" "$acp/conversations/$id.db"; then
            printf '  skip    live  %s\n' "$id"
            continue
        fi
        m="$(newest_of "$p")"
        take_entries "$id" "$(((now - m) / 86400))" "$(removable_entries "$p")"
    done <<EOF
$(find "$acp/brain" -mindepth 1 -maxdepth 1 -print 2>/dev/null | LC_ALL=C sort)
EOF
}

cmd_run() {
    local now cutoff home acp n=0
    now="$(date +%s)"
    cutoff=$((now - DAYS * 86400))
    PS_OUT="$(ps_args)"
    if [ "$APPLY" -eq 1 ]; then
        echo "agy-history-clean: REAL RUN, older than $DAYS days, keeping the newest $KEEP conversations per home"
    else
        echo "agy-history-clean: DRY RUN, nothing is deleted (older than $DAYS days, newest $KEEP conversations per home kept)"
    fi
    if [ -d "$PROV" ] && [ ! -L "$PROV" ]; then
        while IFS= read -r home; do
            [ -n "$home" ] || continue
            acp="$home/antigravity-acp"
            [ -d "$home" ] && [ ! -L "$home" ] && [ -d "$acp" ] && [ ! -L "$acp" ] || continue
            n=$((n + 1))
            echo "home $(basename "$home")"
            clean_home "$acp" "$cutoff" "$now"
        done <<EOF
$(find "$PROV" -mindepth 1 -maxdepth 1 -type d -print 2>/dev/null | LC_ALL=C sort)
EOF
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
    local src="$1" root="$2" args="$3" line out=""
    [ -f "$src" ] && [ ! -L "$src" ] || { echo "agy-history-clean: no unit template $src" >&2; return 1; }
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line//@HIMMEL_ROOT@/$root}"
        out="$out${line//@RUN_ARGS@/$args}"$'\n'
    done < "$src"
    printf '%s' "$out"
}

cmd_arm() {
    local root args svc tmr units="$HERE/../station-ops/units"
    root="$(resolve_root)" || die "cannot resolve the primary checkout" 2
    [[ "$root" =~ $PATH_RE ]] || die "the checkout path '$root' holds a character a unit cannot carry" 2
    args=" --older-than $DAYS --keep-recent $KEEP"
    [ "$APPLY" -eq 0 ] || args=" --apply --copy-confirmed$args"
    unit_active || die "arm needs a working systemctl --user (a systemd user manager)" 2
    svc="$(render_unit "$units/$UNIT_BASE.service" "$root" "$args")" && [ -n "$svc" ] || die "the service unit did not render, nothing was written" 2
    tmr="$(render_unit "$units/$UNIT_BASE.timer" "$root" "$args")" && [ -n "$tmr" ] || die "the timer unit did not render, nothing was written" 2
    if [ "$DRY" -eq 1 ]; then
        echo "DRY agy-history-clean: would install $UNIT_BASE.service and .timer in $UNIT_DIR and enable the timer (run$args)"
        return 0
    fi
    mkdir -p "$UNIT_DIR" || return 1
    printf '%s' "$svc" | atomic_write "$UNIT_DIR/$UNIT_BASE.service" || return 1
    printf '%s' "$tmr" | atomic_write "$UNIT_DIR/$UNIT_BASE.timer" || return 1
    "$SC" --user daemon-reload || die "systemctl --user daemon-reload failed" 1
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
    if unit_active; then "$SC" --user daemon-reload >/dev/null 2>&1 || die "systemctl --user daemon-reload failed" 1; fi
    echo "agy-history-clean: disarmed"
}

case "$sub" in
    run) cmd_run ;;
    arm) cmd_arm ;;
    status) cmd_status ;;
    disarm) cmd_disarm ;;
esac
