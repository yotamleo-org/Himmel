#!/usr/bin/env bash
# scripts/cr/test-clean-main-merge.sh - what review-round.sh clean-merge-forward accepts as a clean merge of main.
# Promise: a review or an approval follows a head only when git's own merge of main into the read head gives the same tree.
# Platform guard: POSIX bash 3.2+; needs git 2.40+.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
RR="$HERE/review-round.sh"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
tmp=$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/clean-main-merge.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0 n=0
g() { git -C "$R" "$@"; }
ci() { g add -A && g commit -qm "$1" && g rev-parse HEAD; }
new() {
    n=$((n + 1)); R="$tmp/r$n"
    git init -q -b main "$R"
    g config user.email t@invalid; g config user.name t
    printf 'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\n' > "$R/a.txt"
    printf 'keep\n' > "$R/gone.txt"
    ci base > /dev/null
    g checkout -q -b pr
    sed 's/^l2$/L2/' "$R/a.txt" > "$R/a.new" && mv "$R/a.new" "$R/a.txt"
    printf 'pr\n' > "$R/pr.txt"
    J=$(ci "the read change")
    g checkout -q main
    printf 'm1\n' > "$R/m.txt"
    M=$(ci "main moves")
    land
    g checkout -q pr
}
land() { g update-ref refs/remotes/origin/main "$(g rev-parse main)"; }
mrg() { g merge -q --no-ff --no-edit "$@" > /dev/null 2>&1; }
ask() { out=$(cd "$R" && bash "$RR" clean-merge-forward "$@" 2>/dev/null); rc=$?; }
tip() { g rev-parse HEAD; }
say() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got $2, want $3"; fails=$((fails + 1)); fi
}
row() { ask "$J" "${3:-$(tip)}"; say "$1" "$rc" "$2"; }

new; mrg main
row "M1 a clean merge of main is accepted" 0
say "M1b the answer names the main commit" "$out" "$M"

new; mrg main; printf 'x' >> "$R/m.txt"; g commit -q -a --amend --no-edit
row "M2 the same merge with one extra byte is refused" 1

new; mrg main; printf 'test\n' > "$R/test-a.sh"; ci "a test after the merge" > /dev/null
row "M3 a merge of main and a test-only commit is refused" 1

new; printf 'x\n' > "$R/x.txt"; ci "add" > /dev/null; mrg main; g rm -q x.txt; g commit -qm "take back"
row "M4 commits of the branch between the merges are refused, also when they cancel out" 1

new; g checkout -q main; printf 'unread\n' > "$R/unread.txt"; ci "a local commit on main" > /dev/null; g checkout -q pr; mrg main
row "M5 a main that is only local is refused" 1

new; g checkout -q -b parent main~1; printf 'p\n' > "$R/p.txt"; ci "parent branch" > /dev/null; g update-ref refs/remotes/origin/parent "$(tip)"; g checkout -q pr; mrg parent
row "M6 a base that is another branch is refused" 1

new; mrg main; g checkout -q main; printf 'm2\n' > "$R/m2.txt"; M2=$(ci "main moves again"); land; g checkout -q pr; mrg main
row "M7 two clean merges of main are accepted" 0
say "M7b the answer names the last main commit" "$out" "$M2"

new; mrg main; N=$(tip); g checkout -q main; printf 'm2\n' > "$R/m2.txt"; ci "main moves again" > /dev/null; land
row "M8 main that moved on after the merge changes nothing" 0 "$N"
say "M8b the answer still names the merged main commit" "$out" "$M"

new; g checkout -q -b side main~1; printf 's\n' > "$R/s.txt"; ci side > /dev/null; g checkout -q main; mrg side; land
O=$(printf 'octopus\n' | g commit-tree "$(g merge-tree --write-tree "$J" main)" -p "$J" -p main -p side)
row "M9 a merge with three parents is refused" 1 "$O"

new; g checkout -q -B pr main; row "M10 a head that does not hold the read head is refused" 1
new; g checkout -q main; mrg pr; land; g checkout -q pr; g merge -q --ff-only main
row "M11 a fast-forward to main is refused" 1

new; g checkout -q main; mrg pr; g revert --no-edit -m 1 HEAD > /dev/null; ci x > /dev/null 2>&1; printf 'z\n' > "$R/z.txt"; ci "main goes on" > /dev/null; land
g checkout -q pr; printf 'more\n' > "$R/more.txt"; J=$(ci "more, read"); mrg main
if [ -e "$R/pr.txt" ]; then echo "FAIL - M12 fixture: the merge did not take the read file away"; fails=$((fails + 1)); fi
row "M12 a merge that takes back a part of the read change is refused" 1

new; g checkout -q main; printf 'pr\n' > "$R/pr.txt"; ci "main takes the same file" > /dev/null; land; g checkout -q pr; mrg main
row "M13 a part of the read change that is already on main is accepted" 0

new; g checkout -q main; sed 's/^l2$/M2/' "$R/a.txt" > "$R/a.new" && mv "$R/a.new" "$R/a.txt"; ci "main edits the same line" > /dev/null; land; g checkout -q pr
mrg main; sed -e '/^<<<<<<< /d' -e '/^=======$/d' -e '/^>>>>>>> /d' "$R/a.txt" > "$R/a.new" && mv "$R/a.new" "$R/a.txt"; ci "resolved" > /dev/null
row "M14 a resolved conflict is refused" 1

new; g checkout -q main; g rm -q gone.txt; g commit -qm "main deletes"; land; g checkout -q pr; printf 'mine\n' >> "$R/gone.txt"; J=$(ci "edits the file"); mrg main; g add gone.txt; g commit -q --no-edit
row "M15 a file main deleted and the branch kept is a conflict and is refused" 1

new; g checkout -q main; g mv a.txt b.txt; ci "main renames" > /dev/null; land; g checkout -q pr; mrg main
row "M16 a rename on main is accepted" 0

new; mkdir -p "$R/.git/info"; mrg main; printf '*.txt merge=union\n' > "$R/.git/info/attributes"
row "M17 info/attributes with a rule is refused" 1
new; mrg main; g config merge.text.driver true
row "M18 a configured merge driver is refused" 1

new; g checkout -q main; printf '*.txt merge=union\n' > "$R/.gitattributes"; sed 's/^l2$/M2/' "$R/a.txt" > "$R/a.new" && mv "$R/a.new" "$R/a.txt"; ci "main sets a union rule" > /dev/null; land; g checkout -q pr
mkdir -p "$R/.git/info"; printf '*.txt merge=union\n' > "$R/.git/info/attributes"; mrg main; rm "$R/.git/info/attributes"
say "M19 the setup ends in a merge of main" "$(g rev-list --parents -n 1 HEAD | wc -w | tr -d ' ') $(g rev-parse -q --verify MERGE_HEAD)" "3 "
row "M19 a union rule in .gitattributes hides no conflict" 1

new; g init -q "$R/sub" 2>/dev/null; git -C "$R/sub" -c user.email=t@invalid -c user.name=t commit -q --allow-empty -m s1
g add sub 2>/dev/null; J=$(ci "a submodule, read"); mrg main
git -C "$R/sub" -c user.email=t@invalid -c user.name=t commit -q --allow-empty -m s2; g add sub; g commit -q --amend --no-edit
g config diff.ignoreSubmodules all
row "M20 a moved submodule that git diff is told to ignore is refused" 1

new; mrg main; g update-ref -d refs/remotes/origin/main
row "M21 no origin/main to check against is refused" 1

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all rows pass"
