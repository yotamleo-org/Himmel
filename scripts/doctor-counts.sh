#!/usr/bin/env bash
# doctor-counts.sh: the one writer of the statusline's doctor counts file (sourced, bash 3.2-safe).
# doctor_counts_write <state-dir> <fail> <warn> returns non-zero on failure.
# shellcheck source=lib/prim.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib/prim.sh" || return 1

doctor_counts_write() {
    local dir="${1:-}" f="${2:-}" w="${3:-}"
    [ -n "$dir" ] || return 2
    case "$f" in ''|*[!0-9]*) return 2 ;; esac
    case "$w" in ''|*[!0-9]*) return 2 ;; esac
    mkdir -p "$dir" || return 1
    printf 'fail=%s warn=%s\n' "$f" "$w" | atomic_write "$dir/counts" || return 1
    return 0
}

doctor_state_publish() {
    local dir="${1:-}" keys="${2:-}" f="${3:-}" w="${4:-}" out
    [ -n "$dir" ] && [ -f "$keys" ] || return 2
    mkdir -p "$dir" || return 1
    if out="$(sed '/^$/d' "$keys" | sort -u && printf x)" && printf '%s' "${out%x}" | atomic_write "$dir/last.tsv"; then
        doctor_counts_write "$dir" "$f" "$w"
        return $?
    fi
    return 1
}

# The saved answers, report.json: { at: <last full run>, rows: [{sev,id,msg,remedy,scope,at}] }.
_doctor_report_write() {
    local file="$1" rows="$2" only="$3" old='{"rows":[]}' out
    if [ -n "$only" ]; then
        [ -f "$file" ] || return 0
        old="$(cat "$file")" || return 1
    fi
    out="$(jq -Rsc --arg only "$only" --argjson old "$old" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
        [split("\u001e")[] | select(. != "") | split("\u001f")
            | {sev: .[0], id: .[1], msg: .[2], remedy: .[3], scope: .[4], at: $now}] as $new
        | {at: (if $only == "" then $now else $old.at end),
           rows: ([$old.rows[] | select(("," + (.id | split("-")[0]) + ",") as $c | $only | contains($c) | not)] + $new)}' "$rows")" || return 1
    printf '%s\n' "$out" | atomic_write "$file"
}

# doctor_report_save <state-dir> <rows-file> <only>: a full run (empty <only>) writes the report; a run of single checks (",C8,C79,") replaces their rows in it.
doctor_report_save() {
    local dir="$1"
    command -v jq >/dev/null 2>&1 || return 0
    mkdir -p "$dir" || return 1
    with_lock "$dir/report.lock" _doctor_report_write "$dir/report.json" "$2" "$3"
}
