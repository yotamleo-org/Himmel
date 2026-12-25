#!/usr/bin/env bash
# verify: fix
# evidence: the Jira release and repair test suites remove every temp dir they make, and a suite that stops doing so is reported.
# mutate: scripts/lint/check-test-tmp-cleanup.sh::END { finish(); exit bad }
# not-shown: the vitest run itself; CI runs these suites (https://vitest.dev/api/#aftereach)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
cd "$ROOT" || fail "no checkout"

suites=(scripts/jira/src/commands/release.test.ts)
for n in engine operator-acts release-state repair-command request-queue rm-run rule-apply spec-sign; do
    suites+=("scripts/jira/src/release/$n.test.ts")
done

echo "1. temp dirs made by the release and repair suites, checked for a matching removal"
if [ -f scripts/lint/check-test-tmp-cleanup.sh ]; then
    bash scripts/lint/check-test-tmp-cleanup.sh "${suites[@]}" || fail "a suite makes a temp dir it never removes"
else
    n=0
    for f in "${suites[@]}"; do
        grep -qF 'rmSync(root,' "$f" || { echo "   $f: temp root never removed"; n=$((n + 1)); }
    done
    [ "$n" -eq 0 ] || fail "$n suites never remove their temp root"
fi

echo "2. a suite that leaves its temp dir behind"
w="$(mktemp -d "${TMPDIR:?}/ev-11648.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
printf '%s\n' "const kept = mkdtempSync(join(tmpdir(), 'x-'));" > "$w/leak.test.ts" || fail "no fixture"
bash scripts/lint/check-test-tmp-cleanup.sh "$w/leak.test.ts" > "$w/out"
[ "$?" -eq 1 ] || fail "the leak is not reported"
sed 's/^.*leak/   leak/' "$w/out"
echo "EVIDENCE-CLAIM holds"
