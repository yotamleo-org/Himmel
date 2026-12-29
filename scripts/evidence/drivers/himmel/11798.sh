#!/usr/bin/env bash
# evidence: block-write-into-main-checkout.sh allows bash -c bodies that set TIMEFORMAT, loop with for and time, or source a library then call one of its functions, and still refuses every write into the primary checkout in the same shapes.
# mutate: scripts/hooks/block-write-into-main-checkout.sh::*) _bwimc_ib_raw=${t//$'\006'/$'\n'}; _bwimc_ib_q=0 ;;
# not-shown: the other two guards of the ticket (test-guard-pr-check-literal.sh and test-block-read-secrets.sh cover them), the live permission layer and the other PreToolUse guards
set -u

hook="$PWD/scripts/hooks/block-write-into-main-checkout.sh"
[ -f "$hook" ] || { echo "setup: the guard is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${HOME:?}/ev-11798.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

primary="$w/git"
mkdir -p "$primary" || { echo "setup: no fixture directory"; exit 2; }
git init -q -b main "$primary" || { echo "setup: no fixture repository"; exit 2; }
: >"$primary/h.sh"
{ git -C "$primary" add -A && git -C "$primary" commit -q -m base; } || { echo "setup: no base commit"; exit 2; }

bad=""
check() {
    local want="$1" cmd="$2" rc=0 payload
    payload=$(jq -cn --arg c "$cmd" --arg d "$primary" '{tool_name:"Bash",tool_input:{command:$c,cwd:$d}}') ||
        { echo "setup: cannot build payload"; exit 2; }
    "${BASH:-bash}" "$hook" <<<"$payload" >/dev/null 2>&1 || rc=$?
    echo "   exit $rc (want $want): ${cmd//$w/\$W}"
    [ "$rc" = "$want" ] || bad="$bad [${cmd//$w/\$W}]"
}

src="$primary/h.sh"
# shellcheck disable=SC2016
{
    echo "1. read-only bodies run from the primary checkout"
    check 0 'bash -c '\''TIMEFORMAT="%R wall %U user %S sys"; for c in a b; do time sleep 0; done'\'''
    check 0 "bash -c 'source $src && handover_root'"

    echo "2. the same shapes still refuse a write into the primary"
    check 2 "bash -c 'source $src && cp a $primary/b'"
    check 2 "bash -c 'source $src && handover_root $primary/b'"
    check 2 'bash -c '\''TIMEFORMAT="%R"; cp a '"$primary"'/b'\'''
    check 2 'bash -c '\''TIMEFORMAT="%R"; for c in a b; do time cp a '"$primary"'/b; done'\'''
    check 2 'bash -c '\''TIMEFORMAT="$(cp a '"$primary"'/b)"; time sleep 0'\'''
    check 2 'bash -c '\''sh -c "cp a '"$primary"'/b"'\'''
    check 2 "bash -c 'touch \";x\"'"
    check 2 'bash -c '\''for f in '"$primary"'/h.sh; do rm $f; done'\'''
    check 2 'bash -c '\''for f in README.md; do echo x > $f; done'\'''
    check 2 'bash -c '\''for f in README.md; do for g in x; do echo x > $f; done; done'\'''
    check 2 'bash -c '\''for f in README.md; do :; done; for g in x; do echo x > $f; done'\'''
    check 2 'bash -c '\''for f in README.md; do printf -v h %s f; echo x > ${!h}; done'\'''
    check 2 "bash -c 'for HOME in scripts; do cd; touch x; done'"
    check 2 "bash -c 'for TMPDIR in scripts; do mktemp x.XXXXXX; done'"
    check 2 "bash -c 'source /nonexistent/git-x.sh $primary/b'"
}

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
