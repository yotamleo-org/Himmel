#!/usr/bin/env bash
# evidence: with CDPATH exported, the git checks a project installs judge a commit, a commit message and a push as they do without it (https://github.com/yotamleo-org/Himmel)
# not-shown: the pre-commit framework, macOS and a remote on a server (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/hooks/check-push-target.sh::SCRIPT_DIR="$(CDPATH=''
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset CDPATH
tree="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14542.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME" || fail "fixture folders"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

step() {
    local how="$1"
    shift
    if [ "$how" = with ]; then
        ( cd "$proj" && CDPATH=. git "$@" ) >"$w/out" 2>&1
    else
        ( cd "$proj" && git "$@" ) >"$w/out" 2>&1
    fi
}

results() {
    local how="$1" commit message branch main why=no rewritten forced force_why=no
    proj="$w/$how/proj"
    local remote="$w/$how/remote.git"
    mkdir -p "$w/$how" || fail "fixture folders"
    { git init -q -b feat/x "$proj" && git init -q --bare "$remote" &&
        git -C "$proj" commit -q --allow-empty -m "chore: [#1] seed" &&
        git -C "$proj" push -q "$remote" HEAD:refs/heads/main &&
        git -C "$proj" commit -q --allow-empty -m "chore: [#1] second seed"; } || fail "fixture repository"
    bash "$tree/scripts/adopt.sh" --only-hooks --target "$proj" >/dev/null 2>&1 || fail "the checks could not be installed"
    printf 'a\n' >"$proj/a.txt"
    git -C "$proj" add a.txt || fail "fixture file"
    step "$how" commit -q -m "chore: [#1] add a file"; commit=$?
    step "$how" commit -q --allow-empty -m "bad message"; message=$?
    step "$how" push -q "$remote" HEAD:refs/heads/feat/x; branch=$?
    step "$how" push -q "$remote" HEAD:refs/heads/main; main=$?
    grep -qF "Direct push to 'main' is not allowed" "$w/out" && why=yes
    rewritten="$(git -C "$proj" commit-tree "HEAD^{tree}" -m "chore: [#1] rewritten")" || fail "fixture repository"
    step "$how" push -q --force "$remote" "$rewritten:refs/heads/main"; forced=$?
    grep -qF "Force-push to 'main' is not allowed" "$w/out" && force_why=yes
    line="commit $commit, message $message, branch push $branch, main push $main, main named $why, forced push $forced, force named $force_why"
}

want="commit 0, message 1, branch push 0, main push 1, main named yes, forced push 1, force named yes"
results without
plain="$line"
results with
set_line="$line"

echo "expected:             $want"
echo "without the variable: $plain"
echo "with the variable:    $set_line"
[ "$plain" = "$want" ] || fail "the checks do not give the expected results without the variable"
[ "$set_line" = "$want" ] || fail "the results with the variable differ"
echo "EVIDENCE-CLAIM holds"
