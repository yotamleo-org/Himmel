#!/usr/bin/env bash
# evidence: a copy of Himmel that lost one program of its chief folder is still known as Himmel: the merge program refuses when the check against the present main cannot be loaded, and that check still applies to the copy; a folder without the chief folder is no Himmel, and its merge goes on as before
# verify: fix
# mutate: scripts/handover/pr-merge.sh::[ -d "$_pm_anchor/scripts/handover/chief-kit" ] || return 1
# mutate-with: [ -e "$_pm_anchor/scripts/handover/chief-kit/go.sh" ] || return 1
# not-shown: GitHub, the review gate and the checks gate, which stubs answer; the other four programs that ask the same question, which their own tests drive
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_INTERACTION_ANCHOR GH_ADMIN_MERGE_OK HIMMEL_CONSOLE_LEG
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
fail() { tail -8 "$w/out"; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

a="$w/copy"
mkdir -p "$a/scripts/handover" "$w/home" "$w/bin"
cp -R scripts/lib "$a/scripts/lib"
cp scripts/handover/pr-merge.sh "$a/scripts/handover/"
cp -R scripts/handover/chief-kit "$a/scripts/handover/chief-kit"
rm -f "$a/scripts/handover/chief-kit/go.sh"
printf 'cr_merge_gate() { return 0; }\n' > "$a/scripts/lib/review-merge-gate.sh"
printf 'ci_green_gate() { return 0; }\n' > "$a/scripts/lib/ci-green-gate.sh"
cat > "$w/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
    "pr list"*) echo 7 ;;
    "pr merge"*) echo merged >> "$MERGES" ;;
    *headRefOid*) echo 1111111111111111111111111111111111111111 ;;
    *mergeable*) echo MERGEABLE ;;
    *baseRefName*) echo main ;;
esac
GH
chmod +x "$w/bin/gh"
git init -q "$a"
git -C "$a" remote add origin https://github.com/acme/repo.git
git -C "$a" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
git -C "$a" checkout -q -b handover/x

merge() {
    : > "$w/merges"
    rc=0
    (cd "$a" && PATH="$w/bin:$PATH" GH_CMD="$w/bin/gh" HOME="$w/home" HANDOVER_DIR="$w/home" MERGES="$w/merges" \
        bash scripts/handover/pr-merge.sh) > "$w/out" 2>&1 || rc=$?
}
target() {
    HIMMEL_INTERACTION_ANCHOR="$a" bash -c '. "$1"; interaction_target_state acme/repo 7 main; echo "$IC_TARGET"' _ "$PWD/scripts/lib/interaction-call.sh" > "$w/out" 2>&1
    cat "$w/out"
}

got=$(target)
[ "$got" = yes ] || fail "the check against the present main does not apply to a copy of Himmel without one of its programs ($got)"
echo "copy without one program: the check against main applies"
rm -f "$a/scripts/lib/interaction-call.sh"
merge
[ ! -s "$w/merges" ] || fail "a copy of Himmel merges without the check against the present main"
[ "$rc" = 10 ] || fail "the merge program did not refuse for the missing check (exit $rc)"
echo "copy without one program, check not loadable: no merge"

mv "$a/scripts/handover/chief-kit" "$w/kit"
got=$(target)
[ "$got" = no ] || fail "a folder without the chief folder counts as Himmel ($got)"
merge
[ -s "$w/merges" ] || fail "another project no longer merges (exit $rc)"
echo "another project: merges as before"
echo "EVIDENCE-CLAIM holds"
