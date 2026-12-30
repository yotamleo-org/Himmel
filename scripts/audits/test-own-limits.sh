#!/usr/bin/env bash
# Promise: public account details are found without sending or echoing private terms, and a short read is never clean.
# git-env-ok: all git operations are inside a throwaway repository.
set -uo pipefail
red=0
trap 'echo "FAIL own-limits line $LINENO" >&2; red=1' ERR
export SHORT=no BINARY=no BIG=no
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_DEFAULT_HASH
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$here/../lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir audit-limits)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME/.himmel" "$tmp/repo/scripts/audits" "$tmp/repo/scripts/lib"
cd "$tmp/repo" || exit 1
git init -q
git config user.name example
git config user.email example@example.invalid
printf '%s\n' 'ordinary example: 876543' 'Our sample plan has 876543 places' >manual
git add manual
git commit -qm 'about the made-up otter account'
git update-ref refs/remotes/origin/main HEAD
cp "$here/own-limits.py" scripts/audits/
export BASE_SHA BLOB_SHA
BASE_SHA="$(git rev-parse HEAD)"
BLOB_SHA="$(git rev-parse HEAD:manual)"
cat >scripts/lib/gh-read.sh <<'STUB'
printf '%s\n' "$*" >>"$HOME/calls"
case "$2" in
    */git/ref/heads/main) printf '{"object":{"sha":"%s"}}' "$BASE_SHA" ;;
    */pulls\?*) printf '[[{"number":9,"head":{"sha":"%s"}}]]' "$BASE_SHA" ;;
    */pulls/9) printf '{"title":"Otter account","body":null,"head":{"sha":"%s"},"state":"open","comments":1,"review_comments":1,"commits":1,"changed_files":1}' "$BASE_SHA" ;;
    */issues/9/comments\?*) echo '[[{"id":11,"body":"otter account"}]]' ;;
    */pulls/9/comments\?*) echo '[[{"id":12,"body":"otter account"}]]' ;;
    */reviews\?*) echo '[[{"id":13,"body":"otter account"}]]' ;;
    */commits\?*) printf '[[{"sha":"%s","commit":{"message":"otter account"}}]]' "$BASE_SHA" ;;
    */files\?*) if [ "$BINARY" = yes ]; then printf '[[{"sha":"%s","status":"removed","changes":0}]]' "$BLOB_SHA"; elif [ "$BIG" = yes ]; then printf '[[{"sha":"%s","status":"removed","changes":2}]]' "$BLOB_SHA"; elif [ "$SHORT" = yes ]; then echo '[[]]'; else printf '[[{"sha":"%s","status":"added"}]]' "$BLOB_SHA"; fi ;;
    graphql) if [[ "$*" == *endCursor=next* ]]; then echo '{"data":{"repository":{"pullRequests":{"nodes":[{"number":5,"title":"otter account","body":"general"}],"pageInfo":{"hasNextPage":false}}}}}'; else echo '{"data":{"repository":{"pullRequests":{"nodes":[],"pageInfo":{"hasNextPage":true,"endCursor":"next"}}}}}'; fi ;;
    *) exit 1 ;;
esac
STUB

rules="$HOME/.himmel/own-limits-rules.json"
run_scan() {
    local rc=0
    python3 scripts/audits/own-limits.py >"$tmp/out" 2>"$tmp/err" || rc=$?
    [ "$rc" = "$1" ] || { echo "unexpected exit $rc"; return 1; }
    local found=0
    grep -Eiq 'otter|876543' "$tmp/out" "$tmp/err" "$HOME/calls" || found=$?
    [ "$found" = 1 ] || { echo "private term escaped or unread"; return 1; }
}
: >"$HOME/calls"
run_scan 0
jq -e '.setup == false and .complete and .count == 0' "$tmp/out"
grep -qx 'not set up' "$tmp/err"
[ ! -s "$HOME/calls" ]
previous="$HOME/.himmel/state/station-checks/nightly/own-limits.json"
mkdir -p "${previous%/*}"
jq '{report: .}' "$tmp/out" >"$previous"
run_scan 0
grep -qx 'not set up' "$tmp/err"
rm "$previous"
printf '%s\n' '[]' >"$rules"
chmod 600 "$rules"
run_scan 2
grep -q 'invalid private' "$tmp/out"
printf '%s\n' '[["otter account"],["our sample plan","876543"]]' >"$rules"
run_scan 1
jq -e '.complete and .count == 9 and (.locations | tostring |
    contains("manual:2") and contains("PR #9 review 13") and contains("main commit") and
    contains("merged PR #5") and contains("PR #9 inline 12") and (contains("manual:1") | not))' "$tmp/out"
jq '{report: .}' "$tmp/out" >"$previous"
run_scan 0
jq -e '.complete and .count == 0 and (.locations | length) == 9' "$tmp/out"
printf '%s\n' '[["our sample plan","876543"],["otter account"]]' >"$rules"
run_scan 0
printf '%s\n' '[["876543","our sample plan"],["otter account"]]' >"$rules"
run_scan 0
printf '%s\n' '[["our sample plan","876543"],["otter account"]]' >"$rules"
cp "$previous" "$tmp/delivered"
jq '.unsent = true | .state = "found"' "$tmp/delivered" >"$previous"
run_scan 1
jq -e '.count == 9' "$tmp/out"
jq '.unsent = true | .state = "incomplete"' "$tmp/delivered" >"$previous"
: >"${previous%.json}.unsent"
run_scan 0
rm "${previous%.json}.unsent"
mv "$tmp/delivered" "$previous"
mv "$rules" "$rules.away"
run_scan 2
jq -e '.complete == false and (.unread[0] | contains("missing or invalid"))' "$tmp/out"
found=0
grep -q 'not set up' "$tmp/out" "$tmp/err" || found=$?
[ "$found" = 1 ]
jq -e '.reported | length == 9 and (tostring | contains("manual") | not)' "$tmp/out"
jq '{report: .}' "$tmp/out" >"$previous"
run_scan 2
mv "$rules.away" "$rules"
printf '%s\n' '[["otter account"],["our sample plan","876543"]]' >"$rules"
run_scan 0
jq -e '[.locations[] | select(.[0] | endswith("manual:2")) | .[1]] == [2]' "$tmp/out"
jq '{state: "found", report: (.reported[0] = "other content")}' "$tmp/out" >"$tmp/edit"
mv "$tmp/edit" "$previous"
run_scan 1
jq -e '.count == 1' "$tmp/out"
: >"${previous%.json}.unsent"
run_scan 1
jq -e '.count == 9' "$tmp/out"
rm "$previous" "${previous%.json}.unsent"
BINARY=yes run_scan 1
jq -e '.complete' "$tmp/out"
BIG=yes run_scan 1
jq -e '.complete and (.locations | tostring | contains("PR #9 blob"))' "$tmp/out"
SHORT=yes run_scan 2
jq -e '.complete == false and (.unread | tostring | contains("short file"))' "$tmp/out"
printf '%s\n' '[["absent word","876543"]]' >"$rules"
run_scan 0
jq -e '.complete and .count == 0' "$tmp/out"
printf 'the Gro\303\237mann account\n' >street
echo 'one spare room' >'otter account.one'
cp 'otter account.one' 'otter account.two'
printf 'split\rterm\n' >returns
git add returns street 'otter account.one' 'otter account.two'
git commit -qm more
git update-ref refs/remotes/origin/main HEAD
BASE_SHA="$(git rev-parse HEAD)"
printf '%s\n' '[["grossmann account"],["otter account"],["spare room"],["split","term"]]' >"$rules"
git config grep.patternType fixed
run_scan 1
jq -e '.locations | tostring | contains("street:1") and contains("returns:1")' "$tmp/out"
jq -e '[.locations[] | select(.[2] == 3)] | length == 2' "$tmp/out"
[ "$red" = 0 ] || exit 1
echo "PASS main, pull request, discussion, history, incomplete reads and redaction"
