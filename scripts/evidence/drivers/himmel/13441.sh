#!/usr/bin/env bash
# evidence: a merge into a listed own fork with an open review finding is refused from the project's own checkout, and the same merge with finished reviews passes.
# verify: fix
# mutate: scripts/hooks/block-unresolved-cr-merge.sh::gate_repo=${named_url%/pull/*}
# not-shown: a real merge and the real gh client (https://cli.github.com/manual/gh_pr_merge); a stand-in answers for gh.
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK CR_PROFILE CR_APP CRITICS_JSON HIMMEL_REPO HIMMEL_CONSOLE_LEG

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
. scripts/lib/load-dotenv.sh || exit 2
policy=$(HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 _himmel_policy_dir) || exit 2
case "$policy" in "$w"/*) ;; *) exit 2 ;; esac
mkdir -p "$policy" "$w/bin" "$w/project" "$w/harness" || exit 2
ln -s "$repo/scripts" "$w/harness/scripts" || exit 2
git -C "$w/harness" init -q || exit 2
git -C "$w/harness" remote add origin https://github.com/h/h.git || exit 2
printf '%s' '{"policy":{"HIMMEL_MERGE_OWN_FORKS":"x/y"}}' >"$policy/config.json"
git -C "$w/project" init -q || exit 2
git -C "$w/project" remote add origin https://github.com/o/r.git || exit 2
git -C "$w/project" config --local himmel.coderabbit true || exit 2
printf '%s\n' '{"kind":"avail","head":"abc123","model":"codex","status":"ok"}' \
    '{"kind":"avail","head":"abc123","model":"claude","status":"ok"}' >"$w/project/.git/cr-critic-scores.jsonl"
cat >"$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$*" in
    "pr view "*) echo '{"number":42,"headRefOid":"abc123","reviewDecision":"","url":"https://github.com/x/y/pull/42"}' ;;
    "api graphql "*"reviews(last:"*) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":0,"nodes":[]}}}}}' ;;
    "api graphql "*) printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":%s,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}\n' "$RESOLVED" ;;
    *"/check-runs"*) echo '{"check_runs":[{"name":"tests","status":"completed","conclusion":"success"}]}' ;;
    *"/statuses"*) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
    *"/pulls/42/reviews"*) echo '[]' ;;
    *"/contents/scripts/ci/ci-trust-paths.txt"*) echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
    *"/contents/.claude/settings.json"*) echo '{}' ;;
    "repo view"*defaultBranchRef*) printf 'main' ;;
    "repo view"*"json url"*) printf 'https://github.com/o/r' ;;
    "repo view"*) printf 'o/r' ;;
    *) echo '{}' ;;
esac
EOF
chmod +x "$w/bin/gh"

bad=""
run() {
    local label=$1 want=$2 resolved=$3 name=$4 rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash -R %s --match-head-commit abc123"},"cwd":"%s"}' "$name" "$w/project" |
        (cd "$w/project" && HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 PATH="$w/bin:$PATH" RESOLVED="$resolved" \
            CRITICS_BASE_JSON="$repo/scripts/handover/critics.json" CRITICS_LOCAL_JSON="$w/no-overlay.json" \
            bash "$w/harness/scripts/hooks/block-unresolved-cr-merge.sh") >"$w/out" 2>&1 || rc=$?
    echo "$label: exit $rc"
    [ "$rc" = "$want" ] || bad="$bad $label"
}
run listed-fork-open-finding 2 false x/y
run listed-fork-finished-reviews 0 true x/y
run unlisted-repository 2 true x/z
if [ -z "$bad" ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
