#!/usr/bin/env bash
# Promise: the search-record check accepts a missing, stale or future-dated record, or a search that found hits leaves a record without a recorded action.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/outside-issue-search.sh"
BASE="${HIMMEL_TEST_TMP:-$HOME/himmel_tmp/outside-issue-search-test}"
mkdir -p "$BASE" || exit 2
tmp="$(mktemp -d "$BASE/t.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi
}

mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$GH_STUB_LOG"
[ -n "${GH_STUB_FAIL:-}" ] && exit 1
case "$1 $2" in
    "search issues") printf '%s\n' "${GH_STUB_ISSUES:-[]}" ;;
    "search prs") printf '%s\n' "${GH_STUB_PRS:-[]}" ;;
    *) exit 9 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
unset GH_STUB_FAIL GH_STUB_ISSUES GH_STUB_PRS
export PATH="$tmp/bin:$PATH" GH_STUB_LOG="$tmp/gh.log" HIMMEL_STATE_DIR="$tmp/state"
REC="$tmp/state/outside-issue-search/TICKET_A/o__r.json"

bash "$SUT" --repo o/r --ticket TICKET_A --query "some bug" >"$tmp/out" 2>&1
check "no hits: exit 0" "$?" 0
check "no hits: action new" "$(jq -r .action "$REC")" new
check "no hits: record fields" "$(jq -r '[.repo,.ticket,.query]|join("|")' "$REC")" "o/r|TICKET_A|some bug"
check "searched issues and prs with the repo" "$(grep -c -E '^search (issues|prs) --repo o/r' "$tmp/gh.log")" 2
check "record is fresh" "$(bash "$SUT" --check --repo o/r --ticket TICKET_A >/dev/null 2>&1; echo $?)" 0
sleep 2
check "stale record refused" "$(bash "$SUT" --check --repo o/r --ticket TICKET_A --max-age 1 >/dev/null 2>&1; echo $?)" 1
jq '.created_epoch += 100000' "$REC" >"$REC.future" || fails=$((fails + 1))
mv "$REC.future" "$REC" || fails=$((fails + 1))
out=$(bash "$SUT" --check --repo o/r --ticket TICKET_A 2>&1 >/dev/null)
rc=$?
check "future-dated record refused" "$rc" 1
check "future-dated record: says so" "$(printf '%s' "$out" | grep -c 'dated in the future')" 1
check "other repo has no record" "$(bash "$SUT" --check --repo o/other --ticket TICKET_A >/dev/null 2>&1; echo $?)" 1
check "other ticket has no record" "$(bash "$SUT" --check --repo o/r --ticket TICKET_B >/dev/null 2>&1; echo $?)" 1
check "empty --limit refused" "$(bash "$SUT" --repo o/r --ticket TICKET_A --query q --limit '' >/dev/null 2>&1; echo $?)" 2
check "empty --max-age refused" "$(bash "$SUT" --check --repo o/r --ticket TICKET_A --max-age '' >/dev/null 2>&1; echo $?)" 2

rm -rf "$tmp/state"
export GH_STUB_ISSUES='[{"number":7,"title":"Original report","state":"closed","url":"https://x/7"}]'
export GH_STUB_PRS='[{"number":9,"title":"Fix it","state":"open","url":"https://x/9"}]'
bash "$SUT" --repo o/r --ticket TICKET_A --query "bug" >"$tmp/out" 2>&1
check "hits, no action: exit 3" "$?" 3
check "hits listed" "$(grep -c -E 'issue #7 closed|pr #9 open' "$tmp/out")" 2
check "hits, no action: no record" "$([ -e "$REC" ] && echo yes || echo no)" no

bash "$SUT" --repo o/r --ticket TICKET_A --query "bug" --action link >/dev/null 2>&1
check "action link: exit 0" "$?" 0
check "action link recorded" "$(jq -r .action "$REC")" link
check "hits recorded with kind" "$(jq -r '[.hits[]|"\(.kind)\(.number)"]|sort|join(",")' "$REC")" "issue7,pr9"
check "created_at is ISO" "$(jq -r .created_at "$REC" | grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$')" 1
bash "$SUT" --repo o/r --ticket TICKET_A --query "bug" >/dev/null 2>&1
check "new search with hits and no action: exit 3" "$?" 3
check "new unadjudicated search drops the old record" "$(bash "$SUT" --check --repo o/r --ticket TICKET_A >/dev/null 2>&1; echo $?)" 1

: >"$tmp/gh.log"
bash "$SUT" --repo o/r --ticket TICKET_A --query "alpha beta gamma" --action link >/dev/null 2>&1
check "pair variants searched" "$(grep -c '^search' "$tmp/gh.log")" 6
check "pair variants named" "$(grep -c -E -- '-- (alpha beta|beta gamma)$' "$tmp/gh.log")" 4
check "hits merged across variants" "$(jq -r '[.hits[]|select(.kind=="issue")]|length' "$REC")" 1
check "merged hit counts every query" "$(jq -r '[.hits[]|select(.kind=="issue")][0].matched' "$REC")" 3

if [ "$(id -u)" -eq 0 ]; then
    echo "skip - unremovable old record (root ignores directory permissions)"
else
    chmod a-w "$(dirname "$REC")" || fails=$((fails + 1))
    out=$(bash "$SUT" --repo o/r --ticket TICKET_A --query bug 2>&1 >/dev/null)
    rc=$?
    chmod u+w "$(dirname "$REC")" || fails=$((fails + 1))
    check "unremovable old record: exit 1" "$rc" 1
    check "unremovable old record: says so" "$(printf '%s' "$out" | grep -c 'cannot remove the previous record')" 1
fi

check "bad repo" "$(bash "$SUT" --repo nope --ticket TICKET_A --query q >/dev/null 2>&1; echo $?)" 2
check "bad ticket (path escape)" "$(bash "$SUT" --repo o/r --ticket '../x' --query q >/dev/null 2>&1; echo $?)" 2
check "bad action" "$(bash "$SUT" --repo o/r --ticket TICKET_A --query q --action maybe >/dev/null 2>&1; echo $?)" 2
check "missing query" "$(bash "$SUT" --repo o/r --ticket TICKET_A >/dev/null 2>&1; echo $?)" 2
rm -rf "$tmp/state"
check "gh failure: exit 1" "$(GH_STUB_FAIL=1 bash "$SUT" --repo o/r --ticket TICKET_A --query q >/dev/null 2>&1; echo $?)" 1
check "gh failure: no record" "$([ -e "$REC" ] && echo yes || echo no)" no

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
