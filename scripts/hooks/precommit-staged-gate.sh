#!/usr/bin/env bash
# Run a whole-tree pre-commit gate as `<cmd> --staged` on a real commit, and as the full check when pre-commit hands it files that are not all staged (`pre-commit run --all-files` / `--files`), so an unrelated staged file cannot turn an --all-files run into a skipped one.
# Usage (hook entry): precommit-staged-gate.sh <cmd> [args...] --staged [args...] --   (pre-commit appends the matched filenames after the `--`)
set -uo pipefail
# git-env-ok: reads the commit's own index through the GIT_INDEX_FILE pre-commit sets
cmd=()
while [ $# -gt 0 ] && [ "$1" != "--" ]; do cmd+=("$1"); shift; done
if [ $# -eq 0 ] || [ "${#cmd[@]}" -eq 0 ]; then
    echo "precommit-staged-gate: usage: precommit-staged-gate.sh <cmd...> --staged -- [files...]" >&2
    exit 2
fi
shift
full=0
if [ $# -gt 0 ]; then
    staged=$(git -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=ACMRTUXB) || staged=""
    if [ -z "$staged" ] || ! git --literal-pathspecs diff --quiet -- "$@"; then
        full=1
    else
        printf '%s\n' "$@" | grep -vxFf <(printf '%s\n' "$staged") >/dev/null
        [ $? -ne 1 ] && full=1
    fi
fi
if [ "$full" = 1 ]; then
    kept=()
    for a in "${cmd[@]}"; do [ "$a" = "--staged" ] || kept+=("$a"); done
    cmd=("${kept[@]}")
fi
exec "${cmd[@]}"
