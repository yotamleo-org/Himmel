#!/usr/bin/env bash
# evidence: a change that adds a test with no feature is refused and the refusal names the file, and the same file with a feature line passes
# verify: fix
# tools: node
# mutate: scripts/qa/qa-test-record.mjs::return lines.length ? 1 : 0;
set -u
# not-shown: the step on GitHub and the pre-push entry (both call this same command with another range); proof scripts and the lint rules are covered by the unit tests

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup error: $1"; exit 2; }

tool="$PWD/scripts/qa/qa-test-record.mjs"
command -v node >/dev/null || setup "no node"
[ -f "$tool" ] || fail "no check refuses a test with no feature: the tool is not in the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14419.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone under the recorder's private TMPDIR
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

g() { git -C "$w" -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
save() {
    g add -A || setup "cannot stage in the scratch repository"
    g commit -q -m c || setup "cannot commit in the scratch repository"
}

git init -q "$w" || setup "no scratch repository"
mkdir -p "$w/scripts/qa" "$w/scripts/new"
printf 'ci\tCI\n' >"$w/scripts/qa/features.txt"
: >"$w/scripts/qa/feature-map.tsv"
save
echo 'echo x' >"$w/scripts/new/test-x.sh"
save

out="$(cd "$w" && node "$tool" check --diff HEAD~1..HEAD 2>&1)"
rc=$?
echo "no feature line: rc=$rc"
echo "$out"
[ "$rc" -eq 1 ] || fail "the added test with no feature was not refused"
case "$out" in *"scripts/new/test-x.sh: no feature"*) ;; *) fail "the refusal does not name the file" ;; esac

printf '# feature: ci\necho x\n' >"$w/scripts/new/test-x.sh"
save
out="$(cd "$w" && node "$tool" check --diff HEAD~2..HEAD 2>&1)"
rc=$?
echo "with a feature line: rc=$rc"
echo "$out"
[ "$rc" -eq 0 ] || fail "the same file with a feature line was refused"
echo "EVIDENCE-CLAIM holds"
