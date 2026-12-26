#!/usr/bin/env bash
# Flow-run ledger append helpers. Bash twin of
# scripts/telegram/flow-run-ledger.ts. Emits byte-identical canonical JSONL
# lifecycle rows and appends them to ~/.himmel/flow-runs.jsonl by default.
# bash 3.2-safe (no associative arrays, no mapfile).
#
# Suite quarantine net: while a shell suite is
# running (HIMMEL_SUITE_LOCK_HELD set, or a test-*.sh script among this
# process's ancestors) a row may only land under a suite temp root (see
# _fr_under_tmp_root). A ledger outside them (a set override or the HOME default)
# is quarantined in ${TMPDIR:-/tmp}/flow-runs-unredirected.jsonl with a WARN.

_fr_src="${BASH_SOURCE[0]:-$0}"
_fr_self_dir=$(cd "$(dirname "$_fr_src")" 2>/dev/null && pwd) || _fr_self_dir="$(dirname "$_fr_src")"
# shellcheck source=flow-run-ledger-path.sh
# shellcheck disable=SC1091
. "$_fr_self_dir/flow-run-ledger-path.sh"

FLOW_RUN_ROTATE_BYTES=10485760

FLOW_RUN_TRUNCATION_SIGNATURE_RE='Background tasks still running.*terminating'

FLOW_RUN_TRANSIENT_SIGNATURE_RE='API Error:.*([Ss]erver error|[Oo]verloaded|mid-response|5[0-9][0-9])|Can'\''t read the current directory \(EINTR\)'

FLOW_RUN_ATTEMPT_MARKER='cadence-attempt'

_fr_now_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

_fr_json_str() {
    local s="$1"
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    s=${s//$'\t'/\\t}
    printf '"%s"' "$s"
}

_fr_json_null_str() {
    if [ -n "${1:-}" ]; then
        _fr_json_str "$1"
    else
        printf 'null'
    fi
}

_fr_json_int() {
    case "${1:-}" in
        "") printf 'null' ;;
        *)  printf '%s' "$1" ;;
    esac
}

_fr_compact_ts() {
    local ts="$1" compact
    compact="${ts:0:16}"
    compact="${compact//-/}"
    compact="${compact//:/}"
    printf '%s' "$compact"
}

flow_run_id() {
    local flow="${1:-}" fired_at="${2:-}" pid="${3:-}"
    [ -n "$fired_at" ] || fired_at=$(_fr_now_utc)
    [ -n "$pid" ] || pid="$$"
    printf '%s-%s-%s\n' "$flow" "$(_fr_compact_ts "$fired_at")" "$pid"
}

flow_run_row_start() {
    local flow="${1:-}" run_id="${2:-}" fired_at="${3:-}" host="${4:-}" lane="${5:-}" model="${6:-}" task_name="${7:-}" log_path="${8:-}" pid="${9:-}"
    [ -n "$fired_at" ] || fired_at=$(_fr_now_utc)
    printf '{"v":1,"ev":"start","flow":%s,"run_id":%s,"fired_at":%s,"host":%s,"lane":%s,"model":%s,"task_name":%s,"log_path":%s,"pid":%s}' \
        "$(_fr_json_str "$flow")" "$(_fr_json_str "$run_id")" "$(_fr_json_str "$fired_at")" \
        "$(_fr_json_null_str "$host")" "$(_fr_json_null_str "$lane")" "$(_fr_json_null_str "$model")" \
        "$(_fr_json_null_str "$task_name")" "$(_fr_json_null_str "$log_path")" "$(_fr_json_int "$pid")"
}

flow_run_row_end() {
    local flow="${1:-}" run_id="${2:-}" ended_at="${3:-}" exit_code="${4:-}" outcome="${5:-}" items_processed="${6:-}" note="${7:-}"
    [ -n "$ended_at" ] || ended_at=$(_fr_now_utc)
    printf '{"v":1,"ev":"end","flow":%s,"run_id":%s,"ended_at":%s,"exit_code":%s,"outcome":%s,"items_processed":%s,"note":%s}' \
        "$(_fr_json_str "$flow")" "$(_fr_json_str "$run_id")" "$(_fr_json_str "$ended_at")" \
        "$(_fr_json_int "$exit_code")" "$(_fr_json_str "$outcome")" "$(_fr_json_int "$items_processed")" \
        "$(_fr_json_null_str "$note")"
}

flow_run_classify() {
    local exit_code="${1:-}" log_path="${2:-}" extra_marker_re="${3:-}" required_marker="${4:-}"
    if [ "${exit_code:-0}" != "0" ]; then
        printf 'error\n'
        return 0
    fi
    if [ -n "$log_path" ] && [ -f "$log_path" ]; then
        if tail -n 50 "$log_path" 2>/dev/null | grep -Eq "$FLOW_RUN_TRUNCATION_SIGNATURE_RE"; then
            printf 'truncated\n'
            return 0
        fi
        if [ -n "$extra_marker_re" ] && tail -n 50 "$log_path" 2>/dev/null | grep -Eq "$extra_marker_re"; then
            printf 'truncated\n'
            return 0
        fi
    fi
    if [ -n "$required_marker" ]; then
        if [ -z "$log_path" ] || [ ! -f "$log_path" ] \
            || ! tail -n 50 "$log_path" 2>/dev/null | tr -d '\r' | grep -Fxq -- "$required_marker"; then
            printf 'parked\n'
            return 0
        fi
    fi
    printf 'complete\n'
}

flow_run_is_transient() {
    local exit_code="${1:-}" log_path="${2:-}"
    [ "${exit_code:-0}" != "0" ] || return 1
    [ -n "$log_path" ] && [ -f "$log_path" ] || return 1
    awk -v m="$FLOW_RUN_ATTEMPT_MARKER" '
        index($0, m) { buf = ""; next }
        { buf = buf $0 "\n" }
        END { printf "%s", buf }
    ' "$log_path" 2>/dev/null | grep -Eq "$FLOW_RUN_TRANSIENT_SIGNATURE_RE"
}

_fr_resolve() {
    local d="${1:-}" rest="" hops=0 t
    case "$d" in */../*|*/..) return 1 ;; esac
    while [ -L "$d" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 8 ] || return 1
        t=$(readlink "$d" 2>/dev/null) || return 1
        case "$t" in
            */../*|*/..|../*) return 1 ;;
            /*) d="$t" ;;
            *) case "$d" in */*) d="${d%/*}/$t" ;; *) d="$t" ;; esac ;;
        esac
    done
    while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do
        rest="/${d##*/}$rest"
        case "$d" in */*) d="${d%/*}" ;; *) d="." ;; esac
        [ -n "$d" ] || d="/"
    done
    d=$(cd -P "$d" 2>/dev/null && pwd -P) || return 1
    printf '%s%s\n' "${d%/}" "$rest"
}

_fr_under_tmp_root() {
    local res root r h
    res=$(_fr_resolve "${1:-}") || return 1
    for root in "${TMPDIR:-/tmp}" /tmp; do
        r=$(cd -P "$root" 2>/dev/null && pwd -P) || continue
        case "$res" in "${r%/}"/*) return 0 ;; esac
    done
    h=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6) || h=''
    if [ -z "$h" ] && command -v dscl > /dev/null 2>&1; then
        h=$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{ print $2 }') || h=''
    fi
    case "$h" in /*) ;; *) return 1 ;; esac
    r=$(cd -P "${h%/}/himmel_tmp" 2>/dev/null && pwd -P) || return 1
    case "$res" in "${r%/}"/run.[!/]* | "${r%/}"/session.[!/]*) return 0 ;; esac
    return 1
}

_fr_argv() {
    local w a
    _fr_av=()
    if [ -r "/proc/$1/cmdline" ]; then
        while IFS= read -r -d '' w; do _fr_av+=("$w"); done < "/proc/$1/cmdline"
    else
        a=$(ps -ww -o args= -p "$1" 2>/dev/null) || return 1
        read -r -a _fr_av <<< "$a"
    fi
}

_fr_script_operand() {
    local i=1 w=""
    case "${_fr_av[0]:-}" in
        bash|sh|dash|zsh|ksh|*/bash|*/sh|*/dash|*/zsh|*/ksh) ;;
        *) return 1 ;;
    esac
    while [ "$i" -lt "${#_fr_av[@]}" ]; do
        w="${_fr_av[$i]}"
        case "$w" in
            --) w="${_fr_av[$((i + 1))]:-}"; break ;;
            -o|-O|+o|+O) i=$((i + 2)); w=""; continue ;;
            -*c*) return 1 ;;
            -*|+*) i=$((i + 1)); w=""; continue ;;
            *) break ;;
        esac
    done
    case "${w##*/}" in test-*.sh) return 0 ;; esac
    return 1
}

_fr_suite_ancestor() {
    local pid="$$" depth=0 ppid
    local -a _fr_av
    while [ "$depth" -lt 16 ] && [ "${pid:-0}" -gt 1 ] 2>/dev/null; do
        _fr_argv "$pid" || return 1
        _fr_script_operand && return 0
        ppid=$(ps -o ppid= -p "$pid" 2>/dev/null) || return 1
        pid="${ppid//[[:space:]]/}"
        depth=$((depth + 1))
    done
    return 1
}

flow_run_append() {
    local line="${1:-}" path dir size signal="" target
    path=$(flow_run_ledger_path)
    if ! _fr_under_tmp_root "$path"; then
        if [ -n "${HIMMEL_SUITE_LOCK_HELD:-}" ]; then
            signal="HIMMEL_SUITE_LOCK_HELD set"
        elif _fr_suite_ancestor; then
            signal="a test-*.sh ancestor"
        fi
        if [ -n "$signal" ]; then
            target="${TMPDIR:-/tmp}/flow-runs-unredirected.jsonl"
            printf '[flow-run-ledger] WARN: shell suite running (%s) and the ledger %s is outside the suite temp root; row quarantined in %s instead of the production ledger. Export HIMMEL_FLOW_RUNS_LEDGER to a scratch path under TMPDIR in the fixture that spawned this wrapper.\n' "$signal" "$path" "$target" >&2
            _fr_under_tmp_root "$target" || return 0
            path="$target"
        fi
    fi
    dir=$(dirname "$path")
    [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || true
    if [ -f "$path" ]; then
        size=$(wc -c < "$path" 2>/dev/null | tr -d '[:space:]') || size=0
        case "$size" in ''|*[!0-9]*) size=0 ;; esac
        if [ "$size" -ge "$FLOW_RUN_ROTATE_BYTES" ]; then
            mv -f "$path" "$path.1" 2>/dev/null || true
        fi
    fi
    printf '%s\n' "$line" >> "$path"
}

_fr_emit_append_start() {
    local flow="${1:-}" fired_at="${2:-}" host="${3:-}" lane="${4:-}" model="${5:-}" task_name="${6:-}" log_path="${7:-}" pid="${8:-}" run_id row
    [ -n "$fired_at" ] || fired_at=$(_fr_now_utc)
    [ -n "$pid" ] || pid="$$"
    [ -n "$host" ] || host=$(hostname 2>/dev/null || uname -n 2>/dev/null)
    [ -n "$host" ] || host=unknown
    run_id=$(flow_run_id "$flow" "$fired_at" "$pid")
    row=$(flow_run_row_start "$flow" "$run_id" "$fired_at" "$host" "$lane" "$model" "$task_name" "$log_path" "$pid")
    flow_run_append "$row"
    printf '%s\n' "$run_id"
}

_fr_emit_append_end() {
    local row
    row=$(flow_run_row_end "$@")
    flow_run_append "$row"
}

_fr_is_main=0
[ "${BASH_SOURCE[0]:-}" = "${0:-}" ] && _fr_is_main=1
if [ "$_fr_is_main" = "1" ]; then
    case "${1:-}" in
        --emit-start)
            shift
            flow_run_row_start "$@"
            ;;
        --emit-end)
            shift
            flow_run_row_end "$@"
            ;;
        --classify)
            shift
            flow_run_classify "$@"
            ;;
        --is-transient)
            shift
            flow_run_is_transient "$@" && exit 0
            exit 1
            ;;
        --append-start)
            shift
            _fr_emit_append_start "$@"
            ;;
        --append-end)
            shift
            _fr_emit_append_end "$@"
            ;;
        *)
            echo "usage: flow-run-ledger.sh (--emit-start|--emit-end|--classify|--is-transient|--append-start|--append-end) ..." >&2
            exit 2
            ;;
    esac
    exit 0
fi
