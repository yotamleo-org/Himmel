#!/usr/bin/env bash
# scripts/cr/suite-fail-ledger.sh [<ledger>] — read the CI failure ledger that
# ci-fail-record.sh appends: how often a suite left to CI
# failed there, and how often that failure cost an extra round (a new push).
set -uo pipefail
help() {
    cat <<'EOF'
Usage: suite-fail-ledger.sh [<ledger>]

Read the CI failure ledger that ci-fail-record.sh appends and print one line: how
often a suite left to CI failed there, at how many heads, and how many of those
heads cost an extra round (a new push). A failure counts once per head, suite and
run.

<ledger> defaults to ~/.himmel/state/suite-evidence/ci-failures.jsonl

Exit: 0 ok, also with a missing or empty ledger; 1 the ledger cannot be read;
2 usage error.
EOF
}
case "${1:-}" in -h|--help) help; exit 0 ;; esac
if [ $# -gt 1 ]; then
    echo "usage: suite-fail-ledger.sh [<ledger>]" >&2
    exit 2
fi
f="${1:-${HOME:-/tmp}/.himmel/state/suite-evidence/ci-failures.jsonl}"
counts="0 0 0"
if [ -e "$f" ] && [ ! -r "$f" ]; then
    echo "suite-fail-ledger: cannot read $f" >&2
    exit 1
fi
if [ -r "$f" ]; then
    counts=$(jq -n -R -r '
        [inputs | fromjson? | select(type == "object")] as $rows
        | ($rows | map(select(.kind == "fail")) | map({repo, pr, head, suite, run}) | unique) as $f
        | ($f | map({repo, pr, head}) | unique) as $h
        | ($rows | map(select(.kind == "round")) | map({repo, pr, head}) | unique) as $r
        | "\($f | length) \($h | length) \([$h[] | select(. as $x | $r | any(. == $x))] | length)"' "$f") || {
        echo "suite-fail-ledger: cannot read $f" >&2
        exit 1
    }
fi
read -r n_fail n_head n_round <<< "$counts"
rate="n/a"
[ "$n_head" -eq 0 ] || rate="$((n_round * 100 / n_head))%"
echo "suite-fail-ledger: $n_fail CI failure(s) of a suite left to CI, at $n_head head(s); $n_round head(s) cost an extra round ($rate)"
