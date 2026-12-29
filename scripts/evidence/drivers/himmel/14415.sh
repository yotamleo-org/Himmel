#!/usr/bin/env bash
# evidence: A CI run starts each test file once, except the listed ones, and a second starter turns the lint step red and names both (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/ci/check-double-start.py::is started twice
# not-shown: the workflow run on GitHub itself, whose uploaded lists show each file once and its runner seconds
# not-shown: macOS, where the setting is absent and every shell test runs as before
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/14415.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

# shellcheck source=/dev/null
. scripts/lib/git-clean.sh || fail "no git cleaner"
git_env_scrub || fail "the git environment cannot be cleared"

plan() { env "$@" HIMMEL_RUNTIME_PREFLIGHT=0 bash scripts/ci/run-shell-tests.sh --list scripts/state 2>&1; }
with="$(plan HIMMEL_JS_JOBS_RUN=1)" || fail "the run with the JS jobs could not be planned"
without="$(plan -u HIMMEL_JS_JOBS_RUN)" || fail "the run without them could not be planned"
left="$(grep -c '^\[SKIP\] .*a JS job of this run' <<<"$with")"
back="$(grep -cE '^\[RUN \] .*/test-state-core\.sh$' <<<"$without")"
echo "shards beside the JS jobs leave out $left state tests; without the setting test-state-core.sh runs $back time(s)"
[ "$left" -ge 1 ] && [ "$back" -eq 1 ] || fail "the shards do not leave out the repeats only where the JS jobs run"

mkdir "$w/tree" || fail "no folder for the copy"
(set -o pipefail; tar -cf - --exclude=./.git . | tar -xf - -C "$w/tree") || fail "no copy of the tree"
git -c init.defaultBranch=main init -q "$w/tree" || fail "no stand-in repository"
python3 scripts/ci/check-double-start.py "$w/tree" || fail "this tree starts a test file twice, or there is no check"
printf '  planted:\n    steps:\n      - run: node --test scripts/qa/snapshot.test.mjs\n' >>"$w/tree/.github/workflows/ci.yml"
said="$(python3 scripts/ci/check-double-start.py "$w/tree" 2>&1)"
rc=$?
echo "$said"
echo "with a planted second caller the check ended with $rc"
both='scripts/qa/snapshot.test.mjs is started twice in one CI run, by other-js-suites and planted$'
if [ "$rc" -ne 1 ] || ! grep -q "$both" <<<"$said"; then
    fail "a second starter did not turn the check red with both names"
fi

echo "EVIDENCE-CLAIM holds"
