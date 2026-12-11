#!/usr/bin/env bash
# bash32-parse-check.sh: `bash -n` every tracked *.sh (or the files given) under stock macOS bash 3.2; names each file that fails.
# Usage: bash32-parse-check.sh [file ...]  (default: git ls-files '*.sh'; BASH_BIN overrides /bin/bash). Exit 0 ok, 1 a file fails, 2 nothing to check.
set -u

bash_bin=${BASH_BIN:-/bin/bash}
[ -x "$bash_bin" ] || { echo "bash32-parse-check: $bash_bin is not executable" >&2; exit 2; }

list=$(mktemp "${TMPDIR:-/tmp}/bash32-parse.XXXXXX") || exit 2
trap 'rm -f "$list"' EXIT

if [ "$#" -gt 0 ]; then
  printf '%s\n' "$@" > "$list"
else
  git ls-files '*.sh' > "$list" || exit 2
fi

checked=0
bad=0
while IFS= read -r f; do
  [ -f "$f" ] || continue
  checked=$((checked + 1))
  if ! err=$("$bash_bin" -n "$f" 2>&1); then
    bad=$((bad + 1))
    echo "BAD $f" >&2
    printf '%s\n' "$err" | head -3 | sed 's/^/    /' >&2
  fi
done < "$list"

echo "bash32-parse-check: checked=$checked bad=$bad ($bash_bin)"
[ "$checked" -gt 0 ] || exit 2
[ "$bad" -eq 0 ]
