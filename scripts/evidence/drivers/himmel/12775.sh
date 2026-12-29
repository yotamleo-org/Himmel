#!/usr/bin/env bash
# evidence: a clean test edit pushes without a marker, but a stale or incomplete certificate, an uncertified second push and an unreviewed PR are refused
# verify: refactor
# mutate: scripts/cr/pr-check-prepublish.sh::die "need a clean feature branch"
# not-shown: hosted CI, live critics, the optional local CodeRabbit adapter and the network. The fixture runs a single test and uses system ShellCheck. (https://git-scm.com/docs/githooks)
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w" HOME="$w/home" PATH="$w/bin:$PATH" TRACKER=jira JIRA_PROJECT_KEY="HIMMEL"
ticket=$JIRA_PROJECT_KEY-1
. scripts/lib/ticket-status.sh || exit 2
unset TICKET_STATUS_STATE_DIR
mirror=$(ts_state_dir)/jira-mirror/$JIRA_PROJECT_KEY
mkdir -p "$mirror" "$w/bin" "$w/base"
printf '## Proof\nRun the test suite.\n' > "$mirror/$ticket.md"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/gh"
cat > "$w/bin/pre-commit" <<'SH'
#!/bin/sh
[ "$1 $2" = "run shellcheck" ] || exit 2
shellcheck scripts/setup/test-dedupe-plugin-installs.sh
SH
chmod +x "$w/bin/"*
cp -R scripts "$w/base/"
mkdir -p "$w/base/marketplace/plugins/himmel-ops/scripts"
cp marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$w/base/marketplace/plugins/himmel-ops/scripts/"
cp .pre-commit-config.yaml "$w/base/"
cd "$w/base" || exit 2
rm -f scripts/cr/coderabbit-local.mjs scripts/ci/final-check-scans.txt
find scripts -type f \( -name 'test-*.sh' -o -name '*.test.*' \) -delete
suite=scripts/setup/test-dedupe-plugin-installs.sh
printf '%s\n' '#!/usr/bin/env bash' 'jq -ne "[1] + [2] == [1,2]"' > "$suite"
git init -qb main
git add -f scripts marketplace .pre-commit-config.yaml
git -c user.name=Fixture -c user.email=fixture commit -qm base
git clone -q --bare . "$w/origin"
git -C "$w/origin" config receive.autogc false
git clone -q "$w/origin" "$w/work"
cd "$w/work" || exit 2
export HIMMEL_REPO="$PWD"
mkdir -p scripts/jira/dist
# shellcheck disable=SC2016
printf '%s\n' 'console.log(`NOT-CORE ${process.argv[process.argv.indexOf("--key") + 1]}`)' > scripts/jira/dist/index.js
mkdir -p templates packaging
git config user.name Fixture
git config user.email fixture
git checkout -qb topic
printf '%s\n' '#!/usr/bin/env bash' 'jq -ne "([1] + [2]) == [1,2]"' > "$suite"
echo "fix(setup): [$ticket] group the test expression" > "$w/title"
printf '## User summary\nContributors can run the corrected setup test locally.\n\n## Ticket coverage\n- Fix setup test: done\n\nRED -> GREEN: the corrected test passes.\n' > "$w/body"
git commit -qam "$(cat "$w/title")" -m $'Platforms tested: Linux\nSecurity reviewed: manual'
tip=$(git rev-parse HEAD)
bash scripts/cr/ledger-append.sh avail --branch topic --head "$tip" --model fixture --status ok
bash scripts/cr/ledger-append.sh comments --branch topic --head "$tip" --status ok --count 0
bash scripts/cr/ledger-append.sh blast --branch topic --head "$tip" --status ran
push_gate() {
    if [ ! -f "$tool" ]; then
        bash scripts/cr/impacted-suites.sh --fast-local "origin/main..$tip" > "$w/fast-local" 2>&1 || exit 2
    fi
    rc=0
    bash scripts/hooks/check-cr-before-push.sh origin "$w/origin" \
        <<< "refs/heads/topic $tip refs/heads/topic $1" > "$w/result" 2>&1 || rc=$?
}
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cert=.git/cr-prepublish/topic
tool=scripts/cr/pr-check-prepublish.sh
if [ -f "$tool" ]; then
    echo "Checking the one-line test correction"
    if ! bash "$tool" check --title-file "$w/title" --body-file "$w/body" > "$w/check" 2>&1; then
        tail -20 "$w/check"; fail "clean head failed"
    fi
    grep -E '^(PASS|SKIP) ' "$w/check"
fi
push_gate 0000000000000000000000000000000000000000
[ "$rc" = 0 ] && [ ! -e .git/cr-pending/topic ] || { tail -12 "$w/result"; fail "clean first push failed"; }
git push -q origin topic
echo "Clean first push accepted without a marker"
if [ -f "$tool" ]; then
    cp "$cert" "$w/good"
    sed "s/^head .*/head $(git rev-parse main)/" "$w/good" > "$cert"
    push_gate "$tip"
    [ "$rc" = 2 ] || fail "hook did not refuse"
    grep -q 'REFUSED stale-head' "$w/result" || fail "stale head accepted"
    echo "Stale head refused"
    sed '/^step suites /d' "$w/good" > "$cert"
    push_gate "$tip"
    [ "$rc" = 2 ] || fail "hook did not refuse"
    grep -q 'REFUSED invalid-format' "$w/result" || fail "missing suite step accepted"
    echo "Incomplete certificate refused"
    cp "$w/good" "$cert"
fi
old=$tip
# shellcheck disable=SC2016
printf '%s\n' 'ca''t "$1"' > unsafe.sh
git add unsafe.sh
git commit -qm "fix: [$ticket] read input"
tip=$(git rev-parse HEAD)
push_gate "$old"
if [ "$rc" = 0 ]; then fail "the second push accepted an uncertified file read"; fi
[ "$rc" = 2 ] && [ ! -e .git/cr-pending/topic ] || fail "unexpected push result"
echo "Uncertified second push refused"
printf 'diff --git a/scripts/evidence/record.sh b/scripts/evidence/record.sh\n+x\n' > "$w/diff"
[ "$(bash scripts/cr/triviality-gate.sh < "$w/diff" 2> "$w/why")" = nontrivial ] || fail "trust path classified trivial"
grep -q trust-path "$w/why" || fail "trust path took the fast path"
echo "Trust edit kept on full review"
SKIP_CR=1 push_gate "$old"
[ "$rc" = 0 ] || fail "emergency push failed"
git push -q origin topic
echo "Testing the direct PR command"
rc=0
CLAUDE_PROJECT_DIR="$PWD" bash scripts/hooks/check-cr-marker-on-pr-create.sh \
    <<< '{"tool_name":"Bash","tool_input":{"command":"gh pr create"}}' > "$w/result" 2>&1 || rc=$?
[ "$rc" = 2 ] || fail "uncertified PR accepted"
grep -q prepublish "$w/result" || fail "uncertified PR accepted"
echo "PR creation refused after emergency push"
echo "EVIDENCE-CLAIM holds"
