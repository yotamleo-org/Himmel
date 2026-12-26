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
    "api --hostname")
        [ -z "${GH_STUB_DURING:-}" ] || eval "$GH_STUB_DURING" >/dev/null 2>&1
        printf '%s\n' "${GH_STUB_HEAD:-}" ;;
    "search issues") printf '%s\n' "${GH_STUB_ISSUES:-[]}" ;;
    "search prs") printf '%s\n' "${GH_STUB_PRS:-[]}" ;;
    *) exit 9 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
unset GH_STUB_FAIL GH_STUB_ISSUES GH_STUB_PRS GH_STUB_DURING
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

mk() { bash "$SUT" --repo "${4:-o/r}" --ticket "$1" --query "$2" --action "$3" >/dev/null 2>&1; }
chk() { bash "$SUT" --check --repo o/r "$@" >"$tmp/chk.out" 2>"$tmp/chk.err"; echo $?; }
rm -rf "$tmp/state"
mk TICKET_A "alpha browse crash" new
mk TICKET_B "unrelated thing" link
check "check without --ticket sees every ticket dir" "$(chk --need-action new)" 0
check "check without --ticket: prints the matching record" "$(grep -c 'TICKET_A/o__r.json' "$tmp/chk.out")" 1
check "title shares a keyword: exit 0" "$(chk --need-action new --title 'Browse URL rejected')" 0
check "title shares no keyword: exit 5" "$(chk --need-action new --title 'zebra giraffe')" 5
check "newer link record for ticket B does not hide ticket A new" "$(chk --need-action new --title 'alpha crash')" 0
check "no --need-action: first fresh record, exit 0" "$(chk)" 0
check "need link with no title: exit 0" "$(chk --need-action link)" 0
rm -rf "$tmp/state"
mk TICKET_B "unrelated thing" link
check "exit 4 when no record has the action" "$(chk --need-action new --title 'unrelated thing')" 4
check "exit 4 names the action on stderr" "$(grep -c '^action=link$' "$tmp/chk.err")" 1
check "exit 1 for a repo with no record" "$(bash "$SUT" --check --repo o/none --need-action new >/dev/null 2>&1; echo $?)" 1
check "title of stop words: exit 6 with a record" "$(chk --need-action link --title 'the and for')" 6
rm -rf "$tmp/state"
check "title of stop words: exit 6 with no record" "$(chk --need-action new --title 'the and for')" 6
check "title with no ascii keyword: exit 6" "$(chk --need-action new --title 'ошибка ссылка')" 6
check "--title without --need-action: exit 2" "$(chk --title 'alpha crash')" 2
check "--need-action without --check: exit 2" "$(bash "$SUT" --repo o/r --ticket TICKET_A --query q --need-action new >/dev/null 2>&1; echo $?)" 2
check "bad --need-action: exit 2" "$(chk --need-action maybe)" 2
mk TICKET_A "alpha browse crash" new
check "order 6 over 0" "$(chk --need-action new --title 'the and')" 6
mk TICKET_C "zebra giraffe" new
check "order 0 over 5 (one matching, one not)" "$(chk --need-action new --title 'zebra herd')" 0
rm -rf "$tmp/state"
mk TICKET_A "alpha browse crash" new
mk TICKET_B "unrelated thing" link
check "order 5 over 4 (non-matching new and a link record)" "$(chk --need-action new --title 'zebra giraffe')" 5
rm -rf "$tmp/state"
mk TICKET_B "unrelated thing" link
check "order 4 over 1 (only a link record)" "$(chk --need-action new --title 'unrelated thing')" 4
check "order 1 (nothing for the repo)" "$(bash "$SUT" --check --repo o/zzz --need-action new --title 'unrelated thing' >/dev/null 2>&1; echo $?)" 1
rm -rf "$tmp/state"
mk TICKET_A "alpha browse crash" new Pingdotgg/T3Code
check "mixed-case write: lowercase record name" "$([ -f "$tmp/state/outside-issue-search/TICKET_A/pingdotgg__t3code.json" ] && echo yes || echo no)" yes
check "mixed-case write found by a lowercase check" "$(bash "$SUT" --check --repo pingdotgg/t3code --need-action new >/dev/null 2>&1; echo $?)" 0
check "mixed-case check finds the lowercase record" "$(bash "$SUT" --check --repo PingDotGG/T3code --need-action new >/dev/null 2>&1; echo $?)" 0
rm -rf "$tmp/state"
mk TICKET_A "alpha browse crash" new
GH_STUB_FAIL=1 bash "$SUT" --repo o/r --ticket TICKET_A --query "alpha browse crash" >/dev/null 2>&1
check "failed search after a new record: exit 1" "$?" 1
check "failed search after a new record: no record file" "$([ -e "$REC" ] && echo yes || echo no)" no
: >"$tmp/gh.log"
bash "$SUT" --repo o/r --ticket TICKET_A --query "the alpha and beta" --action new >/dev/null 2>&1
check "pair builder skips stop words" "$(grep -c -E -- '-- alpha beta$' "$tmp/gh.log")" 2

export GH_STUB_HEAD=0123456789abcdef0123456789abcdef01234567
OLD=1111111111111111111111111111111111111111
WIT="$tmp/state/outside-issue-search/TICKET_A/o__r.witness"
wit() { bash "$SUT" --witness --repo o/r --ticket TICKET_A --sha "${1-$GH_STUB_HEAD}" --command "${2-node repro.js}" --failure "${3-TypeError at line 3}" >"$tmp/wit.out" 2>&1; }
said() { grep -c -- "$1" "$2"; }

rm -rf "$tmp/state"
wit
rc=$?
check "witness: no search record refused" "$rc:$(said 'run the search first' "$tmp/wit.out"):$([ -e "$WIT" ] && echo yes || echo no)" "1:1:no"
mk TICKET_A "alpha browse crash" new
: >"$tmp/gh.log"
wit
check "witness: exit 0" "$?" 0
check "witness: fields" "$(jq -r '[.repo,.ticket,.sha,.command,.failure]|join("|")' "$WIT" 2>/dev/null)" "o/r|TICKET_A|$GH_STUB_HEAD|node repro.js|TypeError at line 3"
check "witness: time recorded" "$(jq -r '(.created_at|test("Z$")) and (.created_epoch > 0)' "$WIT" 2>/dev/null)" true
check "witness: HEAD read from GitHub" "$(grep -c '^api --hostname github.com repos/o/r/commits/HEAD' "$tmp/gh.log")" 1
wit "$OLD"
rc=$?
check "witness: sha that is not HEAD refused, no record" "$rc:$(said 'is not the default-branch HEAD' "$tmp/wit.out"):$([ -e "$WIT" ] && echo yes || echo no)" "1:1:no"
wit abc123
rc=$?
check "witness: short sha refused" "$rc:$(said 'full 40-hex' "$tmp/wit.out")" "2:1"
GH_STUB_FAIL=1 wit
rc=$?
check "witness: gh failure refused" "$rc:$(said 'cannot read the HEAD' "$tmp/wit.out")" "1:1"
for bad in "" "   " TODO tbd N/A "..." "<command you ran>"; do
    wit "$GH_STUB_HEAD" "$bad"
    rc=$?
    check "witness: command [$bad] refused" "$rc:$(said '^outside-issue-search: --command is empty or a placeholder' "$tmp/wit.out")" "2:1"
    wit "$GH_STUB_HEAD" "node repro.js" "$bad"
    rc=$?
    check "witness: failure [$bad] refused" "$rc:$(said '^outside-issue-search: --failure is empty or a placeholder' "$tmp/wit.out")" "2:1"
done
bash "$SUT" --help >"$tmp/wit.out" 2>&1
check "usage says a witness is a claim" "$(said 'not proof that the command ran' "$tmp/wit.out")" 1

nw() { chk --need-action new --title 'alpha crash' --need-witness; }
mk TICKET_A "alpha browse crash" new
check "need-witness: none recorded, exit 8" "$(nw):$(said '^ticket=TICKET_A$' "$tmp/chk.err")" "8:1"
wit
check "need-witness: fresh witness, exit 0" "$(nw)" 0
bash "$SUT" --repo o/r --ticket TICKET_A --query "alpha browse crash" --action new >/dev/null 2>&1
check "need-witness: a new search drops the earlier witness, exit 8" "$(nw)" 8
GH_STUB_DURING="bash '$SUT' --repo o/r --ticket TICKET_A --query 'alpha browse crash' --action new" wit
check "witness during a rerun of the same search: recorded" "$?" 0
check "need-witness: the same search rerun while the witness waits on GitHub, exit 8" "$(nw)" 8
GH_STUB_DURING="bash '$SUT' --repo o/r --ticket TICKET_A --query 'alpha leak' --action new" wit
check "witness during another search: recorded" "$?" 0
check "need-witness: a search run while the witness waits on GitHub, exit 8" "$(chk --need-action new --title 'alpha leak' --need-witness)" 8
mk TICKET_A "alpha browse crash" new
wit
cp "$WIT" "$tmp/good.witness" 2>/dev/null
spoil() {
    jq "$1" "$tmp/good.witness" >"$WIT" 2>/dev/null
    check "need-witness: $2, exit 8" "$(nw):$(said "$3" "$tmp/chk.err")" "8:1"
}
spoil '.created_epoch -= 100000' "stale" 's old (max'
spoil '.created_epoch += 100000' "future-dated" 'dated in the future'
spoil '.repo = "o/other"' "other repo" 'is for another repo'
spoil '.ticket = "TICKET_B"' "other ticket" 'malformed reproduction witness'
spoil '.sha = "abc"' "bad sha" 'malformed reproduction witness'
spoil '.failure = "TODO"' "placeholder failure" 'malformed reproduction witness'
spoil 'del(.created_epoch)' "no time" 'malformed reproduction witness'
spoil '.search_id = "0"' "another search's id" 'is for another search'
{ cat "$tmp/good.witness"; printf 'junk\n'; } >"$WIT"
check "need-witness: trailing junk, exit 8" "$(nw):$(said 'malformed reproduction witness' "$tmp/chk.err")" "8:1"
printf 'not json\n' >"$WIT"
check "need-witness: not JSON, exit 8" "$(nw):$(said 'malformed reproduction witness' "$tmp/chk.err")" "8:1"
rm -f "$WIT"
mk TICKET_A "alpha browse crash" new
printf 'junk\n' >>"$REC"
check "record with trailing junk refused" "$(chk --need-action new):$(said 'unreadable record' "$tmp/chk.err")" "1:1"
wit
rc=$?
check "witness: record with trailing junk refused" "$rc:$(said 'run the search first' "$tmp/wit.out")" "1:1"
rm -rf "$tmp/state"
mk TICKET_C "alpha browse crash" new
bash "$SUT" --witness --repo o/r --ticket TICKET_C --sha "$GH_STUB_HEAD" --command 'node repro.js' --failure 'crash' >/dev/null 2>&1
check "need-witness: any matching record with a witness, exit 0" "$(nw):$(said 'TICKET_C/o__r.json' "$tmp/chk.out")" "0:1"
check "need-witness without --need-action: exit 2" "$(chk --need-witness):$(said 'needs --check --need-action' "$tmp/chk.err")" "2:1"
rm -rf "$tmp/state"
mk TICKET_B "unrelated thing" link
check "need-witness keeps exit 4" "$(chk --need-action new --title 'unrelated thing' --need-witness)" 4
mk TICKET_A "alpha browse crash" new
check "need-witness keeps exit 5" "$(chk --need-action new --title 'zebra giraffe' --need-witness)" 5

[ "$fails" -eq 0 ] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
