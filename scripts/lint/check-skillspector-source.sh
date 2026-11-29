#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
#
# check-skillspector-source.sh — refuse any tracked line that points at the
# PyPI "skillspector" name. A copy of it on the public package index is a
# malicious clone (OSV MAL-2026-6561: it posts host, user and working folder to
# a non-NVIDIA domain); the only source we name is the NVIDIA GitHub repository
# at a pinned tag or commit:
#   uv tool install git+https://github.com/NVIDIA/skillspector.git@<rev>
#
# Refused (case-insensitive): `pip install skillspector`, `uv tool install
# skillspector` (the bare name resolves to PyPI), `skillspector==<ver>`,
# `pypi.org/project/skillspector`. This script and its test carry those strings
# as fixtures and are the only exempt files.
#
# Usage: check-skillspector-source.sh [repo-root]   (default: this checkout)
# Exit: 0 clean · 1 findings (path:line:match) · 2 cannot evaluate

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="${1:-$(cd "$SELF_DIR/../.." && pwd)}"

git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || { echo "check-skillspector-source: '$ROOT' is not a git checkout" >&2; exit 2; }

PATTERN='pip3?[[:space:]]+install[[:space:]]+skillspector|uv[[:space:]]+tool[[:space:]]+install[[:space:]]+skillspector|skillspector==|pypi\.org/project/skillspector'

rc=0
out="$(git -C "$ROOT" grep -nIiE "$PATTERN" -- . ':!scripts/lint/check-skillspector-source.sh' ':!scripts/lint/test-check-skillspector-source.sh')" || rc=$?
case "$rc" in
    0)
        printf '%s\n' "$out"
        echo "check-skillspector-source: the PyPI name is a malicious clone (OSV MAL-2026-6561); install from github.com/NVIDIA/skillspector at a pinned rev: uv tool install git+https://github.com/NVIDIA/skillspector.git@<rev>" >&2
        exit 1 ;;
    1) exit 0 ;;
    *) echo "check-skillspector-source: git grep failed (rc=$rc)" >&2; exit 2 ;;
esac
