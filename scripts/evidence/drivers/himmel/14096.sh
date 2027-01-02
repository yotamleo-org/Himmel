#!/usr/bin/env bash
# evidence: in an agent session a merge of a himmel pull request is refused until an approval for its head exists; with one, or for another repository, it passes.
# verify: fix
# mutate: scripts/hooks/block-unresolved-cr-merge.sh::himmel_repo=$(gate_anchor)
# not-shown: a real merge and the real gh client (https://cli.github.com/manual/gh_pr_merge); a stand-in answers for gh.
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK CR_PROFILE CR_APP CRITICS_JSON HIMMEL_REPO HIMMEL_CONSOLE_LEG HANDOVER_DIR

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u/.config/himmel" "$w/bin" "$w/project" "$w/harness" "$w/records/.locks/go" || exit 2
ln -s "$repo/scripts" "$w/harness/scripts" || exit 2
git -C "$w/harness" init -q || exit 2
git -C "$w/harness" remote add origin https://github.com/o/r.git || exit 2
git -C "$w/project" init -q || exit 2
git -C "$w/project" remote add origin https://github.com/o/r.git || exit 2
git -C "$w/project" config --local himmel.coderabbit true || exit 2
printf '%s\n' '{"kind":"avail","head":"abc123","model":"codex","status":"ok"}' \
    '{"kind":"avail","head":"abc123","model":"claude","status":"ok"}' >"$w/project/.git/cr-critic-scores.jsonl"
cat >"$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    "pr view "*) echo '{"number":42,"title":"fix: a softer jump","headRefOid":"abc123","changedFiles":1,"reviewDecision":"","url":"https://github.com/o/r/pull/42"}' ;;
    "api graphql "*"reviews(last:"*) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":0,"nodes":[]}}}}}' ;;
    "api graphql "*) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' ;;
    *"/check-runs"*) echo '{"check_runs":[{"name":"tests","status":"completed","conclusion":"success"}]}' ;;
    *"/statuses"*) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
    *"/pulls/42/reviews"*) echo '[]' ;;
    *"/contents/scripts/ci/ci-trust-paths.txt"*) printf '# trust paths\n^scripts/ci/\n' ;;
    *"/pulls/42/files"*) printf 'README.md\t\n' ;;
    "api repos/o/r/pulls/42 "*) echo 'abc123|1' ;;
    *"/contents/.claude/settings.json"*) echo '{}' ;;
    "repo view"*defaultBranchRef*) printf 'main' ;;
    "repo view"*"json url"*) printf 'https://github.com/o/r' ;;
    "repo view"*) printf 'o/r' ;;
    *) echo '{}' ;;
esac
EOF
chmod +x "$w/bin/gh" || exit 2
( umask 077; printf '%064d\n' 3543 >"$w/u/.config/himmel/go-hmac.key" ) || exit 2
mac=$(HOME="$w/u" bash -c '. "$1"; go_mac 42 abc123 o/r' _ "$repo/scripts/lib/go-gate.sh") || exit 2

bad=""
run() {
    local label=$1 want=$2 rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --match-head-commit abc123"},"cwd":"%s"}' "$w/project" |
        (cd "$w/project" && HOME="$w/u" HIMMEL_POLICY_FOLLOWS_HOME=1 PATH="$w/bin:$PATH" HIMMEL_REPO="$w/harness" \
            HANDOVER_DIR="$w/records" CRITICS_BASE_JSON="$repo/scripts/handover/critics.json" CRITICS_LOCAL_JSON="$w/no-overlay.json" \
            bash "$w/harness/scripts/hooks/block-unresolved-cr-merge.sh") >"$w/out" 2>&1 || rc=$?
    echo "$label: exit $rc"
    [ "$rc" = "$want" ] || { bad="$bad $label"; grep -o 'block-[a-z-]*: .*' "$w/out" | sed "s|$w|W|g; s|$repo|R|g" | cut -c1-200; }
}
run himmel-no-approval 2
grep -q 'GitHub merges it once its checks are green' "$w/out" || bad="$bad refusal-names-no-way-on"
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$mac" >"$w/records/.locks/go/42.abc123"
run himmel-with-approval 0
rm -f "$w/records/.locks/go/42.abc123"
git -C "$w/harness" remote set-url origin https://github.com/h/elsewhere.git || exit 2
run other-repository-no-approval 0
if [ -z "$bad" ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
