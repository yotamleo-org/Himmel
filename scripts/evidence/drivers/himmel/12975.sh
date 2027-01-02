#!/usr/bin/env bash
# evidence: a branch that adds a code comment clears the review marker with no comments row, while a guard diff with no blast row is still refused
# not-shown: hosted CI, live critics and the prepublish and comment lints, which run in their own suites. The fixture runs the clear gate alone.
# mutate: scripts/cr/clear-review-marker.sh::audit "REFUSED reason=missing-blast-radius
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER
. scripts/lib/prim.sh || exit 2
src=$PWD/scripts
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_TMP_ROOT="$w"
mkdir -p "$w/r/bin" && cd "$w/r" || exit 2
git init -qb main
git config user.email t
git config user.name fixture
git commit -qm base --allow-empty
git init -q --bare .git/origin
git remote add origin "$PWD/.git/origin"
git push -q origin main
mkdir -p scripts/ci scripts/cr scripts/handover scripts/lib scripts/hooks scripts/guardrails src
cp "$src/cr/"{clear-review-marker.sh,anchor-handoff.sh,review-round.sh,ledger-amend-auth.js} scripts/cr/
cp "$src/handover/blast-scope.cjs" scripts/handover/
cp "$src/lib/"{pr-head-reviewed.sh,chokepoint-seam-guard.sh,shared-branch-lock.sh,prim.sh,review-default-base.sh,timeout-bin.sh} scripts/lib/
cp "$src/guardrails/lib.sh" scripts/guardrails/
printf '%s\n' '#!/bin/sh' 'exit 0' > bin/gh
chmod +x bin/gh
git add scripts
git commit -qm scripts
git push -q origin main
git checkout -qb topic
export PATH="$PWD/bin:$PATH" HIMMEL_REPO="$PWD"
unset CR_REQUIRE_CROSS_MODEL SKIP_CR
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
ledger=.git/cr-critic-scores.jsonl
marker=.git/cr-pending/topic
clear_marker() { rc=0; bash scripts/cr/clear-review-marker.sh --pre-push > "$w/out" 2>&1 || rc=$?; }
mint() { mkdir -p .git/cr-pending; printf '2026-12-01 | %s | full\n' "$tip" > "$marker"; printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$tip" > "$ledger"; }

printf '#!/bin/sh\n# keep the lock order stable\necho hi\n' > src/a.sh
git add src/a.sh
git commit -qm "add code with a comment"
tip=$(git rev-parse HEAD)
mint
clear_marker
[ "$rc" = 0 ] || { tail -8 "$w/out"; fail "a code comment with no comments row was refused (rc=$rc)"; }
[ ! -e "$marker" ] || fail "the marker was not cleared"
grep -q 'comments=retired' .git/clear-cr-marker.log || fail "the clear did not record the retired comment gate"
echo "A code comment with no comments row cleared the marker"

printf 'true\n' > scripts/hooks/fixture-guard.sh
git add scripts/hooks/fixture-guard.sh
git commit -qm "change a guard"
tip=$(git rev-parse HEAD)
mint
clear_marker
[ "$rc" = 14 ] || { tail -8 "$w/out"; fail "a guard diff with no blast row was not refused (rc=$rc)"; }
grep -q 'reason=missing-blast-radius' "$w/out" || fail "the refusal does not name the blast row"
[ -e "$marker" ] || fail "the refused marker was removed"
echo "A guard diff with no blast row was refused"
echo "EVIDENCE-CLAIM holds"
