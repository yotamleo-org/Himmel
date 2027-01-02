#!/usr/bin/env bash
# evidence: a change that adds a test with no feature is refused by the command the GitHub workflow runs and the refusal names the file, and the same file with a feature line passes
# verify: fix
# mutate: scripts/qa/qa-test-record.mjs::return lines.length ? 1 : 0;
set -u
# not-shown: a run on GitHub (the command is read from the workflow and run here); proof scripts and the lint rules are covered by the unit tests

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

repo="$PWD"
for name in $(git rev-parse --local-env-vars) PRE_COMMIT_TO_REF; do unset "$name"; done
command -v node >/dev/null || setup "no node"
entry="$(sed -n 's/^ *node \(scripts\/qa\/qa-test-record\.mjs check --diff .*\)$/\1/p' "$repo/.github/workflows/ci.yml")" || setup "cannot read the workflow"
[ -n "$entry" ] || fail "no workflow step refuses a test with no feature"
read -r -a cmd <<<"$entry"
w="$(mktemp -d "${TMPDIR:?}/ev-14419.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

g() { git -C "$w" -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
save() {
    g add -A || setup "cannot stage in the scratch repository"
    g commit -q -m c || setup "cannot commit in the scratch repository"
}
check() {
    out="$(cd "$w" && node "$repo/${cmd[0]}" "${cmd[@]:1}" 2>&1)"
    rc=$?
    echo "$1: rc=$rc"
    echo "$out"
}

git init -q "$w" || setup "no scratch repository"
mkdir -p "$w/scripts/qa" "$w/scripts/new"
printf 'ci\tCI\n' >"$w/scripts/qa/features.txt"
: >"$w/scripts/qa/feature-map.tsv"
save
g update-ref refs/remotes/origin/main HEAD || setup "cannot set the base ref"
echo 'echo x' >"$w/scripts/new/test-x.sh"
save

check "no feature line"
[ "$rc" -eq 1 ] || fail "the added test with no feature was not refused"
case "$out" in *"scripts/new/test-x.sh: no feature"*) ;; *) fail "the refusal does not name the file" ;; esac

printf '# feature: ci\necho x\n' >"$w/scripts/new/test-x.sh"
g add -A || setup "cannot stage in the scratch repository"
g commit -q --amend -m c || setup "cannot commit in the scratch repository"
check "with a feature line"
[ "$rc" -eq 0 ] || fail "the same file with a feature line was refused"
echo "EVIDENCE-CLAIM holds"
