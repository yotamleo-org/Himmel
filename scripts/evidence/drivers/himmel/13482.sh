#!/usr/bin/env bash
# evidence: gen-judge-brief.py writes a second judge's brief for a signed thin-question NO-GO at the head and pins that record, the merge gate accepts a newer signed GO carrying the pin, and a defect or a missing cause is still refused.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-judge-brief.py::    'thin-question',
# not-shown: a live judge subagent (https://docs.claude.com/en/docs/claude-code/sub-agents) or write-verdict.sh writing the second verdict; the GO record is built here and signed with a scratch key
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY HIMMEL_BUCKET_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY
w=$(mktemp -d "${TMPDIR:?}/judge13482.XXXXXX") || exit 2 # prim-ok: scratch home, verdicts and signing key for one run
w=$(cd "$w" && pwd) || exit 2
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/handovers" "$w/repo" || exit 2
cp -R scripts docs "$w/repo/" || exit 2
tree="$w/repo"
export HOME="$w/home" HANDOVER_DIR="$w/handovers" USER_SLUG=u
git init -q -b main "$tree" && cd "$tree" || exit 2
# shellcheck source=scripts/lib/go-gate.sh
. scripts/lib/go-gate.sh || exit 2
# shellcheck source=scripts/lib/handover-path.sh
. scripts/lib/handover-path.sh || exit 2
go_key_ensure || exit 2
root=$(go_resolve_root "$tree") || exit 2
scope=$(go_verdict_scope "$tree" "") || exit 2
case "$root" in "$w"/*) ;; *) fail "the verdict root is outside the scratch directory" ;; esac
verdicts="$root/$scope/verdicts"
git -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m head || exit 2
head=$(git rev-parse HEAD) || exit 2

record() {
    local file="$verdicts/$1/judge.md" mac
    mkdir -p "$verdicts/$1" || exit 2
    # shellcheck disable=SC2016  # literal verdict syntax
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n%s\n\n## Evidence checked\n\nclass: other\n' \
        "$1" "$2" "$3" "$head" "$4" "$5" > "$file" || exit 2
    mac=$(go_verdict_mac "$scope" "$1" judge < "$file") || exit 2 # read-sink-ok: driver scratch file under $w created by this script
    printf 'mac: %s\n' "$mac" >> "$file" || exit 2
}

printf 'console.log("");\n' > "$w/jira.js" || exit 2
printf '#!/usr/bin/env bash\nexit 1\n' > "$w/gh" && chmod +x "$w/gh" || exit 2

brief() {
    printf '{"qid": "js%s", "ticket": "ACME-1", "pr": %s, "head": "%s", "supersedes": ["%s"], "question": "Does the change hold?", "reason": "Disputed review finding.", "prior": "ACME-0 (fixture). Source: none.", "tier": {"category": "unverified-finding", "reason": "a finding the chief could not verify"}}\n' \
        "$1" "$1" "$head" "$2" > "$w/$2.json" || exit 2
    env HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-policy.json" HIMMEL_CEILINGS_LEDGER="$w/no-ledger.tsv" \
        BRIEF_LINT_JIRA_CLI="$w/jira.js" GEN_JUDGE_BRIEF_GH="$w/gh" GEN_JUDGE_BRIEF_INTERACTION=off \
        python3 "$tree/scripts/handover/chief-kit/gen-judge-brief.py" "$w/$2.json" --chief HIMMEL-nextleg-2026-12-24A-x-chief \
        --dispatch-json >"$w/$2.out" 2>"$w/$2.err"
}

record thin 2026-01-01T00:00:00Z NO-GO 1 'nogo-cause: thin-question'
record defect 2026-01-01T00:00:00Z NO-GO 2 'nogo-cause: defect'
record nocause 2026-01-01T00:00:00Z NO-GO 3 ''

brief 1 thin; rc=$?
printf 'brief over a thin-question NO-GO: rc=%s\n' "$rc"
[ "$rc" = 0 ] || { sed -n 's#[^ ]*/[^ ]*#<path>#g; s/^gen-judge-brief: /refused: /p' "$w/thin.err" | tail -3; fail "no brief for the thin-question NO-GO"; }
digest=$(go_record_sha256 < "$verdicts/thin/judge.md") || exit 2 # read-sink-ok: driver scratch file under $w created by this script
grep -qF -- "--supersedes thin/judge:$digest" "$w/thin.out" || fail "the brief does not pin the thin-question record"
echo 'the brief pins the record by its sha256'

for q in defect nocause; do
    n=2; [ "$q" = defect ] || n=3
    brief "$n" "$q"; rc=$?
    printf 'brief over a %s NO-GO: rc=%s\n' "$q" "$rc"
    if [ "$rc" != 1 ] || [ -s "$w/$q.out" ] || ! grep -q 'has cause defect: only a ci' "$w/$q.err"; then
        fail "the $q NO-GO was not refused over its cause"
    fi
done

record js1 2026-01-01T00:00:01Z GO 1 "supersedes: thin/judge:$digest"
pins=$(go_supersede_of "$verdicts/js1" "$head" "$scope" 1) || exit 2
rc=0
result=$(go_nogo_after "$verdicts" 1 "$tree" "$head" "$pins" "$scope") || rc=$?
printf 'merge gate with a newer GO carrying the pin: rc=%s\n' "$rc"
if [ "$rc" != 0 ] || [ "${result%% "$head"*}" != 'superseded thin judge' ]; then
    fail "the merge gate still holds the NO-GO"
fi
echo 'EVIDENCE-CLAIM holds'
