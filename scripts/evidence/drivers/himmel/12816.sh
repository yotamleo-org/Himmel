#!/usr/bin/env bash
# evidence: A signed judge GO on a test-only fix commit lets the reviewed head's fixed finding pass, and without that GO the same finding still blocks.
# billed-exempt: Check 25 evidence driver runs the marker gate on a local fixture with a stubbed judge-go and no live API spend
# not-shown: A real signed judge verdict, the clean-merge-forward carry, a marker clear or a merge, and the other ledger gates.
# mutate: scripts/cr/clear-review-marker.sh::if [ "$_jg_rc" -eq 0 ]; then::+2
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo 'Judge GO fixture setup failed' >&2; exit 2; }

tree=$(pwd -P)
[ -f "$tree/scripts/cr/clear-review-marker.sh" ] || setup_error
repo=$(mktemp -d "${TMPDIR:?}/judge-go.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$repo"' EXIT
cd "$repo" || setup_error
export HOME="$repo"
unset XDG_CONFIG_HOME
export GIT_CONFIG_NOSYSTEM=1
git init -qb main || setup_error
git config user.email evidence || setup_error
git config user.name evidence || setup_error
git commit -qm base --allow-empty || setup_error
git checkout -qb topic || setup_error
git commit -qm reviewed --allow-empty || setup_error
reviewed=$(git rev-parse HEAD) || setup_error
mkdir -p scripts/cr scripts/handover scripts/lib scripts/guardrails tests || setup_error
for f in cr/clear-review-marker.sh cr/anchor-handoff.sh cr/review-round.sh cr/ledger-amend-auth.js handover/blast-scope.cjs \
    lib/pr-head-reviewed.sh lib/chokepoint-seam-guard.sh lib/shared-branch-lock.sh lib/prim.sh lib/review-default-base.sh \
    lib/timeout-bin.sh guardrails/lib.sh; do
    cp "$tree/scripts/$f" "scripts/$f" || setup_error
done
mv scripts/cr/review-round.sh scripts/cr/review-round.real.sh || setup_error
cat > scripts/cr/review-round.sh <<'SH' || setup_error
#!/usr/bin/env bash
if [ "$1" = judge-go ]; then
    [ -f .git/jg-signed ] && [ "$(git rev-parse HEAD)" = "$(printf '%s\n' "$@" | sed -n '/^--head$/{n;p;q;}')" ] || exit 1
    echo jEVIDENCE/GO; exit 0
fi
exec bash "${0%/*}/review-round.real.sh" "$@"
SH
printf 'true\n' > tests/fix.sh || setup_error
git add tests/fix.sh || setup_error
git commit -qm test-only-fix || setup_error
tip=$(git rev-parse HEAD) || setup_error
mkdir -p .git/cr-review-rounds || setup_error
printf '%s\n' "$reviewed" > .git/cr-review-rounds/topic.head || setup_error
ledger() {
    CR_LEDGER="$repo/.git/cr-critic-scores.jsonl" bash "$tree/scripts/cr/ledger-append.sh" "$@" \
        --branch topic --head "$reviewed" --model codex >ledger.out 2>&1 || { cat ledger.out >&2; setup_error; }
}
ledger avail --status ok
ledger finding --id r1 --severity imp --verdict fixed

gate() {
    rc=0
    HIMMEL_REPO="$repo" bash "$repo/scripts/cr/clear-review-marker.sh" --check-findings --tip "$tip" topic > out 2>&1 || rc=$?
    grep -o 'blocking finding(s).*' out | sed 's/[0-9a-f]\{8\}/<head>/g'
    echo "   exit code: $rc"
}

echo "the tip only changes a test file after the reviewed head, which has a fixed finding"
echo "without a signed judge GO:"
gate
[ "$rc" -eq 15 ] || fail "the fixed finding does not block without a judge GO"
: > .git/jg-signed
echo "with a signed judge GO at the tip:"
gate
[ "$rc" -eq 0 ] || fail "the signed judge GO does not clear the fixed finding"
echo 'EVIDENCE-CLAIM holds'
