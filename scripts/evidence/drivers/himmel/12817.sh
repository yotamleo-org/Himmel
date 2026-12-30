#!/usr/bin/env bash
# evidence: The pre-push comment gate passes a parentless commit bound for refs/heads/graph-data, so the graph publish is no longer refused; the publish suite still refuses bad tips, other refs and comment or ticket violations.
# not-shown: a real publish to the hosted graph-data branch, which needs the operator's station and remote write access
# mutate: scripts/graphify/test-publish-graph-channel.sh::GATE="$(hook_block comment-gates-push | awk '/^        pass_filenames:/ { f = 0 } f { sub(/^ +/, ""); printf "%s ", $0 } /^        entry: >-$/ { f = 1 }')"
set -u
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE || exit 1
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_SHALLOW_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_CEILING_DIRECTORIES GIT_SUPER_PREFIX GIT_TEMPLATE_DIR XDG_CONFIG_HOME || exit 1
unset GIT_DEFAULT_HASH GIT_AUTHOR_DATE GIT_COMMITTER_DATE || exit 1

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
entry="$(awk '$0 == "      - id: comment-gates-push" { g = 1 } g && /^        pass_filenames:/ { exit } f { sub(/^ +/, ""); printf "%s ", $0 } g && /^        entry: >-$/ { f = 1 }' .pre-commit-config.yaml)"
[ -n "$entry" ] || fail "no comment-gates-push entry at this ref"

. scripts/lib/prim.sh || fail "cannot load scripts/lib/prim.sh"
work="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$work"' EXIT
export HOME="$work" GIT_AUTHOR_NAME=e GIT_AUTHOR_EMAIL=e GIT_COMMITTER_NAME=e GIT_COMMITTER_EMAIL=e
git init --quiet "$work/repo" || fail "git init failed"
mkdir -p "$work/repo/scripts" || fail "cannot make the scratch tree"
cp -R scripts/lint "$work/repo/scripts/" || fail "cannot copy the lint scripts"
cd "$work/repo" || fail "no scratch repo"
git add -A || fail "cannot stage the scratch repo"
git commit --quiet -m seed || fail "cannot seed the scratch repo"
git update-ref refs/remotes/origin/main HEAD || fail "cannot set origin/main"
orphan="$(git commit-tree "$(git rev-parse 'HEAD^{tree}')" -m orphan)" || fail "cannot make a parentless commit"

echo "1. comment-gates-push, parentless commit bound for refs/heads/graph-data"
ref="refs/heads/graph-data"
PRE_COMMIT_TO_REF="$orphan" PRE_COMMIT_REMOTE_BRANCH="$ref" bash -c "$entry" 2>&1
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the gate refused the parentless graph-data commit"

cd "$src" || fail "no checkout"
echo "2. the publish suite"
out="$(bash scripts/graphify/test-publish-graph-channel.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(comment-gates-push|  FAIL|  PASS: a (parentless|parent check|tip that|ceiling|ticket|new code|clean|shallow|replacement)|  PASS: unrelated history|  PASS: the shallow|passed:)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the publish suite failed"
grep -q '^  PASS: a parentless tip bound for graph-data passes$' <<< "$out" || fail "the gate rows did not run"
echo "EVIDENCE-CLAIM holds"
