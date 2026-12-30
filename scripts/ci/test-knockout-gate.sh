#!/usr/bin/env bash
# Regression suite for knockout-gate.sh. All commits and worktrees belong to
# throwaway repositories; the optional script path is the RED control.
# shellcheck disable=SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="${1:-$ROOT/scripts/ci/knockout-gate.sh}"
T="$(mktemp -d "${TMPDIR:-/tmp}/knockout-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" GIT_CONFIG_GLOBAL="$T/home/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
mkdir -p "$HOME"
fails=0
rows=0
bad() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
ok() { printf 'ok - %s\n' "$1"; }
w() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }
commit() { git add -A && git -c core.hooksPath=/dev/null commit -qm "$1"; }
new_repo() {
    rows=$((rows + 1))
    R="$T/repo-$rows"
    git init -q "$R" || exit 1
    cd "$R" || exit 1
    git config user.name test
    git config user.email test@example.invalid
    git config commit.gpgsign false
    mkdir -p scripts/cr .github/workflows
    cp "$ROOT/scripts/cr/impacted-suites.sh" "$ROOT/scripts/cr/anchor-handoff.sh" scripts/cr/ || exit 1
    cp "$ROOT/.github/workflows/ci.yml" .github/workflows/ci.yml || exit 1
    w value.txt broken
    commit base || exit 1
    BASE=$(git rev-parse HEAD)
    mkdir -p "$R/tmp"
}
verdict() {
    local name="$1" want="$2" reason="$3" rc=0 before after
    before=$(git status --porcelain --untracked-files=no)
    TMPDIR="$R/tmp" bash "$GATE" "$BASE..HEAD" > "$R/output" 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ] && grep -Fq -- "$reason" "$R/output"; then
        ok "$name: exit $want ($reason)"
    else
        bad "$name: expected exit $want ($reason), got $rc: $(< "$R/output")"
    fi
    after=$(git status --porcelain --untracked-files=no)
    if [ "$before" = "$after" ] && [ "$(< value.txt)" = "${VALUE:-fixed}" ]; then
        ok "$name: real checkout unchanged"
    else
        bad "$name: real checkout changed"
    fi
    if [ -z "$(find "$R/tmp" -mindepth 1 -print)" ] && [ "$(git worktree list --porcelain | grep -c '^worktree ')" -eq 1 ]; then
        ok "$name: scratch directory and worktree removed"
    else
        bad "$name: scratch directory or worktree leaked"
    fi
}

new_repo
w value.txt fixed
w test-value.sh 'exit 0 # value.txt is deliberately not tested'
commit vacuous
verdict vacuous 1 'verdict cannot-fail'

new_repo
w value.txt fixed
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit genuine
verdict genuine-fix 0 'verdict can-fail'

new_repo
w value.txt fixed
commit uncovered
verdict zero-suites 1 no-suites

new_repo
w test-only.sh 'exit 0'
commit tests-only
VALUE=broken verdict test-only 3 not-applicable

new_repo
w value.txt fixed
w added.txt present
w test-added.sh '[ -f added.txt ]'
commit added
verdict added-file 0 detected

new_repo
w obsolete.txt present
commit with-obsolete
BASE=$(git rev-parse HEAD)
w value.txt fixed
rm obsolete.txt
w test-deleted.sh '[ ! -f obsolete.txt ]'
commit deleted
verdict deleted-file 0 detected

new_repo
w value.txt fixed
w scripts/hooks/value.test.mjs 'import { readFileSync } from "node:fs";
import { strict as assert } from "node:assert";
import { test } from "node:test";
test("fix", () => assert.equal(readFileSync("value.txt", "utf8").trim(), "fixed"));'
commit node-suite
verdict real-ci-node-runner 0 detected

new_repo
w value.txt fixed
w test-already-red.sh 'exit 1 # value.txt'
commit already-red
verdict already-red 4 baseline-red

new_repo
w value.txt fixed
w test-a-red.sh 'exit 1 # value.txt'
w test-b-value.sh '[ "$(cat value.txt)" = fixed ]'
commit red-and-genuine
verdict red-suite-set-aside 0 'verdict can-fail'

new_repo
w value.txt fixed
w test-a-red.sh 'exit 1 # value.txt'
w test-b-vacuous.sh 'exit 0 # value.txt'
commit red-and-vacuous
verdict red-suite-blocks-cannot-fail 4 'verdict none'

new_repo
w value.txt fixed
w test-a-build.sh 'touch built; exit 1 # value.txt'
w test-b-needs-build.sh '[ -f built ] # value.txt'
commit red-builder
verdict red-suite-still-builds 4 'verdict none'

new_repo
w value.txt fixed
w scripts/unmapped/value.test.mjs '// value.txt'
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit unmapped-and-genuine
verdict unmapped-suite-set-aside 0 'not-judged runner-unmapped scripts/unmapped/value.test.mjs'

new_repo
w value.txt fixed
w scripts/hooks/runtime.test.mjs 'import "./missing-runtime.mjs"; // value.txt'
commit missing-runtime
verdict missing-runtime 4 baseline-red

new_repo
w __tests__/expected.txt broken
commit root-fixture-base
BASE=$(git rev-parse HEAD)
w value.txt fixed
w __tests__/expected.txt fixed
w __tests__/test-root.sh '[ "$(cat value.txt)" = "$(cat __tests__/expected.txt)" ]'
commit root-tests
verdict root-tests 0 detected

new_repo
w value.txt fixed
w test-signal.sh "p=\$PPID
seen=0
while [ \"\$p\" -gt 1 ]; do
    case \"\$(ps -o args= -p \"\$p\")\" in
        'bash $GATE '*) seen=1; pids=\"\$p \$pids\" ;;
        *) [ \"\$seen\" -eq 1 ] && break ;;
    esac
    p=\$(ps -o ppid= -p \"\$p\" | tr -d ' ')
done
kill -TERM \$pids
exit 0 # value.txt"
commit interrupted
verdict interrupt 143 'changed value.txt'

new_repo
w value.txt fixed
w test-hang.sh '[ "$(cat value.txt)" = fixed ] || sleep 60'
commit knockout-hang
start=$SECONDS
SUITE_TIMEOUT=2 verdict knockout-hang 0 detected
if [ $((SECONDS - start)) -lt 30 ]; then ok 'knockout-hang: gate returned within the deadline'; else bad 'knockout-hang: gate outlived the deadline'; fi

new_repo
w value.txt fixed
w test-baseline-hang.sh 'sleep 60 # value.txt'
commit baseline-hang
start=$SECONDS
SUITE_TIMEOUT=2 verdict baseline-hang 4 baseline-red
if [ $((SECONDS - start)) -lt 30 ]; then ok 'baseline-hang: gate returned within the deadline'; else bad 'baseline-hang: gate outlived the deadline'; fi

mkdir -p "$T/stubs"
w "$T/stubs/npm" '#!/usr/bin/env bash
case " $* " in *" ci "*"--ignore-scripts"*) ;; *) exit 97 ;; esac
[ -z "${KO_NPM_FAIL:-}" ] || exit 1
mkdir -p node_modules/.bin
printf "#!/usr/bin/env bash\n[ \"\$(cat ../../value.txt)\" = fixed ]\n" > node_modules/.bin/vitest
chmod +x node_modules/.bin/vitest'
w "$T/stubs/npx" '#!/usr/bin/env bash
echo "bare npx: the suite must run the installed binary" >&2; exit 99'
chmod +x "$T/stubs/npm" "$T/stubs/npx"

new_repo
w scripts/jira/package.json '{"name":"j"}'
w scripts/jira/package-lock.json '{"lockfileVersion":3}'
commit js-base
BASE=$(git rev-parse HEAD)
w value.txt fixed
w scripts/jira/value.test.ts '// value.txt'
commit js-deps
PATH="$T/stubs:$PATH" verdict js-suite-deps 0 detected

new_repo
w scripts/jira/package.json '{"name":"j"}'
w scripts/jira/package-lock.json '{"lockfileVersion":3}'
commit js-base
BASE=$(git rev-parse HEAD)
w value.txt fixed
w scripts/jira/value.test.ts '// value.txt'
commit js-install-fails
KO_NPM_FAIL=1 PATH="$T/stubs:$PATH" verdict js-install-fails 4 deps-install-failed

new_repo
w value.txt fixed
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit zero-cap
SUITE_TIMEOUT=00 verdict zero-cap 1 'bad SUITE_TIMEOUT'

new_repo
w value.txt fixed
w test-a-drain.sh 'cat > /dev/null # value.txt'
w test-b-value.sh '[ "$(cat value.txt)" = fixed ]'
commit stdin-drain
verdict stdin-closed 0 detected

mkdir -p "$T/tstub"
w "$T/tstub/timeout" "#!/usr/bin/env bash
if [ -n \"\${KO_ALWAYS:-}\" ] || [ \"\$(cat value.txt)\" != fixed ]; then exit \"\$KO_RC\"; fi
exec $(command -v timeout) \"\$@\""
chmod +x "$T/tstub/timeout"
for code in 125 126 127; do
    new_repo
    w value.txt fixed
    w test-value.sh '[ "$(cat value.txt)" = fixed ]'
    commit "runner-$code"
    KO_RC=$code PATH="$T/tstub:$PATH" verdict "knockout-exit-$code" 1 "runner-unavailable"
done
new_repo
w value.txt fixed
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit baseline-runner-125
KO_ALWAYS=1 KO_RC=125 PATH="$T/tstub:$PATH" verdict baseline-exit-125 4 "baseline-red"

new_repo
w value.txt fixed
w test-a-tool.sh 'no-such-program-here # value.txt'
w test-b-value.sh '[ "$(cat value.txt)" = fixed ]'
commit missing-tool
verdict missing-tool-set-aside 0 'verdict can-fail'

new_repo
w value.txt fixed
w test-hang.sh '[ "$(cat value.txt)" = fixed ] || sleep 60'
commit per-suite-cap
start=$SECONDS
SUITE_TIMEOUT=60 SUITE_TIMEOUTS="test-hang.sh=2" verdict per-suite-cap 0 detected
if [ $((SECONDS - start)) -lt 30 ]; then ok 'per-suite-cap: override applied'; else bad 'per-suite-cap: global cap used'; fi

new_repo
w value.txt fixed
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit bad-per-suite-cap
SUITE_TIMEOUTS="test-value.sh=0" verdict bad-per-suite-cap 1 'bad SUITE_TIMEOUTS'

new_repo
w value.txt fixed
w test-value.sh '[ "$(cat value.txt)" = fixed ]'
commit nameless-per-suite-cap
SUITE_TIMEOUTS="2" verdict nameless-per-suite-cap 1 'bad SUITE_TIMEOUTS'

new_repo
w value.txt fixed
w test-leftover.sh "(for i in \$(seq 600); do echo leftover-noise >&2; sleep 0.1; done) &
echo \$! >> '$T/leftover.pids'
[ \"\$(cat value.txt)\" = fixed ]"
commit leftover
verdict leftover-writer 0 'verdict can-fail'
alive=0
while IFS= read -r pid; do
    if kill -0 "$pid" 2>/dev/null; then alive=$((alive + 1)); kill "$pid" 2>/dev/null; fi
done < "$T/leftover.pids"
if [ "$(wc -l < "$T/leftover.pids")" -eq 2 ] && [ "$alive" -eq 0 ]; then
    ok 'leftover-writer: ended with its suite'
else
    bad "leftover-writer: $alive left running"
fi

new_repo
w value.txt fixed
w test-flood.sh 'head -c 3000000 /dev/zero | tr "\0" x
head -c 3000000 /dev/zero | tr "\0" y >&2
echo; echo flood-last-line
[ "$(cat value.txt)" = fixed ]'
commit flood
verdict flood-red-stays-red 0 'verdict can-fail'
if grep -q 'output cut: stdout of test-flood.sh' "$R/output" && grep -q 'output cut: stderr of test-flood.sh' "$R/output" &&
    grep -q '^flood-last-line' "$R/output" && [ "$(wc -c < "$R/output")" -lt 5000000 ]; then
    ok 'flood: output cut, last line kept'
else
    bad "flood: output not cut as expected ($(wc -c < "$R/output") bytes)"
fi

rc=0
bash "$GATE" > "$T/usage" 2>&1 || rc=$?
if [ "$rc" -eq 2 ]; then ok 'usage: exit 2'; else bad "usage: expected 2, got $rc"; fi
CI="$ROOT/scripts/ci/knockout-ci.sh"
ci_verdict() {
    local name="$1" want="$2" reason="$3" rc=0; shift 3
    TMPDIR="$R/tmp" bash "$CI" "$@" "$BASE..HEAD" > "$R/output" 2>&1 || rc=$?
    if [ "$rc" -eq "$want" ] && grep -Fq -- "$reason" "$R/output"; then
        ok "$name: exit $want ($reason)"
    else
        bad "$name: expected exit $want ($reason), got $rc: $(< "$R/output")"
    fi
}
new_repo
w value.txt fixed
w test-value.sh 'exit 0 # value.txt is deliberately not tested'
commit ci-vacuous
ci_verdict ci-vacuous 1 all-green
ci_verdict ci-vacuous-record 1 '::notice title=knockout verdict::verdict=cannot-fail tests=yes exit=1'
ci_verdict ci-vacuous-report 0 '::warning title=knockout gate::' --warn
new_repo
w value.txt fixed
w test-hang.sh '[ "$(cat value.txt)" = fixed ] || sleep 60'
commit ci-over-budget
KNOCKOUT_BUDGET=3 ci_verdict ci-over-budget 0 'exit 124' --warn
KNOCKOUT_BUDGET=3 ci_verdict ci-over-budget-record 0 'verdict=none tests=yes exit=124' --warn
new_repo
w value.txt fixed
commit ci-usage
ci_verdict ci-usage 2 'usage: knockout-ci.sh' --warn extra
new_repo
w test-only.sh 'exit 0'
commit ci-test-only
ci_verdict ci-test-only 0 not-applicable
WF="$ROOT/.github/workflows/knockout-gate.yml"
if grep -Fq 'bash scripts/ci/knockout-ci.sh --warn "$commit^..$commit"' "$WF" && grep -Eq '^  schedule:' "$WF"; then
    ok 'ci-workflow: the nightly job runs knockout-ci.sh on each change'
else
    bad 'ci-workflow: knockout-gate.yml does not run knockout-ci.sh every night'
fi
if grep -Fq pull_request "$WF"; then
    bad 'ci-workflow: knockout-gate.yml runs on pull requests'
else
    ok 'ci-workflow: no pull request waits for the gate'
fi
printf '%s cases; %s failed\n' "$rows" "$fails"
[ "$fails" -eq 0 ]
