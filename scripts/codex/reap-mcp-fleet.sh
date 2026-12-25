#!/usr/bin/env bash
# reap-mcp-fleet.sh - report or reap Codex process descendants on Linux/macOS.
#
# dispatch-codex-exec.sh's EXIT trap calls --root-pid after its codex child
# exits. Descendants are found with `ps -eo pid,ppid[,etimes|etime]` and a BFS walk.
# Default mode scans the job registry for stale maintenance processes.
#
# USAGE:
#   scripts/codex/reap-mcp-fleet.sh                                    # report-only (default)
#   scripts/codex/reap-mcp-fleet.sh --kill                             # reap the above
#   scripts/codex/reap-mcp-fleet.sh --root-pid <pid> [--started-at <epoch>] [--kill]
#                                                                       # report/reap descendants of one root pid
#
# ENVIRONMENT:
#   CODEX_JOBS_DIR   Override the job registry dir (tests; default
#                    $HOME/.himmel/state/codex-exec-jobs).
#
# Bash 3.2 safe. Sourcing this file (instead of executing it) defines the
# pure functions below WITHOUT running production code - the hermetic test
# seam (mirrors shared-branch-lock.sh's own sourcing guard).
set -uo pipefail

JOBS_DIR="${CODEX_JOBS_DIR:-$HOME/.himmel/state/codex-exec-jobs}"

_reap_descendants() {
    _rd_table="$1"
    _rd_root="$2"
    _rd_started="${3:-}"
    _rd_frontier="$_rd_root"
    _rd_seen=" $_rd_root "
    _rd_depth=0
    while [ -n "$_rd_frontier" ] && [ "$_rd_depth" -lt 64 ]; do
        _rd_depth=$((_rd_depth + 1))
        _rd_next=""
        for _rd_parent in $_rd_frontier; do
            while read -r _rd_pid _rd_ppid _rd_start; do
                [ -z "$_rd_pid" ] && continue
                [ "$_rd_ppid" = "$_rd_parent" ] || continue
                case "$_rd_seen" in *" $_rd_pid "*) continue ;; esac
                if [ -n "$_rd_started" ]; then
                    [ "$_rd_start" -ge "$_rd_started" ] 2>/dev/null || continue
                fi
                _rd_seen="$_rd_seen$_rd_pid "
                _rd_next="$_rd_next $_rd_pid"
                printf '%s\n' "$_rd_pid"
            done <<EOF
$_rd_table
EOF
        done
        _rd_frontier="$_rd_next"
    done
}

_reap_ps_table() {
    _rpt_now="$(date +%s)"
    if _rpt_raw="$(ps -eo pid,ppid,etimes 2>/dev/null)" && [ -n "$_rpt_raw" ]; then
        printf '%s\n' "$_rpt_raw" | awk -v now="$_rpt_now" '$1+0==$1 && $2+0==$2 {print $1, $2, (now-$3)}'
        return 0
    fi
    if _rpt_raw="$(ps -eo pid,ppid,etime 2>/dev/null)" && [ -n "$_rpt_raw" ]; then
        printf '%s\n' "$_rpt_raw" | awk -v now="$_rpt_now" '$1+0==$1 && $2+0==$2 {
            start = "-"
            if ($3 ~ /^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+$/) {
                clock = $3; days = 0
                if (split(clock, d, "-") == 2) { days = d[1]; clock = d[2] }
                n = split(clock, t, ":"); secs = 0
                for (i = 1; i <= n; i++) secs = secs * 60 + t[i]
                start = now - (days * 86400 + secs)
            }
            print $1, $2, start
        }'
        return 0
    fi
    ps -eo pid,ppid 2>/dev/null | awk '$1+0==$1 && $2+0==$2 {print $1, $2, "-"}'
}

_reap_registry_scan() {
    if [ ! -d "$JOBS_DIR" ]; then
        echo "[reap-mcp-fleet] registry: 0 job(s) (no job registry dir: $JOBS_DIR)."
        return 0
    fi
    _rrs_node=""
    if command -v node >/dev/null 2>&1; then _rrs_node=node; fi
    if [ -z "$_rrs_node" ]; then
        echo "[reap-mcp-fleet] registry: cannot scan (node not found on PATH)." >&2
        return 0
    fi
    _rrs_table="$(_reap_ps_table)"
    _rrs_live=0
    _rrs_dead=0
    _rrs_fleet_total=0
    for _rrs_jf in "$JOBS_DIR"/*.json; do
        [ -f "$_rrs_jf" ] || continue
        _rrs_line="$("$_rrs_node" -e '
            const fs = require("fs");
            let o;
            try { o = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { process.exit(0); }
            if (!o.codex_pid) process.exit(0);
            process.stdout.write(String(o.codex_pid) + "\t" + String(o.started_at || ""));
        ' "$_rrs_jf" 2>/dev/null)"
        [ -n "$_rrs_line" ] || continue
        _rrs_pid="${_rrs_line%%$'\t'*}"
        _rrs_started="${_rrs_line#*$'\t'}"
        if printf '%s\n' "$_rrs_table" | awk -v p="$_rrs_pid" '$1==p{f=1} END{exit !f}'; then
            _rrs_live=$((_rrs_live + 1))
            continue
        fi
        _rrs_dead=$((_rrs_dead + 1))
        _rrs_desc="$(_reap_descendants "$_rrs_table" "$_rrs_pid" "$_rrs_started")"
        if [ -n "$_rrs_desc" ]; then
            _rrs_dcount=$(printf '%s\n' "$_rrs_desc" | grep -c .)
            _rrs_fleet_total=$((_rrs_fleet_total + _rrs_dcount))
            echo "[reap-mcp-fleet] registry job $(basename "$_rrs_jf") (codex pid $_rrs_pid, dead): $_rrs_dcount descendant fleet process(es)"
            if [ "$_kill" -eq 1 ]; then
                printf '%s\n' "$_rrs_desc" | while read -r _rrs_d; do
                    if [ -n "$_rrs_d" ]; then kill -9 "$_rrs_d" 2>/dev/null || true; fi
                done
            fi
        fi
        [ "$_kill" -eq 1 ] && rm -f "$_rrs_jf"
    done
    echo "[reap-mcp-fleet] registry: $_rrs_live job(s) live, $_rrs_dead job(s) dead ($_rrs_fleet_total descendant fleet proc(s))."
}

_reap_main() {
    _kill=0
    _root_pid=""
    _started_at=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --kill) _kill=1; shift ;;
            --root-pid) [ $# -ge 2 ] || { echo "reap-mcp-fleet: missing value for $1" >&2; return 1; }; _root_pid="$2"; shift 2 ;;
            --root-pid=*) _root_pid="${1#--root-pid=}"; shift ;;
            --started-at) [ $# -ge 2 ] || { echo "reap-mcp-fleet: missing value for $1" >&2; return 1; }; _started_at="$2"; shift 2 ;;
            --started-at=*) _started_at="${1#--started-at=}"; shift ;;
            -h|--help) sed -n '2,/^set /p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; return 0 ;;
            *) echo "ERR: unknown argument: $1" >&2; return 1 ;;
        esac
    done

    if [ -n "$_root_pid" ]; then
        _table="$(_reap_ps_table)"
        if printf '%s\n' "$_table" | awk -v p="$_root_pid" '$1==p{f=1} END{exit !f}'; then
            echo "[reap-mcp-fleet] pid $_root_pid is still alive - skipping descendant walk (only reap descendants of a dead root)."
            return 0
        fi
        _descendants="$(_reap_descendants "$_table" "$_root_pid" "$_started_at")"
        if [ -z "$_descendants" ]; then
            echo "[reap-mcp-fleet] no live descendants of pid $_root_pid."
            return 0
        fi
        _count="$(printf '%s\n' "$_descendants" | grep -c .)"
        echo "[reap-mcp-fleet] $_count descendant process(es) of pid $_root_pid:"
        printf '%s\n' "$_descendants" | while read -r _d; do
            [ -n "$_d" ] && echo "  pid $_d"
        done
        if [ "$_kill" -ne 1 ]; then
            echo "[reap-mcp-fleet] report-only (default). Re-run with --kill to terminate the above."
            return 0
        fi
        printf '%s\n' "$_descendants" | while read -r _d; do
            if [ -n "$_d" ]; then kill -9 "$_d" 2>/dev/null || true; fi
        done
        echo "[reap-mcp-fleet] terminated descendant(s) of pid $_root_pid."
        return 0
    fi

    echo "[reap-mcp-fleet] running the registry-driven job scan."
    _reap_registry_scan
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
    _reap_main "$@"
    exit $?
fi
