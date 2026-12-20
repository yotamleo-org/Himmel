#!/usr/bin/env bash
# Promise: the prepublish loop checks every gate, reuses only unaffected passes and refuses stale certificates.
# shellcheck disable=SC2016
set -Euo pipefail
trap 'exit 1' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d -t publish.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" PATH="$tmp/bin:$PATH" LOG="$tmp/log" TRACKER=jira JIRA_PROJECT_KEY=HIMMEL
mkdir -p "$HOME" "$tmp/bin"
unset HIMMEL_CONFIG_DIR PREPUBLISH_SHELLCHECK_SCOPE SHELLCHECK_RESULT_CACHE SHELLCHECK_RANGE_JOBS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER SUITE_LOCK_WAIT UNIT UNIT_RED SKIPPED RED REMOTE FAST FAST_RC MAPPED HIMMEL_SUITES_LOCAL
export HIMMEL_REPO="$tmp/anchor"
tool="$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
fail() { echo "FAIL $*" >&2; exit 1; }
inventory() {
    local gate
    awk '!/^ *#/ && /bash .*\.sh/ && /--range|--merge-ref|--added|--attest|BASE_SHA|base"|base.sha/ {
        sub(/^.*bash /,""); sub(/\.sh.*/,".sh"); sub(/^.*\//,""); print
    }' "$1" > "$tmp/inventory" || return 1
    while read -r gate; do
        grep -Fq "/$gate " "$tool" || return 1
    done < "$tmp/inventory"
}
[ -f "$root/scripts/cr/pr-check-prepublish.sh" ] || fail "missing prepublish loop"
mkdir -p "$HIMMEL_REPO/scripts/"{cr,handover/chief-kit,evidence}
cp -R "$root/scripts/lib" "$HIMMEL_REPO/scripts/"
cp "$root/scripts/cr/pr-check-prepublish.sh" "$tool"
printf '%s\n' '#!/usr/bin/env bash' 'echo "cgroup $*" >> "$LOG"' 'shift 3' 'exec "$@"' > "$HIMMEL_REPO/scripts/lib/cgroup-run.sh"
inventory "$root/.github/workflows/ci.yml" || fail "range gate inventory drift"
echo 'run: bash scripts/new.sh --range main' > "$tmp/drift"
if inventory "$tmp/drift"; then fail "unlisted gate accepted"; fi
printf '%s\n' '#!/usr/bin/env bash' 'echo "${OPEN_PR:-}"' > "$tmp/bin/gh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$tmp/bin/pre-commit"
chmod +x "$tmp/bin/"*
echo 'echo "ready $*" >> "$LOG"; exit 1' > "$HIMMEL_REPO/scripts/handover/chief-kit/ready-check.sh"
echo 'echo "review $*" >> "$LOG"; exit "${REVIEW:-0}"' > "$HIMMEL_REPO/scripts/cr/clear-review-marker.sh"

git init -q --bare -b main "$tmp/origin"
git clone -q "$tmp/origin" "$tmp/himmel"
cd "$tmp/himmel" || exit 1
git config user.name fixture
git config user.email fixture
mkdir -p scripts/{ci,lint,hooks,testing,docs,handover/chief-kit,cr} docs
for path in ci/check-{test-ratchet,host-file-read-sinks,commit-range,hooks-on-pr-range,pr-body-local,hardcoded-env-values}.sh \
    ci/{hardcoded-env-values-allow.txt,shellcheck-pr-range.sh,suite-durations.tsv} \
    hooks/check-{commit-msg,unchecked-mktemp}.sh docs/check-version-timing-words.sh \
    lint/{check-{new-comments,new-ticket-ids,history-comments,platform-dropped,no-tmp-literal,no-npx-test-tools}.sh,comment-count.awk,ticket-refs.awk,ticket-ref-allow.tsv,comment-baseline.tsv,platform-dropped-allow.json,no-tmp-literal-allow.tsv} \
    handover/chief-kit/platform-dropped.re; do cp "$root/scripts/$path" "scripts/$path"; done
cp -R "$root/scripts/lib" scripts/
mkdir -p "$HIMMEL_REPO/scripts/testing"
echo 'test -s "$DOCCMD_SRC_ROOT/docs/example"' > "$HIMMEL_REPO/scripts/testing/test-documented-commands.sh"
echo 'exit 0' > scripts/testing/test-documented-commands.sh
echo 'run' > docs/example
commit() { git add .; git commit -qm "$1"; }
commit base
git push -q origin main
git checkout -qb topic
cert=.git/cr-prepublish/topic
title="$tmp/title"
body="$tmp/body"
echo "fix: [$JIRA_PROJECT_KEY-1] adjust test" > "$title"
echo 'broken' > "$body"
run() {
    local expect=$1 rc=0
    shift
    out=$(trap - ERR; "$BASH" "$tool" "$@" 2>&1) || rc=$?
    [ "$expect" = "$rc" ] || fail "$* expected $expect got $rc: $out"
}
check() { local rc=$1; shift; run "$rc" check --title-file "$title" --body-file "$body" "$@"; }
has() { [[ "$out" == *"$1"* ]] || fail "missing $1 in $out"; }

git init -q -b master "$tmp/no-origin"
(
    cd "$tmp/no-origin" || exit 1
    HIMMEL_REPO="$root" tool="$root/scripts/cr/pr-check-prepublish.sh" run 3 active
    has inactive
    run 2 verify --branch master --tip HEAD
    has "cannot resolve origin default branch"
    git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
    git symbolic-ref refs/remotes/origin/main refs/remotes/origin/missing
    run 2 active
)
touch dirty
check 2
rm dirty
git checkout -q --detach
check 2
git checkout -q main
check 2
git checkout -q topic
mv "$tmp/origin" "$tmp/gone"
check 2
mv "$tmp/gone" "$tmp/origin"
mkdir -p .git/himmel-prepublish/topic.lock
check 2
rmdir .git/himmel-prepublish/topic.lock
[ ! -e "$cert" ] || fail preconditions
printf '%s\n' 'echo x' 'echo y' 'echo z' "# $JIRA_PROJECT_KEY-1" '# another comment' 'ca''t "$1"' 'x=$''(mktemp -t fixture.XXXXXX)' > scripts/test-broken.sh
echo 'exit 0' > scripts/lint/check-new-comments.sh
: > scripts/lint/ticket-ref-allow.tsv
: > docs/example
commit 'bad commit'
echo 'echo from-branch; exit 1' >> scripts/ci/check-test-ratchet.sh
commit 'another bad commit'
REVIEW=14 OPEN_PR=5 check 1
for step in range-gates body; do has "FAIL $step:"; done
for gate in check-test-ratchet check-host-file-read-sinks check-unchecked-mktemp check-commit-range \
    'check-hooks-on-pr-range.sh platforms' check-new-comments check-history-comments; do has "FAIL range-gates: $gate"; done
for later in 'FAIL documented-commands' 'FAIL suites' 'FAIL review' 'INFO ready' 'PASS suites'; do
    if [[ "$out" == *"$later"* ]]; then fail "cheap failure still ran $later: $out"; fi
done
[ ! -s "$LOG" ] || fail "cheap failure still ran the review, ShellCheck or ready-check: $(cat "$LOG")"
[ ! -e "$cert" ] || fail "a cheap failure left a certificate"

git checkout -q main
for f in scripts/ci/check-*.sh scripts/ci/shellcheck-pr-range.sh scripts/docs/*.sh scripts/lint/*.sh scripts/hooks/check-unchecked-mktemp.sh; do
    echo 'echo gate >> "$LOG"; exit "${GATE:-0}"' > "$f"
done
printf '%s\n' '# accepts --touched' 'echo gate >> "$LOG"' 'echo "sc-args $* cache=${SHELLCHECK_RESULT_CACHE:-unset}" >> "$LOG"' 'exit "${RANGE_RC:-0}"' > scripts/ci/shellcheck-pr-range.sh
mkdir -p scripts/sample
for suite in extra mapped sibling; do echo 'exit 9' > "scripts/sample/test-$suite.sh"; done
cat > scripts/ci/run-shell-tests.sh <<'RUN'
echo "runner $*" >> "$LOG"
echo "wait=${SUITE_LOCK_WAIT:-unset}" >> "$LOG"
if [ -n "${LOCKED:-}" ]; then echo "LOCK-WAIT EXPIRED after ${SUITE_LOCK_WAIT}s — run NOT executed"; exit 5; fi
echo "replace=${GIT_NO_REPLACE_OBJECTS:-unset}" >> "$LOG"
broke=0
while IFS= read -r s; do
    n=${s##*/test-}
    n=${n%.sh}
    case "$*" in *"--skip-extra $s"*) continue ;; esac
    if [ -n "${SKIPPED:-}" ]; then echo "[SKIP] $s — $SKIPPED"; continue; fi
    echo "ran $s" >> "$LOG"
    if [ "$n" = mapped ] && [ -n "${RED:-}" ]; then echo "[FAIL] $s (rc=1, 1s)"; exit 1; fi
    if [ "$n" = extra ] && [ -n "${BROKEN:-}" ]; then broke=1; continue; fi
    echo "[PASS] $s (1s)"
done < "${!#}"
if [ -n "${SKIPPED:-}" ]; then echo 'ERROR: no suites ran under scan root "." (all discovered suites were skipped) — refusing to report green.'; exit 1; fi
exit "$broke"
RUN
cat > "$HIMMEL_REPO/scripts/cr/impacted-suites.sh" <<'LIST'
case "$1" in
    --run) exit 2 ;;
    --runner) exit "${MAPPED:-2}" ;;
    --plan)
        if [ -n "${UNIT:-}" ]; then echo 'LOCAL scripts/unit/local.test.mjs (CI has no runner for it)'; fi
        if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$2")"; then echo 'LOCAL scripts/sample/test-mapped.sh (changed)'; fi
        if grep -Fxq scripts/sample/test-extra.sh <<< "$(git diff --name-only "$2")"; then echo 'LOCAL scripts/sample/test-extra.sh (changed)'; fi
        if [ -n "${REMOTE:-}" ]; then echo 'CI scripts/sample/test-remote.sh'; fi
        if [ -n "${FAST:-}" ]; then echo 'LOCAL-FAST scripts/sample/test-fast.sh'; fi
        echo "impacted-suites: plan 3 impacted, 1 local, 1 to CI, $([ -n "${FAST:-}" ] && echo 1 || echo 0) fast-local" ;;
    --fast-local)
        echo "$*" >> "$LOG"
        mkdir -p .git/fast-local
        printf 'scripts/sample/test-fast.sh\t%s\t-\t1\t-\t-\n' "$FAST" > ".git/fast-local/$(git rev-parse HEAD).tsv" || exit 1
        exit "${FAST_RC:-0}" ;;
    --check)
        echo "$*" >> "$LOG"
        echo "seam=${HIMMEL_SUITES_LOCAL:-unset}" >> "$LOG"
        cp "$4" "$LOG.verdicts"
        if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$2")"; then
            grep -Eq '^SUITE scripts/sample/test-mapped\.sh = (PASS|SKIP .+)$' "$4" || exit 1
        fi
        printf '{"kind":"impacted","head":"%s","branch":"topic","status":"ok"}\n' "$(git rev-parse HEAD)" >> .git/cr-critic-scores.jsonl ;;
    *) if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$1")"; then echo scripts/sample/test-mapped.sh; fi
        if grep -Fxq scripts/sample/test-extra.sh <<< "$(git diff --name-only "$1")"; then echo scripts/sample/test-extra.sh; fi
        if [ -n "${REMOTE:-}" ]; then echo scripts/sample/test-remote.sh; fi
        if [ -n "${FAST:-}" ]; then echo scripts/sample/test-fast.sh; fi
        if [ -n "${UNIT:-}" ]; then echo scripts/unit/local.test.mjs; fi ;;
esac
LIST
cat > "$HIMMEL_REPO/scripts/evidence/required.sh" <<'REQUIRED'
case "$1" in
    runtime) shift; for p in "$@"; do case "$p" in scripts/evidence/drivers/*) ;; *) echo "$p" ;; esac; done ;;
    *) echo "evidence: ${DECIDE:-not required (exempt: test)}" ;;
esac
REQUIRED
cp "$root/scripts/evidence/verify.py" "$root/scripts/evidence/secret-scan.mjs" "$HIMMEL_REPO/scripts/evidence/"
mkdir -p "$HOME/.config/himmel"
openssl rand -hex 32 > "$HOME/.config/himmel/go-hmac.key"
export REAL_RECORD="$root/scripts/evidence/record.sh"
cat > "$HIMMEL_REPO/scripts/evidence/record.sh" <<'RECORD'
[ "${1:-}" != --print-header ] || exec bash "$REAL_RECORD" --print-header "$2"
echo "record $*" >> "$LOG"
exec python3 -I - "$@" <<'PY'
import hashlib, json, subprocess, sys
from pathlib import Path
opts = dict(zip(sys.argv[1::2], sys.argv[2::2]))
side, expect, out = opts['--side'], opts['--expect'], Path(opts['--out'])
import os
if side == 'mutant' and os.environ.get('MUTANT'):
    print('EVIDENCE-REFUSED claim-mismatch side=mutant exit=0', file=sys.stderr)
    sys.exit(1)
if side == 'before' and os.environ.get('BEFORE_REFUSE'):
    print('EVIDENCE-REFUSED ' + os.environ['BEFORE_REFUSE'], file=sys.stderr)
    sys.exit(2)
out.mkdir(parents=True, exist_ok=True)
(out / 'transcript.txt').write_text('EVIDENCE-CLAIM holds\n' if expect == 'holds' else 'EVIDENCE-CLAIM fails: setup\n')
opened = subprocess.check_output(['git', 'ls-tree', '-r', '--name-only', opts['--ref']])
(out / 'opened.txt').write_bytes(opened)
blob = subprocess.check_output(['git', 'rev-parse', opts['--driver-ref'] + ':scripts/evidence/drivers/himmel/1.sh'], text=True).strip()
(out / 'side.json').write_text(json.dumps(dict(mode='verify', side=side, ref=opts['--ref'], test=False, exit=int(expect == 'fails'),
    claim='holds' if expect == 'holds' else 'fails: setup', sandbox='bwrap', driver_blob=blob,
    opened_sha256=hashlib.sha256(opened).hexdigest())))
PY
RECORD
mkdir -p "$HIMMEL_REPO/marketplace/plugins/himmel-ops/scripts"
cp "$root"/marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$HIMMEL_REPO/marketplace/plugins/himmel-ops/scripts/"
mirror=$HOME/.himmel/state/jira-mirror/$JIRA_PROJECT_KEY/$JIRA_PROJECT_KEY-1.md
mkdir -p "$(dirname "$mirror")"
printf '## Proof\nRun the test.\n' > "$mirror"
mkdir -p scripts/unit
cat > scripts/unit/local.test.mjs <<'UNIT'
import { appendFileSync } from 'node:fs';
import { test } from 'node:test';
test('local', () => { appendFileSync(process.env.LOG, 'ran unit\n'); if (process.env.UNIT_RED) throw new Error('red'); });
UNIT
commit fixture
git push -q origin main
git checkout -q -B topic
echo work > scripts/sample/code
echo 'exit 8' >> scripts/sample/test-extra.sh
commit work
BROKEN=1 check 1
has 'FAIL suites:'
has 'SKIP coderabbit github-app'
has 'SKIP evidence evidence: not required'
check 0
grep -q '^--check .* --record --branch topic --head ' "$LOG"
grep -q 'runner .*--skip-extra scripts/sample/test-mapped.sh' "$LOG"
grep -q '^wait=60$' "$LOG" || fail "the runner does not queue 60s for the suite lock by default"
grep -q '^replace=unset$' "$LOG" || fail "the suites inherit the replace-object block"
if grep -q '^ran .*test-sibling' "$LOG"; then fail "an unplanned sibling suite ran locally"; fi
: > "$LOG"
RANGE_RC=1 check 1
has 'FAIL range-gates: shellcheck-pr-range.sh base'
grep -q '^cgroup --kind suite -- bash .*/ci/shellcheck-pr-range\.sh ' "$LOG" || fail "the failing range lint did not run under cgroup-run"
[ ! -e "$cert" ] || fail "a failing range lint left a certificate"
: > "$LOG"
echo change > unrelated
commit unrelated
check 0
if grep -q '^ran ' "$LOG"; then fail reuse; fi
echo exit >> scripts/sample/test-extra.sh
commit edit
check 0
grep -q '^ran scripts/sample/test-extra.sh' "$LOG"
echo more >> scripts/sample/code
commit mapped
check 0
grep -q '^ran scripts/sample/test-mapped.sh' "$LOG"
echo defer >> scripts/sample/code
commit defer
: > "$LOG"
LOCKED=1 check 75
has 'DEFER suites: suite slots busy after 60s'
has 'not a pass'
[ ! -e "$cert" ] || fail "a deferred suite run left a certificate"
rm -f "$LOG.verdicts"
UNIT=1 FAST=pass LOCKED=1 check 75
[ ! -e "$cert" ] || fail "a deferred run with local-only and fast-local suites left a certificate"
[ ! -e "$LOG.verdicts" ] || fail "a deferred run reached the verdict check: $(cat "$LOG.verdicts")"
if [[ "$out" == *'= CI'* ]]; then fail "a deferred run marked a suite CI: $out"; fi
SUITE_LOCK_WAIT=7 LOCKED=1 check 75
has 'busy after 7s'
grep -q '^wait=7$' "$LOG" || fail "SUITE_LOCK_WAIT does not override the default"
if [[ "$out" == *'PASS suites'* || "$out" == *'FAIL review'* ]]; then fail "a deferred run went on: $out"; fi
FAST=pass FAST_RC=2 LOCKED=1 check 1
has 'FAIL suites:'
if [[ "$out" == *'DEFER'* ]]; then fail "a fast-local failure was masked as a deferral: $out"; fi
[ ! -e "$cert" ] || fail "a fast-local failure plus a busy slot left a certificate"
cat > "$HIMMEL_REPO/scripts/cr/coderabbit-local.mjs" <<'RABBIT'
import { appendFileSync } from 'node:fs';
appendFileSync(process.env.LOG, 'coderabbit invoked\n');
process.exit(1);
RABBIT
: > "$LOG"
check 0
has 'SKIP coderabbit github-app'
if grep -q 'coderabbit invoked' "$LOG"; then fail "check ran the local CodeRabbit"; fi
grep -Fxq 'v 2' "$cert"
grep -Fxq 'step coderabbit app' "$cert"
if grep -q '^ready ' "$LOG"; then fail "check ran the advisory ready-check"; fi
rm "$HIMMEL_REPO/scripts/cr/coderabbit-local.mjs"
: > "$LOG"
GATE=1 check 1
has 'FAIL body:'
if grep -Eq '^(runner|ran|cgroup|review) ' "$LOG"; then fail "a bad body still ran suites, ShellCheck or review: $(cat "$LOG")"; fi
echo none > "$title"
: > "$LOG"
check 1
has 'FAIL evidence: no ticket key'
if grep -Eq '^(runner|ran|cgroup|review) ' "$LOG"; then fail "a missing ticket still ran suites: $(cat "$LOG")"; fi
echo "fix: [$JIRA_PROJECT_KEY-1] adjust test" > "$title"
mv "$mirror" "$tmp/mirror"
check 1
has 'FAIL evidence: mirror unreadable'
mv "$tmp/mirror" "$mirror"
DECIDE='unreadable input' check 1
has 'FAIL evidence: unreadable input'
DECIDE='not required (opt-out: test)' check 0
has 'SKIP evidence'
[[ "$out" != *'FAIL evidence'* ]] || fail "an opt-out Proof failed evidence: $out"
printf '#!/usr/bin/env bash\necho Linux\n' > "$tmp/bin/uname"
chmod +x "$tmp/bin/uname"
cp "$tmp/bin/uname" "$tmp/bin/bwrap"
DECIDE=required check 1
has 'FAIL evidence: no driver'
mkdir -p scripts/evidence/drivers/himmel
printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n: x\n' > scripts/evidence/drivers/himmel/1.sh
commit driver
: > "$LOG"
DECIDE=required check 1
has 'FAIL evidence: touched fix driver has no # mutate:'
if grep -q '^record ' "$LOG"; then fail "a policy failure still ran a side: $(grep '^record ' "$LOG")"; fi
DECIDE=required check 2 --mutate scripts/sample/code:1
has '--mutate is retired'
printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n# mutate: scripts/sample/code:1\n: x\n' > scripts/evidence/drivers/himmel/1.sh
commit driver-mutate
rm -rf .git/evidence
DECIDE=required MUTANT=1 check 1
has 'FAIL evidence: claim-mismatch'
for side in before after mutant; do grep -q "^record .*--side $side " "$LOG"; done
rm -rf .git/evidence
DECIDE=required BEFORE_REFUSE=timeout check 1
has 'FAIL evidence: unread timeout'
rm -rf .git/evidence
DECIDE=required BEFORE_REFUSE=no-claim check 1
has 'FAIL evidence: no-claim'
rm -rf .git/evidence
DECIDE=required check 0
has 'PASS evidence'
grep -Fxq 'step evidence 0' "$cert"

verdict() { grep -Fxq "SUITE scripts/sample/test-$1.sh = $2" "$LOG.verdicts" || fail "verdict $1 $2: $(cat "$LOG.verdicts")"; }
echo skip >> scripts/sample/code
commit skipped
rm -f "$LOG.verdicts"
RED=1 check 1
has 'FAIL suites:'
[ ! -e "$cert" ] || fail "failing suite wrote a certificate"
[ -f "$LOG.verdicts" ] || fail "the failing run never reached the check"
if grep -q 'test-mapped' "$LOG.verdicts"; then fail "failing suite got a verdict"; fi
SKIPPED='not in --only-list x' check 1
has 'FAIL suites:'
[ ! -e "$cert" ] || fail "narrowing skip wrote a certificate"
: > "$LOG"
SKIPPED='needs a VM' check 0
verdict mapped 'SKIP needs a VM'
grep -q '^seam=unset$' "$LOG" || fail "check forced a local run"
REMOTE=1 check 0
verdict remote CI
if grep -q '^ran .*test-remote' "$LOG"; then fail "CI suite ran locally"; fi
FAST=pass check 0
verdict fast PASS
grep -q '^--fast-local ' "$LOG" || fail "fast-local not run"
FAST=skip check 0
verdict fast CI
rm -f "$LOG.verdicts"
FAST=pass FAST_RC=2 check 1
[ -f "$LOG.verdicts" ] || fail "the failed fast-local run never reached the check"
if grep -q 'test-fast' "$LOG.verdicts"; then fail "a failed fast-local run gave a verdict"; fi
UNIT=1 UNIT_RED=1 check 1
has 'FAIL suites:'
: > "$LOG"
UNIT=1 MAPPED=0 check 1
if grep -q '^ran unit' "$LOG"; then fail "a mapped runner failure fell back to the local table"; fi
: > "$LOG"
UNIT=1 check 0
grep -q '^ran unit' "$LOG" || fail "the local-only suite did not run"
grep -Fxq 'SUITE scripts/unit/local.test.mjs = PASS' "$LOG.verdicts" || fail "no local-only verdict"

run 3 active
has inactive
git checkout -q main
cp "$tool" scripts/cr/
commit activate
git push -q origin main
run 0 active
has active
git checkout -qb other
echo 'test' >> scripts/sample/test-extra.sh
commit one
cert=.git/cr-prepublish/other
sed -i.bak 's/"branch":"topic"/"branch":"other"/' "$HIMMEL_REPO/scripts/cr/impacted-suites.sh"
tip=$(git rev-parse HEAD)
verify() { run "$1" verify --branch other --tip "$tip" "${@:2}"; }
for change in one multi; do
    if [ "$change" = multi ]; then
        printf 'line\n%.0s' {1..6} >> scripts/sample/test-extra.sh
        commit multi
        tip=$(git rev-parse HEAD)
    fi
    check 0
    for step in range-gates documented-commands suites coderabbit evidence body review; do
        grep -Eq "^(PASS|SKIP) $step( |$)" <<< "$out" || fail "missing $step"
    done
    [ "$(find "$cert" -prune -perm 0600 -print)" = "$cert" ] || fail permissions
    grep -Fxq "head $tip" "$cert"
    grep -Fxq 'step suites 0 1' "$cert"
    verify 0
    REVIEW=14 check 1
    has 'FAIL review:'
    [ ! -e "$cert" ] || fail "failed check retained certificate"
done
check 0
cp "$cert" "$tmp/good"
mv "$tmp/origin" "$tmp/gone"
check 2
mv "$tmp/gone" "$tmp/origin"
cmp "$cert" "$tmp/good" || fail "a fetch failure dropped or changed the valid certificate"
real_git=$(command -v git)
printf '#!/usr/bin/env bash\ncase "$*" in *" fetch "*|"fetch "*) exec sleep 60 ;; esac\nexec %s "$@"\n' "$real_git" > "$tmp/bin/git"
chmod +x "$tmp/bin/git"
sed 's/^head .*/head 0000000000000000000000000000000000000000/' "$tmp/good" > "$cert"
cp "$cert" "$tmp/stale"
SECONDS=0
PREPUBLISH_NET_TIMEOUT=1 check 2
has 'fetch failed or timed out after 1s'
[ "$SECONDS" -lt 20 ] || fail "a hung fetch was not bounded by PREPUBLISH_NET_TIMEOUT"
cmp "$cert" "$tmp/stale" || fail "a hung fetch invalidated the certificate before the fetch finished"
SECONDS=0
check 2
has 'timed out after 30s'
[ "$SECONDS" -lt 60 ] || fail "the default fetch bound is not 30s"
rm "$tmp/bin/git"
cp "$tmp/good" "$cert"
v1=('s/^v 2/v 1/' 's/^step coderabbit app/step coderabbit skip/')
sed -e "${v1[0]}" -e "${v1[1]}" "$tmp/good" > "$cert"
verify 0
sed -e "${v1[0]}" -e "${v1[1]}" -e 's/^head .*/head 0000000000000000000000000000000000000000/' "$tmp/good" > "$cert"
verify 1 --record-only
has stale-head
sed -e "${v1[0]}" "$tmp/good" > "$cert"
verify 1 --record-only
sed 's/^step coderabbit app/step coderabbit 0/' "$tmp/good" > "$cert"
verify 1 --record-only
sed -e "${v1[0]}" -e "${v1[1]}" -e 's/^step evidence .*/step evidence ci/' "$tmp/good" > "$cert"
verify 1 --record-only
sed 's/^step evidence .*/step evidence ci/' "$tmp/good" > "$cert"
verify 1 --record-only
has evidence-ci-unavailable
ci_base() {
    local blob tree
    blob=$(printf 'jobs:\n%s\n' "$1" | git hash-object -w --stdin) || fail "ci.yml blob"
    GIT_INDEX_FILE="$tmp/ci-index" git read-tree main || fail "ci index"
    GIT_INDEX_FILE="$tmp/ci-index" git update-index --add --cacheinfo "100644,$blob,.github/workflows/ci.yml" || fail "ci index add"
    tree=$(GIT_INDEX_FILE="$tmp/ci-index" git write-tree) || fail "ci tree"
    git update-ref refs/remotes/origin/main "$(git commit-tree "$tree" -p main -m ci)" || fail "ci base"
}
ci_base '  other-job:'
verify 1 --record-only
has evidence-ci-unavailable
ci_base '  evidence-verify:'
verify 0
git update-ref refs/remotes/origin/main main
cp "$tmp/good" "$cert"
t=$tmp/title
b=$tmp/body
verify 0 --title-file "$t" --body-file "$b"
verify 0 --record-only --title-file "$t" --body-file "$b"
echo changed > "$tmp/body2"
verify 1 --record-only --title-file "$t" --body-file "$tmp/body2"
has body-changed
verify 1 --record-only --title-file "$tmp/body2" --body-file "$b"
has title-changed
verify 2 --record-only --title-file "$t"
for edit in 's/^step coderabbit app/step coderabbit skip/' 's/^step evidence .*/step evidence 1/' '12s/$/x/'; do
    sed "$edit" "$tmp/good" > "$cert"
    verify 1 --record-only
    has invalid-format
done
cp "$tmp/good" "$cert"
for edit in 's/^v 2/v 3/' '/^step suites/d' 's/^step body 0/step body skip/' 's/^branch other/branch topic/' 's/^head .*/head 0000000000000000000000000000000000000000/'; do
    sed "$edit" "$tmp/good" > "$cert"
    verify 1 --record-only
    has REFUSED
done
cp "$tmp/good" "$cert"
echo dirty >> scripts/ci/check-test-ratchet.sh
verify 1
has "REFUSED dirty"
verify 0 --record-only
git restore scripts/ci/check-test-ratchet.sh
REVIEW=14 verify 1
has "REFUSED review"
: > "$LOG"
GATE=1 RANGE_RC=1 verify 0
if grep -Eq '^(gate|cgroup) ' "$LOG"; then fail "verify re-ran the range gates over an unchanged certified head: $(cat "$LOG")"; fi
grep -q '^review ' "$LOG" || fail "verify skipped the review marker check"
: > "$LOG"
GATE=1 REVIEW=14 verify 0 --record-only
[ ! -s "$LOG" ] || fail "record-only ran gates"
mv .git/cr-critic-scores.jsonl "$tmp/ledger"
verify 1 --record-only
has impacted
mv "$tmp/ledger" .git/cr-critic-scores.jsonl
git branch alias
run 1 verify --branch alias --tip "$tip" --record-only
run 2 verify --branch topic --tip "$tip"
run 2 verify --branch other --tip "$(git rev-parse main)"
git update-ref refs/remotes/origin/main HEAD
verify 1 --record-only
has stale-base
git update-ref refs/remotes/origin/main main
cp "$cert.suites" "$tmp/saved"
for reserved in other.suites other.SUITES other.SuItEs/nested; do
    git checkout -qb "$reserved"
    check 2
    cmp "$cert.suites" "$tmp/saved"
    git checkout -q other
    git branch -D "$reserved"
done
echo doc > scripts/cr/README.md
: > docs/example
commit docs
check 1
has 'FAIL documented-commands:'
echo run > docs/example
commit docs-fixed
check 0
has "PASS documented-commands"
sc_last() { grep '^sc-args ' "$LOG" | tail -1; }
cfgdir=$HOME/.himmel
mkdir -p "$cfgdir"
check 0
case "$(sc_last)" in "sc-args "[0-9a-f]*" cache=$HOME/.himmel/state/shellcheck-cache") ;; *) fail "default scope is not closure with the default cache dir: $(sc_last)" ;; esac
[ -d "$HOME/.himmel/state/shellcheck-cache" ] || fail "the default result cache dir was not created"
PREPUBLISH_SHELLCHECK_SCOPE=touched check 0
case "$(sc_last)" in "sc-args --touched "[0-9a-f]*) ;; *) fail "env touched scope did not pass --touched: $(sc_last)" ;; esac
printf '%s\n' '{"policy":{"PREPUBLISH_SHELLCHECK_SCOPE":"touched"}}' > "$cfgdir/config.json"
check 0
case "$(sc_last)" in "sc-args --touched "[0-9a-f]*) ;; *) fail "operator policy touched scope not honoured: $(sc_last)" ;; esac
PREPUBLISH_SHELLCHECK_SCOPE=closure check 0
case "$(sc_last)" in "sc-args "[0-9a-f]*) ;; *) fail "env closure must beat the policy file: $(sc_last)" ;; esac
printf '%s\n' '{"policy":{"PREPUBLISH_SHELLCHECK_SCOPE":"everything"}}' > "$cfgdir/config.json"
check 0
case "$(sc_last)" in "sc-args "[0-9a-f]*) ;; *) fail "an invalid policy value must fail closed to closure: $(sc_last)" ;; esac
PREPUBLISH_SHELLCHECK_SCOPE=bogus check 0
case "$(sc_last)" in "sc-args "[0-9a-f]*) ;; *) fail "an invalid env value must fail closed to closure: $(sc_last)" ;; esac
printf '%s\n' '{"policy":{"PREPUBLISH_SHELLCHECK_SCOPE":"touched"}}' > "$tmp/real-config.json"
rm "$cfgdir/config.json"
ln -s "$tmp/real-config.json" "$cfgdir/config.json"
check 0
case "$(sc_last)" in "sc-args "[0-9a-f]*) ;; *) fail "a symlinked policy file must be ignored: $(sc_last)" ;; esac
rm "$cfgdir/config.json"
if inventory "$tmp/unreadable"; then fail "missing workflow accepted"; fi
echo extra >> unrelated
commit advance
tip=$(git rev-parse HEAD)
verify 1 --record-only
has stale-head
echo broken > .git/refs/remotes/origin/main
run 2 active
