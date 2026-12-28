#!/usr/bin/env bash
# evidence: The unused poller and Node helpers and their tests are gone. The shell result helper reads the chief waiter's rules and its tests pass.
# not-shown: Calls from outside this checkout, dynamically constructed names and live PR polling.
# verify: fix
# mutate: scripts/lib/result.sh::RESULT_OUT="$_out"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

names='pr-poll-healthy\.sh|(^|[^[:alnum:]_-])result(\.test)?\.mjs'
hits=$(grep -rlE --exclude-dir=.git --exclude-dir=node_modules --include='*.sh' --include='*.py' --include='*.go' \
    --include='*.ps1' --include='*.yml' --include='*.yaml' --include='*.js' --include='*.mjs' \
    --include='*.cjs' --include='*.ts' --include='*.tsx' --include='*.jsx' "$names" .) ||
    [ "$?" = 1 ] || fail "caller search failed"
while IFS= read -r path; do
    case "$path" in
        ''|./scripts/evidence/drivers/himmel/14075.sh) ;;
        ./scripts/lib/pr-poll-healthy.sh|./scripts/lib/result.mjs) ;;
        ./scripts/lib/test-pr-poll-healthy.sh|./scripts/lib/result.test.mjs|./scripts/lib/test-result.sh) ;;
        ./scripts/lib/result.sh)
            grep -v '^#' "$path" | grep -Eq "$names" && fail "shell helper still loads a retired file" ;;
        *) fail "unexpected reference in $path" ;;
    esac
done <<<"$hits"
echo "No literal production callers in the checked sources"

# shellcheck source=scripts/lib/result.sh
. scripts/lib/result.sh || fail "cannot read result.sh"
require_ok waiter bash "$PWD/scripts/handover/chief-kit/chief-wait.sh" --rules || fail "waiter failed"
[[ "$RESULT_OUT" == *$'prs\twhole!'* ]] || fail "missing PR wake rule"
echo "result.sh read the PR wake rule"

retired=no
for file in pr-poll-healthy.sh test-pr-poll-healthy.sh result.mjs result.test.mjs; do
    if [ -e "scripts/lib/$file" ] || [ -L "scripts/lib/$file" ]; then
        grep -Eq "$names" "scripts/lib/$file" || fail "unrecognized file at $file"
        echo "Still present: $file"
        retired=yes
    fi
done
if [ "$retired" = yes ]; then fail "retired files remain"; fi
[[ "$hits" != *"./scripts/lib/test-result.sh"* && "$hits" != *"./scripts/lib/result.sh"* ]] || fail "Node references remain"
bash scripts/lib/test-result.sh || fail "shell result tests failed"
echo "EVIDENCE-CLAIM holds"
