#!/usr/bin/env bash
# evidence: a push that reaches a skip-listed suite and a CI-only suite certifies, and a failing suite is still refused with no certificate
# verify: refactor
# mutate: scripts/cr/pr-check-prepublish.sh::if [ -n "$reason" ]; then::+2
# not-shown: hosted CI, live critics, the network and a selection of production size. The fixture runs three small suites. (https://docs.github.com/en/actions)
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w" SUITE_LOCK=0 HOME="$w/home" PATH="$w/bin:$PATH" TRACKER=jira JIRA_PROJECT_KEY="HIMMEL"
ticket=$JIRA_PROJECT_KEY-1
. scripts/lib/ticket-status.sh || exit 2
unset TICKET_STATUS_STATE_DIR
mirror=$(ts_state_dir)/jira-mirror/$JIRA_PROJECT_KEY
mkdir -p "$mirror" "$w/bin" "$w/base"
printf '## Proof\nRun the test suite.\n' > "$mirror/$ticket.md"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/gh"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/pre-commit"
chmod +x "$w/bin/"*
cp -R scripts "$w/base/"
mkdir -p "$w/base/marketplace/plugins/himmel-ops/scripts"
cp marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$w/base/marketplace/plugins/himmel-ops/scripts/"
cp .pre-commit-config.yaml "$w/base/"
cd "$w/base" || exit 2
rm -f scripts/cr/coderabbit-local.mjs scripts/ci/final-check-scans.txt
echo 'echo "evidence: not required (exempt: fixture)"' > scripts/evidence/required.sh
find scripts -type f \( -name 'test-*.sh' -o -name '*.test.*' \) -delete
s=scripts
skipped=$s/test-plugin-test.sh
remote=$s/setup/test-remote-only.sh
quick=$s/cr/test-cr-guarded-closure.sh
printf '%s\n' '#!/usr/bin/env bash' 'test -f scripts/check-ci.sh' > "$skipped"
printf '%s\n' '#!/usr/bin/env bash' 'test -f scripts/check-ci.sh && printenv CI | grep -qx hosted' > "$remote"
printf '%s\n' '#!/usr/bin/env bash' 'test -f scripts/check-ci.sh' > "$quick"
printf '%s\t1\n' "$quick" > scripts/ci/suite-durations.tsv
mkdir -p templates packaging
touch templates/.keep packaging/.keep
git init -qb main
git add -f scripts marketplace templates packaging .pre-commit-config.yaml
git -c user.name=Fixture -c user.email=fixture commit -qm base
git clone -q --bare . "$w/origin"
git clone -q "$w/origin" "$w/work"
cd "$w/work" || exit 2
export HIMMEL_REPO="$PWD"
mkdir -p scripts/jira/dist
# shellcheck disable=SC2016
printf '%s\n' 'console.log(`NOT-CORE ${process.argv[process.argv.indexOf("--key") + 1]}`)' > scripts/jira/dist/index.js
git config user.name Fixture
git config user.email fixture
git checkout -qb topic
echo ':' >> scripts/check-ci.sh
echo "fix(setup): [$ticket] extend the CI check" > "$w/title"
printf '## User summary\nContributors can push a runner change.\n\n## Release note\n- changed: the runner does one more step.\n\n## Ticket coverage\n- Extend the runner: done\n\nRED -> GREEN: the change certifies.\n' > "$w/body"
git commit -qam "$(cat "$w/title")" -m $'Platforms tested: Linux\nSecurity reviewed: manual'
ledger() {
    local head
    head=$(git rev-parse HEAD)
    bash scripts/cr/ledger-append.sh avail --branch topic --head "$head" --model fixture --status ok
    bash scripts/cr/ledger-append.sh comments --branch topic --head "$head" --status ok --count 0
    bash scripts/cr/ledger-append.sh blast --branch topic --head "$head" --status ran
}
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cert=.git/cr-prepublish/topic
certify() { bash scripts/cr/pr-check-prepublish.sh check --title-file "$w/title" --body-file "$w/body" > "$w/check" 2>&1; }
ledger
certify || fail "a skipped suite or a CI-only suite blocked certification"
grep -q "^SUITE $skipped = SKIP ." "$w/check" || fail "the skip has no recorded reason"
[ -f "$cert" ] || fail "no certificate"
grep -q 'FAST-LOCAL SELECTION FULL' "$w/check" || fail "the selection was not full"
grep -q '3 impacted, 0 without a verdict, 1 to CI' "$w/check" || fail "the CI-only suite was not left to CI"
echo "Skip-listed, CI-only and quick suites certified"
printf '%s\n' 'exit 1' >> "$quick"
git commit -qam "fix(setup): [$ticket] break the quick suite"
ledger
if certify; then fail "a failing suite was certified"; fi
grep -q "no pass for $quick" "$w/check" || fail "the failing suite was not the refusal"
[ ! -e "$cert" ] || fail "a failing suite left a certificate"
echo "Failing suite refused with no certificate"
echo "EVIDENCE-CLAIM holds"
