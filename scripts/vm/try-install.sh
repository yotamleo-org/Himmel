#!/usr/bin/env bash
# try-install.sh - try an install change for real on a test machine, from the unpushed worktree, uncommitted edits included.
# Usage: try-install.sh [--worktree <path>] [--keep | --session <id>] [<case>...] | --check <base> <tip>
# Exit: 0 green; 1 red; 2 usage; 3 no verdict (machine, network or npm).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOOP="${TRY_INSTALL_LOOP:-$HERE/builder-vm-loop.sh}"
INSTALL_FILES='^(scripts/adopt\.sh|scripts/machine-setup/(install-plugins|reconcile-enabled-plugins)\.sh|scripts/himmelctl/lib/(state|repo-facts|standalone-bundle|helpers)\.js|scripts/lib/(claude-version|preflight-adopter|station-env|provenance[^/]*|(un)?wire-[^/]*)\.(sh|mjs|js)|docs/setup/settings-template\.json|marketplace/\.claude-plugin/.*|marketplace/plugins/[^/]+/(\.claude-plugin|hooks)/.*)$'
NOT_INSTALLED='(^|/)(test-[^/]*|tests?/.*|fixtures/.*|[^/]*\.test\.[a-z]+|[^/]*\.md)$'

say() { echo "try-install: $*" >&2; }
die() { say "$1"; exit "$2"; }

usage() {
    cat >&2 <<'TEXT'
usage: try-install.sh [--worktree <path>] [--keep | --session <id>] [<case>...]
       try-install.sh --check <base> <tip>
  Default: the current worktree, all six cases, and the machine is put away at the end.
  --keep          leave the machine on and print the line for the next try
  --session <id>  copy the edits to that machine and try again
  --check         say in one line whether the install files of <tip> were tried; silent when none changed
  Cases: account-current account-old account-silent project-current project-old project-silent
TEXT
    exit 2
}

install_files() { grep -E "$INSTALL_FILES" | grep -Ev "$NOT_INSTALLED"; }

fingerprint() {
    local rows files
    rows="$(git -C "$1" ls-tree -r "$2")" || return 1
    files="$(printf '%s\n' "$rows" | cut -f 2 | install_files)"
    printf '%s\n' "$rows" | awk -F '\t' 'NR==FNR {want[$0]; next} $2 in want' <(printf '%s\n' "$files") - | git -C "$1" hash-object --stdin
}

worktree_tree() {
    local index rc=0
    index="$(mktemp "${TMPDIR:-/tmp}/try-install-index.XXXXXX")" || return 1
    { cp "$(git -C "$1" rev-parse --path-format=absolute --git-path index)" "$index" \
        && GIT_INDEX_FILE="$index" git -C "$1" add -A \
        && GIT_INDEX_FILE="$index" git -C "$1" write-tree; } || rc=1
    rm -f "$index" "$index.lock"
    return "$rc"
}

record_file() { printf '%s/live-recipes/install.tsv\n' "$(git -C "$1" rev-parse --path-format=absolute --git-common-dir)"; }

check() {
    local base="$1" tip="$2" changed print last
    changed="$(git diff --name-only --no-renames "$base" "$tip" --)" || die "cannot read $base..$tip" 2
    changed="$(printf '%s\n' "$changed" | install_files)" || return 0
    print="$(fingerprint . "$tip")" || die "cannot read the files of $tip" 2
    last="$(awk -F '\t' -v p="$print" '$1 == p {row = $0} END {print row}' "$(record_file .)" 2>/dev/null)"
    if [ -z "$last" ]; then
        echo "NOT TRIED: no real install was run with the install files of this head ($(printf '%s\n' "$changed" | grep -c '') changed, first ${changed%%$'\n'*}). Run: bash scripts/vm/try-install.sh"
    else
        printf '%s\n' "$last" | awk -F '\t' '{printf "%s: a real install was run with the install files of this head at %s, %s min\n", ($2 == 0 ? "TRIED, green" : "TRIED, RED"), $3, $5}'
    fi
}

WT="" SESSION="" KEEP=0 CASES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --check) [ $# -eq 3 ] || usage; check "$2" "$3"; exit 0 ;;
        --worktree) [ $# -ge 2 ] || usage; WT="$2"; shift 2 ;;
        --session) [ $# -ge 2 ] || usage; SESSION="$2"; KEEP=1; shift 2 ;;
        --keep) KEEP=1; shift ;;
        -*) usage ;;
        *) CASES+=("$1"); shift ;;
    esac
done
WT="$(git -C "${WT:-.}" rev-parse --show-toplevel)" || die "not in a git worktree" 2
script="$(cat "$HERE/try-install-guest.sh")" || die "cannot read try-install-guest.sh" 3

# shellcheck disable=SC2329  # EXIT trap
put_away() {
    [ -n "$SESSION" ] || return 0
    if [ "$KEEP" = 1 ]; then
        say "the machine stays on. Next try: bash $HERE/try-install.sh --session $SESSION"
        say "put it away with: bash $HERE/builder-vm-loop.sh stop --session $SESSION"
    else
        bash "$LOOP" stop --session "$SESSION" >&2 || say "the machine was NOT put away: bash $HERE/builder-vm-loop.sh stop --session $SESSION"
    fi
}
trap put_away EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

started=$SECONDS
before="$(worktree_tree "$WT")" || die "cannot read the worktree" 3
if [ -n "$SESSION" ]; then
    bash "$LOOP" sync --session "$SESSION" >&2 || die "the sync failed" 3
else
    SESSION="$(bash "$LOOP" start --worktree "$WT" | tail -n 1)"
    [ -n "$SESSION" ] || die "no test machine" 3
fi
after="$(worktree_tree "$WT")" || die "cannot read the worktree" 3
say "machine ready after $((SECONDS - started)) s"

bash "$LOOP" run --session "$SESSION" -- bash -c "$script" try-install ${CASES[@]+"${CASES[@]}"}
rc=$?
minutes="$(awk -v s=$((SECONDS - started)) 'BEGIN {printf "%.1f", s / 60}')"
case "$rc" in
    0) echo "try-install: GREEN after $minutes min" ;;
    1) echo "try-install: RED after $minutes min" ;;
    2) exit 2 ;;
    *) die "NO VERDICT after $minutes min (exit $rc)" 3 ;;
esac
if [ ${#CASES[@]} -gt 0 ]; then
    say "not recorded: only some of the cases ran"
elif [ "$before" != "$after" ]; then
    say "not recorded: the worktree changed while it was copied"
else
    record="$(record_file "$WT")"
    { mkdir -p "${record%/*}" \
        && printf '%s\t%s\t%s\t%s\t%s\n' "$(fingerprint "$WT" "$after")" "$rc" "$(date -u +%Y-%m-%dT%H:%MZ)" "$(git -C "$WT" rev-parse HEAD)" "$minutes" >>"$record"; } \
        || say "the run could not be recorded in $record"
fi
exit "$rc"
