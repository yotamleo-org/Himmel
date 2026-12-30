#!/usr/bin/env bash
# Promise: the prepublish loop checks every gate, reuses only unaffected passes and refuses stale certificates.
# shellcheck disable=SC2016,SC2030,SC2031,SC2015
set -Euo pipefail
trap 'exit 1' ERR
part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in a | b | c | left-out) part=$2 ;; *) echo "test-pr-check-prepublish.sh: --part takes a, b, c or left-out; a is the default; b, c and left-out also run as test-pr-check-prepublish-b.sh, -c.sh and -d.sh" >&2; exit 2 ;; esac
    shift 2
fi
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d -t publish.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" PATH="$tmp/bin:$PATH" LOG="$tmp/log" TRACKER=jira JIRA_PROJECT_KEY=HIMMEL
mkdir -p "$HOME" "$tmp/bin"
unset HIMMEL_CONFIG_DIR PREPUBLISH_SHELLCHECK_SCOPE SHELLCHECK_RESULT_CACHE SHELLCHECK_RANGE_JOBS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER SUITE_LOCK_WAIT UNIT UNIT_RED SKIPPED RED REMOTE PREPUBLISH_NONSHELL_JOBS FAST FAST_RC MAPPED HIMMEL_SUITES_LOCAL RANGE_RED
export HIMMEL_REPO="$tmp/anchor"
tool="$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
export PAR_REAL="$root/scripts/cr/impacted-suites.sh"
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
cp "$root/scripts/cr/pr-check-offbox.sh" "$HIMMEL_REPO/scripts/cr/"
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
    lint/{check-{go-hygiene,new-comments,new-ticket-ids,history-comments,platform-dropped,no-tmp-literal,no-npx-test-tools}.sh,comment-count.awk,ticket-refs.awk,ticket-ref-allow.tsv,comment-baseline.tsv,platform-dropped-allow.json,no-tmp-literal-allow.tsv} \
    handover/chief-kit/platform-dropped.re; do cp "$root/scripts/$path" "scripts/$path"; done
cp -R "$root/scripts/lib" "$root/scripts/lint/gohygiene" scripts/
mv scripts/gohygiene scripts/lint/
mkdir -p "$HIMMEL_REPO/scripts/testing"
echo 'test -s "$DOCCMD_SRC_ROOT/docs/example"' > "$HIMMEL_REPO/scripts/testing/test-documented-commands.sh"
echo 'exit 0' > scripts/testing/test-documented-commands.sh
echo 'run' > docs/example
commit() { git add .; git commit -qm "$1"; }
printf 'scripts/sample/test-scan.sh\trun\t1\n' > scripts/ci/final-check-scans.txt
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
has 'FAIL review:'
for later in 'FAIL documented-commands' 'FAIL suites' 'INFO ready' 'PASS suites'; do
    if [[ "$out" == *"$later"* ]]; then fail "a file gate failure still ran $later: $out"; fi
done
if grep -Eq '^(runner|ran|ready) ' "$LOG"; then fail "a file gate failure still ran suites or ready-check: $(cat "$LOG")"; fi
[ ! -e "$cert" ] || fail "a cheap failure left a certificate"

git checkout -q main
for f in scripts/ci/check-*.sh scripts/ci/shellcheck-pr-range.sh scripts/docs/*.sh scripts/lint/*.sh scripts/hooks/check-unchecked-mktemp.sh; do
    echo 'echo gate >> "$LOG"; exit "${GATE:-0}"' > "$f"
done
printf '%s\n' '# accepts --touched' 'echo gate >> "$LOG"' 'echo "sc-args $* cache=${SHELLCHECK_RESULT_CACHE:-unset}" >> "$LOG"' 'exit "${RANGE_RC:-0}"' > scripts/ci/shellcheck-pr-range.sh
mkdir -p scripts/sample
for suite in extra mapped sibling; do echo 'exit 9' > "scripts/sample/test-$suite.sh"; done
cat > scripts/ci/run-shell-tests.sh <<'RUN'
if [ "$1" = --print-jobs ]; then echo 2; exit; fi
if grep -q '/test-scan\.sh$' "${!#}" 2>/dev/null; then echo "[PASS] scripts/sample/test-scan.sh (0s)"; exit 0; fi
echo "runner $*" >> "$LOG"
echo "wait=${SUITE_LOCK_WAIT:-unset}" >> "$LOG"
echo "final=${SUITE_FINAL_CHECK:-unset}" >> "$LOG"
if [ -n "${LOCKED:-}" ]; then echo "runner-rc $LOCKED" >> "$LOG"; echo "LOCK-WAIT EXPIRED after ${SUITE_LOCK_WAIT}s — run NOT executed"; exit "$LOCKED"; fi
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
    --run)
        case "$2" in scripts/par/*) ;; *) case " ${PAR_LIST:-} " in *" $2 "*) ;; *) exit 2 ;; esac ;; esac
        i=${2##*/}
        i=${i%.test.mjs}
        echo "start $i"
        [ -z "${PAR_EV:-}" ] || echo "$(date +%s.%N) $i start" >> "$PAR_EV"
        : > "$PAR_DIR/$i"
        if [ -n "${PAR_HANG:-}" ]; then
            sleep 30 &
            printf '%s %s %s\n' "$PPID" "$!" "$(ps -o pgid= -p $$ | tr -d ' ')" > "$PAR_DIR.hang/$i.pids"
            wait
        fi
        case " ${PAR_MKNM:-} " in *" $i "*) mkdir -p "${2%/*}/node_modules" ;; esac
        case " ${PAR_HOLD:-} " in *" $i "*) for ((t = 0; t < 600; t++)); do [ ! -e "$PAR_DIR.rel/release.$i" ] || break; sleep 0.1; done ;; esac
        [ -z "${PAR_SLEEP:-}" ] || sleep "$PAR_SLEEP"
        for ((t = 0; t < ${PAR_TRIES:-100}; t++)); do
            set -- "$PAR_DIR"/*
            [ "$#" -lt "${PAR_PEERS:-1}" ] || break
            sleep 0.1
        done
        [ "$#" -ge "${PAR_PEERS:-1}" ] || { echo "no peers for $i"; exit 7; }
        case " ${PAR_VANISH:-} " in *" $i "*) sleep 0.3; kill -9 "$PPID"; exit 0 ;; esac
        [ -z "${PAR_EV:-}" ] || echo "$(date +%s.%N) $i end" >> "$PAR_EV"
        case " ${PAR_RED:-} " in *" $i "*) echo "diagnostic from $i"; exit 3 ;; esac
        echo "end $i"
        exit 0 ;;
    --pkg-dir) exec bash "$PAR_REAL" --pkg-dir "$2" ;;
    --runner) exit "${MAPPED:-2}" ;;
    --plan)
        if [ -n "${UNIT:-}" ]; then echo 'LOCAL scripts/unit/local.test.mjs (CI has no runner for it)'; fi
        for i in ${PAR:-}; do echo "LOCAL scripts/par/$i.test.mjs"; done
        for i in ${PAR_LIST:-}; do echo "LOCAL $i"; done
        if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$2")"; then echo 'LOCAL scripts/sample/test-mapped.sh (changed)'; fi
        if grep -Fxq scripts/sample/test-extra.sh <<< "$(git diff --name-only "$2")"; then echo 'LOCAL scripts/sample/test-extra.sh (changed)'; fi
        if [ -n "${REMOTE:-}" ]; then echo 'CI scripts/sample/test-remote.sh'; fi
        if [ -n "${FAST:-}" ]; then echo 'LOCAL-FAST scripts/sample/test-fast.sh'; fi
        echo "impacted-suites: plan 3 impacted, 1 local, 1 to CI, $([ -n "${FAST:-}" ] && echo 1 || echo 0) fast-local" ;;
    --fast-local-gate) exit 1 ;;
    --fast-local)
        echo "$*" >> "$LOG"
        common=$(git rev-parse --path-format=absolute --git-common-dir)
        mkdir -p "$common/fast-local"
        printf 'scripts/sample/test-fast.sh\t%s\t-\t1\t-\t-\n' "$FAST" > "$common/fast-local/$(git rev-parse HEAD).tsv" || exit 1
        case "$FAST" in busy) exit 2 ;; fail) exit 1 ;; esac
        exit "${FAST_RC:-0}" ;;
    --check)
        echo "$*" >> "$LOG"
        echo "seam=${HIMMEL_SUITES_LOCAL:-unset}" >> "$LOG"
        cp "$4" "$LOG.verdicts"
        judged=$4
        case " $* " in *' --ci-rest-into '*)
            into=${!#}
            STUB_INNER=1 bash "$0" "$2" > "$into" || exit 1
            if [ -n "${GONE:-}" ] && [ -e "$LOG.passed-once" ]; then grep -vFx "$GONE" "$into" > "$into.kept"; mv "$into.kept" "$into"; fi
            [ -z "${GONE:-}" ] || : > "$LOG.passed-once"
            while IFS= read -r s; do grep -Fq "SUITE $s = " "$LOG.verdicts" || echo "SUITE $s = CI" >> "$LOG.verdicts"; done < "$into"
            judged=$LOG.verdicts ;;
        esac
        ci_bad=0
        for s in ${GH_LEAVES:-}; do
            ! grep -Fxq "SUITE $s = CI" "$judged" || { echo "impacted-suites: CI NOT ACCEPTED $s (fixture)" >&2; ci_bad=1; }
        done
        [ "$ci_bad" = 0 ] || exit 1
        if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$2")"; then
            taken='PASS|SKIP .+'
            case " $* " in *' --tests-github '*) taken="$taken|CI" ;; esac
            grep -Eq "^SUITE scripts/sample/test-mapped\.sh = ($taken)\$" "$judged" || exit 1
        fi
        printf '{"kind":"impacted","head":"%s","branch":"%s","status":"ok"}\n' "$(git rev-parse HEAD)" "$(git branch --show-current)" >> "$(git rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl" ;;
    *) [ -n "${STUB_INNER:-}" ] || echo "$*" >> "$LOG.listed"
        list=${PAR:-}
        [ -z "${RANGE_RED:-}" ] || [ "${1%..*}" = "$(git merge-base origin/main HEAD)" ] || exit 1
        if [ -n "${PAR_RANGE_FULL:-}" ]; then
            list=$PAR_RANGE_DELTA
            [ "${1%..*}" != "$(git merge-base origin/main HEAD)" ] || list=$PAR_RANGE_FULL
            echo "range $list" >> "$LOG"
        fi
        for i in ${PAR_LIST:-}; do echo "$i"; done
        for i in $list; do echo "scripts/par/$i.test.mjs"; done
        if grep -Fxq scripts/sample/code <<< "$(git diff --name-only "$1")"; then echo scripts/sample/test-mapped.sh; fi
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
mkdir -p "$HIMMEL_REPO/scripts/qa"
echo '{}' > "$HIMMEL_REPO/scripts/qa/model-registry.json"
cat > "$HIMMEL_REPO/scripts/qa/qa-model-replay.mjs" <<'REPLAY'
import { appendFileSync, mkdirSync, writeFileSync } from 'node:fs';
const a = process.argv.slice(2);
const of = (f) => a[a.indexOf(f) + 1];
appendFileSync(process.env.LOG, `replay ${a.join(' ')}\n`);
const kind = process.env.REPLAY ?? 'OUT';
if (kind === 'crash') { console.error('registry is \x1b[31mbroken'); process.exit(1); }
if (kind === 'silent') process.exit(7);
if (kind === 'hang') { writeFileSync(process.env.REPLAY_PID, `${process.pid}\n`); setInterval(() => {}, 1000); await new Promise(() => {}); }
const row = (id, verdict, infra = null) => {
  mkdirSync(`${of('--out')}/${id}`, { recursive: true });
  writeFileSync(`${of('--out')}/${id}/bundle.json`, '{}');
  return { id, verdict, reason: `why\t\x1b[1m${id}`, infra, bundle: `${of('--out')}/${id}/bundle.json` };
};
const models = kind === 'OUT' ? [] : kind.split(',').map((k, i) => row(`m${i}`, ...k.split(':')));
const exit = kind.includes('CONFIRMED') ? 1 : kind === 'OUT' || kind === 'CLEAR-BOUNDED' ? 0 : 2;
console.log(JSON.stringify({ v: 1, verdict: models.find((m) => m.verdict === 'CONFIRMED')?.verdict ?? models[0]?.verdict ?? 'OUT', exit, base: of('--base'), head: of('--head'), out: null, models }));
process.exit(exit);
REPLAY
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
ox=$tmp/ox
oxa=$ox/anchor
OX_CASES="offbox-pass-takes-no-slot offbox-jobs offbox-jobs-unknown offbox-receipt-format offbox-red offbox-no-case offbox-red-then-station offbox-skip
offbox-skip-inside-pass offbox-partial offbox-fails-then-station offbox-fails-then-defers offbox-planted-result offbox-unlisted offbox-drivers-local
offbox-scan-runs offbox-scan-red offbox-scan-no-result offbox-scan-no-list offbox-scan-no-run-row offbox-scan-deferred
offbox-scan-station offbox-scan-also-impacted offbox-scan-tip-list offbox-scan-old-base offbox-scan-base-unreadable"
ox_stand_in() { printf '#!/bin/sh\necho stand-in\n' > "$1" && chmod +x "$1"; }
ox_pin() {
    local sum
    sum=$(sha256sum "$ox/tools/$3" | cut -d ' ' -f 1) && mkdir -p "$oxa/${1%/*}" &&
        sed "s/\($2\)[0-9a-f]\{64\}/\1$sum/" "$root/$1" > "$oxa/$1"
}
ox_suite() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$ox/tree/scripts/t/test-$1.sh"; }
ox_setup() {
    local d=$ox/make s
    mkdir -p "$ox/tools" "$ox/tree" "$d/node/bin" "$d/zip/bun-linux-x64" "$d/wheel/shellcheck_py-1.data/scripts" &&
        ox_stand_in "$d/node/bin/node" && tar -cJf "$ox/tools/node" -C "$d" node &&
        ox_stand_in "$d/zip/bun-linux-x64/bun" && (cd "$d/zip" && python3 -m zipfile -c "$ox/tools/bun" bun-linux-x64/) &&
        ox_stand_in "$d/wheel/shellcheck_py-1.data/scripts/shellcheck" && (cd "$d/wheel" && python3 -m zipfile -c "$ox/tools/shellcheck" shellcheck_py-1.data/) &&
        ox_stand_in "$ox/tools/shfmt" || return 1
    git archive main scripts docs | tar -xf - -C "$ox/tree" && rm -rf "$ox/tree/scripts/ci" "$ox/tree/scripts/sample" "$ox/tree/scripts/unit" &&
        cp -R "$root/scripts/ci" "$ox/tree/scripts/ci" &&
        find "$ox/tree/scripts" -type f \( -name 'test-*' -o -name '*.test.*' \) -exec rm -f {} + &&
        git archive main scripts/ci | tar -xf - -C "$ox/tree" && mkdir -p "$ox/tree/scripts/t" "$ox"/tree/{templates,marketplace,packaging} || return 1
    printf 'scripts/t/test-scan.sh\trun\t1\n' > "$ox/tree/scripts/ci/final-check-scans.txt" || return 1
    touch "$ox"/tree/{templates,marketplace,packaging}/kept
    {
        printf '%s\n' '#!/usr/bin/env bash' 'if [ -n "${OX_STATION:-}" ]; then' \
            '    case " $* " in *" --print-jobs "*) [ -z "${OX_NO_JOBS:-}" ] || exit 1 ;; *) cat "${!#}" >> "$OX_STATION" ;; esac' 'fi'
        cat "$root/scripts/ci/run-shell-tests.sh"
    } > "$ox/tree/scripts/ci/run-shell-tests.sh"
    printf 'scripts/t/test-daily.sh\tdaily\tfixture\n' > "$ox/tree/scripts/ci/suite-tiers.tsv"
    mkdir -p "$ox/tree/scripts/qa"
    echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/t/covered"}]},"replay":[{"cmd":["bash","scripts/t/test-ok.sh"]}]}]}' > "$ox/tree/scripts/qa/model-registry.json"
    for s in ok ok2 unlisted daily scan; do ox_suite "$s" 'exit 0'; done
    ox_suite red 'echo "expected 3 got 4"; exit 7'
    ox_suite empty 'echo "Results: 0 passed, 0 failed"'
    ox_suite guestred 'case "$HOME" in */himmel-offbox/*) exit 7 ;; esac'
    ox_suite skipin 'echo "SKIP x"'
    ox_suite flip '[ -z "${OX_FLIP:-}" ]'
    chmod +x "$ox/tree/scripts/t/"*.sh
    mkdir -p "$ox/tree/scripts/cr"
    cat > "$ox/tree/scripts/cr/impacted-suites.sh" <<'OXLIST'
case "$1" in
    --plan) for s in $OX_LIST; do echo "LOCAL scripts/t/test-$s.sh (changed)"; done; echo 'impacted-suites: plan 0 fast-local' ;;
    --check)
        for s in $OX_LIST; do grep -Eq "^SUITE scripts/t/test-$s\.sh = (PASS|SKIP .+)\$" "$4" || exit 1; done
        printf '{"kind":"impacted","head":"%s","branch":"topic","status":"ok"}\n' "$(git rev-parse HEAD)" >> .git/cr-critic-scores.jsonl
        cat "$4" ;; # read-sink-ok: test stub; $4 is the verdicts file the script under test wrote in its own scratch folder
    *) for s in $OX_LIST; do echo "scripts/t/test-$s.sh"; done ;;
esac
OXLIST
    (cd "$ox/tree" && git init -q -b main . && git add -A && git -c user.name=t -c user.email=t@localhost commit -qm base) &&
        git clone -q --bare "$ox/tree" "$ox/public.git" && git clone -q "$ox/public.git" "$ox/template" &&
        git -C "$ox/template" remote set-url origin https://github.com/acme/repo.git || return 1

    cp -R "$HIMMEL_REPO" "$oxa" && mkdir -p "$oxa/scripts/"{ci,vm,qa,hooks/lib,jira/dist} && cp -R "$root/scripts/vm/boat" "$oxa/scripts/vm/" &&
        cp "$ox/tree/scripts/qa/model-registry.json" "$oxa/scripts/qa/" &&
        cp "$root/scripts/tests/core-spec-cli-stub.js" "$oxa/scripts/jira/dist/index.js" &&
        cp "$root/scripts/hooks/lib/hook-jq.sh" "$oxa/scripts/hooks/lib/" && cp "$ox/tree/scripts/cr/impacted-suites.sh" "$root/scripts/cr/pr-check-offbox.guest.sh" "$oxa/scripts/cr/" &&
        ox_pin scripts/machine-setup/installer-pins.sh 'NODE_TARBALL_SHA256="' node && ox_pin scripts/station-ops/gcp-worker.sh 'BUN_SHA256=' bun &&
        ox_pin .github/workflows/ci.yml 'shfmt_sha=' shfmt && ox_pin .github/ci-image/requirements-shellcheck.txt 'hash=sha256:' shellcheck || return 1
    for s in ok ok2 daily red empty guestred skipin flip; do printf 'offbox\t%s\t%s\n' "scripts/t/test-$s.sh" "scripts/t/test-$s.sh"; done > "$oxa/scripts/ci/suite-reasons.tsv"
}
ox_new() {
    local gate plan
    C=$ox/case-$1 rc=0 CASE_NAME=$1 OX_ENV=() OX_LIST=""
    F=$C/fake W=$C/wt
    mkdir -p "$C/bin" "$C/real" "$F" "$C/tmp" "$C/slots" "$C/gates/gates" "$C/home/.himmel/vm/boat" "$C/home/.himmel/vm/boat-pool/prepublish" "$C/home/.himmel/state" "$C/home/.config" &&
        cp -R "$ox/template" "$W" && cp -R "$HOME/.config/himmel" "$C/home/.config/" && cp -R "$HOME/.himmel/state/jira-mirror" "$C/home/.himmel/state/" &&
        ln -s ../fake "$C/real/fake" && mkdir "$C/real/bin" && cp "$oxa/scripts/vm/boat/fixtures/fake-boat-cli.sh" "$C/real/bin/boat" && chmod +x "$C/real/bin/boat" || return 1
    ox_shim boat '[ -e "${0%/*}/../log-at-first-call" ] || cp "${0%/*}/../log" "${0%/*}/../log-at-first-call"
exec "${0%/*}/../real/bin/boat" "$@"'
    ox_shim curl 'url="${!#}"
while [ "$#" -gt 1 ]; do [ "$1" != -o ] || to="$2"; shift; done
case "$url" in
    https://nodejs.org/*) f=node ;; https://github.com/oven-sh/bun/*) f=bun ;; https://github.com/mvdan/sh/*) f=shfmt ;;
    https://files.pythonhosted.org/*/shellcheck_py-*) f=shellcheck ;; *) exit 22 ;;
esac
cp "'"$ox"'/tools/$f" "$to"'
    : > "$C/log"
    echo "$$" > "$C/home/.himmel/vm/boat-pool/prepublish/watcher.pid"
    echo object > "$F/json"
    echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' > "$C/home/.himmel/config.json"
    printf '[url "file://%s/public.git"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$ox" > "$C/home/.gitconfig"
    jq -cn --arg e "$C/gates" '{account_id: "acct_1", plan: "trial", evidence_dir: $e}' > "$C/home/.himmel/vm/boat/config.json"
    for gate in go-live oc1 oc4 oc5; do
        plan=both
        [ "$gate" != oc1 ] || plan=trial
        jq -cn --arg g "$gate" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-01-02T09:00:00Z", recorded_by: "operator"}' > "$C/gates/gates/$gate.json"
    done
    jq -cn '{canStart: true, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial", keepGoing: {mode: "fail"},
        trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 100, used: 0}, hour: {limit: 100, used: 0}, day: {limit: 200, used: 0}}}' > "$F/limits.json"
    git -C "$W" checkout -q -b topic && ox_write note.txt changed
}
ox_shim() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$C/bin/$1" && chmod +x "$C/bin/$1"; }
ox_write() {
    mkdir -p "$(dirname "$W/$1")" && printf '%s\n' "$2" > "$W/$1" && git -C "$W" add -A && git -C "$W" -c user.name=t -c user.email=t@localhost commit -qm "$1" &&
        tip=$(git -C "$W" rev-parse HEAD)
}
ox_env() {
    (cd "$W" && env -i PATH="$C/bin:$PATH" HOME="$C/home" TMPDIR="$C/tmp" HIMMEL_TMP_ROOT="$C/tmp" HIMMEL_REPO="$oxa" LOG="$C/log" TRACKER=jira \
        JIRA_PROJECT_KEY="$JIRA_PROJECT_KEY" REAL_RECORD="$REAL_RECORD" OX_LIST="$OX_LIST" OX_STATION="$C/station" HIMMEL_SUITE_SEMAPHORE_DIR="$C/slots" HIMMEL_SUITE_SLOTS=1 \
        SUITE_LOCK_DIR="$C/scan" SUITE_HOST_LOCK="$C/host" SUITE_LOCK_WAIT=1 ${OX_ENV[@]+"${OX_ENV[@]}"} "$@")
}
ox_fail() { echo "FAIL $CASE_NAME: $*"; tail -n 25 "$C/out" | sed 's/^/    /'; exit 1; }
ox_check() {
    local want=$1
    rc=0
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-prepublish.sh" check --title-file "$title" --body-file "$body" > "$C/out" 2>&1 || rc=$?
    [ "$rc" = "$want" ] || ox_fail "expected exit $want, got $rc"
}
ox_hold() {
    mkdir "$C/slots/slot-1"
    printf 'pid=%s\nidentity=\nlabel=held\nstarted=%s\n' "$$" "$(date +%s)" > "$C/slots/slot-1/owner"
}
ox_down() { ox_shim boat 'echo "$*" >> "${0%/*}/../down.log"; exit 1'; }
ox_says() { grep -qF -- "$1" "$C/out" || ox_fail "no line '$1'"; }
ox_station() {
    local got="" want=""
    [ ! -e "$C/station" ] || got=$(grep -vx 'scripts/t/test-scan.sh' "$C/station")
    [ "$#" = 0 ] || want=$(printf 'scripts/t/test-%s.sh\n' "$@")
    [ "$got" = "$want" ] || ox_fail "the station was asked for: ${got:-nothing}"
}
ox_receipts() {
    local got="" want="" r
    [ ! -e "$W/.git/cr-prepublish/topic.suites" ] || got=$(grep -v ' scripts/t/test-scan.sh ' "$W/.git/cr-prepublish/topic.suites")
    for r in "$@"; do want="$want$tip scripts/t/test-${r%=*}.sh ${r#*=}"$'\n'; done
    [ "$got" = "${want%$'\n'}" ] || ox_fail "receipts: ${got:-none}"
}
ox_cert() { if [ "$1" = yes ]; then [ -f "$W/.git/cr-prepublish/topic" ]; else [ ! -e "$W/.git/cr-prepublish/topic" ]; fi || ox_fail "certificate wanted: $1"; }
ox_runs() { [ "$(grep -c '^exec .*guest\.sh' "$F/calls.log" 2> /dev/null)" = "$1" ] || ox_fail "sandbox runs wanted: $1, calls: $(cat "$F/calls.log" 2> /dev/null)"; }
ox_audit() { [ "$(tail -n 1 "$W/.git/offbox-runs.jsonl" | jq -r "$1")" = "$2" ] || ox_fail "audit $1: $(cat "$W/.git/offbox-runs.jsonl")"; }
ox_payload() { find "$F/sandboxes" -type f -path "*/himmel-payload/$1" -exec cat {} +; }
ox_guest() { find "$F/sandboxes" -type f -path "*/himmel-offbox/run/result/$1" -exec cat {} +; }
ox_guest_has() { grep -q "$2" < <(ox_guest "$1"); }

ox_case_offbox_pass_takes_no_slot() {
    ox_scan ok
    OX_LIST="ok ok2"
    ox_hold
    ox_check 0
    grep -E '^TIMES [0-9]+s shell-suites$' "$C/out" || ox_fail "missing shell suite time"
    grep -E '^TIMES [0-9]+s total$' "$C/out" || ox_fail "missing total time"
    ox_station
    ox_receipts ok=0 ok2=0
    [ "$(grep '^\[OFFBOX\]' "$C/out")" = "$(printf '[OFFBOX] scripts/t/test-%s.sh\n' ok ok2)" ] || ox_fail "the [OFFBOX] lines"
    ox_cert yes
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-prepublish.sh" verify --branch topic --tip "$tip" --title-file "$title" --body-file "$body" > "$C/out" 2>&1 || ox_fail "verify refused the certificate"
}
ox_case_offbox_jobs() {
    local n want
    OX_LIST=ok
    for n in "" 3; do
        [ -z "$n" ] || OX_ENV=(SUITE_JOBS="$n")
        want=$(ox_env bash scripts/ci/run-shell-tests.sh --print-jobs . 2> /dev/null)
        [ -n "$want" ] && { [ -z "$n" ] || [ "$want" = 3 ]; } || ox_fail "control: --print-jobs says '$want'"
        rm -rf "$W/.git/cr-prepublish"
        ox_check 0
        [ "$(ox_payload meta | grep '^jobs=')" = "jobs=$want" ] || ox_fail "the guest got $(ox_payload meta | grep '^jobs='), the station uses $want"
    done
    ox_station
    ox_runs 2
}
ox_case_offbox_jobs_unknown() {
    local seam
    OX_LIST=ok
    printf 'scripts/t/test-ok.sh fixture\n' > "$C/deny"
    for seam in OX_NO_JOBS=1 SUITE_PARALLEL_DENY="$C/missing" SUITE_PARALLEL_DENY="$C/deny"; do
        OX_ENV=("$seam")
        rm -rf "$W/.git/cr-prepublish" "$C/station"
        ox_check 0
        [ ! -e "$F/calls.log" ] || ox_fail "$seam: a CLI call"
        ox_station ok
        ox_receipts ok=0
    done
}
ox_case_offbox_receipt_format() {
    OX_LIST="ok red"
    ox_check 1
    ox_receipts ok=0 red=7
    awk 'NF != 3 {exit 1}' "$W/.git/cr-prepublish/topic.suites" || ox_fail "a receipt without three fields"
    ox_audit .sandbox bx_fake1
    if grep -rq bx_fake "$W/.git/cr-prepublish"; then ox_fail "a receipt names the place of the run"; fi
}
ox_case_offbox_red() {
    OX_LIST="red unlisted"
    ox_check 1
    ox_receipts red=7
    ox_says '[FAIL] scripts/t/test-red.sh (rc=7, '
    ox_says 'expected 3 got 4'
    ox_says 'FAIL suites:'
    ox_station
    ox_cert no
}
ox_case_offbox_no_case() {
    OX_LIST=empty
    ox_check 1
    ox_receipts empty=1
    ox_says '[FAIL] scripts/t/test-empty.sh (rc=1, '
    ox_says 'ran no case'
    ox_station
    ox_cert no
}
ox_case_offbox_red_then_station() {
    OX_LIST="guestred ok"
    ox_check 1
    ox_receipts guestred=7 ok=0
    ox_check 0
    ox_runs 1
    ox_station guestred
    ox_receipts guestred=7 ok=0 guestred=0
    ox_cert yes
}
ox_case_offbox_skip() {
    OX_LIST="daily ok"
    ox_check 0
    ox_guest_has log '^\[SKIP\] scripts/t/test-daily\.sh' || ox_fail "control: the sandbox did not skip it"
    ox_receipts ok=0
    ox_station daily
    ox_says 'SUITE scripts/t/test-daily.sh = SKIP '
}
ox_case_offbox_skip_inside_pass() {
    OX_LIST="skipin ok"
    ox_check 0
    ox_guest_has manifest '^ran 0 scripts/t/test-skipin\.sh$' || ox_fail "control: no 'ran 0' row"
    ox_guest_has log '^\[PASS\] scripts/t/test-skipin\.sh' || ox_fail "control: no [PASS] line"
    ox_guest_has log '^ skipped=1 ' || ox_fail "control: the summary counts no skip"
    [ "$(ox_guest fail-logs/skip-passes.txt)" = scripts/t/test-skipin.sh ] || ox_fail "control: not in skip-passes.txt"
    ox_station skipin
    ox_receipts ok=0 skipin=0
    if grep -Fxq '[OFFBOX] scripts/t/test-skipin.sh' "$C/out"; then ox_fail "a pass with a skip counted"; fi
}
ox_case_offbox_partial() {
    OX_LIST="ok ok2"
    cat > "$F/rewrite-exec" << 'EDIT'
#!/usr/bin/env bash
d=${0%/*}
awk '/^OFFBOX1 / {printf "%s", $3}' | base64 --decode | jq -c '.files.manifest |= (@base64d | sub("ran 0 [^\n]*test-ok2.sh\n"; "") | @base64)' | base64 | tr -d '\n' > "$d/frame"
printf 'OFFBOX1 %s %s\n' "$(sha256sum < "$d/frame" | cut -d ' ' -f 1)" "$(cat "$d/frame")"
exit "$1"
EDIT
    chmod +x "$F/rewrite-exec"
    ox_check 0
    ox_audit '.none | join(" ")' scripts/t/test-ok2.sh
    ox_station ok2
    ox_receipts ok=0 ok2=0
}
ox_case_offbox_fails_then_station() {
    OX_LIST="ok ok2"
    ox_down
    ox_check 0
    ox_says 'OFFBOX none: '
    [ -s "$C/down.log" ] || ox_fail "control: the CLI was not called"
    ox_station ok ok2
    ox_receipts ok=0 ok2=0
    ox_cert yes
}
ox_case_offbox_fails_then_defers() {
    ox_scan ok
    OX_LIST="ok ok2"
    ox_down
    ox_hold
    ox_check 75
    ox_says 'OFFBOX none: '
    ox_says 'DEFER suites: suite slots busy after 1s'
    ox_receipts
    ox_cert no
}
ox_case_offbox_planted_result() {
    local d
    OX_LIST=flip
    echo scripts/t/test-flip.sh > "$C/list"
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-offbox.sh" run --mode batch --base "$(git -C "$W" rev-parse origin/main)" --head "$tip" \
        --list "$C/list" --jobs 1 --out "$C/offbox" > "$C/out" 2>&1 || ox_fail "control: the green run"
    grep -q $'^scripts/t/test-flip.sh\tpass\t0\t' "$C/offbox/verdicts" || ox_fail "control: no pass verdict"
    for d in "$W/.git" "$C/tmp"; do cp -R "$C/offbox" "$d/offbox"; done
    ox_down
    OX_ENV=(OX_FLIP=1)
    ox_check 1
    ox_says 'OFFBOX none: '
    ox_station flip
    ox_receipts flip=1
    ox_cert no
}
ox_case_offbox_unlisted() {
    OX_LIST="unlisted ok"
    ox_check 0
    [ "$(ox_payload list)" = scripts/t/test-ok.sh ] || ox_fail "sent: $(ox_payload list)"
    ox_station unlisted
    ox_receipts ok=0 unlisted=0
}
ox_owes() {
    command -v bwrap > /dev/null || ox_shim bwrap 'exit 1'
    ox_write scripts/t/code.sh 'echo work'
    ox_write scripts/evidence/drivers/himmel/1.sh '#!/usr/bin/env bash
# evidence: demo
# not-shown: nothing
# verify: fix
# mutate: scripts/t/code.sh::echo work
: x'
    OX_ENV=(DECIDE=required)
}
ox_case_offbox_drivers_local() {
    local side
    OX_LIST=ok
    ox_owes
    ox_check 0
    ox_says 'PASS evidence'
    [ "$(sed -n '1p;10p' "$W/.git/cr-prepublish/topic")" = $'v 2\nstep evidence 0' ] || ox_fail "the certificate is not today's"
    ox_runs 1
    for side in before after mutant; do grep -q "^record .*--side $side " "$C/log-at-first-call" || ox_fail "the $side side did not run before the first CLI call"; done
    [ "$(grep -c '^record ' "$C/log")" = "$(grep -c '^record ' "$C/log-at-first-call")" ] || ox_fail "the driver ran again after the first CLI call"
    [ -n "$(ox_guest log)" ] && [ "$(ox_payload list)" = scripts/t/test-ok.sh ] || ox_fail "sent: $(ox_payload list)"
    if ox_guest_has log evidence/drivers; then ox_fail "a driver path is in the guest's run"; fi
}
ox_scan() { ox_write scripts/ci/final-check-scans.txt "$(printf 'scripts/t/test-%s.sh\trun\t1' "$1")" || exit 1; }
ox_case_offbox_scan_runs() {
    ox_scan ok2
    OX_LIST=ok
    ox_hold
    ox_check 0
    ox_station
    ox_receipts ok2=0 ok=0
    ox_runs 2
    ox_cert yes
}
ox_case_offbox_scan_station() {
    ox_scan unlisted
    OX_LIST=ok
    ox_check 0
    ox_station unlisted
    ox_receipts unlisted=0 ok=0
    ox_cert yes
}
ox_case_offbox_scan_also_impacted() {
    ox_scan ok2
    OX_LIST="ok ok2"
    ox_check 0
    ox_station
    ox_receipts ok2=0 ok=0
    ox_says 'SUITE scripts/t/test-ok2.sh = PASS'
}
ox_case_offbox_scan_old_base() {
    git clone -q --bare "$ox/public.git" "$C/public.git" &&
        printf '[url "file://%s"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$C/public.git" > "$C/home/.gitconfig" &&
        git -C "$W" checkout -q main && git -C "$W" rm -q scripts/ci/final-check-scans.txt &&
        git -C "$W" -c user.name=t -c user.email=t@localhost commit -qm 'no list yet' && git -C "$W" push -q "$C/public.git" main &&
        git -C "$W" checkout -q -B topic main && rm "$C/home/.himmel/config.json" && ox_write note.txt changed || exit 1
    OX_LIST=ok
    ox_check 0
    ox_says 'no scan list before this change; the short scans are left to CI'
    ox_station ok
    if grep -q test-scan "$C/station"; then ox_fail "a scan ran without a list"; fi
    ox_cert yes
}
ox_case_offbox_scan_tip_list() {
    cp -R "$oxa" "$C/anchor" && oxa=$C/anchor && printf 'scripts/t/test-red.sh\trun\t1\n' > "$oxa/scripts/ci/final-check-scans.txt" || exit 1
    OX_LIST=ok
    ox_check 0
    ox_cert yes
}
ox_case_offbox_scan_red() {
    ox_scan red
    OX_LIST=ok
    ox_check 1
    ox_says 'whole-tree scan without a pass: scripts/t/test-red.sh'
    ox_station
    ox_receipts red=7
    ox_runs 1
    ox_cert no
}
ox_case_offbox_scan_deferred() {
    OX_LIST=ok
    ox_hold
    ox_check 75
    ox_says 'DEFER suites: suite slots busy after 1s'
    ox_cert no
}
ox_case_offbox_scan_no_run_row() {
    ox_write scripts/ci/final-check-scans.txt "$(printf '# a note\trun')"
    OX_LIST=ok
    ox_check 1
    ox_says 'no run row in the scan list'
    ox_cert no
}
ox_case_offbox_scan_no_result() {
    ox_scan daily
    OX_LIST=ok
    ox_check 1
    ox_says 'whole-tree scan without a pass: scripts/t/test-daily.sh'
    ox_cert no
}
ox_case_offbox_scan_base_unreadable() {
    local mb
    mb=$(git -C "$W" rev-parse origin/main) && git -C "$W" rm -q scripts/ci/final-check-scans.txt &&
        git -C "$W" -c user.name=t -c user.email=t@localhost commit -qm 'no list' || exit 1
    ox_shim git 'if [[ "$*" == "ls-tree --full-tree '"$mb"' -- scripts/ci/final-check-scans.txt" || "$*" == "cat-file -e '"$mb"':scripts/ci/final-check-scans.txt" ]]; then exit 128; fi
exec '"$(command -v git)"' "$@"'
    OX_LIST=ok
    ox_check 1
    ox_says 'cannot read the merge base'
    ox_cert no
}
ox_case_offbox_scan_no_list() {
    git -C "$W" cat-file -e origin/main:scripts/ci/final-check-scans.txt || ox_fail 'control: the merge base has no list'
    git -C "$W" rm -q scripts/ci/final-check-scans.txt && git -C "$W" -c user.name=t -c user.email=t@localhost commit -qm 'no list' && tip=$(git -C "$W" rev-parse HEAD) || exit 1
    OX_LIST=ok
    ox_check 1
    ox_says 'no whole-tree scan list'
    ox_cert no
}
gxa=$ox/in-use
GX_CASES="google-green google-red missing-row logs-lost google-down both-down all-busy unknown-code order both-files red-codes broken-lines listed station-row fenced-path edited-suite limits-and-empty
off-as-today certificate-v3 skips boat-not-measured trial replay-owed tests-here
evidence-owed evidence-not-owed evidence-owed-fenced evidence-as-today station-on-machine station-fast"
gx_publish() {
    (cd "$oxa" && { [ -d .git ] || git init -q -b in-use .; } && git add -A && git -c user.name=t -c user.email=t@localhost commit -qm in-use &&
        git push -q "$ox/public.git" "HEAD:refs/heads/$1" && git update-ref "refs/remotes/origin/$1" HEAD) || ox_fail "cannot publish the copy in use"
}
gx_setup() {
    local pool stand_ins=$root/scripts/cr/test-pr-check-offbox.sh
    eval "$(sed -n -e '/^program() {.*}$/p' -e '/^swap() {$/,/^}$/p' "$stand_ins")"
    eval "$(sed -n '/^build_answer() {$/,/^extend_anchor() {$/p' "$stand_ins" | sed '$d')"
    # shellcheck disable=SC2034
    WORK=$ox
    build_answer && cp -R "$oxa" "$gxa" && mkdir -p "$gxa/scripts/vm/google" "$gxa/scripts/testing" "$gxa/.github/ci-image" &&
        cp "$root/.github/ci-image/"{Dockerfile,requirements-ci.txt} "$gxa/.github/ci-image/" && cp "$root/scripts/cr/pr-check-offbox-"{keeper,nonshell}.sh "$gxa/scripts/cr/" || return 1
    cp "$root/scripts/vm/google/google-pool.sh" "$gxa/scripts/vm/google/google-pool.sh.real" || return 1
    for pool in google/google boat/boat; do cp "$ox/pool" "$gxa/scripts/vm/$pool-pool.sh" && cp "$ox/answer" "$gxa/scripts/vm/$pool-pool.sh.answer" || return 1; done
    swap "$gxa/scripts/cr/pr-check-offbox.sh" 'eval "home=~$user"' 'home=$HOME'
    swap "$gxa/scripts/cr/pr-check-offbox.sh" '$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)' '$HOME/.himmel/config.json'
    echo 'echo documented-commands >> "$OX_STATION"' > "$gxa/scripts/testing/test-documented-commands.sh"
    printf 'station\t%s\n' $'scripts/t/test-flip.sh\tit starts a tool the machines lack' $'scripts/t/hub.test.mjs\tit starts node itself' \
        $'scripts/t/test-unlisted.sh\tone case is skipped there' $'scripts/t/own.test.mjs\ttwo cases are skipped there' >> "$gxa/scripts/ci/suite-reasons.tsv"
    printf 'skip\tscripts/t/test-daily.sh\tit runs once a day\n' >> "$gxa/scripts/ci/suite-reasons.tsv"
    mkdir -p "$gxa/scripts/handover" || return 1
    cat > "$gxa/scripts/handover/suite-coverage.sh" <<'GXCOVER'
[ "$1" != --root ] || shift 2
for s in "$@"; do
    case "$s" in */test-flip.sh) echo "$s: runs in PR CI (cap 60s)" ;; *) echo "$s: not run in CI (SKIP_LIST)" ;; esac
done
GXCOVER
    cat > "$gxa/scripts/cr/impacted-suites.sh" <<'GXLIST'
here=$HOME/stub
suites() { awk '{print $2}' "$here/plan"; }
case "$1" in
    --plan) cat "$here/plan"; echo "impacted-suites: plan 0 local $(grep -c '^LOCAL-FAST ' "$here/plan") fast-local" ;;
    --fast-local-gate) [ -f ".git/fast-local/$(git rev-parse HEAD).tsv" ] ;;
    --runner) exit 2 ;;
    --fast-local)
        into=.git/fast-local
        case " $* " in *" --from-run "*) [ -f "$4/record" ] || exit 2 ;; *) echo fast-local >> "$OX_STATION" ;; esac
        [ "${5:-}" != --into ] || into=$6
        mkdir -p "$into" && cp "$here/fast.tsv" "$into/$(git rev-parse HEAD).tsv" ;;
    --check)
        if grep '^SUITE [^ ]*/own\.test\.mjs = SKIP ' "$4" | sed 's/^SUITE \([^ ]*\) .*/impacted-suites: SKIP NOT ACCEPTED \1 (CI has no runner for it)/' | grep . >&2; then exit 1; fi
        for s in $(suites); do grep -Eq "^SUITE $s = (PASS|CI|SKIP .+)\$" "$4" || exit 1; done
        case " $* " in *" --record "*) printf '{"kind":"impacted","head":"%s","branch":"topic","status":"ok"}\n' "$(git rev-parse HEAD)" >> .git/cr-critic-scores.jsonl ;; esac
        cat "$4" ;; # read-sink-ok: test stub; $4 is the verdicts file the script under test wrote in its own scratch folder
    --run) echo "$2" >> "$OX_STATION" ;;
    --pkg-dir) ;;
    *) [ -e "$here/carry" ] && [ "${1%%..*}" != "$(git merge-base HEAD origin/main)" ] || suites ;;
esac
GXLIST
    (oxa=$gxa && gx_publish in-use)
}
gx_place() { echo '{"policy":{"PREPUBLISH_OFFBOX":"'"$1"'"}}' > "$C/home/.himmel/config.json"; }
gx_plan() {
    local s
    OX_LIST="$*"
    for s in "$@"; do
        case "$s" in
            quick) echo 'LOCAL-FAST scripts/t/test-quick.sh (changed)' ;;
            away) echo 'CI scripts/t/test-away.sh (changed)' ;;
            *.*) echo "LOCAL scripts/t/$s (changed)" ;;
            *) echo "LOCAL scripts/t/test-$s.sh (changed)" ;;
        esac
    done > "$S/plan"
}
gx() {
    oxa=$gxa S=$C/home/stub
    mkdir -p "$S" && : > "$S/google.calls" && : > "$S/boat.calls" && printf 'scripts/t/test-quick.sh\tpass\t-\t-\t-\t-\n' > "$S/fast.tsv" || ox_fail set-up
    gx_place "$1"
    echo '70002 70003' > "$C/home/.himmel/state/never-boat"
    git -C "$W" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m "fix: [HIMMEL-${2:-70001}] made up" || ox_fail set-up
    ox_write scripts/t/good.test.mjs "import { test } from 'node:test';" && ox_write scripts/t/test-quick.sh 'exit 0' || ox_fail set-up
}
gx_own() { cp -R "$gxa" "$C/in-use" && oxa=$C/in-use || ox_fail set-up; }
gx_boat_measured() { gx_own && swap "$oxa/scripts/cr/pr-check-offbox.sh" 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"' && gx_publish "$CASE_NAME"; }
gx_here() {
    local got="" want=""
    [ ! -e "$C/station" ] || got=$(grep -vx 'scripts/t/test-scan.sh' "$C/station" | sort)
    [ "$#" = 0 ] || want=$(printf '%s\n' "$@" | sort)
    [ "$got" = "$want" ] || ox_fail "started here: ${got:-nothing}, wanted: ${want:-nothing}"
}
gx_asked() { [ "$(wc -l < "$S/google.calls" | tr -d ' ') $(wc -l < "$S/boat.calls" | tr -d ' ')" = "$1 $2" ] || ox_fail "asked: $(cat "$S/google.calls" "$S/boat.calls")"; }
gx_sent() { [ "$(cut -f 2 "$S/sent/jobs" | grep -vx 'scripts/t/test-scan.sh' | sort)" = "$(printf '%s\n' "$@" | sort)" ] || ox_fail "sent: $(cat "$S/sent/jobs")"; }
gx_receipts() {
    local got="" want="" r
    [ ! -e "$W/.git/cr-prepublish-google/topic" ] || got=$(grep -v ' scripts/t/test-scan.sh ' "$W/.git/cr-prepublish-google/topic" | sort)
    for r in "$@"; do want="$want$tip scripts/t/$r"$'\n'; done
    [ "$got" = "$(printf '%s' "$want" | sort)" ] || ox_fail "receipts: ${got:-none}"
}
gx_ran() {
    local got
    [ "$(sed -n 1p "$W/.git/cr-prepublish/topic")" = 'v 3' ] || ox_fail "the certificate is not v 3"
    got=$(sed -n '13,$p' "$W/.git/cr-prepublish/topic" | grep -v -e '^ran here shellcheck ' -e '^ran [a-z]* evidence ' | sort)
    [ "$got" = "$(printf 'ran %s\n' "$@" | sort)" ] || ox_fail "the certificate says: $got"
}
gx_evidence() {
    local cert=$W/.git/cr-prepublish/topic line='ran here evidence none was run'
    [ "$1" != owed ] || line='ran owed evidence a recording is asked for before the merge'
    [ "$(sed -n 10p "$cert")" = "step evidence $1" ] && [ "$(tail -n 2 "$cert")" = $'ran here shellcheck it never leaves this computer\n'"$line" ] || ox_fail "the certificate says: $(cat "$cert")"
    if grep -q '^record ' "$C/log"; then ox_fail "the proof script was started here"; fi
    gx_verify ok
}
gx_verify() {
    local want=$1 rc=0
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-prepublish.sh" verify --branch topic --tip "$tip" --title-file "$title" --body-file "$body" > "$C/out" 2>&1 || rc=$?
    { [ "$want" = ok ] && [ "$rc" = 0 ]; } || { [ "$want" != ok ] && [ "$rc" != 0 ] && grep -qF -- "$want" "$C/out"; } || ox_fail "verify ended with $rc, wanted: $want"
}
gx_nothing() {
    ox_check 1
    ox_says "$1"
    gx_here
    gx_receipts
    ox_receipts
    ox_cert no
}

ox_case_google_green() {
    gx google
    ox_write docs/page text
    gx_plan ok ok2 good.test.mjs quick away
    ox_check 0
    gx_here
    gx_asked 1 0
    gx_sent scripts/t/test-ok.sh scripts/t/test-ok2.sh scripts/t/good.test.mjs fast-local documented-commands
    grep -q $'\tscripts/t/test-scan\\.sh$' "$S/sent/jobs" || ox_fail 'the listed scan did not go to the machine'
    gx_receipts 'test-ok.sh 0 google' 'test-ok2.sh 0 google' 'good.test.mjs 0 google'
    ox_receipts
    gx_ran 'google scripts/t/test-ok.sh' 'google scripts/t/test-ok2.sh' 'google scripts/t/good.test.mjs' 'google scripts/t/test-quick.sh' 'github scripts/t/test-away.sh' 'google documented-commands'
    ox_says 'PASS documented-commands'
    ox_says 'LOGS google '
    gx_verify ok
    ls "$W/.git/cr-prepublish-logs/$tip/"*/logs/batch.log > /dev/null || ox_fail "the logs are not kept"
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent documented-commands
    ox_says '[REUSED] scripts/t/good.test.mjs '
    gx_verify ok
}
ox_case_google_red() {
    local red
    gx google
    ox_write docs/page text
    gx_plan ok good.test.mjs quick
    for red in shell js fast commands; do
        case "$red" in
            shell) echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; echo "expected 3 got 4"; }' ;;
            *) printf 'code() { [ "$1" = %s ] && echo 1 || echo 0; }\nbody_was=$(declare -f body)\neval "said_${body_was}"\nbody() { said_body "$@"; echo "expected 3 got 4"; }\n' "$red" ;;
        esac > "$S/google.edit"
        rm -rf "$W/.git/cr-prepublish-google" "$W/.git/fast-local"
        : > "$S/google.calls"
        ox_check 1
        gx_here
        gx_asked 1 0
        ox_cert no
        ox_says 'expected 3 got 4'
        case "$red" in
            shell) gx_receipts 'test-ok.sh 7 google' 'good.test.mjs 0 google' ;;
            js) gx_receipts 'test-ok.sh 0 google' 'good.test.mjs 1 google' ;;
            fast) [ ! -e "$W/.git/fast-local" ] || ox_fail "a red job left a record" ;;
            commands) ox_says 'FAIL documented-commands: ' ;;
        esac
    done
    rm -rf "$S/google.edit" "$W/.git/fast-local"
    printf 'scripts/t/test-quick.sh\tflaky\tin-pool-retry\t-\t-\t-\n' > "$S/fast.tsv"
    ox_check 0
    gx_here
    grep -q '^ran github scripts/t/test-quick\.sh flaky$' "$W/.git/cr-prepublish/topic" || ox_fail "a suite that was red once does not go to GitHub by name"
}
ox_case_missing_row() {
    gx google
    ox_write docs/page text
    gx_plan ok
    gx_own
    mv "$oxa/scripts/cr/pr-check-offbox.sh" "$oxa/scripts/cr/real-client.sh"
    program "$oxa/scripts/cr/pr-check-offbox.sh" 'here=${0%/*} out=""
[ "$1" = run ] || exec bash "$here/real-client.sh" "$@"
bash "$here/real-client.sh" "$@" || exit
while [ "$1" != --out ]; do shift; done
grep -v "^documented-commands" "$2/verdicts" > "$2/fewer"
mv "$2/fewer" "$2/verdicts"'
    gx_publish "$CASE_NAME"
    gx_nothing 'a sent job has no single answer'
}
ox_case_logs_lost() {
    gx google
    gx_plan ok quick
    : > "$W/.git/cr-prepublish-logs"
    gx_nothing 'the logs cannot be saved'
    gx_asked 1 0
    [ ! -e "$W/.git/fast-local" ] || ox_fail "a run without its logs left a record"
    rm "$W/.git/cr-prepublish-logs"
    ox_check 0
    gx_here
}
ox_case_google_down() {
    local does
    gx google
    gx_plan ok good.test.mjs
    for does in '0 125 no machine of Google is left' '0 255 the connection to g1 was lost' '0 125 Google is closed: the money is used up' half; do
        rm -rf "$W/.git/cr-prepublish-google" && : > "$S/google.calls" && : > "$S/boat.calls"
        echo "$does" > "$S/google.does"
        ox_check 0
        gx_here
        gx_asked 1 1
        gx_ran 'boat scripts/t/test-ok.sh' 'boat scripts/t/good.test.mjs' 'skip documented-commands no-docs-skills-hooks'
        gx_receipts 'test-ok.sh 0 boat' 'good.test.mjs 0 boat'
        gx_verify ok
    done
}
ox_case_both_down() {
    gx google
    gx_plan ok good.test.mjs
    echo '0 125 no machine of Google is left' > "$S/google.does"
    echo '0 90 tcl-expect is not the pinned package' > "$S/boat.does"
    gx_nothing 'no result from a test machine'
    gx_plan ok quick
    : > "$S/google.calls" && : > "$S/boat.calls"
    gx_nothing 'no result from a test machine'
    rm "$S/boat.does" && echo 60 > "$S/hours" && : > "$S/google.calls"
    gx_nothing "Boat's plan has 60 hours left"
    gx_own
    echo '# changed' >> "$oxa/scripts/ci/suite-reasons.tsv"
    rm "$S"/*.does "$S/hours"
    gx_nothing 'the himmel copy in use has changed files'
    git -C "$oxa" -c user.name=t -c user.email=t@localhost commit -qam 'not public'
    gx_nothing 'of the himmel copy in use is not public'
}
ox_case_all_busy() {
    gx google
    gx_plan ok
    gx_own
    swap "$oxa/scripts/cr/pr-check-offbox.sh" 'until_secs=1200 ' 'until_secs=2 '
    swap "$oxa/scripts/cr/pr-check-offbox.sh" 'until_secs=2400' 'until_secs=4'
    gx_publish "$CASE_NAME"
    echo '0 75 every machine of Google is busy' > "$S/google.does"
    echo '0 125 every sandbox is busy and the pool is full' > "$S/boat.does"
    ox_check 75
    ox_says 'DEFER suites: no free machine'
    gx_here
    gx_receipts
    ox_cert no
    ox_check 0
    gx_sent scripts/t/test-ok.sh
    gx_asked 2 1
    gx_here
    ox_cert yes
}
ox_case_unknown_code() {
    gx google
    gx_plan ok quick
    gx_own
    program "$oxa/scripts/cr/pr-check-offbox.sh" 'case "$1" in place) echo google ;; tests-here) ;; *) exit 42 ;; esac'
    gx_nothing 'no result from a test machine'
}
ox_case_order() {
    gx boat-google
    gx_boat_measured
    gx_plan ok ok2
    ox_check 0
    gx_asked 0 1
    gx_ran 'boat scripts/t/test-ok.sh' 'boat scripts/t/test-ok2.sh' 'skip documented-commands no-docs-skills-hooks'
    rm -rf "$W/.git/cr-prepublish-google"
    gx_place google
    ox_check 0
    gx_asked 1 1
    gx_ran 'google scripts/t/test-ok.sh' 'google scripts/t/test-ok2.sh' 'skip documented-commands no-docs-skills-hooks'
    rm -rf "$W/.git/cr-prepublish-google" "$W/.git/cr-prepublish/topic"
    echo 'line_of() { case "$1" in *ok2*) echo "[FAIL] $1 (rc=7, 1s)" ;; *) echo "[PASS] $1 (1s)" ;; esac; }' > "$S/google.edit"
    ox_check 1
    gx_place boat-google
    ox_check 0
    gx_sent scripts/t/test-ok2.sh
    gx_ran "before scripts/t/test-ok.sh $tip" 'boat scripts/t/test-ok2.sh' 'skip documented-commands no-docs-skills-hooks'
    gx_receipts 'test-ok.sh 0 google' 'test-ok2.sh 7 google' 'test-ok2.sh 0 boat'
    gx_here
    gx_verify ok
}
gx_today() {
    local got="" want=""
    [ ! -s "$W/.git/cr-prepublish/topic.suites" ] || got=$(grep -v ' scripts/t/test-scan.sh ' "$W/.git/cr-prepublish/topic.suites")
    [ "$#" = 0 ] || want=$(printf '%s\n' "$@")
    [ "$got" = "$want" ] || ox_fail "today's receipts: ${got:-none}"
}
gx_red() { echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; }' > "$S/google.edit"; }
gx_green() { rm -f "$S/google.edit"; }
ox_case_both_files() {
    local suite=scripts/t/test-mine.sh first second
    gx google
    ox_write "$suite" '[ -z "${OX_FLIP:-}" ]'
    gx_plan mine
    ox_check 0
    gx_today
    gx_place boat
    OX_ENV=(OX_FLIP=1)
    ox_check 1
    gx_here "$suite"
    gx_today "$tip $suite 1"
    OX_ENV=()
    gx_place google
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent "$suite"

    rm -rf "$C/station" "$W/.git/cr-prepublish" "$W/.git/cr-prepublish-google"
    gx_place none
    ox_check 0
    gx_here "$suite"
    first=$tip
    ox_write note.txt later
    second=$tip
    gx_place google
    gx_red
    ox_check 1
    gx_today "$first $suite 0" "$second $suite 7 google"
    : > "$S/carry"
    ox_write note.txt latest
    gx_place none
    rm "$C/station"
    ox_check 0
    gx_here "$suite"
    ox_check 0
    gx_here "$suite"

    rm -rf "$C/station" "$W/.git/cr-prepublish" "$W/.git/cr-prepublish-google"
    gx_place google
    ox_check 1
    gx_green
    ox_check 0
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent
    gx_ran "before $suite $tip" 'skip documented-commands no-docs-skills-hooks'
    gx_here
    gx_place none
    ox_check 0
    gx_here "$suite"

    rm -rf "$C/station" "$W/.git/cr-prepublish"
    mkdir "$W/.git/cr-prepublish"
    printf '%s\n' "$tip $suite 1" "$tip $suite 125 google" > "$W/.git/cr-prepublish/topic.suites"
    echo "$tip $suite 0 google" > "$W/.git/cr-prepublish-google/topic"
    gx_place google
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent "$suite"

    printf '%s\n' "$first $suite 1" > "$W/.git/cr-prepublish/topic.suites"
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent
}
ox_case_red_codes() {
    local suite=scripts/t/good.test.mjs edit
    gx google
    gx_plan good.test.mjs
    for edit in 'body() { :; }' 'last() { :; }' 'code() { echo zero; }'; do
        rm -rf "$C/station" "$W/.git/cr-prepublish" "$W/.git/cr-prepublish-google"
        gx_place google
        echo "$edit" > "$S/google.edit"
        ox_check 1
        gx_receipts 'good.test.mjs 125 google'
        gx_today "$tip $suite 125 google"
        gx_green
        : > "$S/google.calls"
        ox_check 0
        gx_asked 1 0
        gx_sent "$suite"
        gx_here
        gx_place none
        ox_check 0
        gx_here "$suite"
    done
}
ox_case_broken_lines() {
    local kept ok=scripts/t/test-ok.sh ok2=scripts/t/test-ok2.sh line
    gx google
    gx_plan ok ok2
    ox_check 0
    kept=$W/.git/cr-prepublish-google/topic
    cp "$kept" "$C/good"
    for line in "$tip $ok google" "$tip $ok zero google" "${tip:0:20}" "$tip $ok 0 google more" "${tip}0 $ok 0 google"; do
        { cat "$C/good"; printf '%s\n' "$line"; } > "$kept"
        : > "$S/google.calls"
        ox_check 0
        gx_asked 1 0
        case "$line" in *zero*) gx_sent "$ok" ;; *) gx_sent "$ok" "$ok2" ;; esac
    done
    { cat "$C/good"; echo "$tip $ok"; echo "$tip $ok 0 google"; } > "$kept"
    ox_check 0
    gx_sent "$ok2"
    gx_ran "before $ok $tip" "google $ok2" 'skip documented-commands no-docs-skills-hooks'
    echo "$tip $ok" > "$kept"
    printf '%s\n' "$tip $ok 0" "$tip $ok2 0" > "$W/.git/cr-prepublish/topic.suites"
    ox_check 0
    gx_sent "$ok" "$ok2"
    gx_here
}
ox_case_listed() {
    gx google 70002
    gx_boat_measured
    gx_plan ok quick
    ox_check 0
    ox_says 'OFFBOX not run at boat: this change may not go to Boat'
    gx_asked 1 0
    gx_here
    rm -rf "$W/.git/cr-prepublish-google" "$W/.git/cr-prepublish" "$W/.git/fast-local"
    for place in google boat-google; do
        gx_place "$place"
        : > "$S/google.calls"
        echo '0 125 no machine of Google is left' > "$S/google.does"
        gx_nothing 'no result from a test machine'
        : > "$S/google.calls"
        echo '0 75 every machine of Google is busy' > "$S/google.does"
        ox_check 75
        ox_says 'DEFER suites: no free machine'
        gx_receipts
        gx_here
        ox_cert no
        gx_asked 1 0
    done
    if [ -e "$S/boat.status" ]; then ox_fail "Boat was asked about its hours"; fi
    if grep -qE '(^|[^[:alnum:]])0*7000[23]([^[:alnum:]]|$)' "$C/out"; then ox_fail "a number of the list is named"; fi
}
ox_case_station_row() {
    gx google
    printf 'station\tscripts/t/test-ok.sh\ta row of this change\n' >> "$W/scripts/ci/suite-reasons.tsv"
    ox_write note.txt again
    ox_write scripts/t/hub.test.mjs "import { test } from 'node:test';"
    gx_plan ok flip hub.test.mjs
    ox_check 0
    gx_sent scripts/t/test-ok.sh
    gx_here
    gx_receipts 'test-ok.sh 0 google'
    ox_receipts
    if grep -q '^SUITE .* = PASS' < <(grep -E 'test-flip|hub\.test' "$C/out"); then ox_fail "a suite left to GitHub counts as passed"; fi
    ox_says 'SUITE scripts/t/test-flip.sh = SKIP left to github, a ruled skip with its run and sum is owed: it starts a tool the machines lack'
    ox_says 'SUITE scripts/t/hub.test.mjs = SKIP left to github, a ruled skip with its run and sum is owed: it starts node itself'
    gx_ran 'google scripts/t/test-ok.sh' 'github scripts/t/test-flip.sh it starts a tool the machines lack' 'github scripts/t/hub.test.mjs it starts node itself' \
        'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
}
ox_case_station_on_machine() {
    gx google
    ox_write scripts/t/own.test.mjs "import { test } from 'node:test';"
    gx_plan unlisted own.test.mjs
    echo 'cut=true
line_of() { :; }
manifest() { echo "unrun scripts/t/test-unlisted.sh"; }' > "$S/google.edit"
    ox_check 1
    ox_says 'not finished at google: scripts/t/test-unlisted.sh'
    gx_here
    ox_cert no
    rm -rf "$S/google.edit" "$W/.git/cr-prepublish-google" "$W/.git/cr-prepublish"
    : > "$S/google.calls"
    echo '0 125 no machine of Google is left' | tee "$S/google.does" > "$S/boat.does"
    gx_nothing 'no result from a test machine'
    rm "$S/google.does" "$S/boat.does"
    ox_check 0
    gx_sent scripts/t/test-unlisted.sh scripts/t/own.test.mjs
    gx_here
    gx_ran 'google scripts/t/test-unlisted.sh one case is skipped there' 'google scripts/t/own.test.mjs two cases are skipped there' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
}
ox_case_station_fast() {
    gx google
    gx_own
    printf 'station\tscripts/t/test-quick.sh\ta tool is missing there\n' >> "$oxa/scripts/ci/suite-reasons.tsv"
    gx_publish "$CASE_NAME"
    gx_plan ok quick
    ox_check 0
    gx_here
    gx_sent scripts/t/test-ok.sh fast-local
    gx_ran 'google scripts/t/test-ok.sh' 'google scripts/t/test-quick.sh a tool is missing there' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
}
ox_case_evidence_owed() {
    gx google
    gx_boat_measured
    ox_owes
    gx_plan ok
    for place in google boat-google; do
        rm -rf "$W/.git/cr-prepublish-google" "$W/.git/cr-prepublish"
        gx_place "$place"
        ox_check 0
        ox_says 'SKIP evidence owed: the recording is asked for before the merge'
        gx_here
        gx_ran "${place%-google} scripts/t/test-ok.sh" 'skip documented-commands no-docs-skills-hooks'
        gx_evidence owed
    done
}
ox_case_evidence_not_owed() {
    gx google
    gx_plan ok
    ox_check 0
    gx_evidence skip
}
ox_case_evidence_owed_fenced() {
    gx google
    ox_owes
    gx_plan ok flip
    ox_write scripts/t/one.pem x
    ox_check 0
    gx_asked 0 0
    gx_here scripts/t/test-ok.sh scripts/t/test-flip.sh
    gx_evidence owed
}
ox_case_evidence_as_today() {
    gx none
    ox_owes
    gx_plan ok
    ox_check 0
    ox_says 'PASS evidence'
    grep -q '^record ' "$C/log" || ox_fail "the proof script was not started"
    [ "$(sed -n '1p;10p' "$W/.git/cr-prepublish/topic")" = $'v 2\nstep evidence 0' ] || ox_fail "the certificate is not today's"
}
ox_case_fenced_path() {
    gx google
    gx_plan ok good.test.mjs quick
    echo '0 4 x' | tee "$S/google.does" > "$S/boat.does"
    gx_nothing 'no result from a test machine'
    gx_asked 1 1
    ox_write docs/page text
    ox_write scripts/t/one.pem x
    ox_check 0
    gx_asked 1 1
    gx_here scripts/t/test-ok.sh scripts/t/good.test.mjs fast-local documented-commands
    gx_ran 'here scripts/t/test-ok.sh fenced path' 'here scripts/t/good.test.mjs fenced path' 'here scripts/t/test-quick.sh fenced path' 'here documented-commands fenced path'
    gx_verify ok
}
ox_case_edited_suite() {
    gx google
    ox_write scripts/t/test-ok.sh 'exit 0 # edited'
    gx_plan ok
    ox_check 0
    gx_sent scripts/t/test-ok.sh
    gx_here
}
ox_case_limits_and_empty() {
    gx google
    ox_write docs/page text
    gx_plan ok ok2 good.test.mjs
    echo 'cut=true
line_of() { case "$1" in *ok.sh) echo "[PASS] $1 (1s)" ;; esac; }
manifest() { echo "ran 0 scripts/t/test-ok.sh"; echo "unrun scripts/t/test-ok2.sh"; }
filter="del(.jobs[] | select(.kind == \"commands\"))"' > "$S/google.edit"
    ox_check 1
    ox_says 'not finished at google: scripts/t/test-ok2.sh'
    ox_says 'not finished at google: documented-commands'
    gx_receipts 'test-ok.sh 0 google' 'good.test.mjs 0 google'
    ox_cert no
    gx_here
    ox_new "$CASE_NAME-2" && gx google || ox_fail set-up
    gx_plan away
    ox_check 0
    gx_asked 1 0
    gx_sent
    grep -q $'\tscripts/t/test-scan\\.sh$' "$S/sent/jobs" || ox_fail 'the listed scan did not go to the machine'
    gx_ran 'github scripts/t/test-away.sh' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
}
ox_case_off_as_today() {
    local value
    gx google
    gx_plan ok
    ox_check 0
    gx_receipts 'test-ok.sh 0 google'
    for value in '{"policy":{}}' '{"policy":{"PREPUBLISH_OFFBOX":"Google"}}' '{"policy":{"PREPUBLISH_OFFBOX":"yes"}}'; do
        rm -rf "$C/station" "$W/.git/cr-prepublish" && : > "$S/google.calls"
        printf '%s' "$value" > "$C/home/.himmel/config.json"
        ox_check 0
        gx_asked 0 0
        gx_here scripts/t/test-ok.sh
        ox_receipts ok=0
        [ "$(sed -n 1p "$W/.git/cr-prepublish/topic") $(wc -l < "$W/.git/cr-prepublish/topic" | tr -d ' ')" = 'v 2 12' ] || ox_fail "the certificate is not today's"
    done
    gx_receipts 'test-ok.sh 0 google'
}
ox_case_certificate_v3() {
    local cert edit
    gx google
    gx_plan ok flip
    ox_check 0
    cert=$W/.git/cr-prepublish/topic
    gx_verify ok
    cp "$cert" "$C/good"
    for edit in '/^ran google /d' '/^ran here shellcheck/d' '/ documented-commands /d' 's/^ran google /ran mars /' 's/^\(ran here [^ ]*\).*/\1/' 's/^ran here shellcheck/ran google shellcheck/' \
        's/^ran google .*/ran before scripts\/t\/test-ok.sh/' 's/^ran google scripts\/t\/test-ok/ran google scripts\/t\/test-flip/' '1s/.*/v 2/' '1s/.*/v 4/' \
        '10s/.*/step evidence 0/' '10s/.*/step evidence owed/' 's/^ran here evidence .*/ran owed evidence a recording is asked for before the merge/' \
        's/^ran google \(.*\)/ran owed \1 a recording is asked for before the merge/'; do
        sed "$edit" "$C/good" > "$cert"
        ! cmp -s "$C/good" "$cert" || ox_fail "control: nothing changed: $edit"
        gx_verify invalid-format
    done
    sed '8s/ 0 / github /' "$C/good" > "$cert"
    ! cmp -s "$C/good" "$cert" || ox_fail "control: nothing changed: suites github"
    gx_verify "REFUSED tests-github: main's suite coverage"
    sed -n '1,12p' "$C/good" > "$cert"
    gx_verify invalid-format
    sed -n '1,12p' "$C/good" | sed '1s/.*/v 2/' > "$cert"
    gx_verify ok
    sed -e '10s/.*/step evidence owed/' -e 's/^ran here evidence .*/ran owed evidence a recording is asked for before the merge/' "$C/good" > "$cert"
    gx_verify ok
    cp "$cert" "$C/owed"
    for edit in 's/^ran owed evidence .*/ran here evidence none was run/' '10s/.*/step evidence skip/' '10s/.*/step evidence 0/' '/^ran owed evidence /d'; do
        sed "$edit" "$C/owed" > "$cert"
        ! cmp -s "$C/owed" "$cert" || ox_fail "control: nothing changed: $edit"
        gx_verify invalid-format
    done
}
ox_case_skips() {
    gx google
    gx_plan daily ok
    echo 'line_of() { case "$1" in *daily*) echo "[SKIP] $1 — it runs once a day" ;; *) echo "[PASS] $1 (1s)" ;; esac; }
manifest() { echo "skip scripts/t/test-daily.sh"; echo "ran 0 scripts/t/test-ok.sh"; echo "ran 0 scripts/t/test-scan.sh"; }' > "$S/google.edit"
    ox_check 0
    ox_says 'SUITE scripts/t/test-daily.sh = SKIP it runs once a day'
    gx_ran 'skip scripts/t/test-daily.sh it runs once a day' 'google scripts/t/test-ok.sh' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
    ox_new "$CASE_NAME-2" && gx google || ox_fail set-up
    gx_plan ok
    printf '%s\n' 'body() { suites | while read -r suite; do line_of "$suite"; done; printf "== Summary ==\n PASS: 2\n skipped=1 deferred=0\n"; }' \
        'skips() { echo scripts/t/test-ok.sh; }' > "$S/google.edit"
    ox_check 0
    ox_says '[SKIPPED CASES] scripts/t/test-ok.sh'
    gx_here
}
ox_case_boat_not_measured() {
    gx boat-google
    gx_plan ok quick
    gx_nothing "boat-google can't be used yet: Boat's time isn't measured"
    gx_asked 0 0
}
gx_replay() {
    local got=no
    ! grep -q '^replay ' "$C/log" || got=yes
    [ "$got" = "$1" ] || ox_fail "the model replay was started: $got, wanted: $1"
}
gx_ordinary() {
    local cert=$W/.git/cr-prepublish/topic
    OX_ENV=(REPLAY=CLEAR-BOUNDED)
    : > "$C/log"
    ox_check 0
    gx_replay yes
    [ "$(sed -n 1p "$cert")" = 'v 2' ] || ox_fail "the certificate is not v 2"
    if grep -q model-replay "$cert"; then ox_fail "the certificate names a replay"; fi
    gx_verify ok
    echo "ran $1" >> "$cert"
    gx_verify invalid-format
}
ox_case_replay_owed() {
    local line='owed model-replay m: the merge waits for the run on Boat'
    gx boat-google
    gx_boat_measured
    ox_write scripts/t/covered text
    gx_plan ok
    OX_ENV=(REPLAY=CONFIRMED)
    ox_check 0
    gx_here
    gx_replay no
    ox_says 'SKIP model-replay owed: m'
    gx_ran "$line" 'boat scripts/t/test-ok.sh' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
    local offbox=$oxa/scripts/cr/pr-check-offbox.sh
    cp "$offbox" "$C/offbox.saved" && { printf 'case "$*" in left-out) echo boat; exit 0 ;; *replay-jobs*) echo "$*" >> %q; . %q; exit ;; esac\n' "$C/replay-asked" "$C/replay-answer" && cat "$C/offbox.saved"; } > "$offbox" &&
        echo 'echo "OFFBOX none: stand-in" >&2; exit 1' > "$C/replay-answer" && gx_publish "$CASE_NAME" || ox_fail set-up
    ox_check 0
    gx_replay no
    ox_says 'SKIP model-replay owed: m: stand-in'
    [ "$(grep -c -- '--order boat ' "$C/replay-asked")" = 1 ] || ox_fail 'the model run did not get one start of its own on Boat'
    if grep -q model-replay "$S/sent/jobs"; then ox_fail "the check's own start carries the model run"; fi
    gx_red && cp "$S/google.edit" "$S/boat.edit" || ox_fail set-up
    ox_write scripts/t/again text
    : > "$C/replay-asked"
    ox_check 1
    ox_says 'SKIP model-replay earlier-failure'
    [ ! -s "$C/replay-asked" ] || ox_fail 'a red suite still got the model run a start'
    gx_green && rm "$S/boat.edit" || ox_fail set-up
    ox_write scripts/t/after text
    cat > "$C/replay-answer" <<'GXREPLAY'
while [ $# -gt 1 ]; do case "$1" in --out) to=$2 ;; --base) base=$2 ;; --head) head=$2 ;; esac; shift; done
mkdir -p "$to/logs" && echo boat > "$to/place" && : > "$to/logs/batch.log" && printf 'model-replay\tpass\t0\t1\t-\n' > "$to/verdicts" &&
    jq -n --arg h "$head" --arg b "$base" --arg a "$(git -C "$HIMMEL_REPO" rev-parse HEAD)" '{v: 1, head: $h, base: $b, anchor: $a, models: [{id: "m", verdict: "CLEAR-BOUNDED", reason: "", infra: null, bundle: "b", started: true, file: null}]}' > "$to/replay.json"
GXREPLAY
    ox_check 0
    gx_here
    gx_replay no
    grep -Fxq 'ran boat model-replay m' "$W/.git/cr-prepublish/topic" || ox_fail "the certificate does not name the answer of Boat: $(cat "$W/.git/cr-prepublish/topic")"
    gx_verify ok
    cat "$C/offbox.saved" > "$offbox" && gx_publish "$CASE_NAME" || ox_fail set-up
    sed -i.kept '/ model-replay /d' "$W/.git/cr-prepublish/topic" && rm "$W/.git/cr-prepublish/topic.kept"
    gx_verify "REFUSED model-replay: the certificate and main's model registry differ on what is owed"
    ox_write scripts/t/one.pem x
    ox_check 0
    gx_here scripts/t/test-ok.sh
    gx_replay no
    gx_ran "$line" 'here scripts/t/test-ok.sh fenced path' 'skip documented-commands no-docs-skills-hooks'
    gx_verify ok
    gx_place none
    ox_check 1
    gx_replay yes
    ox_says 'FAIL model-replay: m0: '
    gx_ordinary "$line"
    oxa=$ox/anchor
    ox_new "$CASE_NAME-2" && ox_write scripts/t/covered text || ox_fail set-up
    OX_LIST=ok OX_ENV=(REPLAY=CONFIRMED)
    ox_check 1
    gx_replay yes
    ox_says '[OFFBOX] scripts/t/test-ok.sh'
    ox_says 'FAIL model-replay: m0: '
    gx_ordinary "$line"
}
gx_state() { (cd "$W/.git" && find cr-prepublish cr-prepublish-google fast-local cr-critic-scores.jsonl -type f -exec sha256sum {} + 2> /dev/null | sort -k 2); }
gx_trial() {
    local want=$1 rc=0
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-prepublish.sh" check --title-file "$title" --body-file "$body" --trial google --google-hostkey "ssh-ed25519 made-up" > "$C/out" 2>&1 || rc=$?
    [ "$rc" = "$want" ] || ox_fail "the trial ended with $rc, wanted $want"
}
gx_gates() {
    local want=$1 gate rc
    for gate in 'pr_head_certified "$PWD" topic "$1"' 'pr_head_certified "$PWD" topic "$1" --record-only'; do
        rc=0
        ox_env "$BASH" -c '. "$HIMMEL_REPO/scripts/lib/pr-head-reviewed.sh" && '"$gate" _ "$tip" > "$C/gate" 2>&1 || rc=$?
        [ "$rc" = "$want" ] || ox_fail "the gate of a push or a pull request ended with $rc, wanted $want: $(cat "$C/gate")"
    done
}
ox_case_trial() {
    local before
    gx none
    gx_plan ok good.test.mjs quick
    ox_env "$BASH" "$oxa/scripts/cr/pr-check-prepublish.sh" check --title-file "$title" --body-file "$body" --google-hostkey "ssh-ed25519 made-up" > "$C/out" 2>&1 || rc=$?
    [ "$rc" = 2 ] || ox_fail "a real check with a host key ended with $rc"
    gx_asked 0 0
    gx_trial 9
    grep -qF -- ' --google-hostkey ssh-ed25519 made-up ' "$S/google.calls" || ox_fail "the trial does not pass the host key on"
    gx_here
    gx_asked 1 0
    ox_says 'TRIAL google: this check counts for nothing'
    ox_says 'SKIP review trial'
    ox_says 'SKIP evidence trial'
    [ "$(sed -n 1p "$W/.git/cr-prepublish-trial/topic")" = 'TRIAL google' ] || ox_fail "the trial's certificate"
    [ -z "$(gx_state)" ] || ox_fail "the trial left: $(gx_state)"
    if grep -q '^review ' "$C/log"; then ox_fail "the trial asked for the review"; fi
    gx_verify missing-certificate
    gx_gates 1
    gx_place google
    : > "$S/google.calls"
    ox_check 0
    gx_asked 1 0
    gx_sent scripts/t/test-ok.sh scripts/t/good.test.mjs fast-local
    gx_verify ok
    gx_gates 0
    before=$(gx_state)
    gx_trial 9
    echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; }' > "$S/google.edit"
    gx_trial 1
    [ ! -e "$W/.git/cr-prepublish-trial/topic" ] || ox_fail "a red trial left a certificate"
    [ -n "$before" ] && [ "$(gx_state)" = "$before" ] || ox_fail "a trial changed what a real check left"
    gx_verify ok
    rm "$S/google.edit"
    gx_trial 9
    cp "$W/.git/cr-prepublish-trial/topic" "$W/.git/cr-prepublish/topic"
    gx_verify invalid-format
    gx_gates 1
}
gx_policy() { echo "{\"policy\":{$1}}" > "$C/home/.himmel/config.json"; }
gx_as_before() {
    rm -rf "$C/station" "$W/.git/cr-prepublish" "$W/.git/fast-local"
    ox_check 0
    gx_here scripts/t/test-ok.sh scripts/t/good.test.mjs fast-local documented-commands
    gx_verify ok
}
gx_stopped() {
    rm -f "$C/station" && : > "$C/log"
    ox_check 2
    ox_says "$1"
    gx_here
    gx_asked 0 0
    [ ! -s "$C/log" ] || ox_fail "started: $(cat "$C/log")"
}
ox_case_tests_here() {
    local off='"PREPUBLISH_TESTS_HERE":"off"' stop='no test may start on this computer (PREPUBLISH_TESTS_HERE is off): run check --tests github'
    local cert=$W/.git/cr-prepublish/topic code
    gx none
    gx_own
    ox_write docs/page text
    gx_plan ok good.test.mjs quick
    gx_as_before
    gx_policy '"PREPUBLISH_TESTS_HERE":"on"'
    gx_as_before
    rm "$C/home/.himmel/config.json"
    gx_as_before
    OX_ENV=(PREPUBLISH_TESTS_HERE=off)
    gx_as_before
    cp "$cert" "$C/older"
    OX_ENV=(REPLAY=CLEAR-BOUNDED)
    gx_policy "$off"
    gx_stopped "$stop"
    cmp -s "$C/older" "$cert" || ox_fail "the older certificate was touched"
    rm -rf "$W/.git/cr-prepublish"
    printf '{"policy"' > "$C/home/.himmel/config.json"
    gx_stopped 'cannot tell whether a test may start on this computer'
    ox_says 'cannot be read as settings'
    gx_policy "$off"
    ox_owes
    gx_plan ok good.test.mjs quick flip unlisted
    gx_stopped "$stop"
    gx_policy "$off,\"PREPUBLISH_OFFBOX\":\"boat\""
    ox_down
    gx_stopped "$stop"
    [ ! -e "$C/down.log" ] || ox_fail "Boat was asked"
    gx_policy "$off,\"PREPUBLISH_OFFBOX\":\"boat-google\""
    gx_stopped "$stop"
    ox_write scripts/t/one.pem x
    gx_stopped "$stop"
    ox_cert no
    gx_policy ''
    mv "$oxa/scripts/cr/pr-check-offbox.sh" "$oxa/scripts/cr/real-client.sh"
    for code in 1 2; do
        program "$oxa/scripts/cr/pr-check-offbox.sh" '[ "$1" != tests-here ] || { echo "a made-up reason" >&2; exit '"$code"'; }
exec bash "${0%/*}/real-client.sh" "$@"'
        gx_stopped 'cannot tell whether a test may start on this computer'
        ox_says 'a made-up reason'
    done
    ox_cert no
    ox_new "$CASE_NAME-2" && gx none || ox_fail set-up
    gx_policy "$off"
    gx_plan ok
    gx_trial 9
    gx_here
    gx_asked 1 0
}
offbox_cases() {
    local c n=0 bad=0
    for c in "$@"; do
        case " $OX_CASES $GX_CASES " in *[[:space:]]"$c"[[:space:]]*) ;; *) echo "FAIL unknown case $c"; return 1 ;; esac
    done
    if [ "$(uname -s)" != Linux ] || [ "$(id -u)" = 0 ]; then echo "SKIP the off-box cases: the guest needs Linux and a user other than root"; return 0; fi
    ox_setup && gx_setup || { echo "FAIL off-box set-up"; return 1; }
    for c in "$@"; do
        (ox_new "$c" || exit 1; "ox_case_${c//-/_}"; echo "PASS $c") > "$ox/$c.log" 2>&1 &
        n=$((n + 1))
        [ $((n % 4)) != 0 ] || wait
    done
    wait
    for c in "$@"; do
        cat "$ox/$c.log"
        grep -Fxq "PASS $c" "$ox/$c.log" || bad=1
    done
    grep -h '^FAIL ' "$ox"/*.log
    return "$bad"
}
if [ "$part" = a ]; then
# shellcheck disable=SC2086
if ! (trap - ERR EXIT; set +E; if [ "$#" -gt 0 ]; then offbox_cases "$@"; else offbox_cases $OX_CASES $GX_CASES; fi); then fail "off-box cases"; fi
[ "$#" = 0 ] || exit 0

git checkout -q -B topic
echo work > scripts/sample/code
echo 'exit 8' >> scripts/sample/test-extra.sh
commit work
BROKEN=1 check 1
has 'FAIL suites:'
grep -Eq '^TIMES +[0-9]+s total$' <<< "$out" || fail "failed check lost its timing table: $out"
has 'SKIP coderabbit github-app'
has 'SKIP evidence evidence: not required'
check 0
for phase in setup fetch impact-list shell-suites review certificate total; do
    grep -Eq "^TIMES +[0-9]+s $phase$" <<< "$out" || fail "missing time for $phase: $out"
done
grep -qx 'final=1' "$LOG" || fail "the shell batch was not marked as the final check"
grep -q '^--check .* --record --branch topic --head ' "$LOG"
grep -q 'runner .*--skip-extra scripts/sample/test-mapped.sh' "$LOG"
grep -q '^wait=600$' "$LOG" || fail "the runner does not queue 600s for the suite lock by default"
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
for suite in extra mapped; do has "[REUSED] scripts/sample/test-$suite.sh (passed at "; done
git reset -q --soft HEAD~2
git commit -qm 'squashed'
: > "$LOG"
check 0
if grep -q '^ran ' "$LOG"; then fail "a rewritten branch with the same tree reran a passed suite: $(cat "$LOG")"; fi
has '[REUSED] scripts/sample/test-mapped.sh (passed at '
echo rework >> scripts/sample/code
git commit -qam 'squashed, with a code change' --amend
: > "$LOG"
check 0
grep -q '^ran scripts/sample/test-mapped.sh' "$LOG" || fail "a rewritten branch that changes a suite input reused its pass"
if grep -q '^ran scripts/sample/test-extra.sh' "$LOG"; then fail "a rewritten branch reran a suite with no changed input"; fi
if [[ "$out" == *'[REUSED] scripts/sample/test-mapped.sh'* ]]; then fail "a rerun suite was reported as reused: $out"; fi
git commit -q --amend -m 'reworded'
: > "$LOG"
check 0
grep -q '^ran scripts/sample/test-extra.sh' "$LOG" || fail "a pass from a second rewritten head was reused"
if grep -q '^ran scripts/sample/test-mapped.sh' "$LOG"; then fail "the newest rewritten head with the same tree reran its suite"; fi
git commit -q --amend -m 'reworded again'
: > "$LOG"
RANGE_RED=1 check 0
for suite in extra mapped; do grep -q "^ran scripts/sample/test-$suite.sh" "$LOG" || fail "$suite was reused though its changed inputs could not be listed"; done
if [[ "$out" == *'[REUSED]'* ]]; then fail "a suite was reported as reused without its changed inputs: $out"; fi
sed "s|^[0-9a-f]* scripts/sample/test-extra.sh 0\$|$(printf '%040d' 7) scripts/sample/test-extra.sh 0|" "$cert.suites" > "$tmp/suites.lost"
grep -q "^$(printf '%040d' 7) " "$tmp/suites.lost" || fail "no receipt to detach"
cp "$tmp/suites.lost" "$cert.suites"
echo touch >> unrelated
commit 'after a lost receipt'
: > "$LOG"
check 0
grep -q '^ran scripts/sample/test-extra.sh' "$LOG" || fail "a receipt whose commit is gone was reused"
echo exit >> scripts/sample/test-extra.sh
commit edit
check 0
grep -q '^ran scripts/sample/test-extra.sh' "$LOG"
echo more >> scripts/sample/code
commit mapped
check 0
grep -q '^ran scripts/sample/test-mapped.sh' "$LOG"
[ -e "$cert" ] || fail "recheck: no certificate to start from"
review_stub="$HIMMEL_REPO/scripts/cr/clear-review-marker.sh"
cp "$review_stub" "$tmp/review.keep"
printf '%s\n' ': > "$LOG.in-review"' 'for ((i = 0; i < 300; i++)); do [ ! -e "$LOG.in-review" ] && exit 0; sleep 0.1; done' 'exit 1' > "$review_stub"
"$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/recheck.out" 2>&1 &
recheck=$!
for ((i = 0; i < 600; i++)); do [ ! -e "$LOG.in-review" ] || break; sleep 0.1; done
[ -e "$LOG.in-review" ] || fail "recheck: the second check never reached the review: $(cat "$tmp/recheck.out")"
kill -s TERM "$recheck"
sleep 0.3
rm -f "$LOG.in-review"
rc=0
wait "$recheck" || rc=$?
cp "$tmp/review.keep" "$review_stub"
[ "$rc" = 143 ] || fail "recheck: rc=$rc $(cat "$tmp/recheck.out")"
[ ! -e "$cert" ] || fail "recheck: an interrupted second check of the same head left the old certificate"
run 1 verify --branch topic --tip "$(git rev-parse HEAD)"
has missing-certificate
printf '%s\n' ': > "$LOG.in-review"' 'for ((i = 0; i < 300; i++)); do [ ! -e "$LOG.in-review" ] && exit 0; sleep 0.1; done' 'exit 1' > "$review_stub"
mkfifo "$tmp/pipe"
perl -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV' "$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/pipe" 2>&1 &
piped=$!
exec 9< "$tmp/pipe"
for ((i = 0; i < 600; i++)); do [ ! -e "$LOG.in-review" ] || break; sleep 0.1; done
[ -e "$LOG.in-review" ] || fail "closed pipe: the check never reached the review"
[ -d .git/himmel-prepublish/topic.lock ] || fail "closed pipe: the check holds no branch lock"
exec 9<&-
rm -f "$LOG.in-review"
rc=0
wait "$piped" || rc=$?
cp "$tmp/review.keep" "$review_stub"
[ "$rc" = 141 ] || fail "closed pipe: rc=$rc, the check did not die on the pipe"
[ ! -e .git/himmel-prepublish/topic.lock ] || fail "closed pipe: a closed output pipe left the branch lock"
echo defer >> scripts/sample/code
commit defer
: > "$LOG"
LOCKED=5 check 75
grep -Eq '^TIMES +[0-9]+s shell-suites$' <<< "$out" || fail "deferred suite wait was not timed"
has 'DEFER suites: suite slots busy after 600s'
has 'not a pass'
[ ! -e "$cert" ] || fail "a deferred suite run left a certificate"
rm -f "$LOG.verdicts"
UNIT=1 FAST=pass LOCKED=5 check 75
[ ! -e "$cert" ] || fail "a deferred run with local-only and fast-local suites left a certificate"
[ ! -e "$LOG.verdicts" ] || fail "a deferred run reached the verdict check: $(cat "$LOG.verdicts")"
if [[ "$out" == *'= CI'* ]]; then fail "a deferred run marked a suite CI: $out"; fi
SUITE_LOCK_WAIT=7 LOCKED=5 check 75
has 'busy after 7s'
grep -q '^wait=7$' "$LOG" || fail "SUITE_LOCK_WAIT does not override the default"
if [[ "$out" == *'PASS suites'* || "$out" == *'FAIL review'* ]]; then fail "a deferred run went on: $out"; fi
FAST=pass FAST_RC=2 LOCKED=5 check 1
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
cp "$cert" "$tmp/whole"
: > "$LOG"
check 0 --files-only
has 'FILES-ONLY:'
cmp -s "$cert" "$tmp/whole" || fail "a files-only run changed the certificate"
if grep -Eq '^(runner|ran|record|doccmd) ' "$LOG"; then fail "a files-only run started suites: $(cat "$LOG")"; fi
REVIEW=14 check 1 --files-only
has 'FAIL review:'
[[ "$out" != *'FILES-ONLY:'* ]] || fail "a failed files-only run said no gate failed: $out"
cmp -s "$cert" "$tmp/whole" || fail "a failed files-only run changed the certificate"
git update-ref refs/remotes/origin/topic HEAD
REVIEW=14 check 1 --files-only
has 'FAIL review:'
git update-ref -d refs/remotes/origin/topic
check 2 --files-only --trial google
has 'do not go together'
mkdir -p "$HIMMEL_REPO/scripts/vm/boat" "$HOME/.himmel"
echo '{"policy":{"PREPUBLISH_OFFBOX":"boat","PREPUBLISH_LEFT_OUT":"boat"}}' > "$HOME/.himmel/config.json"
cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox.sh" "$tmp/offbox.saved"
cp "$HIMMEL_REPO/scripts/lib/vm-places.sh" "$tmp/vm-places.saved"
client=$(cat "$tmp/offbox.saved")
was='$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)'
now='$HOME/.himmel/config.json'
[[ "$client" == *"$was"* ]] || fail "the read of the account settings has another spelling"
printf '%s\n' "${client//"$was"/$now}" > "$HIMMEL_REPO/scripts/cr/pr-check-offbox.sh"
echo 'exit 3' > "$HIMMEL_REPO/scripts/lib/vm-places.sh"
pool_says() {
    printf 'echo %s\n' "'{\"remote\":{\"vm_hours_remaining\":$1},\"sandboxes\":[],\"starts_last_day\":$2}'" > "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh"
}
pool_says 5 1
check 0 --files-only
[[ "$out" != *' pool: '* ]] || fail "a run that needs no Boat read the pool: $out"
check 75 --files-only --tests boat
has 'DEFER pool: 5 hours are left'
echo 'echo "{\"startsPerDay\":3}"' > "$HIMMEL_REPO/scripts/lib/vm-places.sh"
pool_says 500 3
check 75 --files-only --tests boat
has 'DEFER pool: 3 of 3 Boat starts'
pool_says 500 2
check 0 --files-only --tests boat
has 'NOTE pool: open 500 hours left'
pool_says 60.005 1
check 75 --files-only --tests boat
has 'DEFER pool: 60 hours are left'
pool_sandbox() {
    printf 'echo %s\n' "'{\"remote\":{\"vm_hours_remaining\":500},\"sandboxes\":[{\"state\":\"warm\",\"idle_seconds\":$1,\"idle_ttl\":600}],\"starts_last_day\":3}'" > "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh"
}
pool_sandbox 10
check 0 --files-only --tests boat
has 'NOTE pool: open 500 hours left, 3 starts in the last day, 1 idle sandboxes'
pool_sandbox 600
check 75 --files-only --tests boat
has 'DEFER pool: 3 of 3 Boat starts'
pool_says 500 '"2"'
check 0 --files-only --tests boat
has 'NOTE pool: the state of the Boat pool cannot be read'
rm -r "$HIMMEL_REPO/scripts/vm/boat"
check 0 --files-only --tests boat
has 'NOTE pool: the state of the Boat pool cannot be read'
cp "$tmp/offbox.saved" "$HIMMEL_REPO/scripts/cr/pr-check-offbox.sh"
cp "$tmp/vm-places.saved" "$HIMMEL_REPO/scripts/lib/vm-places.sh"
rm "$HOME/.himmel/config.json" "$cert"
check 0 --files-only
has 'NOTE release-note: not checked'
mkdir -p "$HIMMEL_REPO/scripts/release"
echo '{"default":"adopter","rows":[]}' > "$HIMMEL_REPO/scripts/release/audience.json"
cp "$body" "$tmp/body.saved"
printf '\n## Release note\n- changed: the check reads one more line.\n' >> "$body"
check 0 --files-only
has 'PASS release-note'
[ ! -e "$HIMMEL_REPO/scripts/lib/__pycache__" ] || fail "reading the release note wrote into the himmel copy"
printf -- '- fix: the check reads one more line.\n' >> "$body"
check 1 --files-only
has 'FAIL release-note:'
cp "$tmp/body.saved" "$body"
rm -r "$HIMMEL_REPO/scripts/release"
check 0 --files-only
[ ! -e "$cert" ] || fail "a files-only run wrote a certificate"
run 1 verify --branch topic --tip "$(git rev-parse HEAD)"
has missing-certificate
: > "$LOG"
GATE=1 check 1
has 'FAIL body:'
if grep -Eq '^(runner|ran) ' "$LOG"; then fail "a bad body still ran suites: $(cat "$LOG")"; fi
: > "$LOG"
GATE=1 REVIEW=14 check 1
has 'FAIL body:'
has 'FAIL review:'
if grep -Eq '^(runner|ran) ' "$LOG"; then fail "two file gate failures still ran suites: $(cat "$LOG")"; fi
echo none > "$title"
: > "$LOG"
check 1
has 'FAIL evidence: no ticket key'
if grep -Eq '^(runner|ran) ' "$LOG"; then fail "a missing ticket still ran suites: $(cat "$LOG")"; fi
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
if grep -Eq '^(runner|ran) ' "$LOG"; then fail "a bad driver header still ran suites: $(cat "$LOG")"; fi
DECIDE=required check 2 --mutate scripts/sample/code:1
has '--mutate is retired'
printf '#!/usr/bin/env bash\n# evidence: demo\n# not-shown: nothing\n# verify: fix\n# mutate: scripts/sample/code:1\n: x\n' > scripts/evidence/drivers/himmel/1.sh
commit driver-mutate
rm -rf .git/evidence
printf '#!/usr/bin/env bash\necho Darwin\n' > "$tmp/bin/uname"
: > "$LOG"
DECIDE=required check 1
has 'FAIL evidence: no sandbox'
[[ "$out" != *'PASS evidence'* && "$out" != *'SKIP evidence'* ]] || fail "unrecorded required evidence was passed over: $out"
[ ! -e "$cert" ] || fail "unrecorded required evidence was certified"
if grep -Eq '^(runner|ran|record) ' "$LOG"; then fail "unrecordable evidence still ran suites: $(cat "$LOG")"; fi
check 0
has 'SKIP evidence evidence: not required'
[ "$(sed -n '10p' "$cert")" = 'step evidence skip' ] || fail "not-required evidence: $(sed -n '10p' "$cert")"
printf '#!/usr/bin/env bash\necho Linux\n' > "$tmp/bin/uname"
mkdir -p "$tmp/nobwrap"
for f in /usr/bin/* /bin/* "$(command -v node)"; do
    [ "${f##*/}" = bwrap ] || [ -e "$tmp/nobwrap/${f##*/}" ] || [ -L "$tmp/nobwrap/${f##*/}" ] || ln -s "$f" "$tmp/nobwrap/${f##*/}"
done
mv "$tmp/bin/bwrap" "$tmp/bwrap.off"
(
    PATH="$tmp/bin:$tmp/nobwrap"
    ! command -v bwrap >/dev/null || fail "E2: bwrap still on PATH"
    : > "$LOG"
    DECIDE=required check 1
    has 'FAIL evidence: no sandbox'
    [ ! -e "$cert" ] || fail "E2 certified"
    if grep -q '^runner ' "$LOG"; then fail "E2 ran suites: $(cat "$LOG")"; fi
) || fail E2
mv "$tmp/bwrap.off" "$tmp/bin/bwrap"
rm -rf .git/evidence
DECIDE=required BEFORE_REFUSE=no-sandbox-available check 1
has 'FAIL evidence: unread no-sandbox-available'
[ ! -e "$cert" ] || fail "E3 certified"
rm -rf .git/evidence
: > "$LOG"
DECIDE=required MUTANT=1 check 1
has 'FAIL evidence: claim-mismatch'
for side in before after mutant; do grep -q "^record .*--side $side " "$LOG"; done
if grep -Eq '^(runner|ran) ' "$LOG"; then fail "a surviving mutant still ran suites: $(cat "$LOG")"; fi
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

mkdir -p "$HIMMEL_REPO/scripts/vm"
printf '%s\n' 'echo "recipe $*" >> "$LOG"' 'echo "NOT TRIED: no real install"' > "$HIMMEL_REPO/scripts/vm/try-install.sh"
: > "$LOG"
rm -f "$cert"
check 0
has 'NOTE install-recipe: NOT TRIED: no real install'
grep -Fxq "recipe --check $(git merge-base origin/main HEAD) $(git rev-parse HEAD)" "$LOG" || fail "the install recipe was asked about the wrong commits: $(cat "$LOG")"
[ -e "$cert" ] || fail "an untried install blocked the certificate"
echo 'exit 2' > "$HIMMEL_REPO/scripts/vm/try-install.sh"
check 0
has 'NOTE install-recipe: cannot tell whether this head was tried'
echo 'exit 0' > "$HIMMEL_REPO/scripts/vm/try-install.sh"
check 0
if [[ "$out" == *install-recipe* ]]; then fail "a change without install files got an install-recipe line"; fi

kept() { jq -r "$1" ".git/qa-replay/$(git rev-parse HEAD).json"; }
next() { echo "$1" >> unrelated; commit "$1"; : > "$LOG"; rm -f "$cert"; }
ran() { grep -q '^replay ' "$LOG"; }
: > "$LOG"
check 0
has 'SKIP model-replay no-registered-model'
[ "$(grep -c '^replay ' "$LOG")" = 1 ] && grep -q "^replay --base $(git merge-base origin/main HEAD) --head $(git rev-parse HEAD) .*--budget-s 900" "$LOG" || fail "R1 replay call: $(cat "$LOG")"
[ ! -e .git/qa-replay ] || fail "R1 kept a result for a change no model covers"
next confirmed
REPLAY=MODEL-ONLY,CONFIRMED check 1
has "FAIL model-replay: m1: why  [1mm1 -> fix the code; evidence in $(kept '.models[1].bundle')"
[ -f "$(kept '.models[1].bundle')" ] || fail "R2 the evidence was not kept"
[ ! -e "$cert" ] || fail "R2 a confirmed defect was certified"
: > "$LOG"
REPLAY=CLEAR-BOUNDED check 0
ran || fail "R3 a confirmed result was reused"
has 'PASS model-replay'
: > "$LOG"
REPLAY=CONFIRMED check 0
if ran; then fail "R4 a finished result at the same head ran again"; fi
has '[REUSED] model replay'
record=$PWD/.git/qa-replay/$(git rev-parse HEAD).json
jq '.models[0].verdict = "CONFIRMED"' "$record" > "$tmp/swapped.json"
printf '#!/usr/bin/env bash\n"%s" "$@"\nrc=$?\ncase "$*" in *%s*) cp "%s" "%s" ;; esac\nexit "$rc"\n' \
    "$(command -v jq)" "'.verdict != \"CONFIRMED\"'" "$tmp/swapped.json" "$record" > "$tmp/bin/jq"
chmod +x "$tmp/bin/jq"
REPLAY=CONFIRMED check 0
rm "$tmp/bin/jq"
echo '{"new":1}' > "$HIMMEL_REPO/scripts/qa/model-registry.json"
REPLAY=CLEAR-BOUNDED check 0
ran || fail "R5 a result outlived a registry change"
main_was=$(git rev-parse origin/main)
git push -q origin HEAD~1:main
: > "$LOG"
REPLAY=CLEAR-BOUNDED check 0
ran || fail "R5 a result outlived a new merge base"
git push -q -f origin "$main_was:main"
git fetch -q origin
next open
REPLAY=MODEL-ONLY,INCONCLUSIVE:tlc-timeout,PREEXISTING check 0
has 'NOTE model-replay: not a pass, not a product failure: MODEL-ONLY m0: why'
has 'NOTE model-replay: not a pass, not a product failure: INCONCLUSIVE m1: why'
has 'NOTE model-replay: not a pass: PREEXISTING m2: why'
if [[ "$out" == *'PASS model-replay'* ]]; then fail "R6 an open result was printed as a pass"; fi
if [[ "$out" == *$'\x1b'* ]]; then fail "R6 a control character reached the terminal"; fi
[ -e "$cert" ] || fail "R6 an open result blocked the certificate"
: > "$LOG"
REPLAY=CLEAR-BOUNDED check 0
ran || fail "R7 an infrastructure fault was reused"
next crash
REPLAY=crash check 0
has 'NOTE model-replay: not a pass: the runner gave no result: registry is [31mbroken'
if [[ "$out" == *'FAIL model-replay'* ]]; then fail "R8 a crash with exit 1 was read as a confirmed defect"; fi
next silent
REPLAY=silent check 0
has 'NOTE model-replay: not a pass: the runner gave no result: exit 7'
next stopped
set -m
REPLAY=hang REPLAY_PID=$tmp/replay.pid "$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/replay.out" 2>&1 &
pid=$!
set +m
for ((i = 0; i < 300; i++)); do [ ! -s "$tmp/replay.pid" ] || break; sleep 0.1; done
[ -s "$tmp/replay.pid" ] || fail "R10 the replay never started: $(cat "$tmp/replay.out")"
kill -s TERM "$pid"
rc=0
wait "$pid" || rc=$?
[ "$rc" = 143 ] || fail "R10 a stopped check ended with $rc"
if kill -0 "$(cat "$tmp/replay.pid")" 2>/dev/null; then kill -KILL "$(cat "$tmp/replay.pid")"; fail "R10 the runner outlived the check"; fi
[ ! -e "$cert" ] || fail "R10 a stopped check was certified"
next red
echo rerun >> scripts/sample/code
commit rerun
RED=1 REPLAY=CONFIRMED check 1
has 'SKIP model-replay earlier-failure'
if ran; then fail "R9 the replay ran after a red suite"; fi
check 0

verdict() { grep -Fxq "SUITE scripts/sample/test-$1.sh = $2" "$LOG.verdicts" || fail "verdict $1 $2: $(cat "$LOG.verdicts")"; }
echo skip >> scripts/sample/code
commit skipped
rm -f "$LOG.verdicts"
RED=1 check 1
has 'FAIL suites:'
[ ! -e "$cert" ] || fail "failing suite wrote a certificate"
[ -f "$LOG.verdicts" ] || fail "the failing run never reached the check"
if grep -q 'test-mapped' "$LOG.verdicts"; then fail "failing suite got a verdict"; fi
printf 'boat run r1 complete: OK: all 20 run suites passed skipped=0 on %s\n' "$(git rev-parse HEAD)" > .git/boat-report.txt
: > "$LOG"
RED=1 check 1
grep -q '^ran scripts/sample/test-mapped.sh$' "$LOG" || fail "boat-result-no-prepublish-pass: the red suite was reused"
grep -Fxq "$(git rev-parse HEAD) scripts/sample/test-mapped.sh 1" "$cert.suites" || fail "boat-result-no-prepublish-pass: no status-1 row"
if grep -Fxq "$(git rev-parse HEAD) scripts/sample/test-mapped.sh 0" "$cert.suites"; then fail "boat-result-no-prepublish-pass: a status-0 row"; fi
[ ! -e "$cert" ] || fail "boat-result-no-prepublish-pass: a certificate"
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

pa=$tmp/pa
mkdir -p "$pa/anchor/scripts/cr" "$pa/anchor/scripts/ci" "$pa/anchor/scripts/handover/chief-kit" "$pa/anchor/scripts/evidence"
cp -R "$HIMMEL_REPO/scripts/lib" "$pa/anchor/scripts/"
cp -R "$HIMMEL_REPO/marketplace" "$pa/anchor/"
cp "$root/scripts/cr/pr-check-prepublish.sh" "$root/scripts/cr/anchor-handoff.sh" "$root/scripts/cr/ledger-append.sh" "$pa/anchor/scripts/cr/"
cp "$HIMMEL_REPO/scripts/cr/clear-review-marker.sh" "$root/scripts/cr/pr-check-offbox.sh" "$pa/anchor/scripts/cr/"
cp "$root/scripts/cr/impacted-suites.sh" "$pa/anchor/scripts/cr/impacted-suites.real.sh"
cp "$root/scripts/ci/suite-ledger.sh" "$pa/anchor/scripts/ci/"
printf '\n' > "$pa/anchor/scripts/ci/tree-invariant-suites.txt"
cp "$root/scripts/handover/chief-kit/fill_order.py" "$pa/anchor/scripts/handover/chief-kit/"
cp "$HIMMEL_REPO/scripts/evidence/required.sh" "$HIMMEL_REPO/scripts/evidence/verify.py" "$HIMMEL_REPO/scripts/evidence/secret-scan.mjs" "$pa/anchor/scripts/evidence/"
cat > "$pa/anchor/scripts/cr/impacted-suites.sh" <<'SHIM'
case "$1" in
    --fast-local) exec bash "${0%/*}/impacted-suites.real.sh" "$@" ;;
    --plan) echo 'LOCAL-FAST scripts/sample/test-fast.sh'; echo 'impacted-suites: plan 1 impacted, 0 local, 0 to CI, 1 fast-local' ;;
    --check) exit 0 ;;
    --pkg-dir) exit 1 ;;
    *) echo scripts/sample/test-fast.sh ;;
esac
SHIM
git init -q --bare -b main "$pa/origin"
git clone -q "$pa/origin" "$pa/wt" 2>/dev/null
(
    cd "$pa/wt" || exit 1
    git config user.name fixture
    git config user.email fixture
    cp -R "$tmp/himmel/scripts" "$tmp/himmel/docs" .
    cp "$root/scripts/ci/home-canary.sh" "$root/scripts/ci/live-witness.sh" scripts/ci/
    printf '#!/usr/bin/env bash\nprintf "mode impacted\\nreason fixture\\nsuite scripts/sample/test-fast.sh\\n"\n' > scripts/ci/impacted-selection.sh
    printf '#!/usr/bin/env bash\n[ "$1" != --runner ] || shift 4\nfor s in "$@"; do printf "%%s: runs in PR CI (cap 60s)\\n" "$s"; done\n' > scripts/handover/suite-coverage.sh
    printf 'scripts/sample/test-fast.sh\t3\n' > scripts/ci/suite-durations.tsv
    : > scripts/ci/suite-tiers.tsv
    printf 'exit 1\n' > scripts/sample/test-fast.sh
    printf 'echo "branch dispatcher $*" >> "$PA_BRANCH_LOG"; exit 0\n' > scripts/cr/impacted-suites.sh
    cat > scripts/ci/run-shell-tests.sh <<'STUB'
#!/usr/bin/env bash
if [ "$1" = --list ]; then echo '[RUN ] scripts/sample/test-fast.sh'; exit 0; fi
if grep -q '/test-scan\.sh$' "${!#}" 2>/dev/null; then echo "[PASS] scripts/sample/test-scan.sh (0s)"; exit 0; fi
phase=${SUITE_MANIFEST%/*}
echo "${phase##*/}" >> "$PA_RUNS"
printf 'mode full\nreason fixture\nran 1 scripts/sample/test-fast.sh\n' > "$SUITE_MANIFEST"
printf 'FAIL expected 3 got 4\n' > "$FAIL_LOG_DIR/scripts_ssample_stest-fast.sh.log"
: > "$FAIL_LOG_DIR/.run-complete"
echo 'live-witness: on, 1 suites watched, 0 hard, 0 warn'
exit 1
STUB
    git add -A
    git commit -qm base
    git push -q origin main
    git checkout -qb topic
    echo change >> scripts/sample/fast
    git add -A
    git commit -qm change
) || fail "P-anchor fixture"
(
    cd "$pa/wt" || exit 1
    export HIMMEL_REPO="$pa/anchor" PA_RUNS="$pa/runs" PA_BRANCH_LOG="$pa/branch.log"
    tool="$HIMMEL_REPO/scripts/cr/pr-check-prepublish.sh"
    : > "$PA_RUNS"
    rc=0
    out=$(env -u HIMMEL_CANARY_HOME "$BASH" "$tool" check --title-file "$title" --body-file "$body" 2>&1) || rc=$?
    rec=".git/fast-local/$(git rev-parse HEAD).tsv"
    [ "$rc" = 1 ] || fail "P-anchor expected 1 got $rc: $out record: $(cat "$rec") phases: $(cat "$PA_RUNS")"
    has 'FAIL suites:'
    grep -Eq "^scripts/sample/test-fast\.sh"$'\t'"fail"$'\t'"base-runner-legacy"$'\t' "$rec" || fail "P-anchor record: $(cat "$rec") $out"
    [ "$(tr '\n' ' ' < "$PA_RUNS")" = 'P1 P2 ' ] || fail "P-anchor phases: $(cat "$PA_RUNS")"
    [ ! -e .git/cr-prepublish/topic ] || fail "P-anchor wrote a certificate"
    [ ! -e "$PA_BRANCH_LOG" ] || fail "P-anchor ran the branch dispatcher: $(cat "$PA_BRANCH_LOG")"
) || fail "P-anchor"

export PAR="p1 p2 p3 p4" PAR_DIR="$tmp/par"
par() {
    rm -rf "$PAR_DIR" && mkdir "$PAR_DIR"
    echo par >> scripts/sample/code
    commit "par $1"
    check "$1"
}
par_log() { awk -v h="$(git rev-parse HEAD)" '$1==h && $2 ~ /^scripts\/par\// {print $2, $3}' "$cert.suites" | sort; }
PREPUBLISH_NONSHELL_JOBS=4 PAR_PEERS=4 par 0
[ "$(par_log)" = "$(printf 'scripts/par/p%s.test.mjs 0\n' 1 2 3 4)" ] || fail "parallel ledger: $(par_log)"
for i in 1 2 3 4; do grep -Fxq "SUITE scripts/par/p$i.test.mjs = PASS" "$LOG.verdicts" || fail "no parallel verdict p$i"; done
PREPUBLISH_NONSHELL_JOBS=4 PAR_PEERS=4 PAR_RED="p2 p4" par 1
has 'FAIL suites:'
[ ! -e "$cert" ] || fail "a failing parallel suite wrote a certificate"
has $'start p2\ndiagnostic from p2\nsuite failed: scripts/par/p2.test.mjs (rc=3)\nstart p3\nend p3\nstart p4\ndiagnostic from p4\nsuite failed: scripts/par/p4.test.mjs (rc=3)'
[ "$(par_log)" = "$(printf 'scripts/par/p%s.test.mjs %s\n' 1 0 2 3 3 0 4 3)" ] || fail "parallel failure ledger: $(par_log)"
if grep -q 'par/p[24]\.' "$LOG.verdicts"; then fail "a failed parallel suite got a verdict"; fi
PREPUBLISH_NONSHELL_JOBS=1 PAR="p1 p2" PAR_PEERS=2 PAR_TRIES=5 par 1
has 'no peers for p1'
PREPUBLISH_NONSHELL_JOBS=4 PAR="p1 p2 p1" PAR_PEERS=2 par 0
[ "$(par_log)" = "$(printf 'scripts/par/p%s.test.mjs 0\n' 1 2)" ] || fail "a suite listed twice ran twice: $(par_log)"
: > "$tmp/par.ev"
rm -f "$cert.suites"
PREPUBLISH_NONSHELL_JOBS=4 PAR="p1 p2" PAR_PEERS=1 par 0
: > "$LOG"
PREPUBLISH_NONSHELL_JOBS=4 PAR="p1 p2 p3 p3" PAR_PEERS=1 PAR_EV="$tmp/par.ev" PAR_RANGE_FULL="p1 p2 p3 p3" PAR_RANGE_DELTA="p2" par 0
grep -Fxq 'range p1 p2 p3 p3' "$LOG" && grep -Fxq 'range p2' "$LOG" || fail "R1 ranges: $(cat "$LOG")"
starts() { grep -c " $1 start\$" "$tmp/par.ev" || :; }
[ "$(starts p1) $(starts p2) $(starts p3)" = '0 1 1' ] || fail "R1 starts: $(cat "$tmp/par.ev")"
rm -f "$cert.suites"
: > "$tmp/par.ev"
PREPUBLISH_NONSHELL_JOBS=4 PAR="p1 p2 p3" PAR_PEERS=3 PAR_VANISH=p2 PAR_EV="$tmp/par.ev" par 1
has 'suite failed: scripts/par/p2.test.mjs (rc=none recorded)'
has 'FAIL suites:'
for i in p1 p2 p3; do grep -q " $i start\$" "$tmp/par.ev" || fail "R2: $i never started"; done
for i in p1 p3; do grep -q " $i end\$" "$tmp/par.ev" || fail "R2: $i never ended"; done
if grep -q 'par/p2\.test\.mjs = PASS' "$LOG.verdicts"; then fail "R2: a vanished suite got a verdict"; fi
[ ! -e "$cert" ] || fail "R2 wrote a certificate"
unset PAR

mkdir -p w1/pkgA w1/pkgB w2/pkgA w3/x w3/y w3/n/m
echo node_modules/ > .gitignore
for d in w1/pkgA w1/pkgB w2/pkgA; do echo '{}' > "$d/package.json"; done
touch w1/pkgA/a1.test.mjs
commit "par packages"
sev() { grep -E " $1 $2\$" "$tmp/par.ev" | awk '{print $1; exit}'; }
cross() {
    awk -v a="$1" -v b="$2" '$2==a&&$3=="start"{sa=$1} $2==a&&$3=="end"{ea=$1} $2==b&&$3=="start"{sb=$1} $2==b&&$3=="end"{eb=$1}
        END{exit !(sa && sb && sa<eb && sb<ea)}' "$tmp/par.ev"
}
waiting() { local i; for ((i = 0; i < 600; i++)); do eval "$1" && return 0; sleep 0.1; done; return 1; }
fresh() {
    rm -rf "$PAR_DIR" "$PAR_DIR.rel" "$cert.suites" w1/pkgA/node_modules w1/pkgB/node_modules w2/pkgA/node_modules
    mkdir -p "$PAR_DIR" "$PAR_DIR.rel"
    : > "$tmp/par.ev"
}
export PAR_DIR="$tmp/par" PAR_EV="$tmp/par.ev" HIMMEL_TEST_FIXTURE=1
W1="w1/pkgA/a1.test.mjs w1/pkgA/a2.test.mjs w1/pkgB/b1.test.mjs w1/pkgB/b2.test.mjs"
fresh
PAR_LIST="$W1" PAR_HOLD=a1 PAR_MKNM=b1 PREPUBLISH_NONSHELL_JOBS=4 "$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/w1.out" 2>&1 &
pid=$!
waiting 'grep -q "b1\.test\.mjs 0\$" "$cert.suites" 2>/dev/null' || fail "W1: b1 never recorded: $(cat "$tmp/w1.out")"
[ -d w1/pkgB/node_modules ] || fail "W1: pkgB not prepared"
sleep 3
if grep -Eq ' (a2|b2) start$' "$tmp/par.ev"; then fail "W1: a peer started while a wave-a unit was held: $(cat "$tmp/par.ev")"; fi
: > "$PAR_DIR.rel/release.a1"
rc=0
wait "$pid" || rc=$?
[ "$rc" = 0 ] || fail "W1: rc=$rc $(cat "$tmp/w1.out")"
grep -Fxq 'wave b start' "$tmp/w1.out" || fail "W1: no wave line: $(cat "$tmp/w1.out")"
for i in a1 a2 b1 b2; do [ "$(grep -c " $i start\$" "$tmp/par.ev")" = 1 ] || fail "W1: $i did not start once: $(cat "$tmp/par.ev")"; done
for i in a2 b2; do awk -v a="$(sev a1 end)" -v b="$(sev "$i" start)" 'BEGIN{exit !(a<b)}' || fail "W1: $i started before a1 ended"; done

W2="w2/pkgA/a1.test.mjs w2/pkgA/a2.test.mjs w2/pkgA/a3.test.mjs"
w2() {
    fresh
    echo "$1" >> scripts/sample/code
    commit "w2 $1"
    PAR_LIST="$W2" PAR_SLEEP=1 PREPUBLISH_NONSHELL_JOBS=4 check "$2"
    for i in a1 a2 a3; do [ "$(grep -c " $i start\$" "$tmp/par.ev")" = 1 ] || fail "W2 $1: $i did not start once: $(cat "$tmp/par.ev")"; done
}
PAR_MKNM=a1 w2 prepared 0
cross a2 a3 || fail "W2: the peers of a prepared package did not run side by side: $(cat "$tmp/par.ev")"
w2 nomodules 0
if cross a2 a3; then fail "W2: peers of a package with no node_modules overlapped"; fi
PAR_MKNM=a1 PAR_RED=a1 w2 failedfirst 1
if cross a2 a3; then fail "W2: peers of a package whose first suite failed overlapped"; fi

echo '{}' > package.json
echo '{}' > w3/n/package.json
W3="w3/x/s1.test.mjs w3/y/s2.test.mjs w3/n/m/s3.test.mjs"
commit "w3 root package"
for pair in w3/x/s1.test.mjs=. w3/y/s2.test.mjs=. w3/n/m/s3.test.mjs=w3/n; do
    got=$(bash "$PAR_REAL" --pkg-dir "${pair%=*}") || fail "W3: no package for ${pair%=*}"
    [ "$got" = "${pair#*=}" ] || fail "W3: ${pair%=*} -> $got"
done
mkdir -p "$tmp/nopkg/x"
if got=$(cd "$tmp/nopkg" && bash "$PAR_REAL" --pkg-dir x/s.test.mjs) || [ -n "$got" ]; then fail "W3: a suite with no package.json got '$got'"; fi
fresh
PAR_LIST="$W3" PAR_HOLD=s1 PREPUBLISH_NONSHELL_JOBS=4 "$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/w3.out" 2>&1 &
pid=$!
waiting 'grep -q " s1 start\$" "$tmp/par.ev" && grep -q " s3 end\$" "$tmp/par.ev"' || fail "W3: wave a never ran: $(cat "$tmp/w3.out")"
sleep 2
if grep -q ' s2 start$' "$tmp/par.ev"; then fail "W3: a second suite of the root package ran in wave a"; fi
: > "$PAR_DIR.rel/release.s1"
rc=0
wait "$pid" || rc=$?
grep -q ' s2 start$' "$tmp/par.ev" || fail "W3: s2 never ran: $(cat "$tmp/w3.out")"
rm package.json
commit "w3 done"

echo par >> scripts/sample/code
commit "par signal"
sigs="TERM HUP"
[ -n "$("$BASH" -c 'kill -INT $$; echo ignored' 2>/dev/null)" ] || sigs="$sigs INT"  # vacuous-path-ok: the E2 PATH scrub is subshell-scoped
hang() { fresh; rm -rf "$PAR_DIR.hang"; mkdir "$PAR_DIR.hang"; }
pids_of() { cat "$PAR_DIR.hang"/*.pids 2>/dev/null; }
gone() {
    local w c g
    while read -r w c g; do
        ! kill -0 "$w" 2>/dev/null && ! kill -0 "$c" 2>/dev/null && ! kill -0 -- "-$g" 2>/dev/null || return 1
    done <<< "$1"
}
reap() { local w c g; while read -r w c g; do kill -KILL -- "-$g" 2>/dev/null || :; done <<< "$1"; }
start_check() {
    set -m
    "$BASH" "$tool" check --title-file "$title" --body-file "$body" > "$tmp/sig.out" 2>&1 &
    pid=$!
    set +m
}
for sig in $sigs; do
    for jobs in 1 4; do
        hang
        n=$jobs
        PAR="h1 h2 h3 h4" PAR_HANG=1 PREPUBLISH_NONSHELL_JOBS=$jobs start_check
        waiting '[ "$(pids_of | wc -l)" -ge "$n" ]' || fail "$sig: $n hanging suites never started: $(cat "$tmp/sig.out")"
        all=$(pids_of)
        [ "$(awk '{print $3}' <<< "$all" | sort -u | wc -l)" = "$n" ] || fail "$sig jobs=$jobs: workers share a group: $all"
        kill -s "$sig" "$pid"
        rc=0
        wait "$pid" || rc=$?
        [ "$rc" != 0 ] || fail "$sig: an interrupted check passed"
        gone "$all" || { reap "$all"; fail "$sig jobs=$jobs: a non-shell worker outlived the check: $all"; }
        [ ! -e "$cert" ] || fail "$sig: an interrupted check was certified"
    done
done
unset PAR
mkdir -p s2/pk1 s2/pk2
echo '{}' > s2/pk1/package.json
echo '{}' > s2/pk2/package.json
commit "s2 packages"
barrier_row() {
    local label=$1 bd="$tmp/bd-$1" n=$5 rc=0 i
    rm -rf "$bd"
    mkdir "$bd"
    hang
    PAR_LIST="$2" PAR_HANG=1 PREPUBLISH_NONSHELL_JOBS=$3 PREPUBLISH_NS_SPAWN_BARRIER="$4:$bd" start_check
    waiting '[ -e "$bd/paused" ] && [ "$(pids_of | wc -l)" -ge "$n" ]' || fail "$label: never paused: $(cat "$tmp/sig.out")"
    all=$(pids_of)
    kill -s TERM "$pid"
    waiting '[ -e "$bd/sig" ] || ! kill -0 "$pid" 2>/dev/null' || :
    : > "$bd/go"
    for ((i = 0; i < 300; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid"; reap "$all"; fail "$label: the check missed the signal"; fi
    wait "$pid" || rc=$?
    [ "$rc" = 143 ] || { reap "$all"; fail "$label: rc=$rc $(cat "$tmp/sig.out")"; }
    gone "$all" || { reap "$all"; fail "$label: a worker outlived the check"; }
    [ ! -e "$cert" ] || fail "$label: certified"
}
barrier_row S2a s2/pk1/h1.test.mjs 1 before:a:1 1
barrier_row S2b "s2/pk1/h1.test.mjs s2/pk2/h2.test.mjs" 2 after:a:2 2
unset PAR_DIR PAR_EV HIMMEL_TEST_FIXTURE

echo locks >> scripts/sample/code
commit "locks"
for row in '5::600' '5:7:7' '75::600' '75:7:7'; do
    IFS=: read -r code wait want <<< "$row"
    : > "$LOG"
    LOCKED=$code SUITE_LOCK_WAIT=$wait check 75
    has "DEFER suites: suite slots busy after ${want}s"
    grep -Fxq "runner-rc $code" "$LOG" || fail "L $row: the runner did not return $code"
    [ ! -e "$cert" ] || fail "L $row: a deferred run left a certificate"
done
for fast in busy fail; do
    FAST=$fast check 1
    has 'FAIL suites:'
    [[ "$out" != *'DEFER'* ]] || fail "L fast=$fast deferred: $out"
    [ ! -e "$cert" ] || fail "L fast=$fast certified"
done
: > docs/example
echo h1 >> scripts/sample/code
commit "h1 broken doc"
: > "$LOG"
LOCKED=75 check 1
has 'FAIL documented-commands'
grep -Fxq 'runner-rc 75' "$LOG" || fail "H1: the busy batch never ran"
[[ "$out" != *'DEFER'* ]] || fail "H1: a hard failure was deferred: $out"
[ ! -e "$cert" ] || fail "H1 certified"
echo run > docs/example
commit "h1 restore"
fi

(
    trap - ERR
    set +e
    wb=$tmp/wb wbad=0
    wcert=.git/cr-prepublish/topic
    doccmd=$HIMMEL_REPO/scripts/testing/test-documented-commands.sh
    cp "$doccmd" "$tmp/doccmd.saved"
    echo 'echo doccmd >> "$LOG"' > "$doccmd"
    mkdir -p "$HIMMEL_REPO/scripts/jira/dist"
    cp "$root/scripts/tests/core-spec-cli-stub.js" "$HIMMEL_REPO/scripts/jira/dist/index.js"
    mkdir -p "$wb"
    git init -q --bare -b main "$wb/origin"
    git clone -q "$wb/origin" "$wb/repo" 2> /dev/null
    git -C "$tmp/himmel" archive main | tar -xf - -C "$wb/repo"
    cp -R "$tmp/himmel/scripts/sample" "$wb/repo/scripts/"
    cp "$tmp/himmel/scripts/ci/run-shell-tests.sh" "$wb/repo/scripts/ci/"
    cd "$wb/repo" || exit 1
    git config user.name fixture
    git config user.email fixture
    for f in scripts/ci/check-*.sh scripts/ci/shellcheck-pr-range.sh scripts/docs/*.sh scripts/lint/*.sh scripts/hooks/check-unchecked-mktemp.sh; do
        printf '%s\n' '# accepts --touched' 'exit 0' > "$f"
    done
    mkdir -p scripts/{qa,guardrails,handover/chief-kit,model,trustlisted,corefile,pathfile}
    cp "$root/scripts/guardrails/leak-classes.sh" scripts/guardrails/
    cp "$root/scripts/handover/chief-kit/bucket-gitleaks.sh" scripts/handover/chief-kit/
    cp "$root/.gitleaks.toml" .
    : > .leak-classes-ignore
    echo '^scripts/trustlisted/' > scripts/ci/ci-trust-paths.txt
    echo '^scripts/corefile/' > scripts/ci/ci-trust-paths-core.txt
    echo '^scripts/pathfile/' > scripts/ci/core-paths.txt
    registry='{"tlc":{"version":"1.8.0","sha256":"0000000000000000000000000000000000000000000000000000000000000000"},"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/model/covered.sh"}]},"sha256":[{"path":"scripts/qa/models/m.tla","sha256":"0"}],"replay":[{"cmd":["bash","scripts/sample/test-mapped.sh"]}]}]}'
    mkdir -p scripts/qa/models && echo old > scripts/qa/models/m.tla
    owed='ran owed model-replay m: the merge waits for the run on Boat'
    printf 'scripts/sample/test-mapped.sh\t^scripts/model/covered\\.sh$\n' > scripts/ci/tree-invariant-suites.txt
    echo "$registry" > scripts/qa/model-registry.json
    for d in trustlisted corefile pathfile; do printf 'echo a\necho b\necho c\n' > "scripts/$d/a.sh"; done
    printf 'echo d\necho e\necho f\n' > scripts/model/covered.sh
    echo old > docs/gone
    rm -f scripts/ci/suite-durations.tsv scripts/ci/final-check-scans.txt
    : > scripts/ci/suite-tiers.tsv
    : > scripts/ci/suite-reasons.tsv
    printf '#!/usr/bin/env bash\n[ "$1" != --root ] || shift 2\nfor s in "$@"; do echo "$s: runs in PR CI (cap 60s)"; done\n' > scripts/handover/suite-coverage.sh
    commit base
    git push -q origin main 2> /dev/null

    wb_new() { git checkout -q -f -B topic main && git clean -qfd && rm -f "$wcert" && : > "$LOG"; }
    wb_run() {
        out=$(trap - ERR; "$BASH" "$tool" "$@" 2>&1)
        rc=$?
    }
    wb_check() { wb_run check --title-file "$title" --body-file "$body" --tests github; }
    wb_certified() { [ "$rc" = 0 ] && [ -f "$wcert" ] && [ "$(head -n 1 "$wcert")" = 'v 3' ]; }
    wb_refused() { [ "$rc" != 0 ] && [ ! -e "$wcert" ] && [[ "$out" == *"FAIL $1"* ]] && [[ "$out" == *"$2"* ]]; }
    wb_row() {
        local st=$?
        if [ "$st" = 0 ]; then
            echo "ok - $1"
        else
            echo "FAIL - $1: rc=$rc $(grep '^OFFBOX\|^pr-check-offbox: ' <<< "$out"; tail -n 4 <<< "$out")"
            wbad=1
        fi
    }
    wb_touch() { wb_new && echo "echo changed" >> "$1" && commit change && wb_check; }
    wb_key() { printf 'token=gh%s_%s\n' p "$(openssl rand -hex 18)"; }
    wb_leak() { printf 'see /ho%s/%s/notes\n' me zelda; }

    wb_only_shellcheck() {
        [ "$(grep -E '^(runner|ran|record|replay|doccmd|cgroup)' "$LOG" | sed -E 's,^cgroup --kind suite -- bash [^ ]*/ci/shellcheck-pr-range\.sh [0-9a-f]{40}$,shellcheck,')" = shellcheck ] ||
            { out="started: $(cat "$LOG")"; return 1; }
    }
    wb_plain() {
        wb_new && echo work >> scripts/sample/code && echo more >> docs/example && commit change || return 1
        export DECIDE=required
        wb_check
        unset DECIDE
        wb_certified || return 1
        wb_only_shellcheck || return 1
        grep -Fxq 'step evidence owed' "$wcert" && grep -Eq '^step suites github [0-9]+$' "$wcert" || return 1
        [ "$(tail -n +13 "$wcert")" = "$(printf '%s\n' 'ran github scripts/sample/test-mapped.sh' 'ran skip documented-commands left to github' \
            'ran here shellcheck it never leaves this computer' 'ran owed evidence a recording is asked for before the merge')" ] || { out="certificate: $(cat "$wcert")"; return 1; }
        cp "$wcert" "$wb/good"
        wb_run verify --branch topic --tip "$(git rev-parse HEAD)" --title-file "$title" --body-file "$body"
        [ "$rc" = 0 ]
    }
    wb_plain
    wb_row "WB a change without a safety file is certified and none of the stand-in programs for suites, proof script, commands and replay was started"

    wb_anchor() {
        cp -R "$HIMMEL_REPO" "$wb/anchor" &&
            cp "$root/scripts/cr/impacted-suites.sh" "$root/scripts/cr/anchor-handoff.sh" "$root/scripts/cr/ledger-append.sh" "$wb/anchor/scripts/cr/" &&
            mkdir -p "$wb/anchor/scripts/ci" "$wb/anchor/scripts/qa" && cp scripts/ci/tree-invariant-suites.txt "$wb/anchor/scripts/ci/" &&
            git show origin/main:scripts/qa/model-registry.json > "$wb/anchor/scripts/qa/model-registry.json"
    }
    wb_anchored() {
        out=$(trap - ERR; HIMMEL_REPO="$wb/anchor" "$BASH" "$wb/anchor/scripts/cr/pr-check-prepublish.sh" "$@" --title-file "$title" --body-file "$body" 2>&1)
        rc=$?
    }
    if [ "$part" = a ]; then
    wb_real() {
        wb_anchor && wb_new && echo 'exit 8' >> scripts/sample/test-mapped.sh && commit change || return 1
        wb_anchored check --tests github
        wb_certified && grep -Fxq 'ran github scripts/sample/test-mapped.sh' "$wcert" || return 1
        wb_only_shellcheck || return 1
        jq -se --arg h "$(git rev-parse HEAD)" 'map(select(.kind == "impacted" and .head == $h)) | length == 1 and .[0].unverdicted_n == 0' .git/cr-critic-scores.jsonl > /dev/null
    }
    wb_real
    wb_row "WB the real selection program takes the changed suite as left to GitHub and records the row"

    wb_lists() {
        local d
        for d in trustlisted corefile pathfile; do
            wb_touch "scripts/$d/a.sh" && wb_refused tests-github "scripts/$d/a.sh" || return 1
        done
    }
    wb_lists
    wb_row "WB a file of each of the three lists is refused"
    wb_rename() {
        wb_new && git mv scripts/trustlisted/a.sh scripts/sample/moved.sh && commit rename || return 1
        wb_check
        wb_refused tests-github scripts/trustlisted/a.sh
    }
    wb_rename
    wb_row "WB a rename away from a listed name is refused"
    wb_short() {
        wb_new && : > scripts/ci/ci-trust-paths.txt && echo 'echo changed' >> scripts/trustlisted/a.sh && commit short || return 1
        wb_check
        wb_refused tests-github scripts/trustlisted/a.sh
    }
    wb_short
    wb_row "WB the branch shortens the list: main's list counts"
    wb_hand() {
        [ -f "$wb/good" ] || return 1
        wb_new && echo 'echo changed' >> scripts/trustlisted/a.sh && commit hand || return 1
        local h
        h=$(git rev-parse HEAD)
        mkdir -p "${wcert%/*}"
        sed -e "s/^head .*/head $h/" -e "s/^base .*/base $(git merge-base origin/main HEAD)/" "$wb/good" > "$wcert"
        printf '{"kind":"impacted","head":"%s","branch":"topic","status":"ok"}\n' "$h" >> .git/cr-critic-scores.jsonl
        wb_run verify --branch topic --tip "$h" --record-only
        [ "$rc" != 0 ] && [[ "$out" == *scripts/trustlisted/a.sh* ]]
    }
    wb_hand
    wb_row "WB a hand-written v 3 for a listed file is refused by verify"

    wb_owed() { wb_certified && grep -Fxq "$owed" "$wcert" && [[ "$out" == *'SKIP model-replay owed: m'* ]] && wb_only_shellcheck; }
    wb_registered() { wb_touch scripts/model/covered.sh && wb_owed; }
    wb_registered
    wb_row "WB a file the model registry syncs is certified, the certificate says the replay is owed, and none is started"
    wb_registry_short() {
        wb_new && echo '{"models":[]}' > scripts/qa/model-registry.json && echo 'echo changed' >> scripts/model/covered.sh && commit short || return 1
        wb_check
        wb_owed
    }
    wb_registry_short
    wb_row "WB the branch shortens the registry: main's registry counts"
    wb_registry_rename() {
        wb_new && git mv scripts/model/covered.sh scripts/sample/moved.sh && commit rename || return 1
        wb_check
        wb_owed
    }
    wb_registry_rename
    wb_row "WB a rename away from a registered file: the replay is owed too"
    wb_registry_broken() {
        git checkout -q -f main && echo '{broken' > scripts/qa/model-registry.json && commit broken && git push -q origin main 2> /dev/null || return 1
        wb_touch scripts/sample/code
        local held=0
        wb_refused tests-github model-registry.json || held=1
        git checkout -q -f main && echo "$registry" > scripts/qa/model-registry.json && commit mended && git push -q origin main 2> /dev/null || return 1
        return "$held"
    }
    wb_registry_broken
    wb_row "WB an unreadable registry is refused"

    wb_pool() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        local client=$HIMMEL_REPO/scripts/cr/pr-check-offbox.sh places=$HIMMEL_REPO/scripts/lib/vm-places.sh text held=0
        local was='$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)' now='$HOME/.himmel/config.json'
        cp "$client" "$tmp/pool-client" && cp "$places" "$tmp/pool-places" && mkdir -p "$HIMMEL_REPO/scripts/vm/boat" "$HOME/.himmel" || return 1
        text=$(cat "$tmp/pool-client")
        [[ "$text" == *"$was"* ]] || return 1
        printf '%s\n' "${text//"$was"/$now}" > "$client"
        echo 'exit 3' > "$places"
        echo "echo '{\"remote\":{\"vm_hours_remaining\":5},\"sandboxes\":[],\"starts_last_day\":1}'" > "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh"
        echo '{"policy":{"PREPUBLISH_OFFBOX":"boat","PREPUBLISH_LEFT_OUT":"boat"}}' > "$HOME/.himmel/config.json"
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        if [ "$rc" != 75 ] || [ -e "$wcert" ] || [[ "$out" != *'DEFER pool: 5 hours are left'* ]]; then held=1; fi
        if [ "$held" = 0 ]; then
            echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' > "$HOME/.himmel/config.json"
            wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
            if [ "$rc" != 0 ] || [[ "$out" == *' pool: '* ]]; then held=1; fi
        fi
        cp "$tmp/pool-client" "$client" && cp "$tmp/pool-places" "$places" && rm -r "$HIMMEL_REPO/scripts/vm/boat" && rm "$HOME/.himmel/config.json" || return 1
        return "$held"
    }
    wb_pool
    wb_row "WB a shut Boat pool defers a files-only run only when the change would be sent there"

    wb_planted() {
        wb_new && wb_key > docs/note && commit key || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_planted
    wb_row "WB a planted key is refused"
    wb_all_at_once() {
        wb_new && wb_key > docs/note && commit key || return 1
        : > "$LOG"
        REVIEW=14 wb_check
        grep -q -- '--check ' "$LOG" || return 1
        if grep -q -- '--record' "$LOG"; then return 1; fi
        wb_refused secret-scan '' && wb_refused review ''
    }
    wb_all_at_once
    wb_row "WB a planted key and a missing review are named by the same run"
    wb_files_only() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        if grep -q -- '--record' "$LOG"; then return 1; fi
        [ "$rc" = 0 ] && [ ! -e "$wcert" ] && [[ "$out" == *'FILES-ONLY:'* ]] && wb_only_shellcheck
    }
    wb_files_only
    wb_row "WB a files-only run passes, writes no certificate and starts no suite, command or replay"
    wb_files_left_out() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        wb_check
        wb_certified || return 1
        : > "$LOG"
        GH_LEAVES=scripts/sample/test-mapped.sh wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        [ "$rc" = 1 ] && [[ "$out" == *'FAIL suites: GitHub leaves out a suite, and no test machine is set'* ]] || return 1
        grep -q -- '--check ' "$LOG" || return 1
        if grep -q -- '--record' "$LOG"; then return 1; fi
        wb_run verify --branch topic --tip "$(git rev-parse HEAD)" --title-file "$title" --body-file "$body"
        [ "$rc" = 0 ]
    }
    wb_files_left_out
    wb_row "WB a files-only run fails on a suite no machine can answer and leaves the certificate good"
    wb_full_left_out() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        GH_LEAVES=scripts/sample/test-mapped.sh REVIEW=14 wb_check
        wb_refused review '' && wb_refused suites 'no test machine is set'
    }
    wb_full_left_out
    wb_row "WB a refused full run also names a suite no machine can answer"
    wb_joined() {
        wb_new && echo mine > scripts/sample/code && commit mine || return 1
        git checkout -q -f main && echo theirs > scripts/sample/code && commit theirs && git push -q origin main 2> /dev/null || return 1
        git checkout -q -f topic || return 1
        local held=0
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        [ "$rc" = 0 ] && [[ "$out" == *'NOTE conflict: this version does not join '*'scripts/sample/code'* ]] || held=1
        git checkout -q -f main && git revert --no-edit HEAD > /dev/null && git push -q origin main 2> /dev/null || return 1
        return "$held"
    }
    wb_joined
    wb_row "WB a head that no longer joins the default branch is noted, not refused"
    wb_note_base() {
        wb_new && echo work >> scripts/sample/code && commit parent && git push -q -f origin HEAD:refs/heads/parent 2> /dev/null || return 1
        mkdir -p tests "$HIMMEL_REPO/scripts/release" && echo child > tests/note && commit child || return 1
        echo '{"default":"internal","rows":[{"glob":"scripts/sample/**","audience":"adopter"}]}' > "$HIMMEL_REPO/scripts/release/audience.json" || return 1
        local held=0
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only --base parent
        [[ "$out" == *'PASS release-note'* ]] || held=1
        echo x > "scripts/sample/é" && commit accented || return 1
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only --base parent
        [[ "$out" == *'FAIL release-note'* ]] || held=1
        rm -r "$HIMMEL_REPO/scripts/release"
        return "$held"
    }
    wb_note_base
    wb_row "WB the release note is judged by the files against the PR base, spelled as GitHub spells them"
    wb_no_release_note() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        mkdir -p "$HIMMEL_REPO/scripts/release" && echo '{"default":"adopter","rows":[]}' > "$HIMMEL_REPO/scripts/release/audience.json" || return 1
        local held=0
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        wb_refused release-note 'GitHub' || held=1
        wb_check
        wb_refused release-note 'GitHub' || held=1
        rm -r "$HIMMEL_REPO/scripts/release"
        return "$held"
    }
    wb_no_release_note
    wb_row "WB a change a user can notice with no release note is refused"
    wb_removed() {
        wb_new && wb_key > docs/note && commit key && git rm -q docs/note && echo ok > docs/other && commit removed || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_removed
    wb_row "WB a key added and removed again within the range is refused"
    wb_merge() {
        wb_new && echo one > docs/note && commit one || return 1
        git checkout -q -B side main && echo two > docs/note && commit two && git checkout -q topic || return 1
        git merge -q --no-edit side > /dev/null 2>&1
        wb_key > docs/note && commit resolved && echo clean > docs/note && commit cleaned || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_merge
    wb_row "WB a key written in a merge's resolution and removed later is refused"
    wb_binary() {
        wb_new && echo 'docs/note binary' > .gitattributes && wb_key > docs/note && commit key && git rm -q docs/note && commit removed || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_binary
    wb_row "WB a key in a file git calls binary by the branch's .gitattributes, removed later, is refused"
    wb_leaked() {
        wb_new && wb_leak > docs/note && commit leak || return 1
        wb_check
        wb_refused leak-scan ''
    }
    wb_leaked
    wb_row "WB a leak finding is refused"
    wb_leaked_beside() {
        wb_new && wb_leak > docs/note && printf '%b' "$1" > docs/a && commit leak && git rm -q docs/note && commit removed || return 1
        wb_check
        wb_refused leak-scan ''
    }
    wb_leaked_beside 'plain\n'
    wb_row "WB a leak added and removed again within the range is refused"
    wb_leaked_beside 'a\0b\n'
    wb_row "WB a leak added and removed again beside a file with a NUL byte is refused"
    wb_removed_beside() {
        wb_new && wb_key > docs/note && echo '%PDF-1.7' > docs/a && commit key && git rm -q docs/note && commit removed || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_removed_beside
    wb_row "WB a key added and removed again beside a file that begins like a PDF is refused"
    wb_key_message() {
        wb_new && echo fine > docs/note && commit "%PDF-1.7 $(wb_key)" || return 1
        wb_check
        wb_refused secret-scan ''
    }
    wb_key_message
    wb_row "WB a key in a commit message that begins like a PDF is refused"
    wb_same_name() {
        wb_new && mkdir -p prepublish-texts && wb_leak > prepublish-texts/title && commit leak || return 1
        wb_check
        wb_refused leak-scan prepublish-texts/title:
    }
    wb_same_name
    wb_row "WB a changed file with the name of a scanned text is scanned itself"
    wb_coloured() {
        git config color.ui always
        wb_leaked_beside 'plain\n'
        local bad=$?
        git config --unset color.ui
        return "$bad"
    }
    wb_coloured
    wb_row "WB a leak added and removed again is refused with color.ui=always"
    wb_leaked_message() {
        wb_new && echo fine > docs/note && commit "$(wb_leak)" || return 1
        wb_check
        wb_refused leak-scan ''
    }
    wb_leaked_message
    wb_row "WB a leak finding in a commit message only is refused"
    wb_deletes() {
        wb_new && git rm -q docs/gone && commit delete || return 1
        wb_check
        wb_certified
    }
    wb_deletes
    wb_row "WB a clean change that deletes a file is certified"
    wb_no_scanner() {
        wb_new && echo fine > docs/note && commit fine || return 1
        printf '%s\n' '#!/usr/bin/env bash' 'exit 127' > "$tmp/bin/gitleaks"
        chmod +x "$tmp/bin/gitleaks"
        wb_check
        rm -f "$tmp/bin/gitleaks"
        wb_refused secret-scan ''
    }
    wb_no_scanner
    wb_row "WB a missing scanner is refused"
    wb_merge_of() {
        local b
        local -a sides=()
        for b in "$@"; do
            git checkout -q -f -B "side-$b" main && echo "$b" > "docs/side-$b" && commit "side $b" && sides+=("side-$b") || return 1
        done
        wb_new && echo fine > docs/note && commit fine && git merge -q --no-edit "${sides[@]}" &&
            [ "$(git rev-list --parents -n 1 HEAD | wc -w)" -eq $(($# + 2)) ] && wb_check
    }
    wb_merge_of one && wb_certified
    wb_row "WB a branch with an ordinary merge is certified"
    wb_merge_of one two && wb_refused secret-scan 'a merge with more than two parents'
    wb_row "WB a branch with a merge of three parents is refused"
    wb_unread() {
        local git
        git=$(type -P git)
        wb_new && echo fine > docs/note && commit fine || return 1
        printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in *" --min-parents=3 "*) exit 128 ;; esac' "exec '$git' \"\$@\"" > "$tmp/bin/git"
        chmod +x "$tmp/bin/git"
        wb_check
        rm -f "$tmp/bin/git"
        wb_refused secret-scan 'the commits of the range cannot be read'
    }
    wb_unread
    wb_row "WB commits that git cannot list are refused"
    wb_without() {
        wb_new && echo work >> scripts/sample/code && commit change || return 1
        wb_run check --title-file "$title" --body-file "$body"
        [ "$rc" = 0 ] && [ "$(head -n 1 "$wcert")" = 'v 2' ] && grep -q '^ran scripts/sample/test-mapped.sh$' "$LOG"
    }
    wb_without
    wb_row "WB without the option the certificate is v 2 and the suites ran"

    cp "$tmp/doccmd.saved" "$doccmd"
    exit "$wbad"
    fi

    listed=scripts/trustlisted/a.sh far=scripts/sample/test-remote.sh near=scripts/sample/test-mapped.sh
    if [ "$part" = b ]; then
    mr_ok() {
        commit covered && : > "$LOG" && wb_anchored check --tests github && wb_certified && grep -Fxq "$owed" "$wcert" && grep -Fxq "ran github $near" "$wcert" &&
            [[ "$out" == *'SKIP model-replay owed: m'* ]] && wb_only_shellcheck && mr_verify && [ "$rc" = 0 ]
    }
    mr_verify() { wb_anchored verify --branch topic --tip "$(git rev-parse HEAD)"; }
    mr_differs() { mr_verify; [ "$rc" != 0 ] && [[ "$out" == *'REFUSED model-replay: the certificate and main'* ]] && [[ "$out" != *invalid-format* ]]; }
    wb_anchor && wb_new && echo 'echo changed' >> scripts/model/covered.sh && mr_ok
    wb_row "MR1 a covered change: certified with the owed line and the suite its model replays, no replay started, and verify accepts it"
    grep -Fxv "$owed" "$wcert" > "$wb/edited" && cp "$wb/edited" "$wcert" && mr_differs
    wb_row "MR2 the owed line taken out of the certificate: verify refuses"
    wb_new && echo 'echo changed' >> scripts/model/covered.sh && echo '{"models":[]}' > scripts/qa/model-registry.json && : > scripts/ci/tree-invariant-suites.txt && mr_ok
    wb_row "MR3 the change also takes out the registry entry and the suite's row: main's count, and the replay is owed as before"
    wb_new && echo work >> scripts/sample/code && commit plain && wb_anchored check --tests github && wb_certified && ! grep -q ' model-replay ' "$wcert" &&
        [[ "$out" == *'SKIP model-replay no-registered-model'* ]] && mr_verify && [ "$rc" = 0 ]
    wb_row "MR4 control: a change that no model covers has no such line"
    echo "$owed" >> "$wcert" && mr_differs
    wb_row "MR4 the owed line in the certificate of that change: verify refuses"
    done_line='ran here model-replay m'
    wb_new && echo work >> scripts/sample/code && commit plain && wb_anchored check --tests github && wb_certified && echo "$done_line" >> "$wcert" && mr_differs
    wb_row "MR5 the done line in the certificate of a change no model covers: verify refuses"
    mr_kept() {
        local at
        at=$(git rev-parse HEAD) && mkdir -p .git/qa-replay &&
            jq -n --arg h "$at" --arg b "$(git merge-base origin/main HEAD)" --arg k "$(git rev-parse origin/main:scripts/qa/model-registry.json)" \
                '{v: 1, head: $h, base: $b, key: $k, models: [{id: "m", verdict: "CLEAR-BOUNDED", reason: "", infra: null, bundle: "b", started: true, file: null}]}' > ".git/qa-replay/$at.json"
    }
    mr_done() {
        wb_anchored check --tests github && wb_certified && grep -Fxq "$done_line" "$wcert" && ! grep -q '^ran owed model-replay ' "$wcert" &&
            [[ "$out" == *'PASS model-replay'* ]] && wb_only_shellcheck && mr_verify && [ "$rc" = 0 ]
    }
    wb_new && echo 'echo changed' >> scripts/model/covered.sh && commit covered && : > "$LOG" && mr_kept && mr_done
    wb_row "MR5 a covered change with a counted result: the done line, no replay started, and verify accepts it"
    grep -Fxv "$done_line" "$wcert" > "$wb/edited" && cp "$wb/edited" "$wcert" && mr_differs
    wb_row "MR5 the done line taken out: verify refuses"
    cp "$wb/edited" "$wcert" && printf '%s\n%s\n' "$done_line" "$owed" >> "$wcert" && { mr_verify; [ "$rc" != 0 ]; }
    wb_row "MR5 both lines: verify refuses"
    cp "$wb/anchor/scripts/cr/pr-check-offbox.sh" "$wb/offbox.saved"
    cat > "$wb/anchor/scripts/cr/pr-check-offbox.sh" <<'BOAT'
case "$1" in left-out) echo "${MR_LEFT-boat}"; exit 0 ;; place) echo "${MR_PLACE:-}"; exit 0 ;; run) ;; *) exit 3 ;; esac
case "$*" in "run --mode all "*) ;; *) exit 3 ;; esac
while [ $# -gt 1 ]; do case "$1" in --out) to=$2 ;; --jobs-file) jobs=$2 ;; --order) order=$2 ;; --base) base=$2 ;; --head) head=$2 ;; esac; shift; done
[ "$order" != boat ] || [ "${MR_LEFT-boat}" = boat ] || exit 3
echo "sent $order $(cut -f 2 "$jobs" | tr '\n' ' ')" >> "$LOG"
[ -z "${MR_RC:-}" ]|| { echo "OFFBOX none: ${MR_WHY:-made-up reason}" >&2; exit "$MR_RC"; }
mkdir "$to" && mkdir -p "$to/logs" "$to/replay/m" && echo boat > "$to/place" && : > "$to/logs/batch.log" && echo made > "$to/replay/m/bundle.json" || exit 9
cut -f 2 "$jobs" | while read -r name; do
    if [ "$name" = "${MR_RED:-}" ]; then printf '%s\tfail\t1\t1\t-\n' "$name"; else printf '%s\tpass\t0\t1\t-\n' "$name"; fi
done > "$to/verdicts"
grep -q '^replay' "$jobs" || exit 0
reg=$HIMMEL_REPO/scripts/qa/model-registry.json
[ -z "${MR_MOVED:-}" ] || { cp "$reg" "$reg.now" && echo '{"models":[]}' > "$reg"; } || exit 9
used=$(cd "$HIMMEL_REPO" && { [ -e .git ] || git init -q .; } && git add -f scripts/qa/model-registry.json &&
    git -c user.name=t -c user.email=t@localhost commit-tree -m used "$(git write-tree)") || exit 9
[ -z "${MR_MOVED:-}" ] || mv "$reg.now" "$reg" || exit 9
jq -n --arg h "$head" --arg b "$base" --arg a "$used" --arg v "${MR_SAID:-CLEAR-BOUNDED}" --arg i "${MR_INFRA:-}" \
    '{v: 1, head: $h, base: $b, anchor: $a, models: [{id: "m", verdict: $v, reason: "made-up reason", infra: (if $i == "" then null else $i end), bundle: "b", started: ($i == ""), file: null}]}' > "$to/replay.json"
BOAT
    mr_covered() { wb_new && echo 'echo changed' >> scripts/model/covered.sh && commit covered && rm -rf .git/qa-replay && : > "$LOG"; }
    mr_sent() { [ "$(grep -c '^sent ' "$LOG")" = "$1" ]; }
    mr_owed() { wb_certified && grep -Fxq "$owed" "$wcert" && [[ "$out" == *"SKIP model-replay owed: m: $1"*'the merge waits for it'* ]] && [[ "$out" != *'PASS model-replay'* ]]; }
    done_line='ran boat model-replay m'
    mr_covered && mr_done && mr_sent 1 && grep -Fxq 'sent boat model-replay ' "$LOG" &&
        jq -e '.models[0].id == "m" and (.tree_commit | length) == 40 and (.key | length) == 40' ".git/qa-replay/$(git rev-parse HEAD).json" > /dev/null
    wb_row "R8 no open suite: one start with only the model run, the result is kept, the done line, and verify accepts it"
    : > "$LOG" && mr_done && mr_sent 0
    wb_row "R8 a second check of the same version: no start, the same line"
    jq '.models[0].started = false' ".git/qa-replay/$(git rev-parse HEAD).json" > "$wb/edited" && cp "$wb/edited" ".git/qa-replay/$(git rev-parse HEAD).json" && : > "$LOG" && mr_done && mr_sent 1
    wb_row "R8 a kept result that does not count: Boat is asked again"
    mr_covered && echo '{"models":[]}' > "$wb/anchor/scripts/qa/model-registry.json" && wb_anchored check --tests github &&
        mr_owed 'the kept result is for another model registry' && ! grep -q '^ran boat model-replay ' "$wcert"
    wb_row "R8 the copy in use holds an older model registry: Boat's pass does not count, the line stays owed"
    git show origin/main:scripts/qa/model-registry.json > "$wb/anchor/scripts/qa/model-registry.json"
    mr_covered && MR_MOVED=1 wb_anchored check --tests github && mr_owed 'the kept result is for another model registry' && ! grep -q '^ran boat model-replay ' "$wcert"
    wb_row "R8 the copy in use moved on during the run: the key is the registry of the commit Boat used, the line stays owed"
    wb_new && echo new > scripts/qa/models/m.tla && commit model && rm -rf .git/qa-replay && : > "$LOG" && mr_done && mr_sent 1
    wb_row "R3 R8 a change of only a model file under scripts/qa/models: Boat is asked and the certificate has the line"
    mr_covered && MR_INFRA=java-absent wb_anchored check --tests github && mr_owed 'it did not run: java-absent' && ! grep -q '^ran boat model-replay ' "$wcert"
    wb_row "R3 an answer of Boat that does not count: the owed line with the reason"
    mr_covered && { MR_SAID=CONFIRMED wb_anchored check --tests github; [ "$rc" = 1 ]; } && [ ! -e "$wcert" ] && [[ "$out" == *'FAIL model-replay: m: made-up reason'* ]] &&
        { MR_SAID=CONFIRMED wb_anchored check --tests github; [ "$rc" = 1 ]; } && mr_sent 2
    wb_row "R8 CONFIRMED: exit 1, no certificate, the model is named, and the next check asks Boat again"
    mr_covered && MR_LEFT=off wb_anchored check --tests github && mr_owed 'PREPUBLISH_LEFT_OUT is not on boat' && mr_sent 0
    wb_row "R8 PREPUBLISH_LEFT_OUT off: the owed line and the reason, nothing is sent"
    mr_covered && MR_RC=76 MR_WHY='no result from a test machine (boat: only busy)' wb_anchored check --tests github && mr_owed 'no result from a test machine (boat: only busy)'
    wb_row "R8 Boat busy: the owed line and the reason"
    mr_covered && MR_RC=75 MR_WHY='no result from a test machine (boat: no machine is left)' wb_anchored check --tests github && mr_owed 'no result from a test machine (boat: no machine is left)'
    wb_row "R8 no answer: the owed line and the reason"
    mr_covered && MR_RC=4 MR_WHY='the diff holds the fenced path x' wb_anchored check --tests github && mr_owed 'the diff holds the fenced path x'
    wb_row "R8 a fenced path: the owed line and the reason"
    scan=scripts/sample/test-scan.sh
    : > "$wb/anchor/scripts/ci/suite-reasons.tsv"
    ws_new() { wb_new && printf '%s\trun\t1\n' "$scan" > scripts/ci/final-check-scans.txt && echo work >> scripts/sample/code && commit scan && : > "$LOG"; }
    ws_new && wb_anchored check --tests github && wb_certified && mr_sent 1 && grep -Fxq "sent boat $scan " "$LOG" && wb_only_shellcheck
    wb_row "WS1 GitHub runs the tests: the listed scan is sent to the rented machine before the push"
    wb_new && printf '%s\trun\t1\n' "$near" > scripts/ci/final-check-scans.txt && echo true >> "$near" && commit scan && : > "$LOG" &&
        wb_anchored check --tests github && wb_certified && mr_sent 1 && grep -Fxq "ran boat $near" "$wcert" && mr_verify && [ "$rc" = 0 ]
    wb_row "WS6 a listed scan the change also selects: certified, and verify accepts it"
    ws_new && { MR_RED=$scan wb_anchored check --tests github; [ "$rc" = 1 ]; } && mr_sent 1 && [ ! -e "$wcert" ] && [[ "$out" == *"whole-tree scan without a pass: $scan"* ]]
    wb_row "WS2 a red scan refuses the certificate and is named"
    ws_new && MR_LEFT=off wb_anchored check --tests github && wb_certified && mr_sent 0 && [[ "$out" == *'NOTE scans: not run before the push, no rented machine is set'* ]]
    wb_row "WS3 no rented machine is set: a note, no start, certified"
    ws_new && MR_LEFT=off MR_PLACE=boat wb_anchored check --tests github && wb_certified && mr_sent 0 && [[ "$out" == *'NOTE scans: not run before the push, no rented machine is set'* ]]
    wb_row "WS7 the whole-check setting on Boat without the left-out consent sets no machine: a note, no start, certified"
    ws_new && MR_RC=4 wb_anchored check --tests github && wb_certified && mr_sent 1 && [[ "$out" == *'NOTE scans: not run before the push, a path of this change may not be sent'* ]]
    wb_row "WS4 a change that may not be sent: a note, certified"
    ws_new && { MR_RC=75 wb_anchored check --tests github; [ "$rc" != 0 ]; } && mr_sent 1 && [ ! -e "$wcert" ] && [[ "$out" == *'FAIL suites: no result from a test machine'* ]]
    wb_row "WS5 the machine gives no answer: no certificate"
    cp "$wb/offbox.saved" "$wb/anchor/scripts/cr/pr-check-offbox.sh" && rm -rf .git/qa-replay "$wb/anchor/.git"
    mr_real_sender() {
        local client=$wb/anchor/scripts/cr/pr-check-offbox.sh text was='eval "home=~$user"' now='home=$HOME'
        local account='$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)' config='$HOME/.himmel/config.json'
        text=$(cat "$client") && text=${text//"$was"/$now} && printf '%s\n' "${text//"$account"/$config}" > "$client" &&
            mkdir -p "$wb/anchor/scripts/vm" "$HOME/.himmel" && cp -R "$root/scripts/vm/boat" "$wb/anchor/scripts/vm/" &&
            echo '{"policy":{"PREPUBLISH_LEFT_OUT":"boat"}}' > "$HOME/.himmel/config.json"
    }
    mr_real_sender && mr_covered && wb_anchored check --tests github && mr_owed 'the commit of the himmel copy in use cannot be read'
    wb_row "R8 the real sender takes the model run's start with PREPUBLISH_OFFBOX unset"
    cp "$wb/offbox.saved" "$wb/anchor/scripts/cr/pr-check-offbox.sh" && rm -rf "$HOME/.himmel/config.json" "$wb/anchor/scripts/vm/boat" .git/qa-replay
    fi

    pg=$wb/own/himmel
    mkdir -p "$pg/scripts/ci" "$wb/ssh"
    cp -R "$root/scripts/"{cr,guardrails,lib,lanes,handover,hooks,judge-dir.sh,chokepoints.json} "$pg/scripts/"
    cp -R "$HIMMEL_REPO/." "$pg/"
    git show origin/main:scripts/qa/model-registry.json > "$pg/scripts/qa/model-registry.json"
    : > "$pg/scripts/ci/suite-reasons.tsv"
    cat > "$pg/scripts/cr/pr-check-offbox.sh" <<'PLACE'
case "$1" in place) echo "${PG_PLACE-google}"; exit 0 ;; left-out) echo "${PG_LEFT:-}"; exit 0 ;; tests-here) exit 0 ;; run) ;; *) exit 3 ;; esac
while [ $# -gt 1 ]; do case "$1" in --out) to=$2 ;; --jobs-file) jobs=$2 ;; --base) base=$2 ;; --head) head=$2 ;; esac; shift; done
echo "sent $(cut -f 2 "$jobs" | tr '\n' ' ')" >> "$LOG"
[ -z "${PG_RC:-}" ] || exit "$PG_RC"
mkdir -p "$to/logs" && echo boat > "$to/place" && : > "$to/logs/batch.log"
cut -f 2 "$jobs" | while read -r s; do printf '%s\t%b\n' "$s" "${PG_ANSWER:-pass\t0\t1\t-}"; done > "$to/verdicts"
! grep -q '^replay' "$jobs" || jq -n --arg h "$head" --arg b "$base" --arg a "$(cd "$HIMMEL_REPO" && git add -f scripts/qa/model-registry.json && git -c user.name=t -c user.email=t@localhost commit-tree -m used "$(git write-tree)")" '{v: 1, head: $h, base: $b, anchor: $a, models:[{id: "m", verdict: "CLEAR-BOUNDED", reason: "", infra: null, bundle: "b", started: true, file: null}]}' > "$to/replay.json"
PLACE
    printf '%s\n' '#!/usr/bin/env bash' 'set -- ${!#}' 'exec git "${1#git-}" "$WB_ORIGIN"' > "$wb/ssh/ssh"
    chmod +x "$wb/ssh/ssh"
    export WB_ORIGIN=$wb/origin PATH="$wb/ssh:$PATH" HIMMEL_REPO=$pg
    tool=$pg/scripts/cr/pr-check-prepublish.sh
    git init -q "$pg"
    git -C "$pg" remote add origin git@github.com:acme/himmel.git
    git remote set-url origin git@github.com:acme/himmel.git
    git checkout -q -f main
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != --root ] || shift 2' \
        'for s in "$@"; do case " ${GH_LEAVES:-} " in *" $s "*) echo "$s: not run in CI (fixture)" ;; *) echo "$s: runs in PR CI (cap 60s)" ;; esac; done' > scripts/handover/suite-coverage.sh
    printf 'skip\t%s\t%s\n' scripts/handover/test-hop.sh fixture scripts/cr/test-hermes-critic.sh fixture \
        scripts/test-luna-upgrade-vm.sh 'skipped off-Linux only (fixture)' > scripts/ci/suite-reasons.tsv
    echo 'exit 9' > scripts/handover/test-hop.sh
    commit coverage
    git push -q origin main 2> /dev/null
    # shellcheck source=scripts/lib/signed-yes-fixture.sh
    . "$root/scripts/lib/signed-yes-fixture.sh"
    sy_setup "$pg" "$wb/repo" "$HOME" || exit 1
    trap sy_gone EXIT
    export "${SY_ENV[@]}" PATH="$SY/bin:$PATH"
    wb_new
    sy_author || echo "FAIL - PG set-up: no author record"

    pg_change() {
        local label=$1 f
        shift
        wb_new || return 1
        for f in "$listed" scripts/sample/code "$@"; do echo "echo $label" >> "$f" || return 1; done
        commit "change $label" && head=$(git rev-parse HEAD) && : > "$LOG"
    }
    pg_ok() { wb_check; wb_certified && grep -Eq '^step suites github [0-9]+$' "$wcert" && ! grep -Eq '^(ran|record|replay|doccmd) ' "$LOG"; }
    pg_no() { wb_check; wb_refused tests-github "$listed" && [[ "$out" == *"$1"* ]] && ! grep -Eq '^(ran|sent|record|replay|doccmd) ' "$LOG"; }
    pg_verify() { wb_run verify --branch topic --tip "$(git rev-parse HEAD)" --title-file "$title" --body-file "$body"; }
    pg_verified() { pg_verify; [ "$rc" = 0 ]; }
    pg_unverified() { pg_verify; [ "$rc" != 0 ] && [[ "$out" == *"$1"* ]]; }
    pg_hand() {
        mkdir -p "${wcert%/*}" && sed -e "s/^head .*/head $head/" -e "s/^base .*/base $(git merge-base origin/main HEAD)/" "$wb/good" > "$wcert" &&
            printf '{"kind":"impacted","head":"%s","branch":"topic","status":"ok"}\n' "$head" >> .git/cr-critic-scores.jsonl
    }
    pg_left() { wb_check; wb_refused suites "$1" && [[ "$out" == *"no pass from a test machine: ${2:-$far}"* ]] && ! grep -Eq '^(ran|record|replay|doccmd) ' "$LOG"; }

    if [ "$part" = b ]; then
    rm -f "$LOG.listed"; pg_change pg1 && sy_yes pg1 "$head" topic - && pg_ok && [ ! -e "$LOG.listed" ] && pg_verified
    wb_row "PG1 a protected file with a judge's signed yes for this branch and head is left to GitHub without a list made beside the check, and verify accepts it"
    pg_real() {
        local list=$pg/scripts/cr/impacted-suites.sh held=0
        cp "$list" "$wb/list-stand-in" && cp "$root/scripts/cr/impacted-suites.sh" "$list" || return 1
        pg_change pg1r && sy_yes pg1r "$head" topic - || held=1
        wb_run check --title-file "$title" --body-file "$body" --tests github --files-only
        [ "$rc" = 0 ] && [[ "$out" == *'FILES-ONLY:'* ]] && ! grep -Fq "$head" .git/cr-critic-scores.jsonl || held=1
        REVIEW=14 wb_check
        wb_refused review '' && [[ "$out" != *'FAIL suites'* ]] || held=1
        unset REVIEW
        cp "$wb/list-stand-in" "$list" || return 1
        return "$held"
    }
    pg_real
    wb_row "PG1 the real selection program takes the yes on a files-only run and on a refused full run, and records no row"
    pg_change pg2 && sy_yes pg2 "$head" topic 7 && OPEN_PR=7 pg_ok && OPEN_PR=7 pg_verified
    wb_row "PG2 the same with an open pull request that the yes names"
    pg_change pg3 && pg_no "no judge's signed GO names this version"
    wb_row "PG3 no yes: refused"
    pg_change pg4 && sy_yes pg4 "$head" topic - && echo later >> scripts/sample/code && commit later && head=$(git rev-parse HEAD) && pg_no "no judge's signed GO names this version"
    wb_row "PG4 a yes for the commit before: refused"
    pg_change pg4b && sy_yes pg4b "$head" topic 7 && echo later >> scripts/sample/code && commit later && head=$(git rev-parse HEAD) &&
        SY_NAME=second sy_sign pg4b GO "$head" topic 7 && OPEN_PR=7 pg_no "does not say in its header"
    wb_row "PG4 a yes for the commit before beside a plain GO for this one: refused"
    pg_change pg5 && sy_yes pg5 "$head" topic - && file=$(sy_file pg5) && awk '{sub(/^read the diff/, "read a diff")} 1' "$file" > "$wb/edited" && cp "$wb/edited" "$file" && pg_no "carries no valid signature"
    wb_row "PG5 a broken signature: refused"
    pg_change pg6 && sy_sign pg6 GO "$head" topic - && pg_no "does not say in its header"
    wb_row "PG6 a GO without the line: refused"
    pg_change pg6b && sy_sign pg6b GO "$head" topic - && sy_forge pg6b pg6b '1; /^route_id: / {print "tests-by-github: no"}' && pg_no "does not say in its header"
    wb_row "PG6 a line that says no: refused"
    pg_change pg7 && sy_yes pg7 "$head" other - && pg_no "is not for branch topic"
    wb_row "PG7 a yes for another branch: refused"
    pg_change pg7b && sy_yes pg7b "$head" topic 8 && OPEN_PR=7 pg_no "does not name pull request 7"
    wb_row "PG7 a yes for another pull request: refused"
    pg_change pg7c && sy_yes pg7c "$head" topic - && OPEN_PR=7 pg_no "does not name pull request 7"
    wb_row "PG7 a yes for the branch while a pull request is open: refused"
    for q in dsk1 go-pr-7 lane-pr7; do
        pg_change "pg8$q" && sy_yes pg8 "$head" topic - && sy_forge pg8 "$q" 1 && pg_no "no judge's signed GO names this version"
        wb_row "PG8 a record of $q: refused"
        sy_drop "$q"
    done
    for line in 'lane-rubric: R1-R4' 'delta: no-op'; do
        pg_change "pg8${line%%:*}" && sy_yes pg8 "$head" topic - && sy_forge pg8 "pg8${line%%:*}" "1; /^route_id: / {print \"$line\"}" && pg_no "is no judge's own GO"
        wb_row "PG8 a record with $line: refused"
    done
    pg_change pg8p && sy_yes pg8 "$head" topic - && sy_forge pg8 pg8p '1; END {print "delta-scope: test-only"}' && pg_no "judges only a part"
    wb_row "PG8 a judgement of only a part: refused"
    pg_change pg8l && sy_yes pg8 "$head" topic - && sy_forge pg8 pg8l '1; /^read the diff/ {print "delta-scope: test-only"; for (i = 0; i < 4000; i++) print "a line of evidence behind the mark, one of four thousand such lines"}' &&
        [ "$(wc -c < "$(sy_file pg8l)")" -gt 262144 ] && pg_no "judges only a part"
    wb_row "PG8 a judgement of only a part, the mark far ahead of the record's end: refused"
    pg_change pg8b && SY_BASE=feat/lower sy_yes pg8b "$head" topic - && grep -Fxq 'base: feat/lower' "$(sy_file pg8b)" && pg_no "read against another base than main"
    wb_row "PG8 a yes for the upper part of a stacked branch: refused"
    pg_change pg8m && SY_BASE=main sy_yes pg8m "$head" topic - && pg_ok
    wb_row "PG8 a yes that names main as its base is taken"
    pg_change pg9 && sy_yes pg9 "$head" topic - && sy_sign pg9n NO-GO "$head" topic - && pg_no "says NO to this version"
    wb_row "PG9 a yes and another judge's NO, no pull request: refused"
    pg_change pg9b && sy_yes pg9b "$head" topic 7 && sy_sign pg9c NO-GO "$head" topic 7 && OPEN_PR=7 pg_no "a judge's NO is not ruled out"
    wb_row "PG9 a yes and another judge's NO, with a pull request: refused"
    pg_change pg10 && sy_yes pg10 "$head" topic - && NO_ANSWER=1 pg_no "GitHub does not say which pull request is open"
    wb_row "PG10 no answer about the open pull request: refused"
    OPEN_PR=$'7\n8' pg_no "GitHub does not name one open pull request"
    wb_row "PG10 two open pull requests: refused"
    rm -f "$SY/cache/launch-logs/"*.log && pg_no "launch binding"
    wb_row "PG10 a judge without a logged launch: refused"
    pg_change pg11 && pg_hand && pg_unverified "no judge's signed GO names this version"
    wb_row "PG11 a certificate written by hand without a yes: verify refuses"
    pg_change pg11b && sy_yes pg11b "$head" topic - && pg_ok && sy_drop pg11b && pg_unverified "no judge's signed GO names this version"
    wb_row "PG11 the yes is taken away after the check: verify refuses"
    pg_scan() { wb_check; wb_refused "$1" ''; }
    pg_change pg12 && wb_key > docs/note && commit key && head=$(git rev-parse HEAD) && sy_yes pg12 "$head" topic - && pg_scan secret-scan
    wb_row "PG12 a yes and a planted key: refused"
    pg_change pg12b && wb_leak > docs/note && commit leak && head=$(git rev-parse HEAD) && sy_yes pg12b "$head" topic - && pg_scan leak-scan
    wb_row "PG12 a yes and a leak finding: refused"
    pg_change pg12c && sy_yes pg12c "$head" topic - && export REVIEW=14 && pg_scan review
    wb_row "PG12 a yes and no review of this head: refused"
    unset REVIEW
    pg_change pg13 scripts/model/covered.sh && pg_no "no judge's signed GO names this version"
    wb_row "PG13 control: a protected file and a file of the model replay without a yes: refused"
    sy_yes pg13 "$head" topic - && pg_ok && grep -Fxq "$owed" "$wcert" && pg_verified
    wb_row "PG13 the same with the yes: certified, and the replay is owed"

    export REMOTE=1 GH_LEAVES=$far
    pg_change pg14 && sy_yes pg14 "$head" topic - && pg_ok && [ "$(grep -c '^sent ' "$LOG")" = 1 ] && grep -Fxq "sent $far " "$LOG" &&
        grep -Fxq "ran boat $far" "$wcert" && grep -Fxq "ran github $near" "$wcert" && grep -Fxq "SUITE $far = PASS" "$LOG.verdicts" && grep -Fxq "SUITE $near = CI" "$LOG.verdicts" &&
        pg_verified && pg_ok && [ "$(grep -c '^sent ' "$LOG")" = 1 ] && grep -Fxq "ran boat $far" "$wcert"
    wb_row "PG14 only the suite GitHub leaves out goes to a test machine, once, and the certificate says where"
    for answer in 'red\t1\t1\t-' 'skip\t0\t1\tnot here' 'cut\t-\t1\t-'; do
        pg_change "pg15${answer%%\\*}" && sy_yes pg15 "$head" topic - && PG_ANSWER=$answer pg_left "no pass from a test machine"
        wb_row "PG15 the suite GitHub leaves out comes back ${answer%%\\*}: refused and named"
    done
    pg_change pg15e && sy_yes pg15 "$head" topic - && PG_RC=75 pg_left "no result from a test machine"
    wb_row "PG15 no answer from a test machine: refused and named"
    pg_change pg15f && sy_yes pg15 "$head" topic - && PG_RC=4 pg_left "may not leave this computer"
    wb_row "PG15 a fenced path: refused and named, nothing runs here"
    pg_change pg15g && sy_yes pg15 "$head" topic - && FAST=pass GH_LEAVES=scripts/sample/test-fast.sh pg_left "fast class" scripts/sample/test-fast.sh && ! grep -q '^sent ' "$LOG"
    wb_row "PG15 a suite of the fast class: refused and named"
    pg_change pg16 && sy_yes pg16 "$head" topic - && PG_PLACE='' pg_left "no test machine is set" && ! grep -q '^sent ' "$LOG"
    wb_row "PG16 the setting is off: refused and named"
    unset REMOTE GH_LEAVES
    pg_plain() {
        wb_new && echo work >> scripts/sample/code && commit plain && wb_check && wb_certified || return 1
        sed -i.kept 's/^ran github /ran boat /' "$wcert" && rm -f "$wcert.kept" && pg_unverified "$near has no pass from boat"
    }
    pg_plain
    wb_row "PG17 no protected file and a hand-written ran boat: verify refuses"
    pg_change pg18 && sy_sign pg18 GO "$head" topic - && sy_forge pg18 pg18 '1; END {print "tests-by-github: yes"}' && pg_no "does not say in its header"
    wb_row "PG18 a GO that only quotes the line in its text: refused"
    pg_change pg19 && sy_yes pg19 "$head" topic - &&
        sy_forge pg19 pg19 '/^provider: / {next} /^writer-session: / {print "writer-session: 01234567-89ab-cdef-0123-456789abcdef"; next} /^route_id: / {print "route_id: none"; next} 1' && pg_no "carries no route number"
    wb_row "PG19 a GO of a plain Claude session without a route number: refused"
    pg_change pg20 && sy_yes pg20 "$head" topic - && pg_hand && GH_LEAVES=$near pg_unverified "GitHub leaves out $near"
    wb_row "PG20 a yes and a certificate that leaves to GitHub a suite GitHub does not run: verify refuses and names it"
    fi

    hop=scripts/handover/test-hop.sh critic=scripts/cr/test-hermes-critic.sh cadence=scripts/luna/test-pipeline-cadence.sh upgrade=scripts/test-luna-upgrade-vm.sh
    plain_body=$body
    jira=scripts/jira/live/jira-live.test.ts
    { cat "$plain_body" && printf '\nRuled skip: %s\n' "$hop" "$critic" "$cadence" "$upgrade" "$jira"; } > "$wb/body"
    body=$wb/body
    rs_change() {
        local label=$1 f
        shift
        wb_new || return 1
        for f in scripts/sample/code "$@"; do mkdir -p "$(dirname "$f")" && echo "echo $label" >> "$f" || return 1; done
        commit "change $label" && head=$(git rev-parse HEAD) && : > "$LOG"
    }
    rs_yes() {
        local qid=$1 version=$2 lines='print "tests-by-github: yes"' s
        shift 2
        for s in "$@"; do lines="$lines; print \"suite-skip: $s\""; done
        sy_sign "$qid" GO "$version" topic - && sy_forge "$qid" "$qid" "1; /^route_id: / {$lines}"
    }
    rs_still() { ! grep -Eq '^(ran|sent|record|replay|doccmd) ' "$LOG"; }
    rs_ok() {
        wb_check
        wb_certified && grep -Fxq "ran skip $hop ruled skip, decision 2595, $1/judge" "$wcert" && grep -Fxq "ran github $near" "$wcert" &&
            grep -Fxq "SUITE $hop = SKIP ruled chief decision 2595, $1/judge" "$LOG.verdicts" && rs_still
    }
    rs_no() { wb_check; wb_refused suites "no pass from a test machine: $1 (no ruled skip: " && [[ "$out" == *"$2"* ]] && rs_still; }
    if [ "$part" = c ]; then
    export PG_PLACE='' PAR_LIST=$hop GH_LEAVES=$hop

    rs_jira() { PAR_LIST=$jira GH_LEAVES=$jira "$@"; }
    rs_change rs10 && rs_yes rs10 "$head" "$jira" && rs_jira wb_check && wb_certified && grep -Fxq "ran skip $jira ruled skip, decision 2912, rs10/judge" "$wcert" && rs_still
    wb_row "RS10 the opt-in live Jira test with a judge's signed line and a line in the text: certified"
    rs_change rs10b && rs_yes rs10b "$head" && rs_jira rs_no "$jira" "does not say in its header: suite-skip: $jira"
    wb_row "RS10 a GO without its line: refused and named"
    rs_change rs10c && rs_yes rs10c "$head" "$jira" && { body=$plain_body rs_jira wb_check; wb_refused suites "Ruled skip: $jira"; } && rs_still
    wb_row "RS10 the text does not say it: refused, and the missing line is printed"
    rs_change rs10d scripts/jira/code && rs_yes rs10d "$head" "$jira" && rs_jira rs_no "$jira" "the change touches scripts/jira/"
    wb_row "RS10 the change touches scripts/jira/: no ruled skip, refused and named"
    rs_live() { sy_forge "$1" "$1" "1; END {print \"live-run: $2 passed 12 red 0 sha256 $(printf '%064d' 7)\"}"; }
    rs_change rs10e scripts/jira/code "$jira" && rs_yes rs10e "$head" "$jira" && rs_live rs10e "$head" && rs_jira wb_check && wb_certified &&
        grep -Fxq "ran skip $jira ruled skip, decision 2912, rs10e/judge" "$wcert" && rs_still
    wb_row "RS10 the change touches scripts/jira/ and the GO names the live run at this head: certified"
    rs_change rs10f scripts/jira/code && rs_yes rs10f "$head" "$jira" && rs_live rs10f "$(git rev-parse HEAD~1)" && rs_jira rs_no "$jira" "has no one line naming the live run"
    wb_row "RS10 the live run named is of another head: refused and named"
    rs_change rs10g scripts/jira/code && rs_yes rs10g "$head" "$hop" && rs_yes rs10h "$head" "$jira" && rs_live rs10h "$head" &&
        PAR_LIST="$hop $jira" GH_LEAVES="$hop $jira" rs_no "$jira" "does not say in its header"
    wb_row "RS10 two GOs with one skip each: refused, one GO names every skip"

    rs_change rs1 && rs_yes rs1 "$head" "$hop" && rs_ok rs1 && pg_verified
    wb_row "RS1 no protected file, a ruled skip with a judge's signed line and a line in the text: certified, and verify accepts it"
    rs_change rs2 "$listed" && rs_yes rs2 "$head" "$hop" && rs_ok rs2 && pg_verified
    wb_row "RS2 the same with a protected file"
    rs_change rs3 && rs_yes rs3 "$head" && rs_no "$hop" "does not say in its header: suite-skip: $hop"
    wb_row "RS3 a GO without the line: refused and named"
    rs_change rs3b && rs_yes rs3b "$head" "$hop" && echo later >> scripts/sample/code && commit later && head=$(git rev-parse HEAD) && rs_no "$hop" "no judge's signed GO names this version"
    wb_row "RS3 the line for the commit before: refused and named"
    rs_change rs3c && rs_yes rs3c "$head" && sy_forge rs3c rs3c "1; END {print \"suite-skip: $hop\"}" && rs_no "$hop" "does not say in its header: suite-skip: $hop"
    wb_row "RS3 the line only in the text of the GO: refused and named"
    rs_reason() { printf 'skip\t%s\tadded by the change\n' "$1" >> scripts/ci/suite-reasons.tsv && commit reason && head=$(git rev-parse HEAD); }
    rs_change rs4 && rs_reason "$cadence" && rs_yes rs4 "$head" "$cadence" && PAR_LIST=$cadence GH_LEAVES=$cadence rs_no "$cadence" "not on main's skip list"
    wb_row "RS4 only the change's own skip list holds the suite: refused and named"
    rs_change rs4b && rs_yes rs4b "$head" "$upgrade" && PAR_LIST=$upgrade GH_LEAVES=$upgrade rs_no "$upgrade" "not on main's skip list"
    wb_row "RS4 main skips the suite off Linux only: refused and named"
    rs_change rs5 && rs_yes rs5 "$head" "$critic" && PAR_LIST=$critic GH_LEAVES=$critic rs_no "$critic" "no decision rules its skip"
    wb_row "RS5 a suite main skips without a decision: refused and named"
    rs_table() {
        mkdir -p scripts/lib && { cat "$pg/scripts/lib/tests-github.sh" && printf "tests_github_rulings() { printf '%%s\\\\t2595\\\\n' %s; }\\n" "$critic"; } > scripts/lib/tests-github.sh &&
            bash -n scripts/lib/tests-github.sh && commit table && head=$(git rev-parse HEAD)
    }
    rs_change rs5b && rs_table && rs_yes rs5b "$head" "$critic" && PAR_LIST=$critic GH_LEAVES=$critic rs_no "$critic" "no decision rules its skip"
    wb_row "RS5 the change adds the decision itself: refused and named"
    for f in "$hop" scripts/ci/suite-reasons.tsv scripts/ci/run-shell-tests.sh; do
        rs_change "rs6 $f" "$f" && rs_yes rs6 "$head" "$hop" && rs_no "$hop" "the change touches $f"
        wb_row "RS6 the change touches $f: refused and named"
    done
    rs_change rs6r && git mv "$hop" scripts/handover/test-hopped.sh && commit rename && head=$(git rev-parse HEAD) && rs_yes rs6 "$head" "$hop" && rs_no "$hop" "the change touches $hop"
    wb_row "RS6 the change renames the suite away: refused and named"
    rs_change rs7 && rs_yes rs7 "$head" "$hop" && { body=$plain_body wb_check; wb_refused suites "Ruled skip: $hop"; } && rs_still
    wb_row "RS7 the text does not say it: refused, and the missing line is printed"
    rs_change rs7b && rs_yes rs7b "$head" "$hop" && { body=$plain_body REVIEW=14 wb_check; wb_refused suites "Ruled skip: $hop" && wb_refused review ''; } && rs_still
    wb_row "RS7 a missing ruled skip line and a missing review: both named by one run, no machine asked"
    rs_change rs8 && rs_yes rs8 "$head" "$hop" && sy_sign rs8n NO-GO "$head" topic - && rs_no "$hop" "says NO to this version"
    wb_row "RS8 another judge's NO beside the GO: refused"
    rs_change rs9 && pg_hand && sed -i.kept "s,^ran github $near\$,ran skip $near ruled skip\, decision 2595\, rs9/judge," "$wcert" && rm -f "$wcert.kept" &&
        grep -q "^ran skip $near ruled skip, decision 2595, rs9/judge\$" "$wcert" && body=$plain_body pg_unverified "$near has no ruled skip: it is not on main's skip list"
    wb_row "RS9 a ruled skip written into the certificate by hand: verify refuses"
    rs_change rs9b && rs_yes rs9b "$head" "$hop" && rs_ok rs9b && sy_drop rs9b && pg_unverified "$hop"
    wb_row "RS9 the GO is taken away after the check: verify refuses and names the suite"
    rs_change rs9c && pg_hand && GH_LEAVES=$near body=$plain_body pg_unverified "GitHub leaves out $near"
    wb_row "RS9 no protected file and a certificate that leaves to GitHub a suite GitHub does not run: verify refuses and names it"
    for f in .git/cr-prepublish/topic.suites .git/cr-prepublish-google/topic; do
        rs_change "rs10 $f" && rs_yes rs10 "$head" "$hop" && mkdir -p "${f%/*}" && printf '%s %s 1%s\n' "$head" "$hop" "$([ "$f" = .git/cr-prepublish/topic.suites ] || echo ' boat')" >> "$f" && rs_no "$hop" "it failed at this version"
        wb_row "RS10 a failure of the suite at this version in $f: refused and named"
    done
    rs_change rs11 && rs_yes rs11a "$head" && rs_yes rs11b "$head" "$hop" && rs_ok rs11b && pg_verified
    wb_row "RS11 two GOs, the first without the line: the second counts"
    export REMOTE=1
    rs_change rs12 && rs_yes rs12 "$head" "$hop" && GH_LEAVES="$hop $far" rs_no "$far" "no test machine is set" && [[ "$out" != *"no pass from a test machine: $hop"* ]]
    wb_row "RS12 a ruled skip and a suite a machine can run, the setting off: refused, only the second is named"
    rs_change rs12b && rs_yes rs12b "$head" "$hop" && GH_LEAVES="$hop $far" PG_PLACE=google wb_check && wb_certified && grep -Fxq "sent $far " "$LOG" &&
        grep -Fxq "ran boat $far" "$wcert" && grep -Fxq "ran skip $hop ruled skip, decision 2595, rs12b/judge" "$wcert" && GH_LEAVES="$hop $far" pg_verified
    wb_row "RS12 the same with the setting on: only the second is sent"

    unset PAR_LIST
    export PG_PLACE=google GH_LEAVES=$far
    rs_change rm1 && wb_check && wb_certified && [ "$(grep -c '^sent ' "$LOG")" = 1 ] && grep -Fxq "sent $far " "$LOG" && grep -Fxq "ran boat $far" "$wcert" &&
        grep -Fxq "ran github $near" "$wcert" && pg_verified && wb_check && wb_certified && [ "$(grep -c '^sent ' "$LOG")" = 1 ]
    wb_row "RM1 no protected file: only the suite GitHub leaves out goes to a test machine, once, and verify accepts it"
    rs_change r74 scripts/model/covered.sh && PG_LEFT=boat PG_PLACE=boat wb_check && wb_certified && [ "$(grep -c '^sent ' "$LOG")" = 1 ] && grep -Fxq "sent $far model-replay " "$LOG" &&
        grep -Fxq 'ran boat model-replay m' "$wcert" && PG_LEFT=boat pg_verified
    wb_row "R8 a covered change with a suite GitHub leaves out: one start with both jobs, the done line, and verify accepts it"
    for answer in 'red\t1\t1\t-' 'skip\t0\t1\tnot here'; do
        rs_change "rm2 ${answer%%\\*}" && PG_ANSWER=$answer pg_left "no pass from a test machine"
        wb_row "RM2 no protected file, the suite comes back ${answer%%\\*}: refused and named"
    done
    rs_change rm2n && PG_RC=75 pg_left "no result from a test machine"
    wb_row "RM2 no protected file, no answer from a test machine: refused and named"
    rs_change rm2o && PG_PLACE='' pg_left "no test machine is set" && ! grep -q '^sent ' "$LOG"
    wb_row "RM2 no protected file, the setting is off: refused and named"
    re_awk() { printf '%s\n' '#!/usr/bin/env bash' "case \"\$*\" in *'$1'*) exit 2 ;; esac" "exec '$(type -P awk)' \"\$@\"" > "$tmp/bin/awk.new" && chmod +x "$tmp/bin/awk.new" && mv "$tmp/bin/awk.new" "$tmp/bin/awk"; }
    rs_change re1 && re_awk LOCAL-FAST && { wb_check; rm -f "$tmp/bin/awk"; wb_refused suites "cannot be read"; }
    wb_row "RE1 the fast class cannot be read: refused and said"
    rm -f "$tmp/bin/awk"
    unset GH_LEAVES
    rs_change re1b && wb_check && wb_certified && re_awk quarantine && { pg_verify; rm -f "$tmp/bin/awk"; [ "$rc" != 0 ] && [[ "$out" == *"cannot be read"* ]]; }
    wb_row "RE1 main's suite tiers cannot be read: verify refuses and says so"
    rm -f "$tmp/bin/awk"
    rs_change rn1 && export NO_ANSWER=1 && body=$plain_body wb_check && wb_certified && body=$plain_body pg_verified
    wb_row "RN1 GitHub leaves out nothing: certified as before, and no GO is looked for"
    fi

    [ "$part" = left-out ] || exit "$wbad"
    unset GH_LEAVES NO_ANSWER PG_PLACE PAR_LIST
    export REMOTE=1
    lp_setup() {
        local stand_ins=$root/scripts/cr/test-pr-check-offbox.sh f pool WORK=$wb/pools
        mkdir -p "$WORK" "$pg/scripts/vm/google" "$HOME/stub" "$HOME/.himmel/state" || return 1
        eval "$(sed -n -e '/^program() {.*}$/p' -e '/^swap() {$/,/^}$/p' "$stand_ins")"
        eval "$(sed -n '/^build_answer() {$/,/^extend_anchor() {$/p' "$stand_ins" | sed '$d')"
        for f in scripts/machine-setup/installer-pins.sh scripts/station-ops/gcp-worker.sh .github/workflows/ci.yml .github/ci-image/requirements-shellcheck.txt .github/ci-image/requirements-ci.txt .github/ci-image/Dockerfile; do
            mkdir -p "$pg/${f%/*}" && cp "$root/$f" "$pg/$f" || return 1
        done
        swap "$pg/scripts/qa/qa-model-replay.mjs" 'const a = process.argv.slice(2);' "const a = process.argv.slice(2);
if (a[0] === 'inputs') { const out = a[a.indexOf('--out') + 1]; mkdirSync(out + '/m', { recursive: true }); writeFileSync(out + '/m/M.tla', 'made-up model'); process.exit(0); }" &&
            cp "$root/.gitleaks.toml" "$pg/" || return 1
        build_answer && cp "$root/scripts/cr/"pr-check-offbox{,.guest,-keeper,-nonshell}.sh "$pg/scripts/cr/" && cp -R "$root/scripts/vm/boat" "$pg/scripts/vm/" &&
            cp "$root/scripts/vm/google/google-pool.sh" "$pg/scripts/vm/google/google-pool.sh.real" || return 1
        for pool in google/google boat/boat; do cp "$WORK/pool" "$pg/scripts/vm/$pool-pool.sh" && cp "$WORK/answer" "$pg/scripts/vm/$pool-pool.sh.answer" || return 1; done
        swap "$pg/scripts/cr/pr-check-offbox.sh" 'eval "home=~$user"' 'home=$HOME'
        swap "$pg/scripts/cr/pr-check-offbox.sh" '$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)' '$HOME/.himmel/config.json'
        echo '70002 70003' > "$HOME/.himmel/state/never-boat"
        printf 'skip\t%s\t%s\n' "$hop" fixture "$far" 'skipped off-Linux only (fixture)' >> "$pg/scripts/ci/suite-reasons.tsv"
        git -C "$pg" add -A && git -C "$pg" -c user.name=t -c user.email=t@localhost commit -qm in-use && git -C "$pg" update-ref refs/remotes/origin/in-use HEAD
    }
    lp_change() {
        local made_up=70001
        rs_change "$@" && git commit -q --amend -m "fix: [HIMMEL-$made_up] $1" && head=$(git rev-parse HEAD) && : > "$HOME/stub/google.calls" && : > "$HOME/stub/boat.calls" && rm -f "$HOME/stub/"boat.{does,edit} "$HOME/stub/"*.status
        rm -rf "$HOME/stub/sent"
        lp_set '"PREPUBLISH_LEFT_OUT":"boat"'
    }
    lp_set() { echo "{\"policy\":{$1}}" > "$HOME/.himmel/config.json"; }
    lp_sent() { [ "$(wc -l < "$HOME/stub/boat.calls" | tr -d ' ')" = 1 ] && [ "$(cat "$HOME/stub/sent/jobs")" = "shell"$'\t'"$1" ] && lp_no_google; }
    lp_no_google() { [ ! -s "$HOME/stub/google.calls" ] && [ ! -e "$HOME/stub/google.status" ]; }
    lp_ok() { wb_check; wb_certified && lp_sent "$far" && grep -Fxq "ran boat $far" "$wcert" && grep -Fxq "ran github $near" "$wcert" && grep -Fxq "SUITE $far = PASS" "$LOG.verdicts" && rs_still; }
    lp_no() { wb_check; wb_refused suites "no pass from a test machine: $far" && [[ "$out" == *"$1"* ]] && rs_still && lp_no_google; }
    lp_setup
    wb_row "LP the real client is set up beside stand-ins for the two pools"
    lp_boat() {
        wb_run check --title-file "$title" --body-file "$body" "$@"
        lp_no_google && awk '/^(ran |sent |record |replay |doccmd|--fast-local [^ ]+$)/ {exit 1}' "$LOG"
    }
    lp_change boat-full docs/page && lp_set '"PREPUBLISH_LEFT_OUT":"boat","PREPUBLISH_OFFBOX":"google"' &&
        UNIT=1 FAST=pass DECIDE=required lp_boat --tests boat && wb_certified && [[ "$out" == *"SKIP model-replay no-registered-model"* ]] &&
        grep -Eq '^TIMES +[0-9]+s test-machines$' <<< "$out" &&
        grep -Fxq "ran boat $near" "$wcert" && grep -Fxq 'ran boat scripts/unit/local.test.mjs' "$wcert" &&
        grep -Fxq 'ran boat scripts/sample/test-fast.sh' "$wcert" && grep -Fxq 'ran boat documented-commands' "$wcert" &&
        grep -Fxq 'step evidence owed' "$wcert" && grep -Fxq "ran github $far" "$wcert" && pg_verified
    wb_row "Boat sends the shell, Node, fast and documented jobs, leaves evidence owed and verifies the certificate"
    lp_change boat-kept docs/page && lp_set '"PREPUBLISH_TESTS_HERE":"off","PREPUBLISH_LEFT_OUT":"boat"' && UNIT=1 FAST=pass lp_boat --tests boat && wb_certified
    wb_row "Boat still runs where no test may start on this computer, and starts nothing here"
    lp_owed() {
        local before=''
        [ "$1" = 1 ] || before=$'\n'
        printf '%s0 1 no answer\n' "$before" > "$HOME/stub/boat.does" && lp_boat --tests boat && wb_certified && [[ "$out" == *'SKIP model-replay owed: m'* ]] &&
            grep -Fxq 'ran owed model-replay m: the merge waits for the run on Boat' "$wcert" && [ "$(wc -l < "$HOME/stub/boat.calls" | tr -d ' ')" = "$1" ]
    }
    lp_change boat-model scripts/model/covered.sh && lp_owed 2
    wb_row "Boat asks Boat for the model run of a covered change and writes it as owed without an answer"
    lp_held() {
        local gaps
        gaps=$(. "$root/scripts/lib/tests-github.sh" && tests_github_replay_gaps ".git/qa-replay/$head.json" \
            "$(git rev-parse origin/main:scripts/qa/model-registry.json)" "$(git merge-base origin/main HEAD)" "$head" m) &&
            [[ "$gaps" == m$'\t'"$1"$'\t'* ]]
    }
    pg_verified && grep -q '^ran owed model-replay m:' "$wcert" && lp_held missing && grep -Fv ' model-replay ' "$wcert" > "$tmp/unowed" && cp "$tmp/unowed" "$wcert" &&
        pg_unverified 'REFUSED model-replay: the certificate and main'
    wb_row "Boat: a head that owes the model run is still refused at the merge, and verify refuses it without the owed line"
    lp_replay() {
        local key mb
        key=$(git rev-parse origin/main:scripts/qa/model-registry.json) && mb=$(git merge-base origin/main HEAD) && mkdir -p .git/qa-replay &&
            jq -n --arg key "$key" --arg base "$mb" --arg head "$head" --arg verdict "$1" --arg id "${2:-m}" \
                '{v:1, $key, $base, $head, $verdict, models:[{$id, $verdict, reason:"fixture", bundle:"bundle.json", infra:null, started:true}]}' > ".git/qa-replay/$head.json"
    }
    : > "$HOME/stub/boat.calls" && lp_replay CONFIRMED && lp_owed 1
    wb_row "Boat asks Boat again over a kept CONFIRMED replay"
    lp_held confirmed && pg_verified
    wb_row "Boat: a kept CONFIRMED with no newer result is still refused at the merge"
    : > "$HOME/stub/boat.calls" && lp_replay CLEAR-BOUNDED other && lp_owed 1
    wb_row "Boat does not take a replay for another model"
    : > "$HOME/stub/boat.calls" && lp_replay CLEAR-BOUNDED && lp_boat --tests boat && wb_certified && [[ "$out" == *'[REUSED] model replay'*"PASS model-replay"* ]] &&
        grep -Fxq 'ran here model-replay m' "$wcert" && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat reuses a complete clear replay at exactly this head"
    lp_change boat-trial && lp_boat --trial boat && [ "$rc" = 9 ] && [ ! -e "$wcert" ] && lp_sent "$near" &&
        grep -Fxq 'TRIAL boat' .git/cr-prepublish-trial/topic
    wb_row "Boat trial counts for nothing"
    lp_change boat-off && lp_set '"PREPUBLISH_OFFBOX":"boat"' && lp_boat --tests boat && [ "$rc" = 2 ] && [[ "$out" == *PREPUBLISH_LEFT_OUT* ]] &&
        lp_boat --trial boat && [ "$rc" = 2 ] && [[ "$out" == *PREPUBLISH_LEFT_OUT* ]] && [ ! -s "$HOME/stub/boat.calls" ] && [ ! -e "$wcert" ]
    wb_row "Boat needs consent for both the trial and the check"
    lp_change boat-options && lp_boat --tests boat --trial google && [ "$rc" = 2 ] && lp_boat --tests github --tests boat && [ "$rc" = 2 ] &&
        lp_boat --trial boat --google-hostkey unused && [ "$rc" = 2 ] &&
        lp_boat --trial boat --trial google && [ "$rc" = 2 ] && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat refuses conflicting options"
    lp_change boat-read && printf '%s\n' 'echo boat' 'exit 1' > "$pg/scripts/cr/pr-check-offbox.sh" &&
        lp_boat --tests boat && [ "$rc" = 2 ] && [[ "$out" == *"cannot read Boat consent"* ]] && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat refuses a failed consent lookup even if it printed boat"
    git -C "$pg" restore scripts/cr/pr-check-offbox.sh || exit 1
    lp_change boat-busy && echo '0 125 every sandbox is busy and the pool is full' > "$HOME/stub/boat.does" &&
        lp_boat --tests boat && [ "$rc" = 75 ] && [[ "$out" == *"no free machine"* ]] && [ ! -e "$wcert" ]
    wb_row "Boat busy defers without starting tests here"
    lp_change boat-down && echo '0 125 no answer' > "$HOME/stub/boat.does" &&
        lp_boat --tests boat && wb_refused suites "no result from a test machine"
    wb_row "Boat missing answer refuses without starting tests here"
    lp_change boat-fenced docs/page scripts/sample/one.pem && lp_boat --tests boat && wb_refused suites "fenced path" && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat fenced change refuses without starting tests here"
    lp_change boat-listed && echo 70001 > "$HOME/.himmel/state/never-boat" && lp_boat --tests boat && wb_refused suites "no result from a test machine" &&
        [[ "$out" == *"this change may not go to Boat"* ]] && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "Boat barred ticket refuses without starting tests here"
    echo '70002 70003' > "$HOME/.himmel/state/never-boat"
    export GH_LEAVES=$far
    lp_change lp1 && grep -q "^skip"$'\t'"$far"$'\t'"skipped off-Linux only" "$pg/scripts/ci/suite-reasons.tsv" && lp_ok && pg_verified
    wb_row "LP1 the setting on, no protected file: only the suite GitHub leaves out goes to Boat, and verify accepts the certificate"
    wb_run check --title-file "$title" --body-file "$body" --tests github --tests github && wb_certified && lp_sent "$far" && pg_verified
    wb_row "LP5 a second check at the same version sends nothing"
    lp_change lp1b "$listed" && sy_yes lp1b "$head" topic - && lp_ok && pg_verified
    wb_row "LP1 the same with a protected file and a judge's yes"
    lp_change lp1c && lp_set '"PREPUBLISH_LEFT_OUT":"boat","PREPUBLISH_OFFBOX":"google"' && lp_ok
    wb_row "LP1 with the setting for the whole last check beside it, the left-out suite still goes only to Boat"
    lp_change lpws && printf '%s\trun\t1\n' "$near" > scripts/ci/final-check-scans.txt && git add scripts/ci/final-check-scans.txt && git commit -q --amend --no-edit &&
        head=$(git rev-parse HEAD) && wb_check && wb_certified && [ "$(wc -l < "$HOME/stub/boat.calls" | tr -d ' ')" = 2 ] &&
        grep -Fxq "ran boat $far" "$wcert" && grep -Fxq "ran boat $near" "$wcert" && pg_verified
    wb_row "LP a left-out suite and a listed scan in one check: two starts, certified, and verify accepts it"
    lp_change lp2 && echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; echo "expected 3 got 4"; }' > "$HOME/stub/boat.edit" && lp_no "expected 3 got 4"
    wb_row "LP2 the suite is red at Boat: refused, named, and its lines are shown"
    lp_change lp2s && printf '%s\n' 'line_of() { echo "[SKIP] $1 — no tool"; }' 'manifest() { suites | sed "s/^/skip /"; }' > "$HOME/stub/boat.edit" && lp_no "it was skipped there: no tool"
    wb_row "LP2 the suite is skipped at Boat: refused and named"
    lp_change lp2r && printf '%s\n' 'line_of() { echo "[SKIP] $1 — skipped off-Linux only (fixture)"; }' 'manifest() { suites | sed "s/^/skip /"; }' > "$HOME/stub/boat.edit" && lp_no "SUITE $far = SKIP skipped off-Linux only (fixture)"
    wb_row "LP2 the suite is skipped at Boat for the reason on main's skip list: no pass either, refused and named"
    lp_change lp2c && printf '%s\n' cut=true 'line_of() { :; }' 'manifest() { suites | sed "s/^/unrun /"; }' > "$HOME/stub/boat.edit" && lp_no "not finished at boat: $far"
    wb_row "LP2 the suite is cut off at Boat: refused and named"
    lp_change lp2n && echo '0 125 no machine is left' > "$HOME/stub/boat.does" && lp_no "no result from a test machine (boat: no machine is left)"
    wb_row "LP2 no answer from Boat: refused and named, and Google is not asked"
    lp_change lp2b && echo '0 125 every sandbox is busy and the pool is full' > "$HOME/stub/boat.does" && { wb_check; [ "$rc" = 75 ] && [ ! -e "$wcert" ] && [[ "$out" == *"no free machine"* ]] && rs_still && lp_no_google; }
    wb_row "LP2 Boat is only busy: exit 75, no certificate"
    lp_change lp2o && lp_set '' && lp_no "no test machine is set" && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "LP2 the setting is off: refused and named, and Boat is not asked"
    lp_change lp2h && { GH_LEAVES=$hop PAR_LIST=$hop wb_check; wb_refused suites "no pass from a test machine: $hop"; } && [ ! -s "$HOME/stub/boat.calls" ] && lp_no_google
    wb_row "LP2 the suite is on main's skip list, so no machine runs it: refused and named, and Boat is not asked"
    lp_asis() { [ "$(cat "$HOME/stub/sent/jobs")" = "js"$'\t'"$critic"$'\t'sh ] && lp_no_google; }
    lp_change lp2a && { GH_LEAVES=$critic PAR_LIST=$critic wb_check; wb_certified && lp_asis && grep -Fxq "ran boat $critic" "$wcert"; } && GH_LEAVES=$critic PAR_LIST=$critic pg_verified
    wb_row "LP2 a suite on the skip list without a decision number goes to Boat as it is, and its pass counts"
    lp_change lp2ar && echo 'code() { echo 7; }' > "$HOME/stub/boat.edit" && { GH_LEAVES=$critic PAR_LIST=$critic wb_check; wb_refused suites "no pass from a test machine: $critic"; } && lp_asis
    wb_row "LP2 such a suite that exits red at Boat: refused and named"
    lp_change lp4 && rs_yes lp4 "$head" "$hop" && GH_LEAVES="$hop $far" PAR_LIST=$hop wb_check && wb_certified && lp_sent "$far" && grep -Fxq "ran boat $far" "$wcert" &&
        grep -Fxq "ran skip $hop ruled skip, decision 2595, lp4/judge" "$wcert"
    wb_row "LP4 a ruled skip beside it: only the other suite goes to Boat"
    gone=scripts/sample/test-gone.sh
    lp_change lpg && GONE=$gone GH_LEAVES=$far PAR_LIST=$gone wb_check && wb_certified && ! grep -Fq "$gone" "$wcert" && grep -Fxq "ran boat $far" "$wcert" && pg_verified
    wb_row "LP9 main deletes a suite between the two passes: the certificate counts the suites it lists, and verify accepts it"
    lp_change lp4b && { GH_LEAVES="$hop $far" PAR_LIST=$hop wb_check; wb_refused suites "no pass from a test machine: $hop"; } && [[ "$out" != *"no pass from a test machine: $far"* ]] && lp_sent "$far"
    wb_row "LP4 beside it a suite on the skip list without a judge's line: not sent, refused by name"
    lp_change lp4c && echo '0 125 every sandbox is busy and the pool is full' > "$HOME/stub/boat.does" &&
        { GH_LEAVES="$hop $far" PAR_LIST=$hop wb_check; [ "$rc" = 1 ] && [[ "$out" != *"FAIL suites: no free machine"* ]]; } && wb_refused suites "no pass from a test machine: $hop" &&
        [ "$(wc -l < "$HOME/stub/boat.calls" | tr -d ' ')" = 1 ] && lp_no_google
    wb_row "LP4 Boat is only busy, and beside it a suite no machine runs without a judge's line: exit 1, not 75"
    lp_here() { mkdir -p "${wcert%/*}" && printf '%s %s %s\n' "$1" "$far" "$2" >> "$wcert.suites"; }
    lp_failed_here() { wb_refused suites "it failed on this computer at this version; a new version starts afresh: $far"; }
    lp_change lp7 && lp_ok && lp_here "$head" 1 && pg_unverified "$far has no pass from boat"
    wb_row "LP7 the suite passed at Boat and fails here after the certificate: verify refuses and names it"
    wb_check
    lp_failed_here && lp_sent "$far"
    wb_row "LP7 a check after that: refused and named, and nothing more is sent"
    lp_here "$head" 0 && wb_check && wb_certified && lp_sent "$far" && pg_verified
    wb_row "LP7 control: a later pass here takes the failure back"
    lp_change lp7b && lp_here "$head" 1 && { wb_check; [ "$rc" = 1 ] && lp_failed_here; } && [ ! -s "$HOME/stub/boat.calls" ] && lp_no_google
    wb_row "LP7 the suite failed here and Boat has not run it: refused and named, and Boat is not asked"
    lp_change lp7c && mkdir -p "${wcert%/*}" && echo "echo '$head $far 1' >> '$PWD/$wcert.suites'" > "$HOME/stub/boat.edit" && { wb_check; lp_failed_here; } && lp_sent "$far"
    wb_row "LP7 the suite fails here while Boat works, and Boat's answer is a pass: refused and named"
    lp_change lp7d && echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; }' > "$HOME/stub/boat.edit" && { wb_check; wb_refused suites "no pass from a test machine: $far"; } &&
        grep -Fxq "$head $far 7 boat" "$wcert.suites" && rm "$HOME/stub/boat.edit" && wb_check && wb_certified && pg_verified
    wb_row "LP7 control: a failure at Boat and then a pass at Boat: certified"
    lp_change lp7e && lp_here "$(git rev-parse HEAD^)" 1 && lp_ok && pg_verified
    wb_row "LP7 control: a failure here at another version changes nothing"
    lp_change lp7f && lp_ok && printf '%s %s 1\n' "${head:0:20}" "$far" >> .git/cr-prepublish-google/topic && pg_unverified "$far has no pass from boat"
    wb_row "LP7 a line in Boat's record that is cut off: the pass before it does not count, and verify refuses"
    wb_check && wb_certified && [ "$(wc -l < "$HOME/stub/boat.calls" | tr -d ' ')" = 2 ] && pg_verified
    wb_row "LP7 a check after that sends the suite again, and the new pass counts"
    lp_late() {
        local to
        lp_change "$1" && rs_yes "$1" "$head" "$hop" && to=$(sy_file "$1") && to=${to%/*} && [ -d "$to" ] && mv "$to" "$wb/late" || return 1
        printf '%s\n' "mv '$wb/late' '$to'" > "$HOME/stub/boat.edit"
    }
    export GH_LEAVES="$hop $far" PAR_LIST=$hop
    lp_late lp6 && { body=$plain_body wb_check; [ ! -e "$wb/late" ] && wb_refused suites "lacks this line: Ruled skip: $hop"; } && rs_still
    wb_row "LP6 a judge signs a ruled skip while Boat works, and the text does not name it: refused, and the missing line is printed"
    lp_late lp6b && wb_check && [ ! -e "$wb/late" ] && wb_certified && grep -Fxq "ran skip $hop ruled skip, decision 2595, lp6b/judge" "$wcert"
    wb_row "LP6 the same with the line in the text: certified as a ruled skip"
    lp_late lp6c && echo '0 125 every sandbox is busy and the pool is full' > "$HOME/stub/boat.does" && mv "$HOME/stub/boat.edit" "$HOME/stub/never-boat" && echo 'echo 70002' >> "$HOME/stub/never-boat" &&
        { body=$plain_body wb_check; [ "$rc" = 1 ] && [ ! -e "$wb/late" ] && wb_refused suites "lacks this line: Ruled skip: $hop"; } && rs_still
    wb_row "LP6 the line is missing in the text and Boat is only busy: exit 1, not 75"
    rm -f "$HOME/stub/never-boat"
    unset REMOTE GH_LEAVES PAR_LIST
    lp_plain() {
        rm -f "$wcert" "$wcert.suites" && : > "$LOG"
        wb_run check --title-file "$title" --body-file "$body"
        [ "$rc" = 0 ] && [ "$(head -n 1 "$wcert")" = 'v 2' ] && grep -Fxq "ran $near" "$LOG" && [ ! -s "$HOME/stub/boat.calls" ] && lp_no_google
    }
    lp_change lp3 && lp_plain && cp "$wcert" "$wb/with" && lp_set '' && lp_plain && cmp -s "$wb/with" "$wcert"
    wb_row "LP3 a check without the option runs the suites here, with the setting as without it"

    export REMOTE=1 GH_LEAVES=$far
    lp_off='"PREPUBLISH_TESTS_HERE":"off"'
    lp_advice='remove the reason named here; if that is not possible, the operator decides how this change goes on, because no test may start on this computer'
    lp_told() { [ "$rc" = 1 ] && [ ! -e "$wcert" ] && [[ "$out" == *"$1 -> $lp_advice$2"* ]] && [[ "$out" != *'without --tests'* ]] && rs_still && lp_no_google; }
    printf 'station\t%s\tfixture\n' "$far" >> "$pg/scripts/ci/suite-reasons.tsv" && git -C "$pg" -c user.name=t -c user.email=t@localhost commit -qam station && git -C "$pg" update-ref refs/remotes/origin/in-use HEAD
    wb_row "LP8 set-up: the suite GitHub leaves out is one kept from the test machines"
    lp_change lp8 && lp_set "$lp_off,\"PREPUBLISH_LEFT_OUT\":\"boat\"" && lp_ok && pg_verified
    wb_row "LP8 control: no test may start here and Boat takes what GitHub leaves out: it goes to Boat, and nothing starts here"
    lp_change lp8a && lp_set "$lp_off" && { wb_check; lp_told "GitHub leaves out a suite, and no test machine is set" "; the operator can also set PREPUBLISH_LEFT_OUT"; } &&
        [[ "$out" == *"no pass from a test machine: $far"* ]] && [ ! -s "$HOME/stub/boat.calls" ]
    wb_row "LP8 no test may start here and no machine is set: refused and named, Boat is not asked, and the advice names the operator"
    lp_change lp8b scripts/sample/one.pem && lp_set "$lp_off,\"PREPUBLISH_LEFT_OUT\":\"boat\"" && { wb_check; lp_told "a path of this change may not leave this computer" ""; }
    wb_row "LP8 no test may start here and a path that may not leave: the advice names the operator"
    lp_change lp8c && lp_set "$lp_off" && { FAST=pass GH_LEAVES=scripts/sample/test-fast.sh wb_check; lp_told "GitHub leaves out a suite of the fast class" ""; }
    wb_row "LP8 no test may start here and a suite of the fast class: the advice names the operator"
    lp_change lp8d "$listed" && lp_set "$lp_off" && { wb_check; lp_told "" ""; } && [[ "$out" == *"FAIL tests-github: "* ]]
    wb_row "LP8 no test may start here and a protected file without a judge's yes: the advice names the operator"
    lp_change lp8e "$listed" && lp_set '' && { wb_check; wb_refused tests-github '-> run check without --tests'; }
    wb_row "LP8 control: without the setting the advice is as before"
    printf '{"policy"' > "$HOME/.himmel/config.json" && { wb_check; lp_told "" ""; }
    wb_row "LP8 the settings cannot be read: with the option only the advice changes"
    unset REMOTE GH_LEAVES
    exit "$wbad"
) || fail "WB rows"
[ "$part" = a ] || exit 0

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
go_branch() {
    git checkout -q -B go-topic main
    mkdir -p app
    printf 'package app\n\n// Run does the work.\nfunc Run() {\n\t// stray note\n}\n' > app/a.go
}
git checkout -q main
git rm -rq scripts/lint/check-go-hygiene.sh scripts/lint/gohygiene
git commit -qm 'no go gate'
git push -q origin main
go_branch
commit 'go change, no gate at the base'
check 0
git checkout -q main
echo 'exit 2' > scripts/lint/check-go-hygiene.sh
commit 'go gate without a range mode'
git push -q origin main
go_branch
commit 'go change, old gate at the base'
check 0
cp "$root/scripts/lint/check-go-hygiene.sh" scripts/lint/
cp -R "$root/scripts/lint/gohygiene" scripts/lint/
commit 'the branch brings its own range mode'
check 0
git checkout -q main
cp "$root/scripts/lint/check-go-hygiene.sh" scripts/lint/
commit 'range mode without its go source'
git push -q origin main
go_branch
commit 'go change, incomplete gate at the base'
check 1
has 'FAIL range-gates: check-go-hygiene.sh range'
GIT_LITERAL_PATHSPECS=1 check 1
has 'FAIL range-gates: check-go-hygiene.sh range'
git checkout -q main
cp -R "$root/scripts/lint/gohygiene" scripts/lint/
commit 'go gate with a range mode'
git push -q origin main
if command -v go >/dev/null 2>&1; then
    go_branch
    echo 'exit 0' > scripts/lint/check-go-hygiene.sh
    commit 'stray go comment, gate switched off on the branch'
    check 1
    has 'FAIL range-gates: check-go-hygiene.sh range'
    has 'app/a.go:5: '
else
    echo "SKIP stray Go comment row: no go toolchain"
fi
echo broken > .git/refs/remotes/origin/main
run 2 active

rm -f "$tmp/bin/uname" "$tmp/bin/bwrap"
unset GATE RANGE_RC REVIEW DECIDE CORE_FAULT
helper="$HIMMEL_REPO/scripts/lib/core-spec-gate.sh"
cli="$HIMMEL_REPO/scripts/jira/dist/index.js"
mkdir -p "${cli%/*}"
cp "$root/scripts/tests/core-spec-cli-stub.js" "$cli"
K=$JIRA_PROJECT_KEY-1
K2=$JIRA_PROJECT_KEY-2
printf '## Proof\nRun the test.\n' > "${mirror%/*}/$K2.md"
state() { printf '%s\n' "$*" >"${mirror%/*}/$K.gate"; }
git clone -q --bare "$tmp/origin" "$tmp/core-origin"
git -C "$tmp/core-origin" symbolic-ref HEAD refs/heads/main
git clone -q "$tmp/core-origin" "$tmp/core"
cd "$tmp/core" || exit 1
git config user.name fixture
git config user.email fixture
echo "fix: [$K] adjust the loop" > "$title"
git checkout -q -b nolist
echo note > nolist.txt
commit 'no list yet'
check 0
has 'SKIP core no core list'
git checkout -q main
printf '^core/\n' > scripts/ci/core-paths.txt
mkdir -p core
echo loop > core/loop.sh
echo doomed > core/doomed.sh
commit 'core list'
git push -q origin main
git checkout -qb topic
echo change >> core/loop.sh
commit 'core change'
cert=.git/cr-prepublish/topic
tip=$(git rev-parse HEAD)
lines() { [ "$(wc -l < "$cert" | tr -d ' ')" = 12 ] || fail "certificate shape: $(cat "$cert")"; }
certifies() { check 0 "$@"; has 'PASS core'; lines; run 0 verify --branch "$(git branch --show-current)" --tip "$(git rev-parse HEAD)"; }
refused() {
    check 1 "$@"
    has 'FAIL core:'
    [ ! -e "$cert" ] || fail "a core refusal left a certificate: $out"
}
no_suite() { if grep -Eq '^(runner|ran|--fast-local|--check) ' "$LOG"; then fail "a core refusal still ran suites: $(cat "$LOG")"; fi; }

state OK
certifies
state NO-SPEC
: > "$LOG"
refused
has "FAIL core: $K core/loop.sh has no signed spec (NO-SPEC)"
has "jira release operator spec <release> --keys $K "
no_suite
run 1 verify --branch topic --tip "$tip"
cp "$mirror" "$tmp/mirror-row"
printf 'parent: %s\n' "$K2" >> "$mirror"
printf 'OK\n' > "${mirror%/*}/$K2.gate"
refused
has "FAIL core: $K core/loop.sh has no signed spec (NO-SPEC)"
has "--keys <every key of the parent's record>,$K "
cp "$tmp/mirror-row" "$mirror"
rm "${mirror%/*}/$K2.gate"
state OK
certifies
for answer in SPEC-STALE BYPASS-NEEDS-SPEC SPEC-NEEDS-OPERATOR SPEC-SIGNER-UNKNOWN UNKNOWN; do
    state "$answer"
    : > "$LOG"
    refused
    no_suite
done
state OK
for fault in cli-fail empty wrong-key ok-nonzero; do
    CORE_FAULT=$fault refused
    has 'unread ('
done
mv "$cli" "$tmp/cli"
refused
has "no jira CLI at $cli"
mv "$tmp/cli" "$cli"
mv "$helper" "$tmp/helper"
refused
has 'cannot load core-spec-gate.sh'
: > "$helper"
refused
has 'cannot load core-spec-gate.sh'
mv "$tmp/helper" "$helper"
mv "${helper%/*}/core-spec-lines.sh" "$tmp/core-spec-lines.sh"
refused
has 'FAIL unread (cannot load core-spec-lines.sh in '
: > "${helper%/*}/core-spec-lines.sh"
refused
has 'FAIL unread (cannot load core-spec-lines.sh in '
mv "$tmp/core-spec-lines.sh" "${helper%/*}/core-spec-lines.sh"
mv "${helper%/*}/jira-project.sh" "$tmp/jira-project.sh"
refused
has 'cannot resolve the Jira mirror'
mv "$tmp/jira-project.sh" "${helper%/*}/jira-project.sh"
state BYPASS
certifies
state NO-SPEC
echo 'fix: no key here' > "$title"
refused
has 'FAIL core: no ticket key'
echo "fix: [$K] [$K2] two keys" > "$title"
state OK
printf 'NO-SPEC\n' > "${mirror%/*}/$K2.gate"
refused
has "FAIL core: $K2 "
state NO-SPEC
printf 'OK\n' > "${mirror%/*}/$K2.gate"
refused
has "FAIL core: $K "
rm "${mirror%/*}/$K2.gate"
echo "fix: [$K] adjust the loop" > "$title"
cp "$helper" "$tmp/helper"
printf 'core_spec_lines() { echo "FAIL one-reader-mark"; }\n' >> "$helper"
refused
has 'FAIL core: one-reader-mark'
cp "$tmp/helper" "$helper"
printf 'core_spec_lines() { echo "PASS NOT-CORE"; return 3; }\n' >> "$helper"
refused
has 'FAIL core: unread (the core gate helper exited 3)'
cp "$tmp/helper" "$helper"
for f in scripts/cr/pr-check-prepublish.sh scripts/lanes/worker-pr-open.sh scripts/handover/chief-kit/ready-check.sh; do
    if grep -q '^core_key()' "$root/$f"; then fail "$f defines its own core_key"; fi
done

git checkout -q -b own-list
: > scripts/ci/core-paths.txt
commit 'drop the list on the branch'
cert=.git/cr-prepublish/own-list
refused

git checkout -q -b plain main
echo note > note.txt
commit note
cert=.git/cr-prepublish/plain
certifies
state NO-SPEC label
refused
has "label core has no signed spec"
state NO-SPEC
mkdir -p other
echo q > 'other/a"b.sh'
commit 'quote outside'
certifies
echo q > 'core/a"b.sh'
commit 'quote inside'
: > "$LOG"
refused
grep -Fq 'core/a"b.sh' "$LOG" || fail "the quoted core name was not judged"
git reset -q --hard HEAD~1
printf 'x\n' > "core/line
break"
commit 'line break'
refused
has 'holds a line break'
git reset -q --hard HEAD~1

git checkout -q -b renamed main
git mv core/loop.sh other-loop.sh
commit rename
cert=.git/cr-prepublish/renamed
: > "$LOG"
refused
grep -Eq -- '--paths ([^ ]*,)?core/loop.sh' "$LOG" || fail "a renamed core file was not judged by its old name: $(cat "$LOG")"
git checkout -q -b deleted main
git rm -q core/doomed.sh
commit delete
cert=.git/cr-prepublish/deleted
refused

git checkout -q -b stack main
echo parent > core/parent.sh
commit parent
git push -q origin stack
git checkout -q -b child
echo note > child.txt
commit child
cert=.git/cr-prepublish/child
: > "$LOG"
certifies --base stack
grep -q -- '--paths child.txt ' "$LOG" || fail "the child answered for its parent's paths: $(cat "$LOG")"
refused
git checkout -q -b revert stack
git rm -q core/parent.sh
echo note > revert.txt
commit 'take the parent edit back'
cert=.git/cr-prepublish/revert
: > "$LOG"
refused --base stack
grep -q -- '--paths core/parent.sh,' "$LOG" || fail "the revert was not judged against its base: $(cat "$LOG")"
cp "$tool" "$tmp/tool"
sed 's/"\$default_commit" "\$base_commit"/"$default_commit" "$default_commit"/' "$tmp/tool" > "$tool"
certifies --base stack
git checkout -q child
cert=.git/cr-prepublish/child
refused --base stack
cp "$tmp/tool" "$tool"

git checkout -q topic
cert=.git/cr-prepublish/topic
state OK
real_git=$(command -v git)
shim() {
    printf '#!/usr/bin/env bash\necho "git $*" >> "$LOG"\n%s\nexec %s "$@"\n' "$1" "$real_git" > "$tmp/bin/git"
    chmod +x "$tmp/bin/git"
}
shim :
: > "$LOG"
certifies --base stack
awk '/^git ls-remote --symref / {l++; if (f || m) bad=1} /^git fetch / {f++; if (!l || m) bad=1} /^git merge-base refs/ {m=1} END {exit !(l==1 && f==1 && !bad)}' "$LOG" || fail "not one remote read and one fetch before the merge base: $(grep -E '^git (ls-remote|fetch|merge-base)' "$LOG")"
cp "$cert" "$tmp/good"
shim 'case "$*" in "ls-remote "*) exit 128 ;; esac'
check 2
cmp "$cert" "$tmp/good" || fail "a failed remote read changed the certificate"
shim 'case "$*" in "ls-remote "*) exec sleep 60 ;; esac'
SECONDS=0
PREPUBLISH_NET_TIMEOUT=1 check 2
[ "$SECONDS" -lt 20 ] || fail "a hung remote read was not bounded"
cmp "$cert" "$tmp/good" || fail "a hung remote read changed the certificate"
rm "$tmp/bin/git"
git -C "$tmp/core-origin" symbolic-ref HEAD refs/heads/stack
check 2
has 'git fetch --refmap= origin +refs/heads/stack:refs/remotes/origin/stack'
has 'git remote set-head origin -a'
git -C "$tmp/core-origin" symbolic-ref HEAD refs/heads/main

git worktree add -q -b linked "$tmp/core-linked" topic
cd "$tmp/core-linked" || exit 1
cert=$tmp/core/.git/cr-prepublish/linked
certifies
mv "$cli" "$tmp/cli"
refused
has "no jira CLI at $cli"
mv "$tmp/cli" "$cli"

cd "$tmp/core" || exit 1
git checkout -q main
git rm -q scripts/ci/core-paths.txt
mkdir -p scripts/handover/chief-kit
echo 'exit 0' > scripts/handover/chief-kit/ready-check.sh
commit 'a himmel tree without its list'
git push -q origin main
git checkout -q topic
cert=.git/cr-prepublish/topic
refused
has 'but no scripts/ci/core-paths.txt'
echo "PASS test-pr-check-prepublish"
