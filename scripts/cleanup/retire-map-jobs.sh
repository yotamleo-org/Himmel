#!/usr/bin/env bash
# retire-map-jobs.sh [--check]: himmel-update runs this to take the code map's scheduled jobs off an install that still has them. The update that brings this file still runs the updater from before it, so the jobs go with the next update after that one.
# It removes the crontab rows and runners the map's cadences wrote and their observability entries, clears the alarms only those jobs raised, and turns a post-merge refresh row that kept the search index fresh into the row of post-merge-cadence.sh.
# A commented-out row, a row that does not call one of those runners, logs and every map folder stay. --check only says what it would do. A crontab that cannot be read or written: a warning, nothing changed, exit 0.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/cadence-format.sh
. "$HERE/../lib/cadence-format.sh" || exit 1
# shellcheck source=../lib/observability-registry.sh
. "$HERE/../lib/observability-registry.sh" || exit 1
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$HERE/../lib/crontab-locked-rmw.sh" || exit 1

CHECK=0
case "$#:${1:-}" in
    0:) ;;
    1:--check) CHECK=1 ;;
    *) echo "usage: retire-map-jobs.sh [--check]" >&2; exit 1 ;;
esac

CRONTAB_BIN="${QMD_CADENCE_CRONTAB:-crontab}"
MAP_DIR="${GRAPHMAP_BAT_DIR:-$(cadence_user_home)/.claude/graphmap-cadence}"
CHOICES_DIR="${GRAPH_CHOICES_BAT_DIR:-$(cadence_user_home)/.claude/graph-choices-cadence}"
SEARCH_CADENCE="$HERE/../luna/post-merge-cadence.sh"
TICK_TASK="HIMMEL-PostMergeRefresh"
TICK_RUNNER="$MAP_DIR/post-merge-refresh.sh"

MAP_JOBS="HIMMEL-GraphMap-Luna|$MAP_DIR/graphmap-luna.sh|graphmap-luna
HIMMEL-GraphMap-Himmel|$MAP_DIR/graphmap-himmel.sh|graphmap-himmel
HIMMEL-GraphMapAst-Luna|$MAP_DIR/graphmap-ast-luna.sh|graphmap-ast-luna
HIMMEL-GraphMapAst-Himmel|$MAP_DIR/graphmap-ast-himmel.sh|graphmap-ast-himmel
HIMMEL-GraphPublish-Himmel|$MAP_DIR/graphmap-publish-himmel.sh|graph-publish-*
HIMMEL-GraphSemantic-Luna|$MAP_DIR/graphmap-semantic-luna.sh|graphmap-semantic-luna
HIMMEL-GraphChoices|$CHOICES_DIR/graph-choices.sh|"

FOUND=0
say() { FOUND=1; printf '    %s\n' "$*"; }

cron_path() { local q; q=$(printf '%q' "$1"); printf '%s' "${q//%/\\%}"; }

active_rows() {
    local line path
    path="$(cron_path "$1")"
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        case " $line " in *" $path "*) ;; *) continue ;; esac
        [ -z "${2:-}" ] || [[ "$line" =~ \#\ $2[[:space:]]*$ ]] || continue
        printf '%s\n' "$line"
    done <<<"$CRON_TAB"
}

runner_in_use() {
    local line tail="${1#"${1%/*/*}/"}"
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        case "$line" in *"$tail"* | *"$(cron_path "$1")"*) return 0 ;; esac
    done <<<"$CRON_TAB" || return 0
    return 1
}

drop_rows() {
    local line
    while IFS= read -r line; do
        grep -qxF -- "$line" <<<"$DROP" || printf '%s\n' "$line" || return 1
    done <<<"$CRON_TAB"
}

tick_mode() {
    case "$(grep '^# himmel-post-merge-mode:' "$TICK_RUNNER" 2>/dev/null)" in
        "# himmel-post-merge-mode: graph") echo graph ;;
        "# himmel-post-merge-mode: search" | "# himmel-post-merge-mode: both") echo search ;;
        *) echo unknown ;;
    esac
}

plan() {
    local task runner rows
    DROP="" TICK_ACTION=none
    while IFS='|' read -r task runner _; do
        rows="$(active_rows "$runner" "$task")"
        [ -z "$rows" ] || DROP="${DROP:+$DROP$'\n'}$rows"
    done <<<"$MAP_JOBS"
    TICK_ROWS="$(active_rows "$TICK_RUNNER" "$TICK_TASK")"
    [ -n "$TICK_ROWS" ] || return 0
    TICK_ACTION="$(tick_mode)"
    [ "$TICK_ACTION" != graph ] || DROP="${DROP:+$DROP$'\n'}$TICK_ROWS"
}

# shellcheck disable=SC2329  # called by crontab_locked_rmw
edit_rows() { plan; [ -n "$DROP" ] || return 1; drop_rows; }

forget() {
    if [ "$CHECK" -eq 1 ]; then
        say "would remove the observability entry ${1:-$2}"
    else
        observability_unregister_cadence "$1" "$2"
        say "removed the observability entry ${1:-$2}"
    fi
}

unregister() {
    local registry flows tasks task flow name
    registry="$(observability_registry_path)"
    [ -f "$registry" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    flows="$(jq -r '.flows[]?.name // empty' "$registry" 2>/dev/null)" || return 0
    tasks="$(jq -r '.expected_tasks[]?' "$registry" 2>/dev/null)" || return 0
    while IFS='|' read -r task _ flow; do
        while IFS= read -r name; do
            # shellcheck disable=SC2254  # the publish flow is a pattern: its name carries the checkout's folder
            case "$name" in "") ;; $flow) forget "$name" "$task" ;; esac
        done <<<"$flows"
        ! grep -qxF -- "$task" <<<"$tasks" || forget "" "$task"
    done <<<"$MAP_JOBS"
    ! grep -qxF post-merge-graph <<<"$flows" || forget post-merge-graph ""
    if [ "$TICK_ACTION" = graph ] && grep -qxF -- "$TICK_TASK" <<<"$tasks"; then forget "" "$TICK_TASK"; fi
}

clear_alarms() {
    local file worker found=" "
    for file in "${CADENCE_ALERT_DEDUPE_DIR:-${HOME:-}/.himmel/state/cadence-alert-sent}"/*; do
        worker="${file##*/}"; worker="${worker%.*}"
        case "$worker" in
            graphmap-* | graph-publish-* | post-merge-graph | post-merge-publish | post-merge-peer | post-merge-pages | post-merge-after) ;;
            post-merge-stale-graph | post-merge-stale-published | post-merge-stale-peer | post-merge-stale-search) ;;
            graph-semantic-* | graph-data-* | graph-choices-* | graph-subscription-* | graph-config-unreadable | graph-channel-publish) ;;
            post-merge-*) [ "$TICK_ACTION" = graph ] || continue ;;
            *) continue ;;
        esac
        case "$found" in *" $worker "*) continue ;; esac
        found="$found$worker "
        [ "$CHECK" -eq 1 ] || bash "$HERE/../luna/cadence-alert.sh" clear "$worker"
    done
    [ "$found" != " " ] || return 0
    if [ "$CHECK" -eq 1 ]; then say "would clear the alarms:${found% }"; else say "cleared the alarms:${found% }"; fi
}

remove_runner() {
    [ -e "$1" ] || return 0
    if runner_in_use "$1"; then
        say "kept $1: a crontab row that is not himmel's calls it"
    elif [ "$CHECK" -eq 1 ]; then
        say "would remove the runner $1"
    elif rm -f "$1"; then
        say "removed the runner $1"
    fi
}

echo "==> scheduled jobs of the code map"
if ! command -v "$CRONTAB_BIN" >/dev/null 2>&1; then
    say "skipped: no crontab program on this computer"
    exit 0
fi
read_rc=0
CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)" || read_rc=$?
if [ "$read_rc" -ne 0 ]; then
    case "$CRON_TAB" in
        *"no crontab"*) CRON_TAB="" ;;
        *) say "WARNING: the crontab cannot be read, so nothing was changed; the next update tries again: ${CRON_TAB%%$'\n'*}"; exit 0 ;;
    esac
fi

plan
if [ "$TICK_ACTION" = unknown ]; then
    say "WARNING: the crontab row $TICK_TASK is left alone: $TICK_RUNNER does not say what it refreshes; for the search index: bash scripts/luna/post-merge-cadence.sh on"
fi
if [ "$CHECK" -eq 1 ]; then
    while IFS= read -r row; do [ -z "$row" ] || say "would remove the crontab row: $row"; done <<<"$DROP"
    [ "$TICK_ACTION" != search ] || say "would turn the crontab row $TICK_TASK into the search step"
else
    if [ -n "$DROP" ]; then
        if ! crontab_locked_rmw "$CRONTAB_BIN" edit_rows; then
            say "WARNING: the crontab cannot be written, so nothing was changed; the next update tries again"
            exit 0
        fi
        while IFS= read -r row; do say "removed the crontab row: $row"; done <<<"$DROP"
    fi
    if [ "$TICK_ACTION" = search ] && ! bash "$SEARCH_CADENCE" on 2>&1 | sed 's/^/    /'; then
        say "WARNING: the crontab row $TICK_TASK was not changed; the next update tries again"
        TICK_ACTION=failed
    fi
fi
unregister
clear_alarms

[ "$TICK_ACTION" != search ] || DROP="${DROP:+$DROP$'\n'}$TICK_ROWS"
if [ -n "$DROP" ] && left="$(drop_rows)"; then CRON_TAB="$left"; fi
while IFS='|' read -r _ runner _; do remove_runner "$runner"; done <<<"$MAP_JOBS"
case "$TICK_ACTION" in
    graph | search) remove_runner "$TICK_RUNNER" ;;
    none) case "$CRON_TAB" in *"$(cron_path "$TICK_RUNNER")"*) ;; *) remove_runner "$TICK_RUNNER" ;; esac ;;
esac
[ "$CHECK" -eq 1 ] || rmdir "$MAP_DIR" "$CHOICES_DIR" 2>/dev/null
[ "$FOUND" -eq 1 ] || say "none left from an earlier version"
exit 0
