#!/usr/bin/env bash
# evidence: A resolved review thread passes with the developer's reply last and blocks when CodeRabbit replies again.
# not-shown: Live GitHub delivery and the merge hook, which use the same reviewer gate.
set -uo pipefail

# shellcheck source=scripts/lib/review-merge-gate.sh
. scripts/lib/review-merge-gate.sh || exit 2
cfg='{"panel":[{"slug":"coderabbit","mode":"hard","provider":"github-app","required":true}]}'
export CR_APP=1

# shellcheck disable=SC2329  # called through the sourced gate
cr_signal_state() { echo success; }
# shellcheck disable=SC2329  # called through the sourced gate
_crg_gh() {
    case "$*" in *reviewThreads*) ;; *) return 1 ;; esac
    jq -nc --argjson authors "$authors" '
        ($authors | map({author:{login:.}})) as $comments
        | {data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false},nodes:[
            {id:"PRRT_7",path:"src/a.sh",line:17,isResolved:true,
             comments:{nodes:[$comments[0]]},
             lastComments:{totalCount:($comments|length),nodes:[$comments[-1]]}}
        ]}}}}}'
}

read_gate() {
    local authors="$1"
    echo "Resolved thread, authors in order $authors"
    rc=0
    out=$(_crg_eval "$cfg" octo demo 7426 abc123) || rc=$?
    printf 'Reviewer gate exit %s %s\n' "$rc" "$out"
}

read_gate '["coderabbitai","dev"]'
[ "$rc" = 0 ] || exit 2
read_gate '["coderabbitai","dev","coderabbitai[bot]"]'
case "$rc:$out" in
    1:*'src/a.sh:17 thread PRRT_7'*'follow-up'*) echo 'EVIDENCE-CLAIM holds' ;;
    0:*) echo 'EVIDENCE-CLAIM fails: the unanswered correction passed'; exit 1 ;;
    *) exit 2 ;;
esac
