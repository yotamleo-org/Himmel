#!/usr/bin/env bash
set -uo pipefail

_tb_here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
# shellcheck source=scripts/lib/git-clean.sh
# shellcheck disable=SC1091
. "$_tb_here/../lib/git-clean.sh" || exit 2
git_env_scrub
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null
DIR=${TAKE_BACK_DIR:-$_tb_here/../..}
GH_READ="$_tb_here/../lib/gh-read.sh"
[ -f "$GH_READ" ] || GH_READ=gh

refused() { printf 'REFUSED %s: %s\n' "$1" "$2"; exit 1; }
unread() { echo "take-back: $1" >&2; exit 2; }
usage() { unread "usage: take-back.sh open <merged-pr> | prove <merged-pr> <head>"; }
tb_git() { git -C "$DIR" -c core.hooksPath=/dev/null -c advice.graftFileDeprecated=false "$@"; }

op=${1:-} pr=${2:-} head=${3:-}
[[ $pr =~ ^[1-9][0-9]*$ ]] || usage
info=$(cd "$DIR" && "$GH_READ" pr view "$pr" --json id,state,baseRefName,mergeCommit \
    --jq '[.id, .state, .baseRefName, (.mergeCommit.oid // "")] | @tsv') || unread "cannot read PR #$pr"
IFS=$'\t' read -r id state base merge <<< "$info"
[ "$state" = MERGED ] && [ "$base" = main ] && [[ $merge =~ ^[0-9a-f]{40}$ ]] \
    || refused not-merged "PR #$pr is $state on $base; only a PR merged into main can be taken back"

case "$op" in
    open)
        [ $# -eq 2 ] || usage
        body="## User summary
This takes back one merged change so that the main branch works again. The change comes in again, repaired, as a new pull request.

Reverses #$pr."
        # shellcheck disable=SC2016
        opened=$(cd "$DIR" && gh api graphql -f id="$id" -f body="$body" -f query='mutation($id:ID!,$body:String!){revertPullRequest(input:{pullRequestId:$id,body:$body}){revertPullRequest{number headRefOid headRefName url}}}' \
            --jq '.data.revertPullRequest.revertPullRequest | [.number, .headRefOid, .headRefName, .url] | @tsv') \
            || unread "GitHub did not open the reversal of PR #$pr (on a conflict: repair instead)"
        IFS=$'\t' read -r number at ref url <<< "$opened"
        msg="Revert \"take back #$pr\"

This reverts commit $merge.

Platforms tested: linux (only the state before #$pr, by the checks of that time; this head was not run before GitHub's run)
Security reviewed: ad-hoc, no reader reviewed it: a reversal of #$pr that merges only after the proof from Git
Promise: main holds again what it held before #$pr"
        tree=$(cd "$DIR" && "$GH_READ" api "repos/{owner}/{repo}/git/commits/$at" --jq .tree.sha) || tree=""
        new=$(cd "$DIR" && [ -n "$tree" ] && sha=$(gh api "repos/{owner}/{repo}/git/commits" -f message="$msg" -f tree="$tree" -f "parents[]=$at" --jq .sha) \
            && gh api -X PATCH "repos/{owner}/{repo}/git/refs/heads/$ref" -f sha="$sha" -F force=false >/dev/null \
            && printf '%s' "$sha") \
            || unread "PR #$number is open but its trailer commit was not added; its checks stay red"
        printf 'opened #%s head %s %s\n' "$number" "$new" "$url"
        exit 0 ;;
    prove) [ $# -eq 3 ] && [[ $head =~ ^[0-9a-f]{40}$ ]] || usage ;;
    *) usage ;;
esac

tb_git fetch -q --no-tags origin +refs/heads/main:refs/remotes/origin/main "$head" || unread "cannot fetch main and $head"
main=$(tb_git rev-parse --verify -q 'refs/remotes/origin/main^{commit}') || unread "cannot read origin/main"
read -r -a parents <<< "$(tb_git show -s --format=%P "$merge")"
[ "${#parents[@]}" -eq 1 ] || refused not-squash "$merge does not have exactly one parent"
tb_git merge-base --is-ancestor "$merge" "$main" || refused not-on-main "$merge is not on main"
before=$(cd "$DIR" && "$GH_READ" api "repos/{owner}/{repo}/commits/${parents[0]}/pulls" --jq '.[].number') \
    || unread "cannot read which PR made ${parents[0]}"
if grep -qx "$pr" <<< "$before"; then refused not-squash "#$pr was merged as more than one commit"; fi

rc=0
want=$(tb_git merge-tree --write-tree --no-messages --merge-base="$merge" "$main" "${parents[0]}") || rc=$?
[ "$rc" -ne 1 ] || refused conflicts "a later change on main builds on #$pr; repair it instead"
[ "$rc" -eq 0 ] || unread "git merge-tree failed ($rc)"
want=${want%%$'\n'*}
rc=0
got=$(tb_git merge-tree --write-tree --no-messages "$main" "$head") || rc=$?
[ "$rc" -ne 1 ] || refused conflicts "$head conflicts with today's main"
[ "$rc" -eq 0 ] || unread "git merge-tree failed ($rc)"
got=${got%%$'\n'*}
[ "$want" != "$(tb_git rev-parse "$main^{tree}")" ] || refused nothing-to-take-back "main no longer holds what #$pr changed"
[ "$got" = "$want" ] || refused not-exact "$head on main is not the exact reverse of #$pr"

list=$(tb_git show "$main:scripts/ci/ci-trust-paths.txt") || unread "cannot read main's trust list"
list=$(grep -vE '^[[:space:]]*(#|$)' <<< "$list") || unread "main's trust list is empty"
list+=$'\n''(^|/)hooks/'$'\n''^scripts/guardrails/'$'\n''^scripts/state/'$'\n''^\.codex/'$'\n''^\.agents/hooks\.json$'$'\n''^core/'$'\n''^scripts/himmel/(phase|go-phase)'$'\n''^scripts/(hermes|antigravity)/'$'\n''^scripts/.*guard'$'\n''^scripts/codex/'$'\n''^templates/.*/\.claude/'
names=$(tb_git -c core.quotePath=false diff --no-renames --name-only -z "$main" "$want" | tr '\0' '\n') || unread "cannot list the changed files"
[ -n "$names" ] || unread "no changed file listed"
while IFS= read -r f; do
    case "$f" in
        marketplace/plugins/*) refused plugin "$f: the version bump check refuses an exact reversal of a plugin" ;;
        scripts/ci/ci-trust-paths*.txt) refused protected "$f is the list this check reads" ;;
        .github/workflows/*|scripts/ci/*) continue ;;
    esac
    rc=0
    grep -qE -f <(printf '%s\n' "$list") <<< "$f" || rc=$?
    [ "$rc" -ne 0 ] || refused protected "$f is a safety check on commands, an approval or merge program, or the database"
    [ "$rc" -eq 1 ] || unread "main's trust list holds an invalid pattern"
done <<< "$names"
echo "ok $merge"
