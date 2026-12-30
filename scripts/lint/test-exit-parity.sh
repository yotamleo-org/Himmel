#!/usr/bin/env bash
# test-exit-parity.sh — Tests for scripts/lint/exit-parity.sh.
# Exit: 0 all passed, 1 any failed. bash 3.2-safe.
# Promise: catch an undocumented exit like the review marker's exit 96, reject new baseline rows and fail on missing inputs.

# shellcheck disable=SC2015,SC2016  # A && ok || bad is a test idiom; fixtures hold literal $
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
lint="$here/exit-parity.sh"
repo_root=$(cd "$here/../.." && pwd)
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

. "$repo_root/scripts/lib/prim.sh" || exit 1
tmp=$(tmpdir) || exit 1
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || exit 1
git init -q . && git config user.email t@t && git config user.name t || exit 1
mkdir scripts

run() { out=$(bash "$lint" "$@" 2>&1); rc=$?; }
script() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "scripts/$1.sh"; }
clean() { run; [ "$rc" = 0 ] && ok "$1" || bad "$1 (rc=$rc: $out)"; }
drifts() {
  local name=$1 want
  shift
  run
  [ "$rc" = 1 ] || { bad "$name (rc=$rc: $out)"; return; }
  for want in "$@"; do
    case "$out" in *"$want"*) ;; *) bad "$name (no '$want' in: $out)"; return ;; esac
  done
  ok "$name"
}

script a '# Exit: 0 ok, 2 usage.
[ $# -eq 0 ] || exit 2
exit 0'
git add scripts/a.sh
clean "matching header and body"

script a '# Exit: 0 ok, 2 usage.
[ $# -eq 0 ] || exit 2
exit 5'
drifts "a code the header lacks" "scripts/a.sh" "exit 5"

script a '# Exit: 0 ok, 2 usage.
exit 2
exit "96"'
drifts "a quoted literal status" "scripts/a.sh" "exit 96"

script a '# Exit: 0 ok, 96 locked.
exit "96"'
clean "a quoted literal status the header lists"

script a '# Exit: 0 ok, 2 usage, 3 locked.
[ $# -eq 0 ] || exit 2'
drifts "a listed code nothing returns" "scripts/a.sh" "lists exit code 3"

script a '# Exit: 0 ok, 3 locked.
some_tool; exit "$?"'
clean "a passed-through status can produce a listed code"

script a '# Exit codes:
#   0  ok
#   2  usage (and a longer
# wrapped line); 4 — busy
#
# Usage: a.sh
exit 2
exit 4'
clean "a multi-line section with a wrapped line"

script a '# Exit: 0 ok; 2 usage.
die() { return 7; }
cat <<EOF
exit 8
EOF
awk "BEGIN { exit 9 }"
echo "then exit 6" # exit 5
x="$(printf "%s" "a b")"
trap '\''exit 4'\'' INT
exit 2'
clean "function returns, heredocs, strings, comments and traps are not the script's exit"

script a '# Exit: 0 ok, 2 usage.
main() {
  return 6
}
[ $# -eq 0 ] || exit 2
main "$@"'
drifts "return in main is the script's status" "exit 6"

script a '# Exit: 0 ok; 2 usage; any other non-zero is a failure.
exit 2
exit 5'
clean "a header that opens the non-zero codes"

script a '# Exit: 0 ok, 2 usage.
# A missing tool makes it exit 11.
exit 11
exit 2
exit 143'
clean "a code named in header prose, and a signal status"

script a '# Exit: 0 ok, 2 invalid input: nonzero port required.
exit 2
exit 6'
drifts "nonzero inside a code description is not a catch-all" "exit 6"

script a '# Exit: 0 ok, 2 usage.
main() {
  return 6
}
exit 2
main "$(cat x || exit 2)"'
drifts "a fallback inside an argument does not replace main's status" "exit 6"

script a '# no contract here
exit 5'
clean "a script with no Exit section"

script a '# Exit: 0 ok, 2 usage. Source this file.
exit 5'
clean "a sourced library"

marker() {
  script marker "# Exit codes:
#   0   marker cleared
#   10  usage error
#   13  the branch tip changed
$1
chokepoint_seam_guard scripts/marker.sh || exit 96
exit 10
exit 13"
}
marker '#'
git add scripts/marker.sh
drifts "PR #5627: a seam guard's undocumented exit 96" "scripts/marker.sh" "exit 96"
marker '#   96  the seam guard refused'
clean "replay: the same script once its header names 96"
git rm -q -f scripts/marker.sh

script a '# Exit: 0 ok, 2 usage.
exit 5
exit 2'
git add scripts/a.sh
git commit -qm base
ln -s a.sh scripts/link.sh; git add scripts/link.sh
run --staged
[ "$rc" = 0 ] && ok "--staged passes over a new script link" || bad "staged link (rc=$rc: $out)"
git rm -q -f scripts/link.sh
run --baseline bl.tsv --write-baseline
run --baseline bl.tsv
[ "$rc" = 0 ] && ok "a baselined mismatch passes" || bad "baselined (rc=$rc: $out)"
printf 'exit 6\n' >> scripts/a.sh
run --baseline bl.tsv
[ "$rc" = 1 ] && [[ "$out" == *"exit 6"* ]] && [[ "$out" != *"exit 5"* ]] && ok "a new mismatch beyond the baseline fails" || bad "new mismatch (rc=$rc: $out)"
git add -A
run --staged --baseline bl.tsv
[ "$rc" = 1 ] && ok "--staged sees a staged mismatch, and a first baseline is not growth" || bad "staged (rc=$rc: $out)"
git commit -qm grow-baseline-first

run --baseline bl.tsv --write-baseline
git add -A
run --staged --baseline bl.tsv
[ "$rc" = 1 ] && [[ "$out" == *"new baseline row: scripts/a.sh"* ]] && ok "--staged refuses a new baseline row" || bad "staged growth (rc=$rc: $out)"
git commit -qm grow
run --changed HEAD~1..HEAD --baseline bl.tsv
[ "$rc" = 1 ] && [[ "$out" == *"new baseline row"* ]] && ok "--changed refuses a new baseline row" || bad "changed growth (rc=$rc: $out)"

git mv scripts/a.sh scripts/renamed.sh
run --baseline bl.tsv --write-baseline
git add -A
run --staged --baseline bl.tsv
[ "$rc" = 0 ] && ok "a renamed script's rows move with it" || bad "rename staged (rc=$rc: $out)"
git commit -qm rename
run --changed HEAD~1..HEAD --baseline bl.tsv
[ "$rc" = 0 ] && ok "the same rename passes --changed" || bad "rename changed (rc=$rc: $out)"

grep -v "$(printf '\t6\t')" bl.tsv > bl.new; cp bl.new bl.tsv
printf '#!/usr/bin/env bash\n# Exit: 0 ok, 2 usage.\nexit 5\nexit 2\n' > scripts/renamed.sh
git add -A
run --staged --baseline bl.tsv
[ "$rc" = 0 ] && ok "a shrinking baseline passes" || bad "shrink (rc=$rc: $out)"

printf 'exit 9\n' >> scripts/renamed.sh
run --staged --baseline bl.tsv
[ "$rc" = 0 ] && ok "--staged judges the index, not the working file" || bad "index (rc=$rc: $out)"

printf '#!/usr/bin/env bash\n# Exit: 0 ok, 2 usage.\nexit 5\nexit 2\nexit 7\n' > scripts/renamed.sh
git add scripts/renamed.sh
printf 'scripts/renamed.sh\t7\tundocumented\n' >> bl.tsv
run --staged --baseline bl.tsv
[ "$rc" = 1 ] && [[ "$out" == *"exit 7"* ]] && ok "--staged ignores a row that is only in the working baseline" || bad "staged baseline (rc=$rc: $out)"
git commit -qm seven
printf '#!/usr/bin/env bash\n# Exit: 0 ok, 2 usage.\nexit 5\nexit 2\n' > scripts/renamed.sh
run --changed HEAD~1..HEAD --baseline bl.tsv
[ "$rc" = 1 ] && [[ "$out" == *"exit 7"* ]] && ok "--changed reads the range's tip, not the working files" || bad "changed tip (rc=$rc: $out)"

git rm -q --cached bl.tsv
git add scripts/renamed.sh
run --staged --baseline bl.tsv
[ "$rc" = 1 ] && ok "--staged does not read an untracked baseline" || bad "untracked baseline (rc=$rc: $out)"
git add bl.tsv

rm scripts/renamed.sh
run --baseline bl.tsv
[ "$rc" = 2 ] && ok "a tracked script missing from disk is not reported clean" || bad "missing file (rc=$rc: $out)"
run --changed nonsense
[ "$rc" = 2 ] && ok "a bad range is a usage error" || bad "bad range (rc=$rc: $out)"

echo "passed=$pass failed=$fail"
[ "$fail" = 0 ]
