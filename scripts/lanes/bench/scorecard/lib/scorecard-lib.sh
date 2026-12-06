#!/usr/bin/env bash
# scripts/lanes/bench/scorecard/lib/scorecard-lib.sh - shared reader helpers for
# the transcript-reading scorecard scripts.
#
# Platform guard: POSIX bash 3.2+ / grep / find / awk.
#
# Sourced, never executed. It is the ONE site for the three things every
# transcript reader must agree on, because a copy that drifts is how a metric
# ends up reported over an input set it never had:
#   1. which transcript roots a default run reads       (sc_transcript_roots)
#   2. which session title is a worker / relay / chief   (role_of, worker identity
#      derived from scripts/lib/worker-identity.sh; untitled = unattributed)
#   3. how much of the discovered input a number covers (sc_cov / sc_cov_line)
#
# Users: agg-burn.sh, agg-postpin.sh, extra-metrics.sh, worker-over-by-day.sh
# (all three parts); worker-relaunch.sh, ready-go-latency.sh (part 3 only).
# ledger-metrics.sh and merged-count.sh read `gh`/git, not transcripts, and print
# their own `coverage:` lines in the same shape.

# shellcheck source=../../../../lib/worker-identity.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../../../lib/worker-identity.sh"

sc_transcript_roots() {
    if [ -n "${SCORECARD_PROJECTS_DIR:-}" ]; then
        printf '%s\n' "$SCORECARD_PROJECTS_DIR"
        return 0
    fi
    _sc_primary="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/-home-overlord-Documents-github-himmel"
    printf '%s\n' "$_sc_primary"
    for _sc_d in "$_sc_primary"--claude-worktrees-*; do
        [ -d "$_sc_d" ] && printf '%s\n' "$_sc_d"
    done
    return 0
}

sc_roots_check() {
    _sc_first=$(sc_transcript_roots | head -1)
    [ -d "$_sc_first" ] || { echo "$1: transcript root not found: $_sc_first" >&2; return 2; }
}

sc_discover() {
    _sc_roots=()
    while IFS= read -r _sc_r; do _sc_roots+=("$_sc_r"); done <<EOF
$(sc_transcript_roots)
EOF
    # shellcheck disable=SC2034  # read by the sourcing script's sc_cov_line call
    SC_ROOT_COUNT=${#_sc_roots[@]}
    find "${_sc_roots[@]}" -name '*.jsonl' -type f >"$1" 2>"$2"
}

title_of() { grep -o '"customTitle":"[^"]*"' "$1" 2>/dev/null | tail -1 | sed 's/.*:"//; s/"$//'; }

role_of() {
    [ -n "$1" ] || { echo unattributed; return 0; }
    if _sc_is_worker_title "$1"; then
        case "$1" in *-relay*) echo relay ;; *) echo worker ;; esac
        return 0
    fi
    case "$1" in
        *-console*|*-chief) echo chief ;;
        *-relay*) echo relay ;;
        *legN*) echo worker ;;
        *) if [[ $1 =~ -N[0-9]+- ]]; then echo worker; else echo other; fi ;;
    esac
}

_sc_is_worker_title() {
    [[ $(worker_label "$1") =~ ^N[0-9]+[a-z]*$ ]]
}

sc_launch_context() {
    case "$2" in ""|*/*) echo unknown; return 0 ;; esac
    [ -r "$1/$2.log" ] || { echo unknown; return 0; }
    _sc_modes=$(awk '/^headed-arm:/ {n=0; v=""; for(i=1;i<=NF;i++) if($i ~ /^context=/) {n++; if($i ~ /^context=(1m|standard)$/) v=substr($i, 9)} m=(n==1 && v!="") ? v : "bad"; print m}' "$1/$2.log" | sort -u)
    case "$_sc_modes" in
        1m|standard) echo "$_sc_modes" ;;
        *) echo unknown ;;
    esac
}

SC_COV=""
sc_cov_init() { SC_COV=$(mktemp "${TMPDIR:-/tmp}/scorecard-cov.XXXXXX") || { echo "scorecard: mktemp failed" >&2; return 1; }; }
sc_cov() { printf '%s\n' "$1" >> "$SC_COV"; }

sc_cov_line() {
    _sc_p=$(grep -c '^parsed$' "$SC_COV" 2>/dev/null); _sc_p=${_sc_p:-0}
    _sc_k=$(grep -vc '^parsed$' "$SC_COV" 2>/dev/null); _sc_k=${_sc_k:-0}
    _sc_skipped=$(($1 - _sc_p))
    _sc_bk=$(grep -v '^parsed$' "$SC_COV" 2>/dev/null | sort | uniq -c | awk '{printf "%s%s=%s", (n++ ? " " : ""), $2, $1}')
    if [ "$_sc_skipped" -ne "$_sc_k" ]; then
        _sc_bk="${_sc_bk:+$_sc_bk }unclassified=$((_sc_skipped - _sc_k))"
    fi
    printf 'coverage:%s discovered=%s parsed=%s skipped=%s%s\n' \
        "${2:+ roots=$2}" "$1" "$_sc_p" "$_sc_skipped" "${_sc_bk:+ ($_sc_bk)}"
}
