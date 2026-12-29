#!/usr/bin/env bash
# check-cr-best-effort.sh — CodeRabbit is best effort; nothing tracked may
# schedule, queue, or hold work on it.
#
# Operator ruling 2026-09-21: CodeRabbit is one CI-only reviewer beside the
# local critic panel. The merge gate is CI green + zero unresolved review
# threads + the /pr-check panel. A CodeRabbit finding that exists still
# blocks; CodeRabbit being absent, late, skipped or rate-limited never does,
# and nothing waits on it. Seven finished PRs were once held ~7 h because
# docs and memory taught "one review per hour account-wide, sequence the
# opens". That was the second drift, so the rule is a gate, not prose.
#
# Rule: a line that names CodeRabbit AND carries a scheduling/holding term is
# a violation. Terms: slot, queue, hourly, per hour, /hour, an hour apart,
# "wait for" (it / the review / its review / CodeRabbit / the App), re-trigger,
# full review, "budget the", "rounds are scarce". Negations are NOT parsed —
# a "never wait for it" next to the reviewer's name trips too — so state the
# rule without those words ("CodeRabbit is best effort, not gating"). The one
# escape is an
# explicit same-line marker for quoted history:
#     cr-best-effort-ok: <why this line quotes the old behaviour>
#
# Scope (gate mode = tracked files, so a fresh clone with an empty memory
# directory gets the same verdict): docs/**, .claude/commands/**,
# .agents/skills/**, scripts/** (.sh and .md), CLAUDE.md, README.md.
# `*/fixtures/*` is excluded: frozen red-control copies of old scripts must
# stay byte-identical; so is this guard's own suite, whose RED controls are
#
# Usage:
#   check-cr-best-effort.sh            # gate mode: every tracked in-scope file
#   check-cr-best-effort.sh <file>...  # direct mode: the named files (tests)
# Exit: 0 clean · 1 violation(s) · 2 cannot evaluate (fail-closed).
set -uo pipefail

CR_RE='[Cc]ode[ -]?[Rr]abbit|CODE[ -]?RABBIT'
SCHED_RE='\b(review|hourly|free|cr) slots?\b|\bslots? (is |was )?(free|confirmed|across)\b|\bqueue (the|them|it)\b|\bqueued\b|\bsequence (the|them)\b|\bhourly\b|\bper hour\b|/hour\b|an hour apart|\bone (included )?review (per hour|at a time)\b|\bwait for (it|the review|its review|the app|a review|[Cc]ode[ -]?[Rr]abbit)\b|\bwait approximately\b|\bbudget the\b|rounds are scarce'
MARKER='cr-best-effort-ok:'

fail=0
report() {
    echo "→ check-cr-best-effort: $1:$2 schedules or holds work on CodeRabbit (it is best effort, never gating):" >&2
    echo "    $3" >&2
    echo "    Remove the wait/queue, or quote history with a same-line '$MARKER <reason>' marker." >&2
    fail=1
}

scan_file() {
    local f="$1" label="${2:-$1}" hits mentions n line rc
    [ -r "$f" ] || { echo "check-cr-best-effort: cannot read $f" >&2; return 2; }
    mentions=$(grep -nE "$CR_RE" -- "$f"); rc=$?
    if [ "$rc" -eq 1 ]; then
        return 0
    elif [ "$rc" -ne 0 ]; then
        echo "check-cr-best-effort: cannot scan $label (grep rc=$rc)" >&2
        return 2
    fi
    hits=$(printf '%s\n' "$mentions" | sed 's/merge queue/merge-Q/g' | grep -iE "$SCHED_RE" | grep -vF "$MARKER") || return 0
    while IFS= read -r line; do
        n="${line%%:*}"
        report "$label" "$n" "${line#*:}"
    done <<EOF
$hits
EOF
    return 0
}

staged_mode=0
if [ "${1:-}" = "--staged" ]; then
    shift
    staged_mode=1
fi
if [ $# -gt 0 ]; then
    for f in "$@"; do scan_file "$f" || exit 2; done
else
    root=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "check-cr-best-effort: not a git repo — cannot evaluate" >&2; exit 2; }
    here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null && pwd) || exit 2
    cd "$root" || exit 2
    . "$here/../lib/prim.sh" || { echo "check-cr-best-effort: no prim.sh — cannot evaluate" >&2; exit 2; }
    tmp=$(tmpdir) || { echo "check-cr-best-effort: no scratch folder — cannot evaluate" >&2; exit 2; }
    trap 'rm -rf "$tmp"' EXIT
    listing=(ls-files)
    if [ "$staged_mode" = 1 ]; then
        git diff --cached --quiet --no-renames
        case $? in 0) staged_mode=0 ;; 1) ;; *) exit 2 ;; esac
        git diff --cached --quiet --no-renames -- scripts/hooks/check-cr-best-effort.sh .pre-commit-config.yaml
        case $? in 0) ;; 1) staged_mode=0 ;; *) exit 2 ;; esac
        [ "$staged_mode" = 0 ] || listing=(diff --cached --name-only --no-renames --diff-filter=ACMT)
    fi
    git "${listing[@]}" -z -- 'docs/*.md' 'docs/**/*.md' '.claude/commands/*.md' '.agents/skills/**/*.md' \
        'scripts/*.sh' 'scripts/**/*.sh' 'scripts/*.md' 'scripts/**/*.md' CLAUDE.md README.md > "$tmp/tracked" 2>/dev/null \
        || { echo "check-cr-best-effort: git ls-files failed — cannot evaluate" >&2; exit 2; }
    [ "$staged_mode" = 1 ] || [ -s "$tmp/tracked" ] || { echo "check-cr-best-effort: no in-scope tracked files — cannot evaluate" >&2; exit 2; }
    while IFS= read -r -d '' f; do
        case "$f" in
            */fixtures/*|scripts/hooks/test-check-cr-best-effort.sh) continue ;;
            *$'\n'*) echo "check-cr-best-effort: cannot read $f" >&2; exit 2 ;;
        esac
        printf '%s\0' "$f"
    done < "$tmp/tracked" > "$tmp/scoped" || exit 2
    if [ "$staged_mode" = 1 ] && [ -s "$tmp/scoped" ]; then
        xargs -0 sh -c "git --literal-pathspecs grep --cached -lzE -e \"\$0\" -- \"\$@\"; [ \$? -le 1 ]" "$CR_RE" < "$tmp/scoped" > "$tmp/naming" || exit 2
        while IFS= read -r -d '' f; do
            git show ":$f" > "$tmp/blob" || exit 2
            scan_file "$tmp/blob" "$f" || exit 2
        done < "$tmp/naming"
    elif [ -s "$tmp/scoped" ]; then
        xargs -0 sh -c "grep -lE --null -e \"\$0\" -- \"\$@\"; [ \$? -le 1 ]" "$CR_RE" < "$tmp/scoped" > "$tmp/naming" \
            || { echo "check-cr-best-effort: cannot scan the tracked files — cannot evaluate" >&2; exit 2; }
        while IFS= read -r -d '' f; do
            scan_file "$f" || exit 2
        done < "$tmp/naming"
    fi
fi

exit "$fail"
