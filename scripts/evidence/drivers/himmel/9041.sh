#!/usr/bin/env bash
# evidence: the review scorecard reads a three-branch ledger to hand-computed C1, C2, C3, severity, class and critic numbers, and --check-slices refuses a PR title whose ticket has no complete slice row.
# not-shown: the real ledger, the CodeRabbit history bundle, the escapes and Jira reads, and macOS.
# mutate: scripts/handover/known-findings.sh::const c = classes.find((k) => attributed(k, r, true));
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
[ -f "$tree/scripts/cr/cr-round-metrics.sh" ] || fail "run this driver from the repository root"
work="$(mktemp -d "${TMPDIR:?}/ev-9041.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

row() {
    printf '{"kind":"finding","ts":"%s","branch":"%s","head":"%s","model":"%s","finding_id":"%s","severity":"%s","round":%s,"file":"scripts/x.sh","line":%s,"verdict":"%s","text":"%s"}\n' "$@"
}
{
    row 2026-10-01T00:00:00Z fix/a a1 codex a1 imp 1 1 fixed 'unquoted var in the guard'
    row 2026-10-02T00:00:00Z fix/b b1 codex b1 Important 1 2 fixed 'unquoted var again'
    row 2026-10-02T01:00:00Z fix/b b2 coderabbit b2 Critical 2 3 disproved 'unquoted flag'
    row 2026-10-03T00:00:00Z fix/c c1 codex c1 imp 1 4 disproved 'no timeout bound on the call'
    row 2026-10-03T01:00:00Z fix/c c2 codex c2 imp 2 5 fixed 'unquoted glob expands'
} >"$work/ledger.jsonl"
cat >"$work/known.json" <<'EOF'
{"classes":[
 {"id":"quote-class","kind":"fix","rung":"advisory","title":"t","source":"s","globs":["scripts/**"],"match":"unquoted","canonical":"c","prompt":false},
 {"id":"timeout-class","kind":"fix","rung":"advisory","title":"t","source":"s","globs":["scripts/**"],"match":"timeout","canonical":"c","prompt":false}
]}
EOF
printf '{"tickets":[],"slices":[]}\n' >"$work/no-slices.json"

echo "1. the scorecard over a three-branch ledger"
CR_LEDGER="$work/ledger.jsonl" bash "$tree/scripts/cr/cr-round-metrics.sh" --now 2026-10-20T00:00:00Z --days 30 \
    --known "$work/known.json" --slices "$work/no-slices.json" >"$work/out.txt" 2>"$work/err.txt" || fail "the scorecard exited non-zero"
json="$(grep -m1 '^{' "$work/out.txt")" || fail "the scorecard printed no JSON line"
get() { printf '%s\n' "$json" | jq -c "$1" 2>/dev/null; }
bad=""
want() {
    local got shown
    got="$(get "$2")"
    shown="${got//,/ }"
    echo "   $1 = $shown"
    [ "$got" = "$3" ] || bad="$bad [$1 is $got, not $3]"
}
want 'C1 one-round rate' '.one_round_rate' 0.333
want 'C2 cap-hit rate' '.cap_hit_rate' 0
want 'C1 without CR-only rounds' '.views.no_cr_only.one_round_rate' 0.667
want 'C3 round quality' '.round_quality.rate' 0.6
want 'severity counts' '.findings.by_severity' '{"crit":1,"imp":4}'
want 'class counts' '.findings.by_class' '{"quote-class":4,"timeout-class":1}'
want 'unclassified share' '.unclassified_share' 0
want 'quote-class repeat rate' '.repeat_rate_by_class["quote-class"].rate' 0.75
want 'A3 codex disproved' '.gating_disproved_by_critic.codex.share' 0.25
want 'A3 coderabbit disproved' '.gating_disproved_by_critic.coderabbit.share' 1

echo "2. --check-slices on a ticket with no slice row, then with one"
printf '{"tickets":["EV-1"],"slices":[]}\n' >"$work/slices-none.json"
printf '{"tickets":["EV-1"],"slices":[{"ticket":"EV-1","task":"a","kind":"slice","baseline":"SCORECARD-BASELINE","keep":{"metric":"round_quality.rate","cmp":">=","threshold":0.5,"window_days":14}}]}\n' >"$work/slices-row.json"
bash "$tree/scripts/cr/cr-round-metrics.sh" --check-slices --slices "$work/slices-none.json" --pr-title 'feat(cr): [EV-1] a slice' >"$work/cs1.txt" 2>&1
rc_none=$?
bash "$tree/scripts/cr/cr-round-metrics.sh" --check-slices --slices "$work/slices-row.json" --pr-title 'feat(cr): [EV-1] a slice' >"$work/cs2.txt" 2>&1
rc_row=$?
echo "   no row: exit $rc_none; complete row: exit $rc_row"
[ "$rc_none" -eq 1 ] || bad="$bad [a title with no slice row exited $rc_none, not 1]"
[ "$rc_row" -eq 0 ] || bad="$bad [a title with a complete row exited $rc_row, not 0]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
