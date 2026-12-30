#!/usr/bin/env bash
# orphan-loops.sh — read-only inventory of long-lived shell-tool wrappers
# joined to the owning claude session.
#
# Claude Code runs every Bash-tool call as `<shell> -c source
# ~/.claude/shell-snapshots/snapshot-<shell>-….sh … && eval '<command>'`.
# TaskStop on an agent does NOT reap the background shell that agent spawned
# (fleet halt 2026-09-07: a poll loop outlived its wrapped worker by 2h10m), and a
# chief cannot kill it, so the only defence is to SEE it at the next tick
# instead of at reboot time. Default output is one line, `orphans=<summary>`:
#   orphans=none                         no wrapper older than the floor
#   orphans=<owner>:<count>/<oldest>m,…  wrappers per owning session name
#   orphans=?                            the process table could not be read
# <owner> is the live claude session up the wrapper's ppid chain: its -n name,
# else its session record's `.name` (a T3 thread's title), else `pid<N>`. It is
# `orphan` only when the chain never reaches a live claude session (reparented to
# init/systemd). The age floor is 30 minutes: a live tool call is normal, so
# only a wrapper older than TICK_ORPHAN_MIN (or --min) counts.
#
# --list prints one `pid=<pid> owner=<name> age=<n>m[ session=<pid>]` row per wrapper
# instead of the summary, so the chief has a pid to hand to the worker.
#
# READ-ONLY: this script never signals a process. Bash 3.2-compatible.
# PLATFORM GUARD: Linux-only (procps ps, /proc), like
# the rest of the chief kit.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="${REPO:-$(cd "$HERE/../../.." && pwd)}"

usage() {
    cat <<'USAGE'
usage: orphan-loops.sh [--list] [--min MINUTES]

env: TICK_ORPHAN_MIN (default 30), REPO, CLAUDE_SESSIONS_PROC
USAGE
}

min="${TICK_ORPHAN_MIN:-30}"
list=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --list) list=1; shift ;;
        --min)
            [ "$#" -ge 2 ] || { usage >&2; exit 2; }
            min="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
case "$min" in ''|*[!0-9]*) min=30 ;; esac

# shellcheck source=../../lanes/lib/claude-sessions.sh
. "$REPO/scripts/lanes/lib/claude-sessions.sh"

known=1
census="$(claude_sessions 2>/dev/null)" || known=0
[ -n "$census" ] || known=0
reg_dir="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/sessions"
records=()
for pid in $(printf '%s\n' "$census" | awk -F'\t' '$1 ~ /^[0-9]+$/ && $2 == "" { print $1 }'); do
    [ -r "$reg_dir/$pid.json" ] && records+=("$reg_dir/$pid.json")
done
recorded=""
if [ "${#records[@]}" -gt 0 ] && command -v jq >/dev/null 2>&1; then
    recorded="$(for rec in "${records[@]}"; do jq -r 'select((.name | type) == "string" and .name != "")
        | "@\t\(.pid)\t\(.name | gsub("[\t\n]"; " "))"' "$rec" 2>/dev/null; done)"
fi

sessmap="$(printf '%s\n%s\n' "$recorded" "$census" | awk -F'\t' '
$1 == "@" { record[$2] = $3; next }
$1 ~ /^#/ || $1 == "" { next }
{
    name = $2
    if (name == "") name = record[$1]
    if (name == "" || name == "orphan") name = "pid" $1
    gsub(/[^A-Za-z0-9_.-]/, "_", name)
    printf "%s%s=%s", (n++ ? "," : ""), $1, substr(name, 1, 160)
}')"

ps_out="$(ps -ww -eo pid=,ppid=,etime=,args= 2>/dev/null)" || ps_out="$(ps -eo pid=,ppid=,etime=,args= 2>/dev/null)" || ps_out=""
if [ -z "$ps_out" ]; then
    [ "$list" -eq 1 ] || printf 'orphans=?\n'
    exit 0
fi

printf '%s\n' "$ps_out" | awk -v sessmap="$sessmap" -v min="$min" -v list="$list" -v known="$known" '
function mins(e,   d, t, n, x) {
    d = 0
    if (index(e, "-")) { split(e, x, "-"); d = x[1]; e = x[2] }
    n = split(e, t, ":")
    if (n == 3) return d * 1440 + t[1] * 60 + t[2]
    return d * 1440 + t[1]
}
BEGIN {
    n = split(sessmap, pairs, ",")
    for (i = 1; i <= n; i++) {
        eq = index(pairs[i], "=")
        if (eq > 0) sess[substr(pairs[i], 1, eq - 1)] = substr(pairs[i], eq + 1)
    }
}
{
    pid = $1; ppid[pid] = $2; age[pid] = mins($3)
    a = $0
    for (i = 0; i < 3; i++) sub(/^[ \t]*[^ \t]+[ \t]+/, "", a)
    if (a ~ /^[^ ]*(bash|zsh|sh) -c (source|\.) [^ ]*shell-snapshots\/snapshot-(bash|zsh)-/ && a !~ /&& eval [\047"]bash [\047"]?([^ ]*\/)?chief-wait\.sh[\047"]?( [A-Za-z0-9_.\/=:" +-]*)?[\047"]?( < \/dev\/null)?( && pwd -P >[|] \/tmp\/claude-[A-Za-z0-9]+-cwd)?$/) wrap[++nw] = pid
}
END {
    for (i = 1; i <= nw; i++) {
        pid = wrap[i]
        if (age[pid] < min) continue
        owner = (known ? "orphan" : "?"); p = pid; at = ""
        for (hops = 0; hops < 64; hops++) {
            p = ppid[p]
            if (p == "" || p == 0) break
            if (p in sess) { owner = sess[p]; at = " session=" p; break }
        }
        if (list) { printf "pid=%s owner=%s age=%dm%s\n", pid, owner, age[pid], at; continue }
        if (!(owner in cnt)) order[++no] = owner
        cnt[owner]++
        if (age[pid] > oldest[owner]) oldest[owner] = age[pid]
    }
    if (list) exit
    if ("?" in cnt) { print "orphans=?"; exit }
    out = ""
    for (i = 1; i <= no; i++) out = out (i > 1 ? "," : "") order[i] ":" cnt[order[i]] "/" oldest[order[i]] "m"
    print "orphans=" (out == "" ? "none" : out)
}'
