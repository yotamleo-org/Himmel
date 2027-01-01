#!/usr/bin/env bash
# Run any noisy command, suppress output, print one OK/ERR line + log path.
set -euo pipefail
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/lib/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "quiet-run.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/quiet-run.sh || exit 96

usage() {
    if [ -n "${2:-}" ]; then
        printf '%s\n' "ERR quiet-run-usage: $1; run: $2" >&2
    else
        echo "ERR quiet-run-usage: $1" >&2
        echo "Usage: $0 [--max-bytes N] [--uncut] <label> -- <command...>" >&2
        echo "  A failure prints failure lines and a head/tail excerpt within N bytes (default 16384, QUIET_RUN_MAX_BYTES); --uncut prints the whole log." >&2
    fi
    exit 2
}

untracked_suite_in_worktree() {
    local path="$1" top="$2" dir real_top real_dir CDPATH=''
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
    case "$path" in */*) dir="${path%/*}"; [ -n "$dir" ] || dir=/ ;; *) dir=. ;; esac
    case "$dir" in /*) ;; *) dir="./$dir" ;; esac
    real_dir=$(cd -- "$dir" >/dev/null 2>&1 && pwd -P) || return 1
    real_top=$(cd "$top" 2>/dev/null && pwd -P) || return 1
    case "$real_dir/" in "$real_top"/*) return 0 ;; esac
    return 1
}

suite_run_hint() {
    local path="$1" top dir rel CDPATH=''
    case "$path" in ..|../*|*/..|*/../*) return 1 ;; esac
    case "${path##*/}" in test-*.sh) : ;; *) return 1 ;; esac
    top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
    untracked_suite_in_worktree "$path" "$top" || return 1
    case "$path" in */*) dir="${path%/*}"; [ -n "$dir" ] || dir=/ ;; *) dir=. ;; esac
    case "$dir" in /*) ;; *) dir="./$dir" ;; esac
    dir=$(cd -- "$dir" >/dev/null && pwd -P) || return 1
    top=$(cd "$top" && pwd -P) || return 1
    rel="${dir#"$top"}/${path##*/}"
    rel="${rel#/}"
    case "$rel" in -*) rel="./$rel" ;; esac
    case "${rel%/*}" in
        scripts|scripts/handover|scripts/handover/chief-kit|scripts/cr|scripts/git|scripts/hooks|scripts/guardrails|scripts/lib|scripts/luna|scripts/ci|templates/luna-second-brain/scripts)
            printf 'bash scripts/quiet-run.sh suite -- bash %q' "$rel" ;;
        *)
            printf 'bash scripts/cr/impacted-suites.sh --run %q' "$rel" ;;
    esac
}

run_one_hint() {
    local path="${1#./}" top
    if top=$(git rev-parse --show-toplevel 2>/dev/null); then
        case "$path" in
            "$top"/*) path="${path#"$top"/}" ;;
            /*) : ;;
            *) if [ -f "$path" ]; then path="$(git rev-parse --show-prefix)$path"; fi ;;
        esac
    fi
    case "$path" in -*) path="./$path" ;; esac
    printf 'bash scripts/cr/impacted-suites.sh --run %q' "$path"
}

QR_MAX_BYTES=16384
[ -z "${QUIET_RUN_MAX_BYTES+set}" ] || QR_MAX_BYTES="$QUIET_RUN_MAX_BYTES"
QR_UNCUT=0
[ "${QUIET_RUN_UNCUT:-}" != 1 ] || QR_UNCUT=1
while [ $# -gt 0 ]; do
    case "$1" in
        --max-bytes)
            [ $# -ge 2 ] || usage "--max-bytes needs a value"
            QR_MAX_BYTES="$2"; shift 2 ;;
        --max-bytes=*) QR_MAX_BYTES="${1#--max-bytes=}"; shift ;;
        --uncut) QR_UNCUT=1; shift ;;
        -h|--help)
            [ $# -eq 1 ] || break
            cat <<'USAGE'
quiet-run.sh - run a noisy command, keep its output in a log and print one OK or ERR line.

Usage: quiet-run.sh [--max-bytes N] [--uncut] <label> -- <command...>
  --max-bytes N  size of the excerpt printed on a failure (default 16384)
  --uncut        print the whole log
Label `suite` is for test suites: it takes the station's suite lock and accepts only
suites of this worktree, so run a tool on another checkout directly.

Environment: QUIET_RUN_MAX_BYTES, QUIET_RUN_UNCUT=1, SUITE_LOCK_WAIT (seconds to wait for the lock),
HIMMEL_TMP_ROOT (where logs and temporary files go, default ~/himmel_tmp; TMPDIR holds the log when it lies inside).
Exit codes: the command's own, 2 usage or refusal, 96 seam guard refusal, 129, 130 or 143 on a signal;
label suite also exits with the suite lock's code when the lock is not free.
USAGE
            exit 0 ;;
        *) break ;;
    esac
done
case "$QR_MAX_BYTES" in
    [1-9]|[1-9][0-9]*) [ "${#QR_MAX_BYTES}" -le 9 ] || usage "byte cap too large: $QR_MAX_BYTES" ;;
    *) usage "byte cap must be a positive integer, got '$QR_MAX_BYTES'" ;;
esac
case "$QR_MAX_BYTES" in *[!0-9]*) usage "byte cap must be a positive integer, got '$QR_MAX_BYTES'" ;; esac

[ $# -ge 1 ] || usage "missing <label> -- <command...>"

LABEL="$1"; shift
if [ "${1:-}" != "--" ]; then
    if [ "$LABEL" = "suite" ] && [ $# -gt 0 ]; then
        QR_DROPPABLE=1
        for arg in "${@:1:$#-1}"; do
            case "$arg" in bash|-|--|---) ;; *) QR_DROPPABLE=0 ;; esac
        done
        if [ "$QR_DROPPABLE" -eq 1 ] && QR_HINT=$(suite_run_hint "${!#}"); then
            usage "missing or misplaced '--' after the label" "$QR_HINT"
        fi
    fi
    usage "expected '--' between the label and the command"
fi
shift
[ $# -ge 1 ] || usage "no command after '--'"

for arg in "$@"; do
    case "$arg" in
        ..|../*|*/..|*/../*)
            printf '%s\n' "ERR quiet-run: refusing '..' path component in argv: $(printf '%q' "$arg")" >&2
            exit 2
            ;;
    esac
done

if [ "$LABEL" = "suite" ] && [ "${1:-}" = "bash" ]; then
    SUITE_PATH="${2:-}"
    EXEC_PATH="$SUITE_PATH"
    BASENAME="${SUITE_PATH##*/}"
    case "$BASENAME" in
        test-*.sh) : ;;
        *.test.ts|*.test.tsx|*.test.mts|*.test.js|*.test.mjs|*.test.cjs)
            usage "label 'suite' runs shell suites, not a JS/TS test file" "$(run_one_hint "$SUITE_PATH")"
            ;;
        impacted-suites.sh)
            if [ "${3:-}" = "--run" ] && [ -n "${4:-}" ]; then
                usage "impacted-suites.sh is not a suite" "$(run_one_hint "$4")"
            fi
            usage "suite discovery is not a suite" "bash scripts/cr/impacted-suites.sh"
            ;;
        *)
            if [ "$BASENAME" = "run-shell-tests.sh" ]; then
                for arg in "$@"; do
                    if [ "$arg" = "--impacted" ]; then
                        usage "suite discovery is not a suite" "bash scripts/cr/impacted-suites.sh"
                    fi
                done
            fi
            usage "label 'suite' requires a tracked test-*.sh"
            ;;
    esac
    if TOPLEVEL_ERR=$(env LC_ALL=C git rev-parse --show-toplevel 2>&1 1>/dev/null); then
        REPO_TOPLEVEL=$(env LC_ALL=C git rev-parse --show-toplevel)
        while [ "${SUITE_PATH#./}" != "$SUITE_PATH" ]; do
            SUITE_PATH="${SUITE_PATH#./}"
        done
        REPO_TOPLEVEL_POSIX="$REPO_TOPLEVEL"
        if command -v cygpath >/dev/null 2>&1; then
            REPO_TOPLEVEL_POSIX=$(cygpath -u "$REPO_TOPLEVEL" 2>/dev/null) || REPO_TOPLEVEL_POSIX="$REPO_TOPLEVEL"
            [ -n "$REPO_TOPLEVEL_POSIX" ] || REPO_TOPLEVEL_POSIX="$REPO_TOPLEVEL"
        fi
        case "$SUITE_PATH" in
            "$REPO_TOPLEVEL"/*|"$REPO_TOPLEVEL_POSIX"/*)
                case "$SUITE_PATH" in
                    "$REPO_TOPLEVEL"/*) SUITE_PATH="${SUITE_PATH#"$REPO_TOPLEVEL"/}" ;;
                    *) SUITE_PATH="${SUITE_PATH#"$REPO_TOPLEVEL_POSIX"/}" ;;
                esac
                TRACKED_MATCH=$(git -C "$REPO_TOPLEVEL" --literal-pathspecs ls-files -- "$SUITE_PATH" 2>/dev/null) || TRACKED_MATCH=""
                ;;
            *)
                TRACKED_MATCH=$(git --literal-pathspecs ls-files -- "$SUITE_PATH" 2>/dev/null) || TRACKED_MATCH=""
                ;;
        esac
        if [ "$TRACKED_MATCH" != "$SUITE_PATH" ] \
            && ! untracked_suite_in_worktree "$EXEC_PATH" "$REPO_TOPLEVEL_POSIX"; then
            usage "label 'suite' requires a tracked test-*.sh (or an untracked regular one inside the worktree)"
        fi
    else
        case "$TOPLEVEL_ERR" in
            *"not a git repository (or any"*)
                echo "quiet-run: not a git repo — skipping tracked-file check for label 'suite'" >&2
                ;;
            *)
                echo "ERR quiet-run: label 'suite' tracked-file check failed unexpectedly: $TOPLEVEL_ERR" >&2
                exit 2
                ;;
        esac
    fi
fi

if [ "$LABEL" = "suite" ] && [ "${1:-}" != "bash" ] && QR_TOP=$(git rev-parse --show-toplevel 2>/dev/null); then
    QR_REAL_TOP=$(cd "$QR_TOP" 2>/dev/null && pwd -P) || QR_REAL_TOP="$QR_TOP"
    qr_prev=""
    for arg in "$@"; do
        qr_path=""
        case "$arg" in
            --directory=/*|--cwd=/*|--dir=/*|--project=/*|--prefix=/*|--work-tree=/*) qr_path="${arg#*=}" ;;
            --directory=..*|--cwd=..*|--dir=..*|--project=..*|--prefix=..*|--work-tree=..*) qr_path=.. ;;
            /*) case "$qr_prev" in --directory|--cwd|--dir|--project|--prefix|--work-tree|-C) qr_path="$arg" ;; esac ;;
        esac
        qr_prev="$arg"
        [ -n "$qr_path" ] || continue
        case "$qr_path/" in "$QR_TOP"/*|"$QR_REAL_TOP"/*) continue ;; esac
        printf '%s\n' "ERR quiet-run: label 'suite' runs this worktree's test suites only and $(printf '%q' "$arg") is outside it (redirect to a scratch file if the output is noisy); run it directly:$(printf ' %q' "$@")" >&2
        exit 2
    done
fi

QR_RUN_TMP=""
qr_end=0
# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
if ! { [ -r "$_csg_dir/lib/himmel-tmp.sh" ] && . "$_csg_dir/lib/himmel-tmp.sh" \
    && QR_ROOT="$(himmel_tmp_root)" && QR_RUN_TMP="$(himmel_tmp_mkdir run tree)"; }; then
    echo "ERR quiet-run: no usable disk temp root (HIMMEL_TMP_ROOT, default \$HOME/himmel_tmp); refusing rather than using /tmp" >&2
    exit 2
fi
case "${TMPDIR:-}" in
    "$QR_ROOT"/?*) QR_LOG_DIR="$TMPDIR" ;;
    *) QR_LOG_DIR="$QR_ROOT" ;;
esac
export TMPDIR="$QR_RUN_TMP" HIMMEL_TMP_ROOT="$QR_RUN_TMP"
trap 'own_tree_done "$QR_RUN_TMP" $? "$QR_ROOT"' EXIT

if [ "$LABEL" = "suite" ]; then
    SEM_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/suite-semaphore.sh"
    # shellcheck source=lib/suite-semaphore.sh
    if ! { [ -r "$SEM_LIB" ] && . "$SEM_LIB"; } 2>/dev/null; then
        echo "ERR quiet-run: label 'suite' needs $SEM_LIB" >&2
        exit 2
    fi
    SEM_RC=0
    SEM_HINT="bash scripts/quiet-run.sh suite --$(printf ' %q' "$@")"
    case "${SUITE_LOCK_WAIT:-}" in
        ''|*[!0-9]*) SEM_WAIT=0 ;;
        *) SEM_WAIT=$((10#$SUITE_LOCK_WAIT)) ;;
    esac
    if [ "$SEM_WAIT" -gt 0 ]; then
        suite_sem_acquire_ranked suite "$SEM_HINT" 5 || SEM_RC=$?
    else
        suite_sem_acquire suite "$SEM_HINT" || SEM_RC=$?
    fi
    [ "$SEM_RC" -eq 0 ] || exit "$SEM_RC"
    trap 'qr_end=$?; suite_sem_release; own_tree_done "$QR_RUN_TMP" "$qr_end" "$QR_ROOT"' EXIT
    export HIMMEL_SECRETS_KEYRING=off
    export HEADED_ARM_CPUSLICE=off
    if [ -z "${HIMMEL_QUOTA_DIR:-}" ]; then
        QR_QUOTA_DIR=$(mktemp -d "${TMPDIR:-/tmp}/quiet-run-quota.XXXXXX") || { # prim-ok: named for its owner so a leftover dir is traceable; removed by the EXIT trap below
            echo "ERR quiet-run: cannot make a scratch HIMMEL_QUOTA_DIR" >&2
            exit 2
        }
        export HIMMEL_QUOTA_DIR="$QR_QUOTA_DIR"
        trap 'qr_end=$?; suite_sem_release; rm -rf "$QR_QUOTA_DIR"; own_tree_done "$QR_RUN_TMP" "$qr_end" "$QR_ROOT"' EXIT
    fi
fi

LOG="$QR_LOG_DIR/quiet-run-${LABEL}-$(date +%Y%m%d-%H%M%S)-$$.log"

{
    echo "=== quiet-run $LABEL @ $(date -Iseconds) ==="
    echo "cmd=$*"
    echo ""
} >>"$LOG"

# shellcheck disable=SC2329,SC2317  # invoked only through the traps below
reap() {
    local sig="$1" code="$2" i=0
    trap '' TERM INT HUP
    CHILD="${CHILD:-${!:-}}"
    if [ -z "$CHILD" ]; then
        echo "ERR quiet-run $LABEL killed by $sig before the command started (log: $LOG)" >&2
        exit "$code"
    fi
    kill -TERM -- "-$CHILD" 2>/dev/null || true
    while kill -0 -- "-$CHILD" 2>/dev/null && [ "$i" -lt 20 ]; do
        sleep 0.25
        i=$((i + 1))
    done
    kill -KILL -- "-$CHILD" 2>/dev/null || true
    wait "$CHILD" 2>/dev/null || true
    echo "ERR quiet-run $LABEL killed by $sig (log: $LOG)" >&2
    exit "$code"
}

QR_WRAP=()
if [ "$LABEL" = "suite" ] && [ -z "${HIMMEL_BATCH_SCOPE:-}" ] \
    && bash "$_csg_dir/lib/cgroup-run.sh" --armed 2>/dev/null; then
    QR_WRAP=(bash "$_csg_dir/lib/cgroup-run.sh" --kind suite --)
fi

START=$(date +%s)
RC=0
if [ -t 0 ]; then
    ${QR_WRAP[@]+"${QR_WRAP[@]}"} "$@" >>"$LOG" 2>&1 || RC=$?
else
    CHILD=""
    trap 'reap TERM 143' TERM
    trap 'reap INT 130' INT
    trap 'reap HUP 129' HUP
    set -m
    ${QR_WRAP[@]+"${QR_WRAP[@]}"} "$@" >>"$LOG" 2>&1 &
    CHILD=$!
    wait "$CHILD" || RC=$?
fi
if [ "$LABEL" = "suite" ]; then
    LEDGER_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci/suite-ledger.sh"
    # shellcheck source=ci/suite-ledger.sh
    # shellcheck disable=SC1091
    if [ -r "$LEDGER_LIB" ] && . "$LEDGER_LIB" 2>/dev/null; then
        suite_ledger_append "${SUITE_PATH:-$*}" "$RC" "$(( $(date +%s) - START ))" || true
    fi
fi
DUR=$(( $(date +%s) - START ))
if [ "$RC" -eq 0 ]; then
    echo "OK quiet-run $LABEL (${DUR}s, log: $LOG)"
    [ "$QR_UNCUT" -eq 0 ] || cat "$LOG"
    exit 0
fi
QR_ERR_LINE="ERR quiet-run $LABEL exit=$RC (${DUR}s, log: $LOG)"
if [ "$QR_UNCUT" -eq 1 ]; then
    cat "$LOG" >&2
    echo "$QR_ERR_LINE" >&2
    exit "$RC"
fi
QR_BUDGET=$(( QR_MAX_BYTES - $(printf %s "$QR_ERR_LINE" | LC_ALL=C wc -c) - 2 ))
if command -v own_tree_is >/dev/null 2>&1 && own_tree_is "$QR_RUN_TMP"; then
    QR_BUDGET=$(( QR_BUDGET - $(printf 'own-tree: %s stays: the run was red\n' "$QR_RUN_TMP" | LC_ALL=C wc -c) ))
fi
if [ "$QR_BUDGET" -gt 0 ]; then
    QR_EXCERPT="$QR_RUN_TMP/excerpt"
    {
        echo "--- failure lines ---"
        tail -n +4 "$LOG" | LC_ALL=C grep -aE 'FAIL|ERROR|Error:|AssertionError|✖|not ok|fatal:' | LC_ALL=C cut -b1-300 | head -n 40 || true
        echo "--- tail ---"
        tail -n 15 "$LOG" | LC_ALL=C cut -b1-300 || true
        echo "--- head ---"
        tail -n +4 "$LOG" | head -n 5 | LC_ALL=C cut -b1-300 || true
    } >"$QR_EXCERPT" 2>/dev/null || true
    head -c "$QR_BUDGET" "$QR_EXCERPT" >&2
    echo >&2
fi
echo "$QR_ERR_LINE" >&2
exit "$RC"
