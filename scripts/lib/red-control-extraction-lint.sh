#!/usr/bin/env bash
# scripts/lib/red-control-extraction-lint.sh -- repo-wide gate against a
# specific RED-control fragility class: a test
# suite extracting a RED-control mutant via `git show <historical-sha>:<path>`
set -uo pipefail

usage() {
    cat <<'USAGE'
Usage: bash scripts/lib/red-control-extraction-lint.sh [PATH...]

Flags a test suite that extracts a RED-control mutant via
`git show <7-40 hex sha>:<path>` -- unreachable from a shallow clone or
source archive, and permanently gone once a squash-merged PR branch is
deleted. Use a committed fixtures/red-control/
snapshot instead.

  PATH   a file or directory to scan (directories are walked for test-*.sh).
         Defaults to the repo's scripts/ directory.

Prints one "<file>:<line>: <content>" line per hit on stdout. Exit 0 = clean,
1 = hit(s) found, 2 = scan-setup failure.
USAGE
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

roots=()
if [ "$#" -gt 0 ]; then
    for r in "$@"; do roots+=("$r"); done
else
    roots=("$DEFAULT_ROOT")
fi

PATTERN='git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?show[[:space:]]+"?(\$\{?[A-Za-z_][A-Za-z0-9_]*_SHA\}?|[0-9a-fA-F]{7,40})"?:[^[:space:]]+'

files=()
for r in "${roots[@]}"; do
    if [ -f "$r" ]; then
        files+=("$r")
    elif [ -d "$r" ]; then
        while IFS= read -r f; do
            files+=("$f")
        done < <(find "$r" -type f -name 'test-*.sh' 2>/dev/null | sort)
    else
        echo "red-control-extraction-lint: FAILED to scan $r (not a file or directory)" >&2
        exit 2
    fi
done

hits=0
for f in ${files[@]+"${files[@]}"}; do
    while IFS=: read -r lineno content; do
        [ -n "$lineno" ] || continue
        printf '%s:%s: %s\n' "$f" "$lineno" "$content"
        hits=$((hits+1))
    done < <(grep -nE "$PATTERN" "$f" | grep -vE '^[0-9]+:[[:space:]]*#')
done

if [ "$hits" -gt 0 ]; then
    echo "red-control-extraction-lint: $hits hit(s)" >&2
    exit 1
fi
echo "red-control-extraction-lint: 0 hits in ${#files[@]} test-*.sh files scanned" >&2
exit 0
