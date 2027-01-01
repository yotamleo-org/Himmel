#!/usr/bin/env bash
# Sourced by test suites: a judge's signed records in a scratch folder, with a key, a launch log and a T3 answer of their own.
# shellcheck disable=SC2016

sy_setup() {
    SY_ROOT=$1 SY_REPO=$2 SY_HOME=${3:-}
    # shellcheck source=scripts/lib/himmel-tmp.sh
    . "$SY_ROOT/scripts/lib/himmel-tmp.sh" || return 1
    SY=$(himmel_tmp_mkdir signed-yes) || return 1
    [ -n "$SY_HOME" ] || SY_HOME=$SY/home
    mkdir -p "$SY_HOME/.config/himmel" "$SY/handover" "$SY/cache/launch-logs" "$SY/disktmp" "$SY/t3" "$SY/bin" || return 1
    [ -s "$SY_HOME/.config/himmel/go-hmac.key" ] || printf '%064d\n' 7 > "$SY_HOME/.config/himmel/go-hmac.key" || return 1
    SY_ENV=(HANDOVER_DIR="$SY/handover" USER_SLUG=tuser HIMMEL_TMP_ROOT="$SY/disktmp" HIMMELCTL_CACHE_DIR="$SY/cache" HIMMEL_ROUTE_LEDGER="$SY/routes.jsonl"
        HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$SY/policy.json" T3_SEND_BIN="$SY/bin/t3" T3_FIXTURE_DIR="$SY/t3" CLAUDE_CODE_SESSION_ID="")
    printf '%s\n' '#!/usr/bin/env bash' '[ "$1 $2" = "thread show" ] && cat "$T3_FIXTURE_DIR/$3.json"' > "$SY/bin/t3"
    printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in' \
        '    "pr list") [ -z "${NO_ANSWER:-}" ] || exit 1; echo "${OPEN_PR:-}" ;;' \
        '    "pr view") jq -nc --arg b "${SY_BRANCH:-topic}" "{headRefName:\$b}" ;;' \
        '    *) echo "${OPEN_PR:-}" ;;' 'esac' > "$SY/bin/gh"
    chmod +x "$SY/bin/t3" "$SY/bin/gh"
}
sy_x() { (cd "$SY_REPO" && env HOME="$SY_HOME" PATH="$SY/bin:$PATH" HIMMEL_REPO="$SY_REPO" "${SY_ENV[@]}" "$@"); }
sy_author() { sy_x bash "$SY_ROOT/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source t3:author-1 --actor launcher --worktree "$SY_REPO" > /dev/null; }
sy_sign() {
    local qid=$1 answer=$2 head=$3 branch=$4 pr=$5 tid="judge-$1-${3:0:8}-${SY_NAME:-one}" route dir
    local -a at=(--branch "$branch")
    [ "$pr" = - ] || at+=(--pr "$pr")
    route=$(printf '%s %s' "$qid" "$head" | git hash-object --stdin | cut -c 1-12)
    jq -nc --arg r "$route" --arg h "$head" '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J0",class:"deep",asked:{kind:"judge",phase:"first",delta_class:"trust",head:$h}}' >> "$SY/routes.jsonl" || return 1
    jq -nc --arg t "$tid" '{thread:{threadId:$t,providerInstanceId:"claudeAgent_console-judge",model:"claude-opus-5-5",options:[{id:"reasoningEffort",value:"high"}],createdBy:"agent"},error:null}' > "$SY/t3/$tid.json" || return 1
    sy_x bash "$SY_ROOT/scripts/handover/launch-record.sh" "$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$route" high --provider claudeAgent_console-judge --head "$head" "${at[@]}" > /dev/null || return 1
    dir=$(sy_x bash "$SY_ROOT/scripts/judge-dir.sh" --t3 "$tid") || return 1
    printf 'class: other\nclass-reason: fixture\n\nread the diff at %s\n' "$head" > "$dir/evidence.md"
    [ -z "${SY_SKIP:-}" ] || [ -n "${SY_NO_NOTE:-}" ] || printf 'note: suite-skip %s: not run at this version, owed before the merge: a green run\n' "$SY_SKIP" >> "$dir/evidence.md"
    sy_x bash "$SY_ROOT/scripts/handover/chief-kit/write-verdict.sh" "$qid" "$answer" "$head" "${at[@]}" ${SY_BASE:+--base "$SY_BASE"} --evidence-file "$dir/evidence.md" --judge "${SY_NAME:-judge}" \
        --model claude-opus-5-5 --effort high --provider claudeAgent_console-judge --thread-id "$tid" --route-id "$route" ${SY_OPTION:+"$SY_OPTION"} ${SY_SKIP:+--suite-skip "$SY_SKIP"} > /dev/null
}
sy_file() { find "$SY/handover" -path "*/verdicts/$1/${2:-judge}.md"; }
sy_forge() {
    local from to=$2 name=${4:-judge} dir scope
    from=$(sy_file "$1" "$name") && [ -n "$from" ] || return 1
    dir=${from%/*/*}
    scope=${dir#"$SY/handover/"}
    scope=${scope%/verdicts}
    sed '$d' "$from" | awk "$3" > "$SY/forged" && rm "$from" && mkdir -p "$dir/$to" || return 1
    sy_x bash -c '. "$1" && printf "mac: %s\n" "$(go_verdict_mac "$2" "$3" "$4")"' _ "$SY_ROOT/scripts/lib/go-gate.sh" "$scope" "$to" "$name" < "$SY/forged" > "$SY/mac" &&
        cat "$SY/mac" >> "$SY/forged" && mv "$SY/forged" "$dir/$to/$name.md"
}
sy_yes() { sy_sign "$1" GO "$2" "$3" "$4" && sy_forge "$1" "$1" '1; /^route_id: / {print "tests-by-github: yes"}' "${SY_NAME:-judge}"; }
sy_drop() { rm -rf "${SY:?}/handover"/*/*/verdicts/"$1"; }
sy_gone() { rm -rf "${SY:?}"; }
