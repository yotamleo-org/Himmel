#!/usr/bin/env bash
# try-install.sh - try an install change for real on a Boat sandbox, from the unpushed worktree, uncommitted edits included.
# Usage: try-install.sh --billed [--worktree <path>] [<case>...] | --check <base> <tip>
# Exit: 0 green; 1 red; 2 usage or refused by the pool; 3 no verdict (sandbox, network or npm).
set -uo pipefail
# shellcheck disable=SC1091
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "try-install.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
POOL="${TRY_INSTALL_POOL:-$HERE/boat/boat-pool.sh}"
# shellcheck source=scripts/lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 3
INSTALL_FILES='^(scripts/adopt\.sh|scripts/machine-setup/(install-plugins|reconcile-enabled-plugins)\.sh|scripts/himmelctl/lib/(state|repo-facts|standalone-bundle|helpers)\.js|scripts/lib/(claude-version|preflight-adopter|station-env|provenance[^/]*|(un)?wire-[^/]*)\.(sh|mjs|js)|docs/setup/settings-template\.json|marketplace/\.claude-plugin/.*|marketplace/plugins/[^/]+/(\.claude-plugin|hooks)/.*)$'
NOT_INSTALLED='(^|/)(test-[^/]*|tests?/.*|fixtures/.*|[^/]*\.test\.[a-z]+|[^/]*\.md)$'

say() { echo "try-install: $*" >&2; }
die() { say "$1"; exit "$2"; }

usage() {
    cat >&2 <<'TEXT'
usage: try-install.sh --billed [--worktree <path>] [<case>...]
       try-install.sh --check <base> <tip>
  Default: the current worktree and all six cases. Nothing is installed on this computer.
  --billed        your consent to a sandbox run, as boat-pool.sh asks for it
  --check         say in one line whether the install files of <tip> were tried; silent when none changed
  Cases: account-current account-old account-silent project-current project-old project-silent
TEXT
    exit 2
}

install_files() { grep -E "$INSTALL_FILES" | grep -Ev "$NOT_INSTALLED"; }

fingerprint() {
    local rows files
    rows="$(git -C "$1" ls-tree -r --full-tree "$2")" || return 1
    files="$(printf '%s\n' "$rows" | cut -f 2 | install_files)"
    printf '%s\n' "$rows" | awk -F '\t' 'NR==FNR {want[$0]; next} $2 in want' <(printf '%s\n' "$files") - | git -C "$1" hash-object --stdin
}

worktree_print() {
    local scratch rc
    scratch="$(tmpdir)" || return 1
    (
        objects="$(git -C "$1" rev-parse --path-format=absolute --git-path objects)" && mkdir "$scratch/objects" \
            && cp -p "$(git -C "$1" rev-parse --path-format=absolute --git-path index)" "$scratch/index" || exit 1
        export GIT_INDEX_FILE="$scratch/index" GIT_OBJECT_DIRECTORY="$scratch/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$objects"
        git -C "$1" add -A && tree="$(git -C "$1" write-tree)" && fingerprint "$1" "$tree"
    )
    rc=$?
    rm -rf "$scratch"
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
        echo "NOT TRIED: no real install was run with the install files of this head ($(printf '%s\n' "$changed" | grep -c '') changed, first ${changed%%$'\n'*}). Run: bash scripts/vm/try-install.sh --billed"
    else
        printf '%s\n' "$last" | awk -F '\t' '{printf "%s: a real install was run with the install files of this head at %s, %s min\n", ($2 == 0 ? "TRIED, green" : "TRIED, RED"), $3, $5}'
    fi
}

WT="" CONSENT=() CASES=()
while [ $# -gt 0 ]; do
    case "$1" in
        --check) [ $# -eq 3 ] || usage; check "$2" "$3"; exit 0 ;;
        --worktree) [ $# -ge 2 ] || usage; WT="$2"; shift 2 ;;
        --billed) CONSENT=(--billed); shift ;;
        -*) usage ;;
        *) CASES+=("$1"); shift ;;
    esac
done
WT="$(git -C "${WT:-.}" rev-parse --show-toplevel)" || die "not in a git worktree" 2
script="$(cat "$HERE/try-install-guest.sh")" || die "cannot read try-install-guest.sh" 3

started=$SECONDS
before="$(worktree_print "$WT")" || die "cannot read the worktree" 3
bash "$POOL" run ${CONSENT[@]+"${CONSENT[@]}"} --type default --wait-secs 600 --worktree "$WT" --again -- bash -c "$script" try-install ${CASES[@]+"${CASES[@]}"} \
    | jq --unbuffered -Rrj '. as $line | ((fromjson? | objects) // {stdout: ($line + "\n")})
        | if .type == "stdout" or .type == "stderr" then .data elif has("stdout") then .stdout, (.stderr // "") else empty end'
rc=${PIPESTATUS[0]}
minutes="$(awk -v s=$((SECONDS - started)) 'BEGIN {printf "%.1f", s / 60}')"
case "$rc" in
    0) echo "try-install: GREEN after $minutes min" ;;
    1) echo "try-install: RED after $minutes min" ;;
    2) exit 2 ;;
    *) die "NO VERDICT after $minutes min (exit $rc)" 3 ;;
esac
if [ ${#CASES[@]} -gt 0 ]; then
    say "not recorded: only some of the cases ran"
elif [ "$before" != "$(worktree_print "$WT")" ]; then
    say "not recorded: the install files changed during the run"
else
    record="$(record_file "$WT")"
    { mkdir -p "${record%/*}" \
        && printf '%s\t%s\t%s\t%s\t%s\n' "$before" "$rc" "$(date -u +%Y-%m-%dT%H:%MZ)" "$(git -C "$WT" rev-parse HEAD)" "$minutes" >>"$record"; } \
        || say "the run could not be recorded in $record"
fi
exit "$rc"
