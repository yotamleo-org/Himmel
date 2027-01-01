# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034 # sourced after adopt-test-fixture.sh, which assigns work; the suites read the real_* paths
# adopt-commit-fixture.sh: the shared helper of the test-adopt-commit-*.sh suites
trap 'fail "a setup step failed on line $LINENO"' ERR
mkdir -p "$work/editbin"
real_git=$(command -v git); real_jq=$(command -v jq); real_mv=$(command -v mv)
new_trial() {
  mkdir -p "$1" "$work/late-$2" &&
    git -C "$1" init -q -b main &&
    git -C "$1" config user.email t@t && git -C "$1" config user.name t &&
    git -C "$1" config commit.gpgsign false &&
    git -C "$1" commit -q --allow-empty -m "chore: initial commit"
}
