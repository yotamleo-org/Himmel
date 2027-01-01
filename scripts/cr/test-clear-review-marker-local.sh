#!/usr/bin/env bash
set -uo pipefail
src=$(cd "$(dirname "$0")/.." && pwd) || exit 1
. "$src/lib/fixture-tempdir.sh" || exit 1
repo=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$repo"' EXIT
fixture_enter_git_init_dir "$repo" || exit 1
git init -qb main || exit 1
git config user.email test@example.org || exit 1
git config user.name test || exit 1
git commit -qm base --allow-empty || exit 1
git init -q --bare "$repo/.git/origin" || exit 1
git remote add origin "$repo/.git/origin" || exit 1
git push -q origin main || exit 1
git checkout -qb topic || exit 1
mkdir -p scripts/hooks || exit 1
printf 'true\n' > scripts/hooks/fixture-guard.sh || exit 1
git add scripts/hooks/fixture-guard.sh || exit 1
git commit -qm change || exit 1
mkdir -p scripts/ci scripts/cr scripts/lib scripts/hooks scripts/guardrails bin || exit 1
cp "$src/cr/"{clear-review-marker.sh,anchor-handoff.sh,review-round.sh,ledger-amend-auth.js} scripts/cr/ || exit 1
mkdir -p scripts/handover && cp "$src/handover/blast-scope.cjs" scripts/handover/ || exit 1
cp "$src/lib/"{pr-head-reviewed.sh,chokepoint-seam-guard.sh,shared-branch-lock.sh,prim.sh,review-default-base.sh,timeout-bin.sh} scripts/lib/ || exit 1
cp "$src/guardrails/lib.sh" scripts/guardrails/ || exit 1
cp "$src/hooks/"{check-cr-before-push.sh,check-commit-msg.sh} scripts/hooks/ || exit 1
cp "$src/ci/check-pr-body-local.sh" scripts/ci/ || exit 1
mkdir -p scripts/evidence && cp "$src/evidence/required.sh" scripts/evidence/ || exit 1
cp "$src/lib/"{attest-trailers.sh,check-pr-title.sh,ticket-id-internal.sh,project-mode.sh,pr_user_summary.py,release_note.py} scripts/lib/ || exit 1
mkdir -p scripts/release && cp "$src/release/audience.json" scripts/release/ || exit 1
cat > bin/gh <<'SH'
#!/bin/sh
test "$1 $2" = "pr list"
SH
chmod +x bin/gh || exit 1
export PATH="$repo/bin:$PATH" HIMMEL_REPO="$repo"
unset CR_REQUIRE_CROSS_MODEL SKIP_CR
tip=$(git rev-parse HEAD) || exit 1
base=$(git rev-parse main) || exit 1
marker=.git/cr-pending/topic
ledger=.git/cr-critic-scores.jsonl
clear_marker() { bash "$repo/scripts/cr/clear-review-marker.sh" "$@"; }
review() {
    printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$1" > "$ledger"
}
blocking() {
    printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"r1","severity":"imp","verdict":"agreed"}\n' "$tip" >> "$ledger"
}
blast() { printf '{"kind":"blast","branch":"topic","head":"%s","status":"ran"}\n' "$tip" >> "$ledger"; }
push_hook() {
    bash "$repo/scripts/hooks/check-cr-before-push.sh" origin "$repo/.git/origin" <<< "refs/heads/topic $tip refs/heads/topic 0000000000000000000000000000000000000000"
}
if [ "${1:-}" = --first-push ]; then
    review "$tip" || exit 1
    blast || exit 1
    push_hook || exit 1
    [ ! -e "$marker" ] || { echo "Reviewed first push minted a pending marker" >&2; exit 1; }
    blocking || exit 1
    push_hook || exit 1
    [ -s "$marker" ] || exit 1
    exit
fi
mkdir -p .git/cr-pending || exit 1
printf '2026-12-01 | %s | full\n' "$tip" > "$marker" || exit 1
review "$base" || exit 1
status=0
clear_marker --pre-push || status=$?
[ "$status" -eq 14 ] || exit 1
[ -f "$marker" ] || exit 1
review "$tip" || exit 1
blocking || exit 1
status=0
clear_marker --pre-push || status=$?
[ "$status" -eq 15 ] || exit 1
[ -f "$marker" ] || exit 1
review "$tip" || exit 1
status=0
clear_marker --pre-push > blast-result || status=$?
[ "$status" -eq 14 ] || exit 1
grep -q 'reason=missing-blast-radius' blast-result || exit 1
[ -f "$marker" ] || exit 1
status=0
clear_marker --pre-push --tip "$tip" > blast-result || status=$?
[ "$status" -eq 14 ] || exit 1
grep -q 'reason=missing-blast-radius' blast-result || exit 1
blast || exit 1
status=0
clear_marker --pre-push --dry-run || status=$?
[ "$status" -eq 10 ] || exit 1
status=0
clear_marker --pre-push --tip "$base" || status=$?
[ "$status" -eq 12 ] || exit 1
export JIRA_PROJECT_KEY=TESTPROJ TRACKER=jira
printf 'feat(ci): [%s-1] verify code\n' "$JIRA_PROJECT_KEY" > title || exit 1
summary=$'## User summary\nWorkers and operators can read what this pull request changes for them.\n\n## Release note\nnone, internal: only a fixture changes\n\n'
printf '%s## What\nNo proof yet\n' "$summary" > body || exit 1
status=0
clear_marker --pre-push --pr-files title body > lint-out 2>&1 || status=$?
[ "$status" -eq 10 ] || exit 1
[ -f "$marker" ] || exit 1
grep -qF 'the body shows no proof' lint-out || exit 1
! grep -qF 'user-summary:' lint-out || exit 1
printf '## Ticket coverage\n- Verify code: done\n\n## Proof\nBefore: the marker suite failed. After: it passes.\n' > body || exit 1
status=0
clear_marker --pre-push --pr-files title body > lint-out 2>&1 || status=$?
[ "$status" -eq 10 ] || exit 1
[ -f "$marker" ] || exit 1
grep -qF 'user-summary:' lint-out || exit 1
printf '%s## Ticket coverage\n- Verify code: done\n\n## Proof\nBefore: the marker suite failed. After: it passes.\n' "$summary" > body || exit 1
clear_marker --pre-push --pr-files title body || exit 1
[ ! -e "$marker" ] || exit 1
git update-ref -d refs/remotes/origin/main || exit 1
status=0
clear_marker --pre-push || status=$?
[ "$status" -eq 12 ] || exit 1
git update-ref refs/remotes/origin/main "$base" || exit 1
mv scripts/lib/review-default-base.sh scripts/lib/review-default-base.sh.bak || exit 1
status=0
clear_marker --pre-push || status=$?
[ "$status" -eq 11 ] || exit 1
mv scripts/lib/review-default-base.sh.bak scripts/lib/review-default-base.sh || exit 1
git push -q origin main:topic || exit 1
printf '2026-12-01 | %s | full | origin | refs/heads/topic | %s/.git/origin | %s\n' "$base" "$repo" "$base" > "$marker" || exit 1
clear_marker --pre-push || exit 1
[ -s "$marker" ] || exit 1
status=0
clear_marker || status=$?
[ "$status" -eq 16 ] || exit 1
git push -q origin topic || exit 1
clear_marker || exit 1
[ ! -e "$marker" ] || exit 1
reviewed=$tip
printf 'false\n' > scripts/hooks/fixture-guard.sh || exit 1
git commit -qm repeat-stop-fix scripts/hooks/fixture-guard.sh || exit 1
tip=$(git rev-parse HEAD) || exit 1
mkdir -p .git/cr-review-rounds || exit 1
printf '%s\n' "$reviewed" > .git/cr-review-rounds/topic.head || exit 1
printf '2026-12-01 | %s | full\n' "$tip" > "$marker" || exit 1
review "$reviewed" || exit 1
printf '{"kind":"blast","branch":"topic","head":"%s","status":"ran"}\n' "$reviewed" >> "$ledger"
blast || exit 1
status=0
clear_marker --pre-push > jg-out 2>&1 || status=$?
[ "$status" -eq 14 ] || { cat jg-out; echo "expected refusal without judge-go, got $status" >&2; exit 1; }
[ -f "$marker" ] || exit 1
mv scripts/cr/review-round.sh scripts/cr/review-round.real.sh || exit 1
cat > scripts/cr/review-round.sh <<'SH' || exit 1
#!/usr/bin/env bash
if [ "$1" = judge-go ]; then [ "$5" = "$(git rev-parse HEAD)" ] || exit 1; echo jTEST/GO; exit 0; fi
exec bash "${0%/*}/review-round.real.sh" "$@"
SH
status=0
clear_marker --pre-push > jg-out 2>&1 || status=$?
[ "$status" -eq 0 ] || { cat jg-out; echo "pre-push refused a signed judge GO: $status" >&2; exit 1; }
grep -qF 'signed judge GO' jg-out || exit 1

reviewed=$tip
printf 'true\n' > scripts/cr/test-fixture.sh || exit 1
git add scripts/cr/test-fixture.sh || exit 1
git commit -qm test-only-fix scripts/cr/test-fixture.sh || exit 1
tip=$(git rev-parse HEAD) || exit 1
printf '%s\n' "$reviewed" > .git/cr-review-rounds/topic.head || exit 1
review "$reviewed" || exit 1
printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"r1","severity":"imp","verdict":"fixed"}\n' "$reviewed" >> "$ledger"
cat > scripts/cr/review-round.sh <<'SH' || exit 1
#!/usr/bin/env bash
if [ "$1" = judge-go ]; then [ -f .git/jg-signed ] || exit 1; [ "$5" = "$(git rev-parse HEAD)" ] || exit 1; echo jTEST/GO; exit 0; fi
exec bash "${0%/*}/review-round.real.sh" "$@"
SH
status=0
clear_marker --check-findings --tip "$tip" topic > jg-out 2>&1 || status=$?
[ "$status" -eq 15 ] || { cat jg-out; echo "test-only fix without judge GO: expected 15, got $status" >&2; exit 1; }
grep -qF 'only changes test paths' jg-out || { cat jg-out; echo "fix commit was not carried as test-only" >&2; exit 1; }
: > .git/jg-signed || exit 1
status=0
clear_marker --check-findings --tip "$tip" topic > jg-out 2>&1 || status=$?
[ "$status" -eq 0 ] || { cat jg-out; echo "test-only fix with a signed judge GO refused: $status" >&2; exit 1; }
echo 'local and remote marker checks passed'
