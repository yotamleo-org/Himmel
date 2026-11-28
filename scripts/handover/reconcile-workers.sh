#!/usr/bin/env bash
# reconcile-workers.sh -- reconcile offload-lane worker metadata after an
# unclean dispatcher/session exit.
#
# A worker wrapper normally moves meta.json from status=running to a terminal
# state. If the dispatching Claude session exits first, the wrapper and worker
# can die together, leaving a false running row and (in shared-branch mode) a
# stale writer lock. This helper marks only running rows whose recorded pid is
# confirmed dead and whose metadata is older than the terminal-write grace
# window as orphaned, preserving every other metadata field via an atomic JSON
# rewrite. An unprobeable or still-settling row stays running and keeps its lock.
# A shared lock is removed only when its own recorded holder pid is confirmed dead.
#
# Usage:
#   bash scripts/handover/reconcile-workers.sh
#   bash scripts/handover/reconcile-workers.sh --list-live
#   bash scripts/handover/reconcile-workers.sh --report
#
# --report reconciles exactly like the default mode and also
# prints one line per running seat to stdout, then a count summary:
#   SEAT <DIED|NEVER-STARTED|STILL-RUNNING> <lane>/<task> pid=<pid> detail=<why> meta=<path>
#   reconcile-report: died=<n> never-started=<n> still-running=<n>
# DIED is a confirmed-dead pid past the grace window (detail=confirmed-dead),
# or a started seat whose pid was never written, past the unprobeable ceiling
# (detail=unprobeable-ceiling); either way the row is orphaned. NEVER-STARTED
# is a row with no recorded pid AND no started_at. Everything else -- live,
# settling, unprobeable inside the ceiling -- is STILL-RUNNING, never reaped.
# The periodic runner is reconcile-cadence.sh.
#
# Env:
#   WORKER_BRIDGE_ROOT   Bridge root override (default: BRIDGE_ROOT, then
#                        ~/.claude/handover/bridge).
#   WORKER_PID_ALIVE_CMD Test seam: executable invoked as <cmd> <pid>; rc 0
#                        means live, rc 1 confirmed dead, every other rc
#                        unprobeable. Production probes with `kill -0`.
#   RECONCILE_GRACE_SECS Minimum meta.json age before a confirmed-dead worker
#                        may be orphaned (default: 120).
#   RECONCILE_UNPROBEABLE_CEILING_SECS Absolute backstop (default: 172800 =
#                        48h) for rows whose pid was never written (the
#                        writeLiveWorkerMeta fallback marker shape, HIMMEL-
#                        1511): once the session directory is older than
#                        this ceiling, the row is terminal-marked even
#                        though liveness stays unprobeable. Deliberately far
#                        larger than RECONCILE_GRACE_SECS -- a backstop, not
#                        a grace replacement.
#   RECONCILE_TEST_NOW_MS Test seam: epoch-ms override for "now" in the
#                        ceiling check, so an exact-boundary case can be
#                        tested without racing the wall clock (real elapsed
#                        time between an mtime write and the check always
#                        makes the observed age strictly greater than any
#                        nominal ceiling, which can never expose a `>` vs
#                        `>=` off-by-one). Unset in production.
#
# Exit: 0 success/nothing to do; 2 malformed metadata or reconciliation error.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE="${WORKER_BRIDGE_ROOT:-${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}}"
MODE="${1:-reconcile}"
RECONCILE_GRACE_SECS="${RECONCILE_GRACE_SECS:-120}"
RECONCILE_UNPROBEABLE_CEILING_SECS="${RECONCILE_UNPROBEABLE_CEILING_SECS:-172800}"

case "$MODE" in
    reconcile|--list-live|--report) : ;;
    -h|--help)
        echo "usage: reconcile-workers.sh [--list-live|--report]"
        exit 0
        ;;
    *)
        echo "ERR reconcile-workers: unknown arg: $MODE" >&2
        exit 2
        ;;
esac

case "$RECONCILE_GRACE_SECS" in
    ''|*[!0-9]*)
        echo "ERR reconcile-workers: RECONCILE_GRACE_SECS must be a non-negative integer" >&2
        exit 2
        ;;
esac

case "$RECONCILE_UNPROBEABLE_CEILING_SECS" in
    ''|*[!0-9]*)
        echo "ERR reconcile-workers: RECONCILE_UNPROBEABLE_CEILING_SECS must be a non-negative integer" >&2
        exit 2
        ;;
esac

worker_pid_alive() {
    local pid="$1" rc
    case "$pid" in
        ''|*[!0-9]*|0) return 2 ;;
    esac

    if [ -n "${WORKER_PID_ALIVE_CMD:-}" ]; then
        "$WORKER_PID_ALIVE_CMD" "$pid"
        rc=$?
        case "$rc" in
            0|1) return "$rc" ;;
            *)
                echo "WARN reconcile-workers: worker PID probe command failed for PID $pid (rc=$rc); liveness is unprobeable" >&2
                return 2
                ;;
        esac
    fi

    if kill -0 "$pid" 2>/dev/null; then
        return 0
    fi

    return 1
}

_worker_census() {
    # shellcheck disable=SC2016  # JavaScript template literals, not shell expansion.
    node -e '
const fs = require("fs");
const readline = require("readline");
let failed = false;
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
    if (line === "") return;
    const sep = line.indexOf("\x1f");
    const origPath = sep === -1 ? line : line.slice(0, sep);
    const openPath = sep === -1 ? line : line.slice(sep + 1);
    let o;
    try { o = JSON.parse(fs.readFileSync(openPath, "utf8")); }
    catch (e) {
        console.error(`ERR reconcile-workers: cannot parse ${origPath}: ${e.message}`);
        failed = true;
        return;
    }
    const vals = [o.status, o.pid, o.shared_branch, o.repo_dir, o.lane, o.task_name, o.started_at, o.pid_probe];
    process.stdout.write(origPath + "\x1f" + vals.map(v => v == null ? "" : String(v)).join("\x1f") + "\n");
});
rl.on("close", () => { process.exit(failed ? 2 : 0); });
'
}

_worker_meta_is_fresh() {
    # shellcheck disable=SC2016  # JavaScript template literal, not shell expansion.
    node -e '
const fs = require("fs");
const p = process.argv[1];
const graceMs = Number(process.argv[2]) * 1000;
try { process.exit(Date.now() - fs.statSync(p).mtimeMs < graceMs ? 0 : 1); }
catch (e) { console.error(`ERR reconcile-workers: cannot stat ${p}: ${e.message}`); process.exit(2); }
' "$1" "$RECONCILE_GRACE_SECS"
}

_worker_mark_orphaned() {
    # shellcheck disable=SC2016  # JavaScript template literals, not shell expansion.
    node -e '
const fs = require("fs");
const p = process.argv[1];
const expected = Number(process.argv[2]);
let o;
try { o = JSON.parse(fs.readFileSync(p, "utf8")); }
catch (e) { console.error(`ERR reconcile-workers: cannot re-read ${p}: ${e.message}`); process.exit(2); }
if (o.status !== "running" || Number(o.pid) !== expected) process.exit(3);
o.status = "orphaned";
const tmp = `${p}.tmp-reconcile-${process.pid}`;
fs.writeFileSync(tmp, JSON.stringify(o, null, 2) + "\n");
fs.renameSync(tmp, p);
' "$1" "$2"
}

_worker_unprobeable_ceiling_exceeded() {
    # shellcheck disable=SC2016  # JavaScript template literal, not shell expansion.
    node -e '
const fs = require("fs");
const path = require("path");
const p = process.argv[1];
const ceilingMs = Number(process.argv[2]) * 1000;
const now = process.argv[3] ? Number(process.argv[3]) : Date.now();
try { process.exit(now - fs.statSync(path.dirname(p)).mtimeMs >= ceilingMs ? 0 : 1); }
catch (e) { console.error(`ERR reconcile-workers: cannot stat ${path.dirname(p)}: ${e.message}`); process.exit(2); }
' "$1" "$RECONCILE_UNPROBEABLE_CEILING_SECS" "${RECONCILE_TEST_NOW_MS:-}"
}

_worker_mark_orphaned_unprobeable() {
    # shellcheck disable=SC2016  # JavaScript template literals, not shell expansion.
    node -e '
const fs = require("fs");
const p = process.argv[1];
let o;
try { o = JSON.parse(fs.readFileSync(p, "utf8")); }
catch (e) { console.error(`ERR reconcile-workers: cannot re-read ${p}: ${e.message}`); process.exit(2); }
const pid = o.pid == null ? "" : String(o.pid);
if (o.status !== "running" || /^[1-9][0-9]*$/.test(pid)) process.exit(3);
o.status = "orphaned";
const tmp = `${p}.tmp-reconcile-${process.pid}`;
fs.writeFileSync(tmp, JSON.stringify(o, null, 2) + "\n");
fs.renameSync(tmp, p);
' "$1"
}

_worker_common_dir() {
    local repo="$1" out
    out=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || out=""
    if [ -n "$out" ]; then
        printf '%s\n' "$out"
        return 0
    fi
    out=$(git -C "$repo" rev-parse --git-common-dir 2>/dev/null) || out=""
    [ -n "$out" ] || return 1
    case "$out" in
        /*|[A-Za-z]:/*|[A-Za-z]:\\*) printf '%s\n' "$out" ;;
        *) (cd "$repo" 2>/dev/null && cd "$out" 2>/dev/null && pwd -P) ;;
    esac
}

_worker_lockdir() {
    local repo="$1" branch="$2" common slug
    common=$(_worker_common_dir "$repo") || return 1
    slug=$(printf '%s' "$branch" | tr -c 'a-zA-Z0-9-' '-')
    printf '%s/himmel-shared-branch/%s.lock\n' "$common" "$slug"
}

_worker_lock_owner_pid() {
    node -e '
const fs = require("fs");
try {
  const o = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  if (Number.isInteger(o.pid) && o.pid > 0) process.stdout.write(String(o.pid));
} catch (_) {}
' "$1"
}

_worker_release_dead_lock() {
    local repo="$1" branch="$2" lockdir owner owner_now claimed rc
    lockdir=$(_worker_lockdir "$repo" "$branch") || return 1
    [ -d "$lockdir" ] || return 1
    [ -f "$lockdir/owner.json" ] || return 1
    owner=$(_worker_lock_owner_pid "$lockdir/owner.json")
    [ -n "$owner" ] || return 1
    worker_pid_alive "$owner"
    rc=$?
    [ "$rc" -eq 1 ] || return 1

    owner_now=$(_worker_lock_owner_pid "$lockdir/owner.json")
    [ "$owner_now" = "$owner" ] || return 1
    claimed="${lockdir}.reconcile.$$"
    if [ -e "$claimed" ]; then
        echo "WARN reconcile-workers: stale-lock claim path already exists '$claimed'; left the lock in place" >&2
        return 1
    fi
    if ! mv "$lockdir" "$claimed" 2>/dev/null; then
        echo "WARN reconcile-workers: could not claim stale lock '$lockdir'; left it in place" >&2
        return 1
    fi
    rm -rf "$claimed"
    if [ -d "$claimed" ]; then
        echo "WARN reconcile-workers: claimed stale lock '$claimed' could not be removed" >&2
        return 1
    fi
    return 0
}

FAILED=0

MUTATE=0
case "$MODE" in reconcile|--report) MUTATE=1 ;; esac

N_DIED=0
N_NEVER=0
N_RUNNING=0
_report_seat() {
    [ "$MODE" = "--report" ] || return 0
    case "$1" in
        DIED) N_DIED=$((N_DIED + 1)) ;;
        NEVER-STARTED) N_NEVER=$((N_NEVER + 1)) ;;
        *) N_RUNNING=$((N_RUNNING + 1)) ;;
    esac
    printf 'SEAT %s %s/%s pid=%s detail=%s meta=%s\n' "$1" "${lane:-unknown}" "${task_name:-unknown}" "${pid:-absent}" "$2" "$meta"
}

census_paths=""
claudex_roots=$(node "$SCRIPT_DIR/../lanes/claudex-session-root.mjs" all ${WORKER_BRIDGE_ROOT:+--bridge-root "$WORKER_BRIDGE_ROOT"}) || claudex_roots="$BRIDGE/claudex-sessions"
claudex_dirs=()
while read -r d; do [ -n "$d" ] && claudex_dirs+=("$d"); done <<< "$claudex_roots"
for lane_dir in "${claudex_dirs[@]}"; do
    for meta in "$lane_dir"/*/meta.json; do
        [ -f "$meta" ] || continue
        census_paths="$census_paths$meta"$'\n'
    done
done

if [ -n "$census_paths" ]; then
    census_orig_file=$(mktemp 2>/dev/null) && census_open_file=$(mktemp 2>/dev/null)
    if [ -z "${census_orig_file:-}" ] || [ -z "${census_open_file:-}" ]; then
        echo "ERR reconcile-workers: mktemp failed for worker census batch" >&2
        rm -f "${census_orig_file:-}"
        FAILED=1
        census_rows=""
    else
        printf '%s' "$census_paths" > "$census_orig_file"
        cp "$census_orig_file" "$census_open_file"
        census_rows=$(paste -d $'\x1f' "$census_orig_file" "$census_open_file" | _worker_census)
        rc=$?
        [ "$rc" -eq 0 ] || FAILED=1
        rm -f "$census_orig_file" "$census_open_file"
    fi

    while IFS=$'\x1f' read -r meta status pid branch repo_dir lane task_name started_at pid_probe <&3; do
        [ -n "$meta" ] || continue
        [ "$status" = "running" ] || continue

        if worker_pid_alive "$pid"; then
            if [ "$MODE" = "--list-live" ]; then
                printf '%s task=%s pid=%s meta=%s\n' "${lane:-unknown}" "${task_name:-unknown}" "$pid" "$meta"
            fi
            _report_seat STILL-RUNNING alive
            continue
        else
            probe_rc=$?
        fi
        if [ "$probe_rc" -ne 1 ]; then
            never_started=0
            case "$pid" in
                ''|*[!0-9]*|0)
                    [ -z "$started_at" ] && [ -z "$pid_probe" ] && never_started=1
                    if [ "$MUTATE" -eq 1 ] && _worker_unprobeable_ceiling_exceeded "$meta"; then
                        _worker_mark_orphaned_unprobeable "$meta"
                        rc=$?
                        if [ "$rc" -eq 0 ]; then
                            summary="reconcile-workers: orphaned ${lane:-unknown}/${task_name:-unknown} pid=never-written (unprobeable past ${RECONCILE_UNPROBEABLE_CEILING_SECS}s ceiling)"
                            if [ -n "$branch" ]; then
                                [ -n "$repo_dir" ] || repo_dir="$SCRIPT_DIR/../.."
                                if _worker_release_dead_lock "$repo_dir" "$branch"; then
                                    summary="$summary; released shared lock $branch"
                                fi
                            fi
                            echo "$summary"
                            if [ "$never_started" -eq 1 ]; then
                                _report_seat NEVER-STARTED unprobeable-ceiling
                            else
                                _report_seat DIED unprobeable-ceiling
                            fi
                            continue
                        fi
                        if [ "$rc" -ne 3 ]; then
                            FAILED=1
                            _report_seat STILL-RUNNING error
                            continue
                        fi
                    fi
                    ;;
            esac
            echo "WARN reconcile-workers: unprobeable ${lane:-unknown}/${task_name:-unknown} pid=${pid:-absent}; treating as possibly alive, leaving metadata and any shared lock untouched" >&2
            if [ "$MODE" = "--list-live" ]; then
                printf '%s task=%s pid=%s state=unprobeable meta=%s\n' "${lane:-unknown}" "${task_name:-unknown}" "${pid:-absent}" "$meta"
            fi
            if [ "$never_started" -eq 1 ]; then
                _report_seat NEVER-STARTED no-pid-no-start
            else
                _report_seat STILL-RUNNING unprobeable
            fi
            continue
        fi

        if _worker_meta_is_fresh "$meta"; then
            echo "WARN reconcile-workers: settling ${lane:-unknown}/${task_name:-unknown} pid=${pid:-absent}; meta.json is newer than the ${RECONCILE_GRACE_SECS}s grace, leaving metadata and any shared lock untouched" >&2
            if [ "$MODE" = "--list-live" ]; then
                printf '%s task=%s pid=%s state=settling meta=%s\n' "${lane:-unknown}" "${task_name:-unknown}" "${pid:-absent}" "$meta"
            fi
            _report_seat STILL-RUNNING settling
            continue
        else
            freshness_rc=$?
        fi
        if [ "$freshness_rc" -ne 1 ]; then
            FAILED=1
            _report_seat STILL-RUNNING error
            continue
        fi
        [ "$MUTATE" -eq 1 ] || continue

        _worker_mark_orphaned "$meta" "$pid"
        rc=$?
        if [ "$rc" -eq 3 ]; then
            continue
        fi
        if [ "$rc" -ne 0 ]; then
            FAILED=1
            _report_seat STILL-RUNNING error
            continue
        fi

        summary="reconcile-workers: orphaned ${lane:-unknown}/${task_name:-unknown} pid=${pid:-0}"
        if [ -n "$branch" ]; then
            [ -n "$repo_dir" ] || repo_dir="$SCRIPT_DIR/../.."
            if _worker_release_dead_lock "$repo_dir" "$branch"; then
                summary="$summary; released shared lock $branch"
            fi
        fi
        echo "$summary"
        _report_seat DIED confirmed-dead
    done 3<<< "$census_rows"
fi

if [ "$MODE" = "--report" ]; then
    echo "reconcile-report: died=$N_DIED never-started=$N_NEVER still-running=$N_RUNNING"
fi

[ "$FAILED" -eq 0 ] || exit 2
exit 0
