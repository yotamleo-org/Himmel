#!/usr/bin/env bash
# Platform guard: bash 3.2+. Offline snapshot/cache contract.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W=$(mktemp -d "${TMPDIR:-/tmp}/pr-snapshot-test.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
export GH_PR_SNAPSHOT_CACHE_DIR="$W/cache" GH_LOG="$W/calls" HEAD_FILE="$W/head" REPLY_FILE="$W/reply"
SHA=0123456789abcdef0123456789abcdef01234567
NEW=1111111111111111111111111111111111111111
printf '%s\n' "$SHA" > "$HEAD_FILE"
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "${HANG_ON:+$*}" in
    "${HANG_ON:-}"?*) printf '%s\n' "$$" > "$HANG_FILE.new"; mv "$HANG_FILE.new" "$HANG_FILE"; exec sleep 60 ;;
esac
case "$*" in
    *'pullRequest(number:$n)'*) cat "$PAGE_FILE" ;;
    'api graphql'*) cat "$REPLY_FILE"; [ -z "${CHANGE_HEAD:-}" ] || printf '%s\n' "$CHANGE_HEAD" > "$HEAD_FILE" ;;
    'api repos/'*)
        cat "$HEAD_FILE"
        if [ -n "${FAIL_FINAL_HEAD:-}" ] && [ "$(grep -c '^api repos/' "$GH_LOG")" -eq 2 ]; then exit 1; fi ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$W/bin/gh"
export PATH="$W/bin:$PATH"
fails=0
check() { if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf 'FAIL - %s: [%s] != [%s]\n' "$1" "$2" "$3"; fails=$((fails+1)); fi; }
fixture() {
    jq -n --arg h "$1" '{data:{repository:{p77:{number:77,headRefOid:$h,mergeStateStatus:"CLEAN",reviewDecision:"APPROVED",body:"## Ticket coverage\n- ask: done",state:"OPEN",title:"test",headRefName:"fix/test",isDraft:false,mergedAt:null,commits:{nodes:[{commit:{oid:$h,messageHeadline:"fix: [ACME-1] test",messageBody:"",parents:{totalCount:1}}}],pageInfo:{hasNextPage:false,endCursor:null}},author:{__typename:"User",login:"Goomal",id:"U_kgDOBieNbw"},isCrossRepository:true,reviewThreads:{nodes:[{id:"PRRT_a",isResolved:true,resolvedBy:{login:"yotamleo"},path:"a.sh",line:3,originalLine:3,comments:{nodes:[{author:{login:"coderabbitai"}}]},lastComments:{nodes:[{author:{login:"coderabbitai"}}]}}],pageInfo:{hasNextPage:false,endCursor:null}},statusCheckRollup:{contexts:{nodes:[{__typename:"CheckRun",name:"build",status:"COMPLETED",conclusion:"SUCCESS",startedAt:null,completedAt:null,checkSuite:{workflowRun:{workflow:{name:"CI"}}}}],pageInfo:{hasNextPage:false,endCursor:null}}}}}}}' > "$REPLY_FILE"
}
run() { bash "$HERE/gh-pr-snapshot.sh" acme/repo 60 "$@"; }
fixture "$SHA"
rc=0; out=$(run 77) || rc=$?
check 'snapshot returns usable data' "$rc" 0
check 'snapshot head' "$(printf '%s' "$out" | jq -r '.[0].headRefOid' 2>/dev/null)" "$SHA"
check 'workflow identity normalized' "$(printf '%s' "$out" | jq -r '.[0].statusCheckRollup[0].workflowName' 2>/dev/null)" CI
calls=$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)
check 'one GraphQL request' "${calls:-0}" 1
rc=0; out=$(run 77) || rc=$?
check 'cache hit succeeds' "$rc" 0
check 'cache hit makes no GraphQL request' "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 1
printf '%s\n' "$NEW" > "$HEAD_FILE"
fixture "$NEW"
rc=0; out=$(run 77) || rc=$?
check 'stale-head cache replaced' "$(printf '%s' "$out" | jq -r '.[0].headRefOid' 2>/dev/null)" "$NEW"
check 'new head fetched' "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 2
printf '%s\n' "$SHA" > "$HEAD_FILE"
fixture "$SHA"
rc=0; out=$(CHANGE_HEAD="$NEW" run 77) || rc=$?
check 'push during fetch fails closed' "$rc" 1
check 'push during fetch returns no stale data' "$out" ''
printf '%s\n' "$SHA" > "$HEAD_FILE"
printf '%s\n' '{"errors":[{"message":"unreadable"}]}' > "$REPLY_FILE"
rc=0; out=$(run 77) || rc=$?
check 'unreadable snapshot fails closed' "$rc" 1
check 'unreadable snapshot returns no data' "$out" ''
fixture "$SHA"
jq '.data.repository.p88 = (.data.repository.p77 | .number=88)' "$REPLY_FILE" > "$W/batch"
mv "$W/batch" "$REPLY_FILE"
: > "$GH_LOG"
rc=0; out=$(run 77 88) || rc=$?
check 'batch succeeds' "$rc" 0
check 'batch returns both PRs' "$(printf '%s' "$out" | jq -c 'map(.number)' 2>/dev/null)" '[77,88]'
check 'batch uses one query' "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 1
printf '%s\n' "$NEW" > "$HEAD_FILE"
fixture "$NEW"
rc=0; out=$(run 77 88) || rc=$?
check 'missing alias fails closed' "$rc" 1
check 'partial batch returns no data' "$out" ''
fixture "$NEW"
jq '.data.repository.p77.reviewThreads.nodes = [{}]' "$REPLY_FILE" > "$W/bad"
mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(run 77) || rc=$?
check 'malformed thread is unreadable, not unresolved data' "$rc" 1
fixture "$NEW"
jq '.data.repository.p77.commits.nodes[0].commit.parents = null' "$REPLY_FILE" > "$W/bad"
mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(run 77) || rc=$?
check 'missing parent counts fail closed' "$rc" 1
export PAGE_FILE="$W/page"
fixture "$NEW"
jq '.data.repository.p77.reviewThreads.pageInfo = {hasNextPage:true,endCursor:"next"}' "$REPLY_FILE" > "$W/start"
mv "$W/start" "$REPLY_FILE"
jq -n --arg h "$NEW" '{data:{repository:{pullRequest:{headRefOid:$h,reviewThreads:{nodes:[{id:"PRRT_b",isResolved:false,comments:{nodes:[]},lastComments:{nodes:[]}}],pageInfo:{hasNextPage:false,endCursor:null}}}}}}' > "$PAGE_FILE"
rc=0; out=$(run 77) || rc=$?
check 'continuation thread page succeeds' "$rc" 0
check 'unresolved thread after page one is retained' "$(printf '%s' "$out" | jq -r '.[0].reviewThreads.nodes | map(select(.isResolved == false)) | length' 2>/dev/null)" 1
rc=0; out=$(run 77) || rc=$?
check 'paginated result cache succeeds' "$rc" 0
jq '.data.repository.pullRequest.reviewThreads.pageInfo = {hasNextPage:true,endCursor:"next"}' "$PAGE_FILE" > "$W/cycle"
mv "$W/cycle" "$PAGE_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'cursor cycle fails closed' "$rc" 1
for field in commits statusCheckRollup; do
    fixture "$NEW"
    jq --arg f "$field" 'if $f == "commits" then .data.repository.p77.commits.pageInfo = {hasNextPage:true,endCursor:"next"} else .data.repository.p77.statusCheckRollup.contexts.pageInfo = {hasNextPage:true,endCursor:"next"} end' "$REPLY_FILE" > "$W/start"
    mv "$W/start" "$REPLY_FILE"
    jq --arg f "$field" '.data.repository.p77 | if $f == "commits" then {headRefOid,commits:(.commits | .pageInfo={hasNextPage:false,endCursor:null})} else {headRefOid,statusCheckRollup:(.statusCheckRollup | .contexts.pageInfo={hasNextPage:false,endCursor:null})} end | {data:{repository:{pullRequest:.}}}' "$REPLY_FILE" > "$PAGE_FILE"
    : > "$GH_LOG"
    rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
    check "$field continuation succeeds" "$rc" 0
    check "$field continuation retains both pages" "$(printf '%s' "$out" | jq -r --arg f "$field" '.[0][$f] | length' 2>/dev/null)" 2
    check "$field continuation costs two queries" "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 2
done
printf '\n' > "$HEAD_FILE"
rc=0; out=$(run 77) || rc=$?
check 'unreadable head refuses cached data' "$rc" 1
check 'unreadable head returns no cached data' "$out" ''
printf '%s\n' "$NEW" > "$HEAD_FILE"
locks=("$GH_PR_SNAPSHOT_CACHE_DIR"/*.json)
key=${locks[0]##*/}; key=${key%%-*}
lock="$GH_PR_SNAPSHOT_CACHE_DIR/$key.flock"
# shellcheck source=scripts/lib/flock.sh
# shellcheck disable=SC1091
. "$HERE/flock.sh"
take() {
    rm -f "$W/held"
    (
        exec 9>>"$lock"
        himmel_flock 9 || exit 1
        : > "$lock"
        [ -z "$1" ] || printf '%s\n' "$1" > "$lock"
        : > "$W/held"
        exec sleep "$2"
    ) &
    taker=$!
    until [ -e "$W/held" ] || ! kill -0 "$taker" 2>/dev/null; do sleep .05; done
}
drop() { kill "$taker" 2>/dev/null; wait "$taker" 2>/dev/null; }
take 4242 60
: > "$GH_LOG"
t0=$SECONDS
rc=0; out=$(GH_PR_SNAPSHOT_LOCK_WAIT=2 run 77 2> "$W/err") || rc=$?
elapsed=$((SECONDS - t0))
in_range=no; { [ "$elapsed" -ge 2 ] && [ "$elapsed" -le 4 ]; } && in_range=yes
check 'contention fails closed' "$rc" 1
check 'contention returns no data' "$out" ''
check 'contention does not bypass lock to fetch' "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 0
check 'contention stderr names the holder pid' "$(grep -c 'still held by pid 4242' "$W/err")" 1
check "contention waits the bound (2 to 4 s, took $elapsed)" "$in_range" yes
check 'contention leaves the number of the holder intact' "$(cat "$lock" 2>/dev/null)" 4242
drop
freed_run() {
    fixture "$NEW"; : > "$GH_LOG"
    take 4242 1
    rc=0; out=$(GH_PR_SNAPSHOT_LOCK_WAIT="$1" bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
    wait "$taker"
}
freed_run 09
check 'wait 09: lock freed during the wait succeeds' "$rc" 0
check 'wait 09: snapshot returned' "$(printf '%s' "$out" | jq -r '.[0].number' 2>/dev/null)" 77
check 'wait 09: one GraphQL request' "$(grep -c '^api graphql' "$GH_LOG" 2>/dev/null || true)" 1
freed_run abc
check 'wait abc: read as the default, so the freed lock is taken' "$rc" 0
freed_run 9223372036854775808
check 'wait 4+ digits: read as the default, so the freed lock is taken' "$rc" 0
fixture "$NEW"; : > "$GH_LOG"
take 4242 60
t0=$SECONDS
rc=0; out=$(GH_PR_SNAPSHOT_LOCK_WAIT=0 bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77 2> "$W/err") || rc=$?
elapsed=$((SECONDS - t0))
check 'wait 0: try once fails closed' "$rc" 1
check "wait 0: no wait (took $elapsed s)" "$([ "$elapsed" -le 1 ] && echo yes || echo no)" yes
check 'wait 0: the number of the holder is intact' "$(cat "$lock" 2>/dev/null)" 4242
drop
take '' 60
rc=0; out=$(GH_PR_SNAPSHOT_LOCK_WAIT=0 bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77 2> "$W/err") || rc=$?
check 'no number yet: fails closed' "$rc" 1
check 'no number yet: stderr says pid ?' "$(grep -c 'still held by pid ?' "$W/err")" 1
check 'no number yet: no shell redirect error leaks' "$(grep -c 'No such file' "$W/err")" 0
drop
for call in 'api repos/' 'api graphql'; do
    : > "$GH_LOG"; rm -f "$W/hang"
    HANG_ON="$call" HANG_FILE="$W/hang" bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77 > /dev/null 2>&1 &
    killed=$!
    for (( i=0; i<200; i++ )); do [ ! -e "$W/hang" ] || break; sleep .05; done
    check "killed run ($call): it was stopped while it held the lock" "$([ -s "$W/hang" ] && echo yes)" yes
    kill -KILL "$killed"; wait "$killed" 2>/dev/null
    rc=0; out=$(GH_PR_SNAPSHOT_LOCK_WAIT=2 bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77 2> "$W/err") || rc=$?
    check "killed run ($call): its gh still runs" "$(kill -0 "$(cat "$W/hang")" 2>/dev/null && echo yes)" yes
    check "killed run ($call): the next one gets the lock ($(cat "$W/err"))" "$rc" 0
    check "killed run ($call): the next one returns the snapshot" "$(printf '%s' "$out" | jq -r '.[0].number' 2>/dev/null)" 77
    kill "$(cat "$W/hang")" 2>/dev/null
done
for f in "$GH_PR_SNAPSHOT_CACHE_DIR"/*.json; do
    jq '.repository = "github.com/foreign/repo"' "$f" > "$W/foreign"
    mv "$W/foreign" "$f"
done
printf '%s\n' '{"errors":[{"message":"unreadable"}]}' > "$REPLY_FILE"
rc=0; out=$(run 77) || rc=$?
check 'foreign repository cache tag is never served' "$rc" 1
fixture "$NEW"
: > "$GH_LOG"
rc=0; out=$(FAIL_FINAL_HEAD=1 bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'failed final head read with valid stdout still fails closed' "$rc" 1
check 'failed final head read publishes nothing' "$out" ''
fixture "$NEW"
: > "$GH_LOG"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'author fields: snapshot succeeds' "$rc" 0
check 'author fields: query selects author type, login and node id' "$(grep -c 'author{__typename login ...on User{id} ...on Bot{id}} isCrossRepository' "$GH_LOG")" 1
check 'author fields: projected' "$(printf '%s' "$out" | jq -c '.[0] | [.author, .authorIsBot, .authorId, .isCrossRepository]' 2>/dev/null)" '["Goomal",false,"U_kgDOBieNbw",true]'
check 'author fields: thread resolver projected' "$(printf '%s' "$out" | jq -c '.[0].reviewThreads.nodes[0].resolvedBy' 2>/dev/null)" '{"login":"yotamleo"}'
check 'thread fields: id, path, line and both comment reads projected' "$(printf '%s' "$out" | jq -c '.[0].reviewThreads.nodes[0] | [.id, .path, .line, .comments.nodes[0].author.login, .lastComments.nodes[0].author.login]' 2>/dev/null)" '["PRRT_a","a.sh",3,"coderabbitai","coderabbitai"]'
check 'thread fields: query selects id, the first comment and the last five' "$(grep -c 'nodes{id isResolved resolvedBy{login} path line originalLine comments(first:1){nodes{author{login}}} lastComments:comments(last:5){totalCount nodes{author{__typename login}}}}' "$GH_LOG")" 1
fixture "$NEW"
jq 'del(.data.repository.p77.reviewThreads.nodes[0].lastComments)' "$REPLY_FILE" > "$W/bad"; mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'thread fields: a thread without its last comments is unreadable, not silent-free' "$rc" 1
fixture "$NEW"
jq '.data.repository.p77.author = {__typename:"Bot",login:"github-actions",id:"BOT_kgDOx"}' "$REPLY_FILE" > "$W/bot"; mv "$W/bot" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'bot author: projected as app/<login>' "$(printf '%s' "$out" | jq -c '.[0] | [.author, .authorIsBot, .authorId]' 2>/dev/null)" '["app/github-actions",true,"BOT_kgDOx"]'
fixture "$NEW"
jq '.data.repository.p77.isCrossRepository = "true"' "$REPLY_FILE" > "$W/bad"; mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'non-boolean fork flag: snapshot invalid' "$rc" 1
check 'non-boolean fork flag: no data' "$out" ''
fixture "$NEW"
jq 'del(.data.repository.p77.isCrossRepository)' "$REPLY_FILE" > "$W/bad"; mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'missing fork flag: snapshot invalid' "$rc" 1
fixture "$NEW"
jq '.data.repository.p77.author = {__typename:"User",login:7}' "$REPLY_FILE" > "$W/bad"; mv "$W/bad" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'non-string author login: snapshot invalid' "$rc" 1
fixture "$NEW"
jq '.data.repository.p77.author = null' "$REPLY_FILE" > "$W/null"; mv "$W/null" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'null author (deleted account): valid' "$rc" 0
check 'null author: projected as null' "$(printf '%s' "$out" | jq -c '.[0] | [.author, .authorIsBot, .authorId]' 2>/dev/null)" '[null,false,null]'
fixture "$NEW"
jq '.data.repository.p77.author |= del(.id)' "$REPLY_FILE" > "$W/noid"; mv "$W/noid" "$REPLY_FILE"
rc=0; out=$(bash "$HERE/gh-pr-snapshot.sh" acme/repo 0 77) || rc=$?
check 'missing node id: valid' "$rc" 0
check 'missing node id: projected as null' "$(printf '%s' "$out" | jq -c '.[0] | [.author, .authorId]' 2>/dev/null)" '["Goomal",null]'
[ "$fails" -eq 0 ] || exit 1
printf 'ALL PASS\n'
