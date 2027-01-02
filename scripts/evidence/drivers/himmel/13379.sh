#!/usr/bin/env bash
# evidence: pr-merge does not run its --admin retry on a pull request that changed to another base after the first attempt, and still runs it when the base is unchanged (https://cli.github.com/manual/gh_pr_merge)
# not-shown: the Dependabot sweep, a live GitHub merge, and a base moved after the last read; pr-merge is driven with a stub gh
# verify: fix
# mutate: scripts/handover/pr-merge.sh::_pm_base_check "$num" || return 1
set -u
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

merge="$PWD/scripts/handover/pr-merge.sh"
[ -f "$merge" ] || fail "scripts/handover/pr-merge.sh is absent"

scratch=$(mktemp -d "${TMPDIR:?}/ev13379.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/bin" "$scratch/repo" "$scratch/handover" "$scratch/config" || fail "no scratch directory"
log="$scratch/gh.log"

cat > "$scratch/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
    "pr list"*) echo 42 ;;
    "pr view"*"state,headRefOid,baseRefName"*) echo "OPEN $EV_HEAD release" ;;
    "pr view"*"--json baseRefName --jq"*) if grep -q '^pr merge' "$GH_LOG"; then echo "$EV_BASE_LATER"; else echo release; fi ;;
    "pr view"*"baseRefName,headRefOid"*) echo "main $EV_HEAD" ;;
    "pr view"*"--json headRefOid --jq"*) echo "$EV_HEAD" ;;
    "pr view"*"--json title"*) ;;
    "pr view"*) printf '{"number":42,"headRefOid":"%s","url":"https://github.com/o/r/pull/42"}\n' "$EV_HEAD" ;;
    "pr merge"*"--admin"*) echo merged ;;
    "pr merge"*) echo "GraphQL: Protected branch update failed (mergePullRequest)" >&2; exit 1 ;;
    "api graphql"*) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}' ;;
    "api repos"*check-runs*) echo '{"check_runs":[]}' ;;
    "api repos"*statuses*) echo '[{"context":"CodeRabbit","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}},{"context":"ci","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
    "api repos"*) echo '{}' ;;
esac
STUB
chmod +x "$scratch/bin/gh"

url=$(git -C "$PWD" config --local --get remote.origin.url) || url=""
case "$url" in
    https://github.com/* | ssh://git@github.com/* | git@github.com:*) ;;
    *) url=https://github.com/test/test.git ;;
esac

(
    cd "$scratch/repo" || exit 1
    git init -q -b main && git -c user.name=t -c user.email=t -c commit.gpgsign=false commit -q --allow-empty -m init \
        && git checkout -q -b handover/x-slug && git remote add origin "$url"
) || fail "the scratch repository could not be built"

head=0123456789abcdef0123456789abcdef01234567

run() {
    local base_at_retry=$1
    : > "$log"
    (
        cd "$scratch/repo" || exit 99
        unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK CR_APP FORGE HIMMEL_INTERACTION_ANCHOR
        GH_LOG="$log" EV_HEAD="$head" EV_BASE_LATER="$base_at_retry" GH_CMD="$scratch/bin/gh" PATH="$scratch/bin:$PATH" \
            CR_PROFILE=none GH_ADMIN_MERGE_OK=1 HIMMEL_TEST=1 INTERACTION_TEST_CONFIRM_GAP=0.1 \
            HANDOVER_DIR="$scratch/handover" HIMMEL_CONFIG_DIR="$scratch/config" \
            MERGE_BLOCK_ALERT_DIR="$scratch/alerts" MERGE_BLOCK_ALERT_CMD=true TELEGRAM_ACCESS_PATH="$scratch/access.json" \
            TICKET_STATUS_STATE_DIR="$scratch/state" \
            bash "$merge"
    ) > "$scratch/out" 2>&1
}

rc=0
run release || rc=$?
[ "$rc" = 0 ] || fail "with an unchanged base pr-merge exited $rc: $(tail -n 3 "$scratch/out")"
[ "$(grep -c '^pr merge .*--admin' "$log")" = 1 ] || fail "with an unchanged base the --admin retry did not run"

rc=0
run main || rc=$?
[ "$(grep -c '^pr merge .*--admin' "$log")" = 0 ] || fail "the --admin retry ran after the pull request was moved from release to main"
[ "$rc" = 10 ] || fail "a moved base ended with exit $rc, not 10"

echo "EVIDENCE-CLAIM holds"
