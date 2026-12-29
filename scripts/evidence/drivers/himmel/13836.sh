#!/usr/bin/env bash
# evidence: The twenty removed files are gone, the suite list and the lists of test starts stay true without them, and pstack is at the version its own test pins (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: marketplace/plugins/pstack/.claude-plugin/plugin.json::"version":
# not-shown: that the kept tests catch what the removed files caught, which the pull request shows with planted faults
# not-shown: the workflow run on GitHub itself
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

w="$(mktemp -d "${TMPDIR:?}/13836.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
# shellcheck source=/dev/null
. scripts/lib/git-clean.sh || fail "no git cleaner"
git_env_scrub || fail "the git environment cannot be cleared"

starters=(
    marketplace/plugins/pstack/test-vendor.sh
    scripts/cr/test-coderabbit-local.sh
    scripts/graphify/test-semantic-batch.sh
    scripts/handover/chief-kit/test-ask-question.sh
    scripts/handover/chief-kit/test-critic-policy.sh
    scripts/lib/test-user-scope-filter.sh
    scripts/qa/test-qa.sh
    scripts/state/test-import-work.sh
    scripts/state/test-state-go-pipeline.sh
    scripts/state/test-state-ledger.sh
    scripts/state/test-state-rows.sh
)
there=0
for file in "${starters[@]}"; do [ ! -e "$file" ] || there=$((there + 1)); done
for n in 11048 11748 12136 13427 13777 13779 13823 13922 8430; do
    [ ! -e "scripts/evidence/drivers/himmel/$n.sh" ] || there=$((there + 1))
done

list="$(HIMMEL_JS_JOBS_RUN=1 HIMMEL_RUNTIME_PREFLIGHT=0 bash scripts/ci/run-shell-tests.sh --list . 2>&1)" || fail "the suite list could not be made"
named() { grep -cE "^\[[A-Z ]+\] (\./)?$1( |$)" <<<"$list"; }
listed=0
for suite in "${starters[@]}"; do
    [ "$(named "$suite")" -eq 0 ] || listed=$((listed + 1))
done
kept="$(named scripts/state/test-state-core.sh)"

mkdir "$w/tree" || fail "no folder for the copy"
(set -o pipefail; tar -cf - --exclude=./.git . | tar -xf - -C "$w/tree") || fail "no copy of the tree"
git -c init.defaultBranch=main init -q "$w/tree" || fail "no stand-in repository"
python3 scripts/ci/check-double-start.py "$w/tree" || fail "a list of test starts is not true of this tree"

rows="$(grep -hv '^#' scripts/ci/run-by-js-job.txt scripts/ci/double-start-allow.txt)" || fail "a list of test starts cannot be read"
named_rows=0
for suite in "${starters[@]}"; do
    ! grep -qF "$suite" <<<"$rows" || named_rows=$((named_rows + 1))
done

echo "removed test starters still named in the two lists of test starts: $named_rows of 11"
echo "removed files still in the tree: $there of 20"
echo "removed test starters still named in the suite list: $listed of 11"
echo "a state test that stays, test-state-core.sh, is named $kept time(s)"
[ "$kept" -eq 1 ] || fail "the suite list lost a test that stays"
[ "$there" -eq 0 ] && [ "$listed" -eq 0 ] && [ "$named_rows" -eq 0 ] || fail "removed files are still there or still listed"

version="$(sed -n 's/^ *"version": *"\([0-9.]*\)".*/\1/p' marketplace/plugins/pstack/.claude-plugin/plugin.json)"
[ -n "$version" ] || fail "pstack names no version"
pinned="$(grep -cF "release-managed version $version'" scripts/lanes/tests/pstack-plugin.test.mjs)"
echo "pstack version $version is pinned by its test $pinned time(s)"
[ "$pinned" -eq 1 ] || fail "pstack is not at the version its test pins"

echo "EVIDENCE-CLAIM holds"
