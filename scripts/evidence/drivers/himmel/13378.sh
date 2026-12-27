#!/usr/bin/env bash
# evidence: the first review step that a worker types by hand sees a change to every file of the review's own list, takes that list from main, not from the branch, and prints nothing when no such file changed.
# verify: fix
# mutate: scripts/lib/review-paths.tsv::scripts/clean.sh
# not-shown: the guide's copy, the command table, the comparison of the two lists and a list that only main changed, which test-pr-check-pair.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

setup() { echo "setup: $1"; exit 2; }
skill_dir=.agents/skills/pr-check
page="$skill_dir/SKILL.md"
script=scripts/cr/pr-check-context.sh
[ -f "$page" ] && [ -f "$script" ] || setup "the page or the script is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-13378.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
sed -n '/^ *if mb=/,/^ *fi$/p' "$page" > "$w/step"
grep -q 'git ls-files --others' "$w/step" || setup "no command in the page"
sed -n '/^cr_guarded="/,/"$/p' "$script" | sed 's/^cr_guarded="//; s/"$//' | tr ' ' '\n' | sed '/^$/d' > "$w/list"
[ "$(grep -c . "$w/list")" -gt 100 ] || setup "no list in the script"
while IFS= read -r p; do
    if [ -d "$p" ]; then echo "$p/zz.sh"; else echo "$p"; fi
done < "$w/list" > "$w/files"

g() { git -C "$w/repo" -c user.name=t -c user.email=t -c commit.gpgsign=false "$@"; }
mkdir -p "$HOME" "$w/repo/scripts/lib" || setup "no fixture folders"
echo base > "$w/repo/base.txt"
[ ! -f scripts/lib/review-paths.tsv ] || cp scripts/lib/review-paths.tsv "$w/repo/scripts/lib/" || setup "cannot copy the list"
{ g init -q -b main && g add -A && g commit -qm base && g update-ref refs/remotes/origin/main HEAD; } || setup "no fixture repo"
step() { (cd "$w/repo" && bash "$w/step" 2>/dev/null); }
bad=""

echo "== no change, then a change to a file that is not on the list"
g checkout -q -b clean || setup "no branch"
echo x > "$w/repo/other.txt"
{ g add -A && g commit -qm other; } || setup "no commit"
out="$(step)"
echo "   printed: ${out:-nothing}"
[ -z "$out" ] || bad="$bad not-silent"

echo "== a change to every entry of the script's list, in one branch"
{ g checkout -q main && g checkout -q -b every; } || setup "no branch"
while IFS= read -r p; do
    { mkdir -p "$w/repo/${p%/*}" && echo branch >> "$w/repo/$p"; } || setup "cannot write a listed file"
done < "$w/files"
{ g add -A && g commit -qm every; } || setup "no commit"
step > "$w/seen"
missed="$(grep -vxF -f "$w/seen" "$w/files")"
n=0
[ -z "$missed" ] || n="$(grep -c . <<< "$missed")"
echo "   entries: $(grep -c . "$w/files"), not seen: $n"
[ "$n" = 0 ] || bad="$bad unseen-entries"

echo "== a branch that empties its own copy of the list and changes scripts/clean.sh"
{ g checkout -q main && g checkout -q -b own; } || setup "no branch"
{ mkdir -p "$w/repo/scripts/lib" && echo scripts/cr > "$w/repo/scripts/lib/review-paths.tsv" && echo branch > "$w/repo/scripts/clean.sh"; } || setup "cannot write the branch's list"
{ g add -A && g commit -qm own; } || setup "no commit"
if step | grep -qx scripts/clean.sh; then echo "   scripts/clean.sh: seen"; else echo "   scripts/clean.sh: not seen"; bad="$bad own-list"; fi

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
