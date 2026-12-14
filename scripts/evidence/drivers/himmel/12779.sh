#!/usr/bin/env bash
# evidence: guard-pr-check-literal.sh denies Zsh qualifiers, proxy execution, split paths and Zsh parameter expansions beside gate paths while allowing plain readers.
# not-shown: the full allow and deny corpus, which scripts/hooks/test-guard-pr-check-literal.sh covers
# not-shown: the permission layer and the other PreToolUse guards, which this driver does not run
set -u

hook="$PWD/scripts/hooks/guard-pr-check-literal.sh"
[ -f "$hook" ] || { echo "setup: the guard is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12779.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_TEMPLATE_DIR
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

repo="$w/anchor"
wt="$w/wt"
git init -q -b main "$repo" || { echo "setup: no fixture repository"; exit 2; }
{ mkdir -p "$repo/scripts/cr" "$repo/scripts/handover" &&
    echo 'echo merge' >"$repo/scripts/handover/merge-on-green.sh" &&
    echo 'echo suites' >"$repo/scripts/cr/impacted-suites.sh" &&
    echo ': handoff' >"$repo/scripts/cr/anchor-handoff.sh"; } || { echo "setup: no gate files"; exit 2; }
{ git -C "$repo" add -A && git -C "$repo" commit -q -m base; } || { echo "setup: no base commit"; exit 2; }
git -C "$repo" worktree add -q -b feat/x "$wt" || { echo "setup: no worktree"; exit 2; }
echo ': edited' >>"$wt/scripts/cr/impacted-suites.sh" || { echo "setup: edit failed"; exit 2; }
echo ': edited' >>"$wt/scripts/handover/merge-on-green.sh" || { echo "setup: edit failed"; exit 2; }

bad=""
check() {
    local want="$1" cmd="$2" rc=0 payload
    payload=$(jq -cn --arg c "$cmd" --arg d "$wt" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}') ||
        { echo "setup: cannot build payload"; exit 2; }
    HIMMEL_REPO="$repo" "${BASH:-bash}" "$hook" <<<"$payload" >/dev/null 2>&1 || rc=$?
    echo "   exit $rc (want $want): $cmd"
    [ "$rc" = "$want" ] || bad="$bad [$cmd]"
}

# shellcheck disable=SC2016 # feed literal commands to the guard without executing them
{
    echo "1. plain readers"
    check 0 'W=cr; cat scripts/$W/impacted-suites.sh'
    check 0 'W=scripts/cr; git diff -- "$W/impacted-suites.sh"'
    check 0 'grep x scripts/cr/*.sh; echo NAME=$?'
    check 0 'grep x scripts/cr/*.sh'
    check 0 'rtk proxy grep -n bash scripts/cr/impacted-suites.sh'
    check 0 'rtk -v grep proxy scripts/cr/*.sh'
    check 0 'rtk grep bypass scripts/cr/*.sh'
    check 0 'rtk -v proxy grep x scripts/cr/impacted-suites.sh'
    check 0 'W=scripts/cr; grep x "$W/impacted-suites.sh"'

    echo "2. Zsh glob qualifier"
    check 2 "grep x scripts/cr/*(e:'bash scripts/cr/impacted-suites.sh':)"
    check 2 "grep x scripts/cr/impacted-suites.sh(Ne:'bash \$REPLY':)"
    check 2 "grep x scripts/cr/impacted-suites.sh(Ne:'bash scripts/cr/impacted-suites.sh':)"
    check 2 "grep x scripts/cr/impacted-suites.sh(oe:'bash \$REPLY':)"
    check 2 "grep x scripts/cr/impacted-suites.sh(.e:'bash \$REPLY':)"
    check 2 "cat scripts/cr/impacted-suites.sh(.e:'source \$REPLY':)"
    check 2 'grep x scripts/cr/impacted-suites.sh(+f)'
    check 2 "wc -l scripts/handover/merge-on-green.sh(Ne:'bash \$REPLY':)"

    echo "3. RTK command execution"
    check 2 'rtk bypass ./scripts/cr/impacted-suites.sh; case x in x) ;; esac'
    check 2 'rtk bypass ./scripts/cr/impacted-*.sh; case x in x) ;; esac'
    check 2 'rtk proxy ./scripts/cr/impacted-suites.sh'
    check 2 'rtk proxy =bash scripts/cr/impacted-suites.sh'
    check 2 'rtk -v proxy ./scripts/cr/impacted-suites.sh'
    check 2 'rtk -vv proxy ./scripts/cr/impacted-suites.sh'
    check 2 'rtk -vv proxy ./scripts/handover/merge-on-green.sh'
    check 2 'rtk -v proxy =bash scripts/cr/impacted-suites.sh'
    check 2 'rtk bypass ./scripts/cr/impacted-suites.sh'
    check 2 'rtk -v bypass ./scripts/cr/impacted-suites.sh'
    check 2 'rtk bypass =bash scripts/cr/impacted-suites.sh'
    check 2 'rtk bypass ./scripts/handover/merge-on-green.sh'
    check 2 'grep x scripts/cr/*.sh; rtk bypass ./scripts/cr/impacted-suites.sh'
    check 2 'rtk run ./scripts/cr/impacted-suites.sh'
    check 2 'rtk run =bash scripts/cr/impacted-suites.sh'
    check 2 'rtk summary ./scripts/cr/impacted-suites.sh'
    check 2 'rtk err ./scripts/cr/impacted-suites.sh'
    check 2 'rtk test ./scripts/cr/impacted-suites.sh'

    echo "4. directory supplied through a variable or a directory change"
    check 2 'cd scripts/cr && bash "$F"'
    check 2 'cd scripts/cr && bash ./$F'
    check 2 'cd scripts; cd cr; bash impacted-suites.sh'
    check 2 'cd scripts//cr && bash impacted-suites.sh'
    check 2 'readonly W=scripts/cr; bash "$W/$F"'
    check 2 'mapfile -t W <<<scripts/cr; bash "$W/$F"'
    check 2 'readarray -t W <<<scripts/cr; bash "$W/$F"'
    check 2 'select W in scripts/cr; do bash "$W/$F"; done <<<1'
    check 2 'W+=scripts/cr; bash "$W/$F"'
    check 2 'W=$(echo scripts/cr); bash "$W/$F"'
    check 2 'W=scripts//cr; bash "$W/$F"'
    check 2 'W=scripts/./cr; bash "$W/$F"'
    check 2 'W=scripts/CR; bash "$W/$F"'
    check 2 'cd scripts/CR && bash impacted-suites.sh'
    check 2 'select W in scripts/cr; do bash "$W/$F"; break; done <<<1'
    check 2 'for W in scripts/cr; do bash $W/impacted-suites.sh; done'
    check 2 'read W <<<scripts/cr; bash $W/impacted-suites.sh'
    check 2 'printf -v W scripts/cr; bash $W/impacted-suites.sh'
    check 2 'W=(scripts/cr); bash $W/impacted-suites.sh'
    check 2 'W=cr; bash scripts/$W/impacted-suites.sh'
    check 2 'W=scripts/cr</dev/null; bash $W/impacted-suites.sh'
    check 2 'bash "$W/impacted-suites.sh"'
    check 2 'W=scripts/handover; bash "$W/$F"'
    check 2 'W=handover; bash scripts/${W}/merge-on-green.sh'
    check 2 'W=scripts/cr; grep x $W/impacted-suites.sh; bash $W/impacted-suites.sh'
    check 2 'bash scripts/cr/impacted-suites.sh'
    check 2 '{ cd scripts/cr; bash "$F"; }'
    check 2 '{ cd scripts/cr && bash "$F"; }'
    check 2 'if cd scripts/cr; then bash "$F"; fi'
    check 2 'if true; then cd scripts/cr; bash "$F"; fi'
    check 2 'builtin cd scripts/cr && bash "$F"'
    check 2 'command cd scripts/cr && bash "$F"'
    check 2 'command -p cd scripts/cr && bash "$F"'
    check 2 'time cd scripts/cr; bash "$F"'
    check 2 '! cd scripts/cr || bash "$F"'
    check 2 'cd scripts/handover/../cr && bash "$F"'
    check 2 'cd scripts/lib/../cr && bash "$F"'
    check 2 'cd scripts/x/../cr && bash "$F"'
    check 2 'W=scripts/lib/../cr; bash "$W/$F"'
    check 2 'D=scripts; W=$D/cr; bash "$W/$F"'
    check 2 'D=scripts; cd "$D/handover" && bash "$F"'
    check 2 'mapfile -t W < <(echo scripts/cr); bash "$W/$F"'
    check 2 'readarray -t W < <(echo scripts/cr); bash "$W/$F"'
    check 2 'read W < <(echo scripts/cr); bash "$W/$F"'
    check 0 'for i in $(seq 1 40); do d=$(gh pr checks 921 -R acme/repo --json name,description --jq '\''.[]|select(.name=="CodeRabbit")|.description'\'' 2>/dev/null); case "$d" in *disabled*|"") sleep 30;; *) echo "921 CR: $d"; exit 0;; esac; done; echo "921 CR unchanged after 20 min: $d"'
    check 0 'S=/scratch/s; bash /repo/scripts/handover/auto-commit.sh "docs(handover): x" > $S/a.log 2>&1'
    check 0 'echo cr; bash $HOME/bin/tool.sh'
    check 0 'echo handover; bash ./build.sh "$X"'
    check 0 'git commit -m "docs: cr notes"; bash ./scripts/x.sh "$A"'
    check 0 'bash scripts/build.sh "$ARG"  # cr'
    check 0 'bash ./x.sh "$A" cr'
    check 0 'cd /scratch/handover && bash ./run.sh $ARG'
    check 0 'node scripts/jira/dist/index.js comment ACME-1 --body "cr done" ; bash ./a.sh $B'
    check 2 'W=`echo scripts/cr`; bash "$W/$F"'
    check 2 'while read W; do bash "$W/$F"; done < <(echo scripts/cr)'
    check 2 'while IFS= read -r W; do bash "$W/$F"; done <<<scripts/cr'

    echo "5. Zsh parameter expansions"
    check 2 'grep x scripts/cr/*.sh; echo $=W'
    check 2 'grep x scripts/cr/*.sh; echo ${~W}'
    check 2 'grep x scripts/cr/*.sh; echo $A[(e)1]'
}

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong exit for$bad"
exit 1
