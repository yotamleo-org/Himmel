#!/usr/bin/env bash
# evidence: the judge desk and its request queue are gone with their tests and fixtures, no live list, page, skill or program names them, and a session that is still registered as a judge desk is refused when it tries to write a verdict
# verify: fix
# mutate: docs/handover/chief-sections/judge.md::  the spec around it. The generator paragraph below is what it runs.
# mutate-with:   the spec around it. Otherwise start judge-desk.sh, which the paragraph below explains.
# not-shown: a judge at work in Claude Code (https://code.claude.com/docs/en/sub-agents); the registered session and the handover folder are made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

kit=scripts/handover/chief-kit
for p in judge-desk.sh judge-queue.sh test-judge-desk.sh test-judge-queue.sh fixtures/judge-desk fixtures/judge-queue; do
    [ ! -e "$kit/$p" ] || { echo "still present: $p"; fail "a part of the judge desk is still there"; }
done
hits="$(grep -rnE '(^|[^_])judge-(desk|queue)\.sh' docs/handover marketplace/plugins/himmel-ops scripts/ci/final-check-scans.txt scripts/ci/suite-durations.tsv scripts/models/fixed-model-names.tsv "$kit" scripts/evidence/drivers/himmel/13897.sh)"
case $? in
    0) printf '%s\n' "$hits" | cut -c1-200; fail "a live file still names the judge desk's programs" ;;
    1) ;;
    *) fail "a list, page or program cannot be read" ;;
esac
echo "the judge desk: no program, test, fixture or mention left"

if [ ! -e .git ]; then
    { git init -q . && git remote add origin https://github.com/o/r.git; } || fail "no git checkout"
fi
. scripts/lib/himmel-tmp.sh || fail "scripts/lib/himmel-tmp.sh is missing"
himmel_tmp_root >/dev/null || export HIMMEL_TMP_ROOT="$PWD/.evidence-tmp"
made="$(himmel_tmp_mkdir evidence-desk)" || fail "no scratch folder on a disk"
D="$(cd "$made" && pwd -P)" || fail "the scratch folder cannot be entered"
trap 'rm -rf "$D"' EXIT
root="$(pwd -P)"
ev="$D/scratch/claude-$(id -u)"
(umask 077; mkdir -p "$D/home" "$D/root" "$ev") || fail "no fixture folders"
unset HIMMEL_BUCKET_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_JUDGE_QID HIMMEL_CONSOLE_RELAY
export HOME="$D/home" HANDOVER_DIR="$D/root" USER_SLUG=tester HIMMEL_TMP_ROOT="$D/scratch"
export HIMMEL_VERDICT_MODEL="claude-sonnet-5-6" HIMMEL_VERDICT_EFFORT="high"
export HIMMEL_CEILINGS_LEDGER="$D/none.tsv"
scope="$(bash -c '. scripts/lib/go-gate.sh && go_verdict_scope "$1"' _ "$root")" || fail "the verdict folder cannot be worked out"
mkdir -p "$D/root/$scope/judge-desk" || fail "no fixture folders"
echo desk-session > "$D/root/$scope/judge-desk/sessions"
printf 'class: option-parsing\n\n## Evidence checked\n\n- 1. read the parser\n' > "$ev/evidence.md"
said="$(CLAUDE_CODE_SESSION_ID=desk-session bash "$root/scripts/handover/write-verdict.sh" q1 GO 0123456789abcdef0123456789abcdef01234567 --evidence-file "$ev/evidence.md" --pr 501 2>&1)"
rc=$?
echo "a registered desk session asks for a verdict: exit $rc, ${said##*$'\n'}"
case "$rc:$said" in
    3:*"this is a judge desk session"*) ;;
    *) fail "a registered desk session is not refused" ;;
esac
[ ! -e "$D/root/$scope/verdicts/q1" ] || fail "the refused session wrote a verdict"
echo "EVIDENCE-CLAIM holds"
