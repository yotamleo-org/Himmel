#!/usr/bin/env bash
# evidence: both post-merge rows keep the lowercase repository and the remaining work from the pull request
# verify: feature
# mutate: scripts/handover/merge-on-green.sh::post_fields+=("remaining_text=$remaining_text")
# not-shown: a live GitHub merge (https://cli.github.com/manual/gh_pr_merge) and Jira comment. The merge command runs with local stand-ins for both.
set -uo pipefail

export MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. scripts/handover/test-merge-on-green.sh || exit 2
export HIMMEL_STATE_DB_DIR="$MOG_SUITE_TMP/db"
[[ "$HIMMEL_STATE_DB_DIR" == "${MOG_SUITE_TMP:?}/"* ]] || exit 2
export ARMAUTOMERGE=1
export USER_SLUG='u'
export STUB_JIRA_BUILD=1
export STUB_NWO='Acme/Widget'
export STUB_PR_TITLE='feat: [ACME-374] import the first list'
export STUB_PR_BODY='Remaining: import the second list'

echo "Merge Acme/Widget pull request 77 with one list left to import."
run_mog 0 "partial merge"
assert_gh_has "merge reached GitHub stand-in" "pr merge"
[ "$FAIL" -eq 0 ] || exit 2
log="$LAST_TMP/ts/status-events.jsonl"
rows=$(jq -sc '[.[] | select(.event == "merge" and .stage != "pre-merge")]' "$log") || exit 2
jq -e 'length == 2 and .[0].stage == "pre-jira" and .[1].result == "noop"' <<< "$rows" >/dev/null || exit 2
jq -r '.[] | [(.stage // "result"), (.repo // "missing repository"), (.remaining_text // "missing text")] | join(" | ")' <<< "$rows"
if jq -e 'all(.repo == "acme/widget" and .remaining_text == "import the second list")' <<< "$rows" >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: a post-merge row lacks the expected repository or remaining work"
    exit 1
fi
