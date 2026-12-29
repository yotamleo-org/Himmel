#!/usr/bin/env bash
# evidence: A saved driver with a secret path is rejected, and a test-only Git change gets a verified rehearsal receipt.
# not-shown: Nested sandbox recording and publication on a pull request.
# mutate: scripts/ci/verify-pr-evidence.sh::report['tickets'] = tickets
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tool=scripts/ci/verify-pr-evidence.sh
[ -f "$tool" ] || fail 'verify-pr-evidence.sh absent'
work=$(mktemp -d "${TMPDIR:?}/rehearse.XXXXXX") || exit 2 # prim-ok: private recorder sandbox
trap 'rm -rf "$work"' EXIT

sample="$work/sample.sh"
printf '%s\n' '# evidence: example' '# not-shown: deployment' >"$sample" || exit 2
bash "$tool" --scan-only "$sample" || fail 'clean driver rejected'
printf 'cat /%s%s\n' . env >>"$sample" || exit 2
rc=0
finding=$(bash "$tool" --scan-only "$sample") || rc=$?
[[ $rc == 1 && $finding == "driver-secret-path $sample:3" ]] || fail 'wrong scan result'
echo 'Saved driver accepted. Adding a secret path on line 3 produced driver-secret-path, exit 1.'

[[ $PWD == "${EVIDENCE_REPO:-}" && ! -e .git ]] || exit 2
git init -q || exit 2
contract="$PWD/scripts/ci/dev-contract.sh"
export JIRA_PROJECT_KEY='HIMMEL'
export HIMMEL_JIRA_MIRROR="$work" HIMMEL_TMP_ROOT="$work"
ticket="$JIRA_PROJECT_KEY-42"
printf 'test: [%s] check the fixture\n' "$ticket" >"$work/title" || exit 2
printf '## Proof\nCheck the fixture.\n' >"$work/$ticket.md" || exit 2
cat >"$work/body" <<'BODY' || exit 2
## User summary
Authors can verify a test fixture locally.
## Ticket coverage
- fixture: done
## RED -> GREEN
The missing fixture is now present.
BODY

git init -q -b main "$work/repo" || exit 2
cd "$work/repo" || exit 2
git config user.name example || exit 2
git config user.email example@local || exit 2
git commit -qm base --allow-empty || exit 2
base=$(git rev-parse HEAD) || exit 2
git update-ref refs/remotes/origin/main "$base" || exit 2
mkdir -p scripts/evidence/tests || exit 2
echo sample >scripts/evidence/tests/sample || exit 2
git add scripts/evidence/tests/sample || exit 2
git commit -qm fixture || exit 2
head=$(git rev-parse HEAD) || exit 2

args=(--base origin/main --head "$head" --title-file "$work/title" --body-file "$work/body")
bash "$contract" "${args[@]}" >"$work/log" 2>&1 || fail 'could not issue receipt'
bash "$contract" --verify "${args[@]}" >>"$work/log" 2>&1 || fail 'receipt did not verify'
jq -e --arg key "$ticket" --arg head "$head" --arg base "$base" '
    .completed["ci/verify-pr-evidence.sh"].producer |
    .rehearsal == true and .status == "passed" and .head == $head and .base == $base
    and .tickets[$key].decision == "not-required"
' .git/dev-contract/receipt.json >/dev/null || fail 'wrong rehearsal result'
echo 'Verified the signed receipt for both Git commits. Test-only change, rehearsal: true.'
echo 'EVIDENCE-CLAIM holds'
