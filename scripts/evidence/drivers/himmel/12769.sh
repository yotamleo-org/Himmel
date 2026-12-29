#!/usr/bin/env bash
# evidence: source and himmel-guard fences deny container run, privileged=true and a heredoc terraform destroy, and allow a flag after the image
# not-shown: a live Claude Code session, a marketplace install, and a station without shfmt
# mutate: scripts/hooks/block-docker-privesc.sh::--privileged=*)     case "${tok#*=}" in 0|f|F|false|FALSE|False) ;; *) return 0 ;; esac ;;
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v jq >/dev/null 2>&1 || fail "jq is missing"
unset DOCKER_PRIVESC_OK INFRADESTROYOK INFRA_HD_CHILD

nl=$'\n'
bad=0
check() {
    local want=$1 guard=$2 command=$3 rc=0
    jq -nc --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$dir/$guard" >/dev/null 2>&1 || rc=$?
    echo "exit $rc (want $want) $dir/$guard: ${command//$nl/ / }"
    [ "$rc" = "$want" ] || bad=1
}

for dir in scripts/hooks marketplace/plugins/himmel-guard/hooks/fences/hooks; do
    check 2 block-docker-privesc.sh "docker container run --privileged alpine true"
    check 2 block-docker-privesc.sh "docker run --privileged=true alpine true"
    check 2 block-infra-destroy.sh "cat <<EOF${nl}\$(terraform destroy)${nl}EOF"
    check 0 block-docker-privesc.sh "docker run --rm alpine echo --privileged"
done

[ "$bad" = 0 ] || fail "a guard returned the wrong exit code"
echo "EVIDENCE-CLAIM holds"
exit 0
