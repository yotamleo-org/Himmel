#!/usr/bin/env bash
# scripts/ci/check-test-ratchet.sh — the test-growth ratchet (decision 1957).
#
# A PR may not add a test file, or raise the timed suite seconds, without one
# line naming the promise the test keeps. The line is `Promise: <what would
# break, in one line>` and comes from either place:
#   - a commit message in the PR range, on a line of its own (covers any growth);
#   - the first 20 lines of each ADDED test file, as a comment (covers files only).
# A rise in seconds with no new file needs the commit-message form.
#
# What counts as growth, so a move or a delete never trips it:
#   - an added test file is `A` in `git diff -M`, or an `R` whose old path was not
#     a test; an added file whose basename is also a deleted test's is a move and
#     is skipped; a test renamed to a test path is not added at all;
#   - the seconds are the sum of the data rows of scripts/ci/suite-durations.tsv
#     at the range base and at HEAD (committed content). The table is only read.
# Test file = test-*.sh, test_*.py, *_test.py, *.test.{ts,tsx,js,mjs,cjs},
# *.spec.{ts,js}, outside any fixtures directory.
#
# Usage: check-test-ratchet.sh --range [--merge-ref] <base>
#   Scans merge-base(<base>, HEAD)..HEAD (with --merge-ref, HEAD^1..HEAD for a CI
#   merge-ref checkout).
# Exit codes: 0 clean; 1 one FAIL line per violation; 2 usage or git error.
set -uo pipefail

TABLE=scripts/ci/suite-durations.tsv

usage() { echo "usage: check-test-ratchet.sh --range [--merge-ref] <base>" >&2; exit 2; }

MODE=""; MERGE_REF=0; BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --range) MODE=range ;;
    --merge-ref) MERGE_REF=1 ;;
    -*) usage ;;
    *) [ -z "$BASE" ] || usage; BASE="$1" ;;
  esac
  shift
done
[ "$MODE" = range ] || usage
[ "$MERGE_REF" -eq 1 ] || [ -n "$BASE" ] || usage

if [ "$MERGE_REF" -eq 1 ]; then
  OLD="$(git rev-parse --verify -q 'HEAD^1')" || OLD=""
else
  OLD="$(git merge-base "$BASE" HEAD)" || OLD=""
fi
if [ -z "$OLD" ]; then
  echo "check-test-ratchet: cannot resolve the range base '${BASE:-HEAD^1}' (fail-closed)" >&2
  exit 2
fi

is_test() {
  case "$1" in
    fixtures/*|*/fixtures/*|*-fixtures/*|*/node_modules/*) return 1 ;;
  esac
  case "${1##*/}" in
    test-*.sh|test_*.py|*_test.py|*.test.ts|*.test.tsx|*.test.js|*.test.mjs|*.test.cjs|*.spec.ts|*.spec.js) return 0 ;;
  esac
  return 1
}

table_seconds() {
  local listing blob
  listing="$(git ls-tree --name-only "$1" -- "$TABLE")" || return 1
  if [ -z "$listing" ]; then echo 0; return 0; fi
  blob="$(git show "$1:$TABLE")" || return 1
  awk -F'\t' '
    /^#/ || NF < 2 { next }
    $2 ~ /^[0-9]+(\.[0-9]+)?$/ { s += $2 }
    END { printf "%.3f\n", s + 0 }' <<< "$blob"
}

if ! status="$(git -c core.quotePath=false diff --name-status -M "$OLD" HEAD)"; then
  echo "check-test-ratchet: git diff failed (fail-closed)" >&2
  exit 2
fi

deleted_names=""
added=""
while IFS="$(printf '\t')" read -r st p1 p2; do
  [ -n "$st" ] || continue
  case "$st" in
    D) is_test "$p1" && deleted_names="$deleted_names
${p1##*/}" ;;
    R*)
      if is_test "$p1"; then
        deleted_names="$deleted_names
${p1##*/}"
      elif is_test "$p2"; then
        added="$added
$p2"
      fi ;;
    A) is_test "$p1" && added="$added
$p1" ;;
  esac
done <<EOF
$status
EOF

new_files=""
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "
$deleted_names
" in
    *"
${f##*/}
"*) continue ;;
  esac
  new_files="$new_files
$f"
done <<EOF
$added
EOF

before="$(table_seconds "$OLD")" || { echo "check-test-ratchet: cannot read $TABLE at the range base (fail-closed)" >&2; exit 2; }
after="$(table_seconds HEAD)" || { echo "check-test-ratchet: cannot read $TABLE at HEAD (fail-closed)" >&2; exit 2; }
seconds_rose=0
if awk -v a="$after" -v b="$before" 'BEGIN { exit !(a > b) }'; then seconds_rose=1; fi
msgs="$(git log --format=%B "$OLD..HEAD")" || { echo "check-test-ratchet: git log failed (fail-closed)" >&2; exit 2; }
PROMISE_RE='^Promise:[[:space:]]*[^[:space:]]+([[:space:]]+[^[:space:]]+){2,}'
msg_promise=0
if grep -Eq "$PROMISE_RE" <<< "$msgs"; then msg_promise=1; fi

bad=0
flag() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }

n_new=0
while IFS= read -r f; do
  [ -n "$f" ] || continue
  n_new=$((n_new + 1))
  [ "$msg_promise" -eq 1 ] && continue
  hdr="$(git show "HEAD:$f" | sed -n '1,20p')"
  if ! grep -Eq '^[[:space:]]*(#|//|\*|/\*+)[[:space:]]*Promise:[[:space:]]*[^[:space:]]+([[:space:]]+[^[:space:]]+){2,}' <<< "$hdr"; then
    flag "new test file without a promise line: $f (add '# Promise: <what would break>' in its first 20 lines, or a 'Promise:' line in a commit message)"
  fi
done <<EOF
$new_files
EOF

if [ "$seconds_rose" -eq 1 ] && [ "$msg_promise" -ne 1 ]; then
  flag "timed suite seconds rose $before -> $after in $TABLE with no 'Promise:' line in any commit message of the range"
fi

echo "check-test-ratchet: $n_new new test file(s), suite seconds $before -> $after"
[ "$bad" -eq 0 ]
