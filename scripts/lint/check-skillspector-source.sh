#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# check-skillspector-source.sh — refuse a tracked line that points at the PyPI "skillspector" name.
# Exit: 0 clean, 1 findings, 2 cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-skillspector-source.sh - refuses a tracked line that installs or links the
PyPI package "skillspector", a malicious clone (OSV MAL-2026-6561).

Usage: check-skillspector-source.sh [repo-root]   (default: this checkout)

Install it from NVIDIA's repository at a pinned tag or commit:
  uv tool install git+https://github.com/NVIDIA/skillspector.git@<rev>
Exit: 0 clean; 1 findings (path:line:match); 2 cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="${1:-$(cd "$SELF_DIR/../.." && pwd)}"

git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || { echo "check-skillspector-source: '$ROOT' is not a git checkout" >&2; exit 2; }

NAME='skillspector([^A-Za-z0-9._/-]|$)'
LEAD='(^|[^A-Za-z0-9._-])'
FLAGS='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*'
INSTALL="(pip3?|uv[[:space:]]+tool|uv[[:space:]]+pip)[[:space:]]+install${FLAGS}[[:space:]]+[\"']?${NAME}"
PIN="${LEAD}skillspector[[:space:]]*(==|>=|<=|~=|!=)"
URL="pypi\\.org/project/skillspector([^A-Za-z0-9._-]|\$)"
PATTERN="$INSTALL|$PIN|$URL"

rc=0
files=()
while IFS= read -r -d '' f; do
    files+=("$f")
done < <(git -C "$ROOT" grep --no-color --no-full-name -lzIiF skillspector -- . ':!scripts/lint/check-skillspector-source.sh' ':!scripts/lint/test-check-skillspector-source.sh'; printf '%s\0' "$?")
last=$((${#files[@]} - 1))
rc="${files[$last]}"
unset "files[$last]"
if [ "$rc" -eq 0 ]; then
    out="$(git --literal-pathspecs -C "$ROOT" grep -nIiE "$PATTERN" -- "${files[@]}")" || rc=$?
fi
case "$rc" in
    0)
        printf '%s\n' "$out"
        echo "check-skillspector-source: the PyPI name is a malicious clone (OSV MAL-2026-6561); install from github.com/NVIDIA/skillspector at a pinned rev: uv tool install git+https://github.com/NVIDIA/skillspector.git@<rev>" >&2
        exit 1 ;;
    1) exit 0 ;;
    *) echo "check-skillspector-source: git grep failed (rc=$rc)" >&2; exit 2 ;;
esac
