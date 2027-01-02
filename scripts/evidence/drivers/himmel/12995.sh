#!/usr/bin/env bash
# evidence: One --preflight run of the real marker gate lists all three missing review steps with their fixes and writes nothing, a CI run still pending exits 75 as a wait in both modes, and the complete branch then clears as before.
# verify: feature
# billed-exempt: Check 25 evidence driver runs the marker gate on a local fixture repository with stubbed gh and check-ci and no live API spend
# not-shown: A real GitHub PR or CI run, the refusals that still stop at once (marker binding, tools, ledger read), and the callers that read exit 75. (https://github.com/yotamleo-org/Himmel)
# mutate: scripts/cr/clear-review-marker.sh::[ "$preflight" -eq 1 ] || exit 75
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Preflight fixture setup failed' >&2; exit 2; }

tree=$(pwd -P)
[ -f "$tree/scripts/cr/clear-review-marker.sh" ] || setup_error
repo=$(mktemp -d "${TMPDIR:?}/preflight.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$repo"' EXIT
cd "$repo" || setup_error
export HOME="$repo"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE XDG_CONFIG_HOME CHECK_CI_DISTINCT_DEADLINE CR_REQUIRE_CROSS_MODEL HIMMEL_REPO
export GIT_CONFIG_NOSYSTEM=1 HIMMEL_POLICY_FOLLOWS_HOME=1 MERGE_BLOCK_ALERT_CMD=true
git init -qb main || setup_error
git config user.email evidence || setup_error
git config user.name evidence || setup_error
echo hi > f.txt || setup_error
git add f.txt || setup_error
git commit -qm base || setup_error
git checkout -qb topic || setup_error
echo ':' > g.sh || setup_error
git add g.sh || setup_error
git commit -qm work || setup_error
git init -q --bare .git/origin.git || setup_error
git remote add origin .git/origin.git || setup_error
git push -q -u origin topic 2>/dev/null || setup_error
tip=$(git rev-parse HEAD) || setup_error
base=$(git rev-parse main) || setup_error
mkdir -p scripts/cr scripts/handover scripts/lib scripts/lint bin .git/cr-pending .git/cr-class-sweeps || setup_error
for f in cr/clear-review-marker.sh cr/anchor-handoff.sh cr/review-round.sh cr/ledger-append.sh cr/ledger-amend-auth.js \
    handover/blast-scope.cjs handover/claude-floor.mjs lib/chokepoint-seam-guard.sh lib/shared-branch-lock.sh \
    lib/prim.sh lib/review-default-base.sh lib/timeout-bin.sh lib/merge-block-alert.sh lint/check-history-comments.sh \
    lint/ticket-refs.awk lint/ticket-ref-allow.tsv; do
    cp "$tree/scripts/$f" "scripts/$f" || setup_error
done
cat > bin/gh <<'SH' || setup_error
#!/usr/bin/env bash
[ -f .git/pr-open ] || exit 0
echo "7 $(git rev-parse HEAD)"
SH
cat > scripts/check-ci.sh <<'SH' || setup_error
#!/usr/bin/env bash
[ "$(cat .git/ci-state)" = green ] && exit 0
echo "check-ci: DEADLINE-PENDING" >&2
[ "${CHECK_CI_DISTINCT_DEADLINE:-0}" = 1 ] && exit 7
exit 2
SH
chmod +x bin/gh scripts/check-ci.sh || setup_error
git add -A scripts bin || setup_error
printf '2026-12-01T10:00:00+00:00 | %s | full | origin | refs/heads/topic | .git/origin.git | %s\n' "$tip" "$base" > .git/cr-pending/topic || setup_error
mkdir -p .git/clock || setup_error
record() {
    printf '#!/usr/bin/env bash\necho %s\n' "2026-12-01T$1:00Z" > .git/clock/date || setup_error
    chmod +x .git/clock/date || setup_error
    shift
    PATH="$repo/.git/clock:$PATH" CR_LEDGER="$repo/.git/cr-critic-scores.jsonl" \
        bash "$tree/scripts/cr/ledger-append.sh" "$@" --branch topic --head "$tip" --model codex \
        > .git/record.out 2>&1 || { cat .git/record.out >&2; setup_error; }
}
record 10:30 score --raw-path g.sh --critical 0 --important 0 --suggestions 1
record 10:30 finding --id codex-1 --severity sug --file g.sh --line 1 --verdict fixed

gate() {
    rc=0
    HIMMEL_REPO="$repo" PATH="$repo/bin:$PATH" bash "$repo/scripts/cr/clear-review-marker.sh" "$@" > .git/out 2>&1 || rc=$?
    grep -E 'preflight: |  Then record it|write-verdicts\.sh sweep|Run /pr-check on this HEAD|REFUSED reason=|WAIT reason=|CR clean' .git/out \
        | sed -E "s/$tip/<tip>/g; s/${tip:0:8}/<tip>/g; s/^[0-9T:Z-]+ //; s/(MISSING reason=[a-z-]+|WAIT reason=[a-z-]+|REFUSED reason=[a-z-]+).*/\1/"
    echo "   exit code: $rc"
}
marker() { [ -f .git/cr-pending/topic ]; }

echo "1. the branch owes three review steps: no critic answered, a fixed finding has no variant sweep, no lessons-pass row"
echo "   preflight:"
ledger_before=$(cksum < .git/cr-critic-scores.jsonl)
gate --preflight
[ "$rc" -eq 14 ] || fail "preflight did not exit 14 on the missing review steps"
for r in no-responders missing-variant-sweep missing-preflight; do
    grep -q "preflight: MISSING reason=$r" .git/out || fail "preflight did not list $r"
done
marker || fail "preflight removed the marker"
[ ! -e .git/clear-cr-marker.log ] || fail "preflight wrote the clear-marker log"
[ "$(cksum < .git/cr-critic-scores.jsonl)" = "$ledger_before" ] || fail "preflight wrote the ledger"
echo "   the marker stays, the clear-marker log and the ledger are untouched"
echo "   the clear on the same branch:"
gate
[ "$rc" -eq 14 ] || fail "the clear did not refuse with 14"
grep -q 'REFUSED reason=no-responders' .git/out || fail "the clear did not refuse at the first floor"
! grep -q 'missing-variant-sweep' .git/out || fail "the clear went past the first floor"

echo "2. the three steps are done and a PR opens with CI still running"
record 10:30 avail --status ok
record 10:00 preflight
printf 'SWEEP [codex-1@%s] class=fixture-class :: sites=g.sh, f.txt\n' "$tip" > .git/cr-class-sweeps/topic || setup_error
: > .git/pr-open || setup_error
echo pending > .git/ci-state || setup_error
echo "   preflight:"
gate --preflight
[ "$rc" -eq 75 ] || fail "preflight did not exit 75 on CI still running"
echo "   the clear:"
log_before=$(wc -l < .git/clear-cr-marker.log)
gate
[ "$rc" -eq 75 ] || fail "the clear did not exit 75 on CI still running"
marker || fail "the clear removed the marker while CI was running"
! grep -q REFUSED <<< "$(tail -n +"$((log_before + 1))" .git/clear-cr-marker.log)" || fail "CI still running was logged as a refusal"

echo "3. CI goes green"
echo green > .git/ci-state || setup_error
echo "   preflight:"
gate --preflight
[ "$rc" -eq 0 ] || fail "preflight did not pass on the complete branch"
marker || fail "preflight removed the marker"
echo "   the clear:"
gate
[ "$rc" -eq 0 ] || fail "the complete branch did not clear"
marker && fail "the marker is still present after the clear"
grep -q "CLEARED branch=topic sha=$tip responders=1 pr=#7" .git/clear-cr-marker.log || fail "no CLEARED log row"
echo 'EVIDENCE-CLAIM holds'
