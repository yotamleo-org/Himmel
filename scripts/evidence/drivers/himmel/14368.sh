#!/usr/bin/env bash
# evidence: the suite list leaves out a suite the default branch has deleted, keeps one the branch changed, and keeps it when the default branch cannot be read.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::|| drop_base_deleted
# not-shown: the merge check itself on a live pull request. It takes this list from the lister, either live or from the list the lister recorded.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
lister="$PWD/scripts/cr/impacted-suites.sh"
work="$(mktemp -d "${TMPDIR:?}/gone-suite.XXXXXX")" || exit 2 # prim-ok: isolated recorder scratch
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
mkdir -p "$repo/scripts" || exit 2
g() { git -C "$repo" -c user.name=t -c user.email=t@e -c commit.gpgsign=false "$@"; }
suite() { printf 'bash scripts/tool.sh %s\n' "${2:-}" >"$repo/scripts/test-$1.sh"; }

g init -q || exit 2
echo '# tool' >"$repo/scripts/tool.sh"
suite gone
suite edited
g add -A && g commit -q -m base || exit 2
base=$(g rev-parse HEAD)
g checkout -q -b work || exit 2
echo '# tool 2' >"$repo/scripts/tool.sh"
suite edited again
g commit -q -a -m change || exit 2
head=$(g rev-parse HEAD)
g checkout -q -b main-side "$base" || exit 2
g rm -q scripts/test-gone.sh scripts/test-edited.sh && g commit -q -m delete || exit 2
main=$(g rev-parse HEAD)
g checkout -q work && g update-ref refs/remotes/origin/main "$main" || exit 2

list() { (cd "$repo" && env -i PATH="$PATH" HOME="$work" TMPDIR="$work" HIMMEL_IMPACTED_MEMO=0 bash "$lister" "$base..$head"); }

out=$(list 2>"$work/err") || exit 2
echo "Listed with the deletion on the default branch: ${out//$'\n'/ } ."
cat "$work/err"
grep -qxF scripts/test-edited.sh <<<"$out" || fail "the changed suite left the list"
! grep -qxF scripts/test-gone.sh <<<"$out" || fail "the deleted suite is still listed"
grep -qF 'left out scripts/test-gone.sh' "$work/err" || fail "the left-out suite is not named"

tree=$(g rev-parse "$main^{tree}") || exit 2
rm -f "$repo/.git/objects/${tree:0:2}/${tree:2}" || exit 2
out=$(list 2>"$work/err") || fail "an unreadable default branch stopped the list"
echo "Listed when the default branch cannot be read: ${out//$'\n'/ } ."
grep -qxF scripts/test-gone.sh <<<"$out" || fail "the suite was left out without a readable default branch"
echo "EVIDENCE-CLAIM holds"
