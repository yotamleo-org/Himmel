#!/usr/bin/env bash
# evidence: after a judge or the critics read version J, only a clean merge of main into J is accepted as the same change, and the answer names the merged main commit; a code, test-only or comment-only commit, a resolved conflict and one extra byte in the merge are each refused
# verify: fix
# mutate: scripts/lib/go-gate.sh::if ! cd "$1" || ! m=$(bash "$lib/../cr/review-round.sh" clean-merge-forward::+2
# not-shown: a signed approval, go.sh, the merge command, the critics' ledger, a real pull request or remote (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_REPO
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
src="$PWD"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
[ -f "$src/scripts/lib/go-gate.sh" ] || fail "go-gate.sh missing from the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-13392.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
r="$w/repo"
git init -q -b main "$r" || fail "git init"
g() { git -C "$r" "$@"; }
ci() { if ! g add -A || ! g commit -qm "$1"; then fail "commit: $1"; fi; }
g config user.name t || fail "git identity"
g config user.email t@fixture || fail "git identity"
printf 'l1\nl2\nl3\nl4\nl5\n' > "$r/a.txt"
printf 'exit 1\n' > "$r/test-a.sh"
ci base
g checkout -qb work || fail "branch"
printf 'l1\nread\nl3\nl4\nl5\n' > "$r/a.txt"
ci "the read change"
J="$(g rev-parse HEAD)" || fail "read head"
g checkout -q main || fail "main"
printf 'm\n' > "$r/m.txt"
ci "main moves"
M="$(g rev-parse HEAD)" || fail "main commit"
g checkout -qb main2 || fail "second main"
printf 'l1\nother\nl3\nl4\nl5\n' > "$r/a.txt"
ci "main changes the same line"
C="$(g rev-parse HEAD)" || fail "conflicting main commit"

ask() {
    out="$(bash -c '. "$1/scripts/lib/go-gate.sh" || exit 2; go_clean_main_merge "$2" "$3" "$4"' _ "$src" "$r" "$J" "$(g rev-parse HEAD)" 2>&1)"
    rc=$?
    echo "$1: exit $rc, $out"
}
at() { g checkout -q --detach "$J" || fail "checkout"; g update-ref refs/remotes/origin/main "$1" || fail "origin/main"; }
refused() {
    ask "$1"
    [ "$rc" -eq 1 ] || fail "$1: exit $rc, not 1"
    case "$out" in *"so a judge must rule on"*) ;; *) fail "$1: the answer names no way on" ;; esac
}

at "$M"; g merge -q --no-ff --no-edit "$M" || fail "clean merge"
ask "a clean merge of main"
[ "$rc:$out" = "0:$M" ] || fail "the clean merge was not accepted with its main commit"
printf 'x' >> "$r/m.txt"; g commit -qa --amend --no-edit || fail "extra byte"
refused "the same merge with one extra byte"
at "$M"; printf 'code\n' > "$r/b.txt"; ci code
refused "a code commit"
at "$M"; printf 'exit 0\n' > "$r/test-a.sh"; ci test
refused "a test-only commit"
at "$M"; printf '# a remark\n' >> "$r/test-a.sh"; ci comment
refused "a comment-only commit"
at "$C"; g merge -q --no-ff --no-edit "$C" >/dev/null 2>&1 && fail "the conflict did not arise"
printf 'l1\nread other\nl3\nl4\nl5\n' > "$r/a.txt"; ci "conflict resolved"
refused "a merge of main with a resolved conflict"
echo "EVIDENCE-CLAIM holds"
exit 0
