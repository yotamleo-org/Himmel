#!/usr/bin/env bash
# Checks the test changes of a range against the test ratchet.
# Exit: 0 clean, 1 violations, 2 usage or git error.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-test-ratchet.sh: check the test changes of a range against the test ratchet.
Usage: check-test-ratchet.sh --range <base> | --range --merge-ref
Scans merge-base(<base>, HEAD)..HEAD; with --merge-ref, HEAD^1..HEAD.
Exit: 0 clean, 1 violations (FAIL lines), 2 usage or git error.
EOF
  exit 2 ;;
esac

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

added_tests=()
while IFS= read -r f; do
  [ -z "$f" ] || added_tests+=("$f")
done <<EOF
$new_files
EOF
n_new=${#added_tests[@]}
if [ "$n_new" -gt 0 ] && [ "$msg_promise" -ne 1 ]; then
  promised="$(git --literal-pathspecs -c core.quotePath=false grep --threads=1 --full-name -anE -e '^[[:space:]]*(#|//|\*|/\*+)[[:space:]]*Promise:[[:space:]]*[^[:space:]]+([[:space:]]+[^[:space:]]+){2,}' HEAD -- "${added_tests[@]}")" ||
    [ $? -eq 1 ] || { echo "check-test-ratchet: cannot read the new test files (fail-closed)" >&2; exit 2; }
  for f in "${added_tests[@]}"; do
    [[ $'\n'"$promised" =~ $'\n'"HEAD:$f:"([1-9]|1[0-9]|20): ]] ||
      flag "new test file without a promise line: $f (add '# Promise: <what would break>' in its first 20 lines, or a 'Promise:' line in a commit message)"
  done
fi

if [ "$seconds_rose" -eq 1 ] && [ "$msg_promise" -ne 1 ]; then
  flag "timed suite seconds rose $before -> $after in $TABLE with no 'Promise:' line in any commit message of the range"
fi

MOCK_LIMIT=50

mocked_lines() {
  case "$1" in
    *.sh)
      awk -v q="'" '
        BEGIN { opener = "(^|[^<])<<-?[ \t]*\\\\?[\"" q "]?[A-Za-z_][A-Za-z_0-9]*" }
        tag != "" {
          t = $0
          if (strip) sub(/^\t+/, "", t)
          if (t == tag) { if (stub) n += count; tag = ""; next }
          if (count == 0 && $0 ~ /^[ \t]*#!/) stub = 1
          count++
          next
        }
        /^[ \t]*#/ { next }
        /(printf|echo) .*#!\// { n++ }
        match($0, opener) {
          s = substr($0, RSTART, RLENGTH)
          strip = index(s, "<<-") > 0
          sub("^.*<<-?[ \t]*\\\\?[\"" q "]?", "", s)
          tag = s; count = 0; stub = 0
        }
        END { print n + 0 }' ;;
    *.js|*.mjs|*.cjs|*.ts|*.tsx)
      awk -v q="'" '
        BEGIN { quoted = "[\"" q "]#!/" }
        open { n++; if (index($0, "`")) open = 0; next }
        index($0, "`#!/") { n++; if (!index(substr($0, index($0, "`#!/") + 1), "`")) open = 1; next }
        $0 ~ quoted { n++ }
        END { print n + 0 }' ;;
    *) echo 0 ;;
  esac
}

stub_files() {
  git -c core.quotePath=false grep --threads=1 --full-name -anF -e '#!/' "$1" -- > "$found" || [ $? -eq 1 ] || return 1
  awk -v rev="$1:" '
    { s = substr($0, length(rev) + 1); if (match(s, /:[0-9]+:/) && !(substr(s, RSTART + 1, 2) == "1:" && substr(s, RSTART + RLENGTH) ~ /^#!/)) print substr(s, 1, RSTART - 1) }' "$found" | sort -u
}
found="$(mktemp "${TMPDIR:-/tmp}/check-test-ratchet.XXXXXX")" || { echo "check-test-ratchet: no scratch file (fail-closed)" >&2; exit 2; }  # prim-ok: CI runs a base copy of this script alone, without scripts/lib
trap 'rm -f "$found"' EXIT
stubs_old="$(stub_files "$OLD")" || { echo "check-test-ratchet: cannot search $OLD (fail-closed)" >&2; exit 2; }
stubs_new="$(stub_files HEAD)" || { echo "check-test-ratchet: cannot search HEAD (fail-closed)" >&2; exit 2; }

mocked_at() {
  local rev="$1" stubs="$stubs_new"
  mocked=0
  [ "$rev" = HEAD ] || stubs="$stubs_old"
  case "$2" in
    scripts/hooks/test-*) return ;;
  esac
  is_test "$2" || return 0
  case $'\n'"$stubs"$'\n' in
    *$'\n'"$2"$'\n'*) mocked="$(git show "$rev:$2" | mocked_lines "$2")" ;;
  esac
}

net_mocked=0
while IFS="$(printf '\t')" read -r st p1 p2; do
  case "$st" in
    A | M* | T*) mocked_at HEAD "$p1"; net_mocked=$((net_mocked + mocked)) ;;
    R* | C*) mocked_at HEAD "$p2"; net_mocked=$((net_mocked + mocked)) ;;
  esac
  case "$st" in
    D | M* | T* | R* | C*) mocked_at "$OLD" "$p1"; net_mocked=$((net_mocked - mocked)) ;;
  esac
done <<EOF
$status
EOF

echo "check-test-ratchet: net mocked lines $net_mocked (stub-script bodies in test files; scripts/hooks/test-* exempt)"
if [ "$net_mocked" -gt "$MOCK_LIMIT" ] && ! grep -Eq '^mock-reason:[[:space:]]*[^[:space:]]' <<< "$msgs"; then
  printf 'WARN %s net new mocked lines (limit %s) and no "mock-reason:" line in a commit message; prefer a real run in a sandbox (scripts/test-himmel-doctor-t1.sh)\n' "$net_mocked" "$MOCK_LIMIT"
fi

echo "check-test-ratchet: $n_new new test file(s), suite seconds $before -> $after"
[ "$bad" -eq 0 ]
