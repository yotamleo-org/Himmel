#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C intentional in check() and the final assert
# Tests for scripts/cr/cr-thread-recorder.sh — every GitHub call is a gh shim
# (GH_CMD), never live. Fixture PRs carry CodeRabbit review threads; the
# recorder must turn each into one ledger row, once.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/cr-thread-recorder.sh"
FIXB="$HERE/../lib/fixtures/cr-body"
tmp="$(mktemp -d -t cr-rec-test.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
FIX="$tmp/fix"; mkdir -p "$FIX"
LEDGER="$tmp/ledger.jsonl"; : > "$LEDGER"
SHIM_LOG="$tmp/shim.log"; : > "$SHIM_LOG"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

cat > "$tmp/gh" <<'SHIM'
#!/usr/bin/env bash
echo "$* tok=${GH_TOKEN:-ambient}" >> "$SHIM_LOG"
num=""
for a in "$@"; do case "$a" in num=*) num="${a#num=}";; esac; done
case "$1 $2" in
  "repo view") echo "o/r"; exit 0 ;;
  "pr list") cat "$FIX/prs.txt"; exit 0 ;;
esac
case "$1:$2" in
  api:graphql) case " $* " in
      *" after=c1 "*) cat "$FIX/pr-$num-p2.json" ;;
      *" after="*) echo "shim: unexpected cursor in gh $*" >&2; exit 1 ;;
      *) cat "$FIX/pr-$num.json" ;;
    esac; exit 0 ;;
  api:repos/o/r/pulls/*/reviews) n="${2#repos/o/r/pulls/}"; n="${n%/reviews}"
    if [ -f "$FIX/reviews-$n.json" ]; then cat "$FIX/reviews-$n.json"; else echo '[]'; fi; exit 0 ;;
esac
echo "shim: unexpected gh $*" >&2; exit 1
SHIM
chmod +x "$tmp/gh"
cat > "$tmp/fakesleep" <<'SLP'
#!/usr/bin/env bash
echo "slept $1" >> "$SLEEPS"
SLP
chmod +x "$tmp/fakesleep"
SLEEPS="$tmp/sleeps"; : > "$SLEEPS"
unset GH_TOKEN GITHUB_TOKEN CR_RECORDER_GH_TOKENS GHQ_SCAN_FLOOR GH_BUDGET_FLOOR CR_RECORDER_MAX_WAIT CR_RECORDER_LIST_CAP
export GH_CMD="$tmp/gh" FIX SHIM_LOG SLEEPS CR_LEDGER="$LEDGER" CR_RECORDER_REPO="o/r" \
  CR_RECORDER_SLEEP_CMD="$tmp/fakesleep"

thread() {
  jq -n --arg id "$1" --argjson res "$2" --arg at "$3" --arg sha "$4" --argjson line "$5" \
        --arg who "$6" --arg title "$7" --arg body "${8:-}" --arg reply "${9:-rejected}" \
    '{author:{login:$who},createdAt:$at,originalCommit:{oid:$sha},
        body:(if $body != "" then $body else "_⚠️ Potential issue_ | _🟠 Major_\n\n**"+$title+"**\n\nbecause reasons." end)} as $root
     | (if $reply == "none" then []
        elif ($reply | startswith("followup:")) then [{author:{login:"dev"},body:("Follow-up: " + ($reply | ltrimstr("followup:")) + ".")}]
        elif $reply == "ghost" then [{author:null,body:"Rejected: gone."}]
        elif $reply == "appbot" then [{author:{__typename:"Bot",login:"some-app"},body:"Follow-up: ACME-1."}]
        elif $reply == "refollow" then [{author:{login:"dev"},body:"Follow-up: ACME-9."},{author:{login:"dev"},body:"Follow-up: ACME-10."}]
        elif $reply == "followreject" then [{author:{login:"dev"},body:"Follow-up: ACME-9."},{author:{login:"dev"},body:"Rejected: after all, not needed."}]
        elif $reply == "chatwin" then [{author:{login:"dev"},body:"thanks, looking"}]
        elif $reply == "followchat" then [{author:{login:"dev"},body:"Follow-up: ACME-9."},{author:{login:"dev"},body:"thanks all"}]
        elif $reply == "followfixed" then [{author:{login:"dev"},body:"Follow-up: ACME-9."},{author:{login:"dev"},body:"Fixed at abc1234."}]
        elif $reply == "window" then [{author:{login:"github-actions[bot]"},body:"ok"}]
        elif $reply == "botchat" then [{author:{login:"coderabbitai"},body:"Noted."},{author:{login:"github-actions[bot]"},body:"ok"}]
        else [{author:{login:"dev"},body:"Rejected: not needed."}] end) as $rep
     | {id:$id,isResolved:$res,isOutdated:false,path:"a.sh",line:$line,originalLine:$line,
      resolvedBy:(if $res then {login:"dev"} else null end),
      comments:{nodes:[$root]},
      lastComments:{totalCount:(if ($reply == "window" or $reply == "chatwin") then 40 else (1 + ($rep | length)) end),nodes:([$root | {author,body}] + $rep)}}'
}
mkpr() {
  local num="$1" br="$2" st="$3" rem="$4" rst="$5"; shift 5
  printf '%s\n' "$@" | jq -s --arg n "$num" 'map(.id = $n + ":" + .id)' > "$FIX/nodes.tmp"
  jq -n --argjson num "$num" --arg br "$br" --arg st "$st" --argjson rem "$rem" --arg rst "$rst" --slurpfile nodes "$FIX/nodes.tmp" \
    '$nodes[0] as $nodes | {data:{rateLimit:{cost:1,remaining:$rem,resetAt:$rst},
       repository:{pullRequest:{number:$num,state:$st,mergedAt:"2026-10-20T10:00:00Z",headRefName:$br,headRefOid:"1111111111111111111111111111111111111111",
         commits:{nodes:[{commit:{committedDate:"2026-10-20T09:00:00Z"}}]},
         reviewThreads:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$nodes}}}}}' > "$FIX/pr-$num.json"
}
FAR="2030-01-01T00:00:00Z"
count_rows() { grep -c "\"pr\":$1," "$LEDGER" | tr -d ' '; }
verdict_of() { grep "\"thread_id\":\"$1:$2\"" "$LEDGER" | jq -r --argjson p "$1" 'select(.pr==$p)|.verdict'; }

T_FIXED="$(thread T1 true  2026-10-20T08:00:00Z 2222222222222222222222222222222222222222 10 coderabbitai 'Fix the thing')"
T_DISPR="$(thread T2 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 20 coderabbitai 'Rename the other thing')"
T_OPEN="$(thread T3 false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 30 coderabbitai 'Handle the empty case')"
T_HUMAN="$(thread T4 false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 40 someone 'A human remark')"

mkpr 12 feat/x12 MERGED 4000 "$FAR" "$T_FIXED" "$T_DISPR" "$T_OPEN" "$T_HUMAN"
jq -n --rawfile body "$FIXB/pr-777-outside-diff-blockquote.body.txt" \
  '[{id:1,user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"1111111111111111111111111111111111111111",submitted_at:"2026-10-20T09:50:00Z",body:$body}]' > "$FIX/reviews-12.json"
out="$(bash "$SUT" 12 2>&1)"; rc=$?
check "12: recorder exits 0" "$rc" "0"
check "12: three threads + one outside finding = 4 rows" "$(count_rows 12)" "4"
check "12: resolved after a later commit is fixed" "$(verdict_of 12 T1)" "fixed"
check "12: resolved with no later commit is disproved" "$(verdict_of 12 T2)" "disproved"
check "12: open at merge is unaddressed" "$(verdict_of 12 T3)" "unaddressed"
check "12: the human thread gets no row" "$(grep -c '"thread_id":"12:T4"' "$LEDGER" | tr -d ' ')" "0"
check "12: the outside-diff finding is a coderabbit-outside row" \
  "$(grep '"pr":12,' "$LEDGER" | jq -r 'select(.model=="coderabbit-outside")|.finding_id' )" "cr-od-39c3193c8945"
check "12: inline rows carry branch, head, model" \
  "$(grep '"thread_id":"12:T1"' "$LEDGER" | jq -r '[.branch,.head,.model,.kind]|join(" ")')" "feat/x12 2222222222222222222222222222222222222222 coderabbit finding"

before="$(wc -l < "$LEDGER" | tr -d ' ')"
out="$(bash "$SUT" 12 2>&1)"; rc=$?
check "12: the re-run exits 0" "$rc" "0"
check "12: the re-run reads the PR" "$(grep -c '^cr-thread-recorder: 1 PR(s) read' <<< "$out" | tr -d ' ')" "1"
check "12: a re-run adds no rows" "$(wc -l < "$LEDGER" | tr -d ' ')" "$before"

mkpr 13 feat/x13 MERGED 4000 "$FAR" "$T_FIXED" "$T_DISPR"
HAND='{"kind":"finding","ts":"2026-10-20T08:10:00Z","branch":"feat/x13","head":"2222222222222222222222222222222222222222","model":"coderabbit","finding_id":"cr-a-10","severity":"imp","file":"a.sh","line":10,"verdict":"fixed","artifact":"diff","perspective":"off","text":"Fix the thing"}'
echo "$HAND" >> "$LEDGER"
bash "$SUT" 13 >/dev/null 2>&1
check "13: the hand-written finding is matched, only the other thread is added" "$(count_rows 13)" "1"
check "13: the hand-written row is byte-identical" "$(grep -c -F "$HAND" "$LEDGER" | tr -d ' ')" "1"

mkpr 14 feat/x14 OPEN 4000 "$FAR" "$T_OPEN"
bash "$SUT" 14 >/dev/null 2>&1
check "14: an unmerged PR gets no rows" "$(count_rows 14)" "0"

printf '15\n' > "$FIX/prs.txt"
mkpr 15 feat/x15 MERGED 4000 "$FAR" "$T_OPEN"
bash "$SUT" --since 2026-09-04 >/dev/null 2>&1
check "15: --since records the listed merged PR" "$(count_rows 15)" "1"
: > "$SHIM_LOG"
bash "$SUT" --since 2026-09-04 --until 2026-10-01 >/dev/null 2>&1
check "15: --until bounds the search to a date range" "$(grep -c 'merged:2026-09-04\.\.2026-10-01' "$SHIM_LOG" | tr -d ' ')" "1"
printf '15\n16\n' > "$FIX/prs.txt"
out="$(CR_RECORDER_LIST_CAP=2 bash "$SUT" --since 2026-09-04 --until 2026-10-01 2>&1 >/dev/null)"
check "15: a list at the cap warns" "$(grep -c 'WARNING the search returned 2 PRs' <<< "$out" | tr -d ' ')" "1"
printf '15\n' > "$FIX/prs.txt"

S_NONE="$(thread S1 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 10 coderabbitai 'Silent resolve' '' none)"
S_BOT="$(thread S2 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 20 coderabbitai 'Bot chatter only' '' botchat)"
S_FOLLOW="$(thread S3 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 30 coderabbitai 'Backlogged' '' followup:ACME-9)"
S_REJECT="$(thread S4 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 40 coderabbitai 'Rejected with reason')"
S_LATE="$(thread S5 true  2026-10-20T08:00:00Z 2222222222222222222222222222222222222222 50 coderabbitai 'Silent but fixed later' '' none)"
S_GHOST="$(thread S6 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 60 coderabbitai 'Deleted replier' '' ghost)"
S_APP="$(thread S7 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 70 coderabbitai 'App replier' '' appbot)"
S_REFOLLOW="$(thread S8 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 80 coderabbitai 'Corrected follow-up' '' refollow)"
S_FOLLREJ="$(thread S9 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 90 coderabbitai 'Follow-up then rejected' '' followreject)"
S_WINDOW="$(thread S10 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 100 coderabbitai 'Reply outside the window' '' window)"
S_CHATWIN="$(thread S11 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 110 coderabbitai 'Chatter in a cut window' '' chatwin)"
S_FOLLCHAT="$(thread S12 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 120 coderabbitai 'Follow-up then chatter' '' followchat)"
S_FOLLFIX="$(thread S13 true  2026-10-20T09:30:00Z 2222222222222222222222222222222222222222 130 coderabbitai 'Follow-up then fixed claim' '' followfixed)"
mkpr 90 feat/x90 MERGED 4000 "$FAR" "$S_NONE" "$S_BOT" "$S_FOLLOW" "$S_REJECT" "$S_LATE" "$S_GHOST" "$S_APP" "$S_REFOLLOW" "$S_FOLLREJ" "$S_WINDOW" "$S_CHATWIN" "$S_FOLLCHAT" "$S_FOLLFIX"
rc90=0; bash "$SUT" 90 >/dev/null 2>&1 || rc90=$?
check "90: the recorder exits 0" "$rc90" 0
check "90: a silent resolve with no later commit is unaddressed, never disproved" "$(verdict_of 90 S1)" "unaddressed"
check "90: the silent row says it was a silent resolve" "$(grep '"thread_id":"90:S1"' "$LEDGER" | jq -r '.reason')" "thread resolved by dev with no reply and no later commit (silent resolve)"
check "90: the silent row carries no dismissed-unverified reason code" "$(grep '"thread_id":"90:S1"' "$LEDGER" | jq -r '.reason_code // "none"')" "none"
check "90: bot-only chatter is not a reply" "$(verdict_of 90 S2)" "unaddressed"
check "90: a follow-up reply is deferred to its ticket" "$(grep '"thread_id":"90:S3"' "$LEDGER" | jq -r '[.verdict,.deferred_to,.reason_code]|join(" ")')" "deferred ACME-9 scope-creep"
check "90: a reply from a deleted account is not a reply" "$(verdict_of 90 S6)" "unaddressed"
check "90: a typed-Bot reply is not a reply" "$(verdict_of 90 S7)" "unaddressed"
check "90: a later rejection overrides an earlier follow-up" "$(grep '"thread_id":"90:S9"' "$LEDGER" | jq -r '[.verdict,(.deferred_to // "none")]|join(" ")')" "disproved none"
check "90: a window that cannot prove silence records no unaddressed verdict" "$(grep '"thread_id":"90:S10"' "$LEDGER" | jq -r '[.verdict,(.reason | test("incomplete"))]|join(" ")')" " true"
check "90: a corrected follow-up records the newest ticket" "$(grep '"thread_id":"90:S8"' "$LEDGER" | jq -r '[.verdict,.deferred_to]|join(" ")')" "deferred ACME-10"
check "90: ordinary human chatter in a cut window proves no disposition" "$(grep '"thread_id":"90:S11"' "$LEDGER" | jq -r '[.verdict,(.reason | test("incomplete"))]|join(" ")')" " true"
check "90: chatter after a follow-up keeps the follow-up" "$(grep '"thread_id":"90:S12"' "$LEDGER" | jq -r '[.verdict,.deferred_to]|join(" ")')" "deferred ACME-9"
check "90: a fixed claim after a follow-up stays disproved" "$(grep '"thread_id":"90:S13"' "$LEDGER" | jq -r '[.verdict,.reason_code]|join(" ")')" "disproved dismissed-unverified"
check "90: the fixed-claim row says no later commit backs the claim" "$(grep '"thread_id":"90:S13"' "$LEDGER" | jq -r '.reason | test("claims a fix")')" "true"
check "90 control: a rejected reply keeps disproved" "$(grep '"thread_id":"90:S4"' "$LEDGER" | jq -r '[.verdict,.reason_code]|join(" ")')" "disproved dismissed-unverified"
check "90 control: a silent resolve after a later commit stays fixed" "$(verdict_of 90 S5)" "fixed"

mkpr 16 feat/x16 MERGED 5 "$FAR" "$T_OPEN"
mkpr 17 feat/x17 MERGED 4000 "$FAR" "$T_OPEN"
: > "$SHIM_LOG"
out="$(CR_RECORDER_GH_TOKENS="tokB-secret" bash "$SUT" 16 17 2>&1)"
check "16-17: both PRs recorded" "$(( $(count_rows 16) + $(count_rows 17) ))" "2"
check "17: the second PR was read with the rotated token" "$(grep -c 'num=17 .*tok=tokB-secret' "$SHIM_LOG" | tr -d ' ')" "1"
check "16: the first PR was read with the ambient auth" "$(grep -c 'num=16 .*tok=ambient' "$SHIM_LOG" | tr -d ' ')" "1"
check "no token value reaches the output" "$(grep -c 'tokB-secret' <<< "$out" | tr -d ' ')" "0"

mkpr 116 feat/x116 MERGED 400 "$FAR" "$T_OPEN"
mkpr 117 feat/x117 MERGED 4000 "$FAR" "$T_OPEN"
floor_tok() { : > "$SHIM_LOG"; env "$@" CR_RECORDER_GH_TOKENS="tokB-secret" bash "$SUT" 116 117 >/dev/null 2>&1 || echo "recorder rc=$?"; sed -n 's/.*num=117 .*tok=//p' "$SHIM_LOG"; }
check "116-117: a token at 400 is parked under the shared GraphQL floor (500)" "$(floor_tok A=1)" "tokB-secret"
check "116-117: GH_BUDGET_FLOOR moves that floor" "$(floor_tok GH_BUDGET_FLOOR=300)" "ambient"

soon="$(date -u -d '+30 seconds' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -v+30S +%Y-%m-%dT%H:%M:%SZ)"
mkpr 18 feat/x18 MERGED 5 "$soon" "$T_OPEN"
mkpr 19 feat/x19 MERGED 4000 "$FAR" "$T_OPEN"
: > "$SLEEPS"
bash "$SUT" 18 19 >/dev/null 2>&1
check "18-19: the run slept for the reset" "$(grep -c '^slept' "$SLEEPS" | tr -d ' ')" "1"
check "19: recorded after the wait" "$(count_rows 19)" "1"

mkpr 20 feat/x20 MERGED 4000 "$FAR" "$(thread T9 false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 90 coderabbitai-example 'A lookalike remark')"
bash "$SUT" 20 >/dev/null 2>&1
check "20: a lookalike bot login gets no row" "$(count_rows 20)" "0"

mkpr 21 feat/x21 MERGED 4000 "$FAR" "$T_OPEN"
jq -n '[{id:1,user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"1111111111111111111111111111111111111111",submitted_at:"2026-10-20T09:50:00Z",
  body:"> **⚠️ Outside diff range comments (2)**\n\nnothing parseable here\n"}]' > "$FIX/reviews-21.json"
bash "$SUT" 21 >/dev/null 2>&1; rc=$?
check "21: an unparseable outside-diff list exits 3" "$rc" "3"

mkpr 26 feat/x26 MERGED 4000 "$FAR" "$T_OPEN"
jq -n --rawfile body "$FIXB/pr-4269-followup-comments.body.txt" \
  '[{id:1,user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"1111111111111111111111111111111111111111",submitted_at:"2026-10-20T09:50:00Z",body:$body}]' > "$FIX/reviews-26.json"
bash "$SUT" 26 >/dev/null 2>&1; rc=$?
check "26: a Follow-up Comments review exits 0" "$rc" "0"
check "26: the Follow-up finding is a coderabbit-outside row" \
  "$(grep '"pr":26,' "$LEDGER" | jq -r 'select(.model=="coderabbit-outside")|[.finding_id,.severity,.file,.line]|join(" ")')" \
  "cr-od-4bf4bd0d34fe sug scripts/guardrails/test-guardrail-posix-paths.sh 18-35"

REAL_BODY="$(printf '_⚠️ Potential issue_ | _🟡 Minor_\n\n**<picture><img alt="Minor" src="x"/></picture> Minor** · **Stability & Availability** · **Quick win**\n\n**Select the finding title, not the header.**\n\nbecause reasons.')"
mkpr 22 feat/x22 MERGED 4000 "$FAR" "$(thread T22 false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 50 coderabbitai 'unused' "$REAL_BODY")"
bash "$SUT" 22 >/dev/null 2>&1; rc=$?
check "22: recorder exits 0" "$rc" "0"
check "22: the stored text is the finding title, not the severity header" \
  "$(grep '"thread_id":"22:T22"' "$LEDGER" | jq -r '.text')" "Select the finding title, not the header."
# shellcheck disable=SC2016  # literal backticks in the comment body
STAR_BODY="$(printf '_⚠️ Potential issue_ | _🟡 Minor_\n\n**<picture><img alt="Minor" src="x"/></picture> Minor** · **Stability & Availability** · **Quick win**\n\n**Handle `*.sh` files**\n\n**Proposed fix:**\n\nbecause reasons.')"
mkpr 23 feat/x23 MERGED 4000 "$FAR" "$(thread T23 false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 50 coderabbitai 'unused' "$STAR_BODY")"
bash "$SUT" 23 >/dev/null 2>&1; rc=$?
check "23: recorder exits 0" "$rc" "0"
# shellcheck disable=SC2016  # literal backticks in the expected title
check "23: a title with an asterisk inside is kept whole" \
  "$(grep '"thread_id":"23:T23"' "$LEDGER" | jq -r '.text')" 'Handle `*.sh` files'

BODY5K="$(head -c 5000 /dev/zero | tr '\0' 'x')"
pg2=(); for i in $(seq 1 40); do
  pg2+=("$(thread "B$i" false 2026-10-20T08:30:00Z 2222222222222222222222222222222222222222 $((100 + i)) coderabbitai t "$BODY5K")"); done
mkpr 25 feat/x24 MERGED 4000 "$FAR" "${pg2[@]}"
jq -c '.data.repository.pullRequest.number = 24' "$FIX/pr-25.json" > "$FIX/pr-24-p2.json"
mkpr 24 feat/x24 MERGED 4000 "$FAR" "$T_OPEN"
jq -c '.data.repository.pullRequest.reviewThreads.pageInfo = {hasNextPage:true,endCursor:"c1"}' "$FIX/pr-24.json" > "$FIX/pr-24.n" && mv "$FIX/pr-24.n" "$FIX/pr-24.json"
bash "$SUT" 24 >/dev/null 2>&1; rc=$?
check "24: a 200 KB second page of threads is recorded, the run exits 0" "$rc" "0"
check "24: both pages are recorded (1 + 40 rows)" "$(count_rows 24)" "41"

mkdir "$tmp/ro"; : > "$tmp/ro/ledger.jsonl"; mkdir "$tmp/ro/ledger.jsonl.lock"
out="$(CR_LEDGER="$tmp/ro/ledger.jsonl" bash "$SUT" 12 2>&1)"; rc=$?
check "ledger append blocked by a held lock path: the run exits 3" "$rc" "3"
check "ledger append blocked by a held lock path: the PR is not counted as read" "$(grep -c '^cr-thread-recorder: 1 PR(s) read' <<< "$out" | tr -d ' ')" "0"


SHA2=2222222222222222222222222222222222222222
PRE=2020-06-01T10:00:00Z; POST=2099-06-01T10:00:00Z
MINOR_BODY="$(printf '_⚠️ Potential issue_ | _🟡 Minor_\n\n**Rename the helper**\n\nbecause reasons.')"
TRIV_BODY="$(printf '_⚠️ Potential issue_ | _🔵 Trivial_\n\n**Trim the comment**\n\nbecause reasons.')"
PLAIN_BODY="$(printf '**A remark with no severity word**\n\nbecause reasons.')"
field_of() { grep "\"thread_id\":\"$1:$2\"" "$LEDGER" | jq -r --argjson p "$1" "select(.pr==\$p)|$3"; }

check "CRO7 --parity-since prints one ISO date" "$(bash "$SUT" --parity-since | grep -cE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | tr -d ' ')" "1"

mkpr 30 feat/x30 OPEN 4000 "$FAR" "$(thread T1 false $POST $SHA2 10 coderabbitai 'Fix the thing')" \
  "$(thread T2 false $POST $SHA2 20 coderabbitai x "$TRIV_BODY")"
out="$(bash "$SUT" --open --pr 30 2>&1)"; rc=$?
check "CRO1 open mode exits 0" "$rc" "0"
check "CRO1 a Major and a Trivial post-rollout thread write two rows" "$(count_rows 30)" "2"
check "CRO1 Major is imp, at originalCommit, empty verdict" "$(field_of 30 T1 '[.severity,.head,(.verdict//"")]|join(" ")')" "imp $SHA2 "
check "CRO1 Trivial is sug, empty verdict" "$(field_of 30 T2 '[.severity,(.verdict//"")]|join(" ")')" "sug "
before="$(wc -l < "$LEDGER" | tr -d ' ')"
bash "$SUT" --open --pr 30 >/dev/null 2>&1; rc=$?
check "CRO2 a second open run exits 0" "$rc" "0"
check "CRO2 a second open run writes nothing" "$(wc -l < "$LEDGER" | tr -d ' ')" "$before"

mkpr 31 feat/x31 OPEN 4000 "$FAR" "$(thread T1 false $POST $SHA2 10 coderabbitai x "$PLAIN_BODY")"
bash "$SUT" --open --pr 31 >/dev/null 2>&1
check "CRO3 a thread with no severity word maps to imp" "$(field_of 31 T1 .severity)" "imp"

mkpr 32 feat/x32 OPEN 4000 "$FAR" "$(thread T1 true $POST $SHA2 10 coderabbitai x "$MINOR_BODY")"
bash "$SUT" --open --pr 32 >/dev/null 2>&1
check "CRO5 an already-resolved post-rollout thread gets a row with an empty verdict" "$(field_of 32 T1 '[.severity,(.verdict//"")]|join(" ")')" "sug "
mkpr 33 feat/x33 MERGED 4000 "$FAR" "$(thread T1 true 2026-10-20T08:00:00Z $SHA2 10 coderabbitai x "$MINOR_BODY")"
bash "$SUT" 33 >/dev/null 2>&1
check "CRO5 the same body gets the same severity in merged mode" "$(field_of 33 T1 .severity)" "sug"

mkpr 34 feat/x34 OPEN 4000 "$FAR" "$(thread OLD true $PRE $SHA2 10 coderabbitai 'An old thread')" \
  "$(thread NEW true $POST $SHA2 20 coderabbitai 'A new thread')"
bash "$SUT" --open --pr 34 >/dev/null 2>&1
check "CRO7 only the post-rollout thread gets a row" "$(count_rows 34)" "1"
check "CRO7 the row is the 2099 thread" "$(field_of 34 NEW .severity)" "imp"

mkpr 35 feat/x35 OPEN 4000 "$FAR" "$(thread T1 false $POST $SHA2 10 coderabbitai 'Fix the thing')"
echo '{"kind":"finding","ts":"2026-12-09T08:10:00Z","branch":"feat/x35","head":"'"$SHA2"'","model":"coderabbit","finding_id":"cr-a-10","severity":"imp","file":"a.sh","line":10,"verdict":"fixed","artifact":"diff","perspective":"off","text":"Fix the thing"}' >> "$LEDGER"
bash "$SUT" --open --pr 35 >/dev/null 2>&1
check "CRO8 a hand-written row on file plus title does not stop the thread_id row" "$(count_rows 35)" "1"

mkpr 36 feat/x36 MERGED 4000 "$FAR" \
  "$(thread T1 true 2026-10-20T08:00:00Z $SHA2 10 coderabbitai x "$MINOR_BODY")" \
  "$(thread T2 true 2026-10-20T08:00:00Z $SHA2 20 coderabbitai 'Fix the first')" \
  "$(thread T3 true 2026-10-20T08:00:00Z $SHA2 30 coderabbitai 'Fix the second')" \
  "$(thread T4 true 2026-10-20T09:30:00Z $SHA2 40 coderabbitai 'Dismissed')"
bash "$SUT" 36 >/dev/null 2>&1; rc=$?
check "CRO9 the batch exits 0" "$rc" "0"
check "CRO9 no thread is dropped" "$(count_rows 36)" "4"
check "CRO6 a Minor resolved after a later commit has an empty verdict" "$(field_of 36 T1 '(.verdict//"")')" ""
check "CRO6 and the Suggestion-alone reason" "$(field_of 36 T1 .reason)" "resolved after a later commit, Suggestion alone"
check "CRO9 both Major threads are fixed" "$(field_of 36 T2 .verdict) $(field_of 36 T3 .verdict)" "fixed fixed"
check "CRO6 resolved with no later commit is disproved" "$(field_of 36 T4 '[.verdict,.reason_code]|join(" ")')" "disproved dismissed-unverified"

CRM="$tmp/crm"; mkdir -p "$CRM"
(
  cd "$CRM" && git init -q -b main . && git config user.email t@t.t && git config user.name t &&
  echo hi > f.txt && git add f.txt && git commit -qm base && git checkout -qb feat/x &&
  echo more >> f.txt && echo ':' > g.sh && git add g.sh && git commit -qam work
) >/dev/null 2>&1
CRM_H="$(git -C "$CRM" rev-parse HEAD)"
mkdir -p "$CRM/scripts/cr" "$CRM/scripts/lib" "$CRM/scripts/lint" "$CRM/home/.config/himmel"
mkdir -p "$CRM/scripts/handover" && cp "$HERE/../handover/blast-scope.cjs" "$HERE/../handover/claude-floor.mjs" "$CRM/scripts/handover/"
for f in clear-review-marker.sh ledger-append.sh anchor-handoff.sh review-round.sh ledger-amend-auth.js; do
  cp "$HERE/$f" "$CRM/scripts/cr/$f"
done
for f in station-id.cjs policy-home.cjs chokepoint-seam-guard.sh shared-branch-lock.sh prim.sh review-default-base.sh timeout-bin.sh merge-block-alert.sh; do
  cp "$HERE/../lib/$f" "$CRM/scripts/lib/$f"
done
cp "$HERE/../lint/check-history-comments.sh" "$HERE/../lint/ticket-refs.awk" "$HERE/../lint/ticket-ref-allow.tsv" "$CRM/scripts/lint/"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$CRM/home/.config/himmel/go-hmac.key"
CRM_LED="$CRM/.git/cr-critic-scores.jsonl"
printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$CRM_H" > "$CRM_LED"
mkpr 40 feat/x OPEN 4000 "$FAR" "$(thread OLD true $PRE "$CRM_H" 10 coderabbitai 'An old thread')" "$(thread NEW true $POST "$CRM_H" 20 coderabbitai 'A new thread')"
CR_LEDGER="$CRM_LED" bash "$SUT" --open --pr 40 >/dev/null 2>&1
CRM_ID="$(grep '"thread_id":"40:NEW"' "$CRM_LED" | jq -r .finding_id)"
check "CRM1 open mode wrote one row, for the 2099 thread" "$(grep -c '"source":"cr-thread-recorder"' "$CRM_LED" | tr -d ' ')" "1"
crm_check() { (cd "$CRM" && env HOME="$CRM/home" HIMMEL_REPO="$CRM" bash "$CRM/scripts/cr/clear-review-marker.sh" --check-findings --tip "$1" feat/x 2>&1); }
crm_out="$(crm_check "$CRM_H")"; crm_rc=$?
check "CRM1 the marker check is held by the open-mode row" "$([ "$crm_rc" -ne 0 ] && echo held)" "held"
check "CRM1 and it names the 2099 row" "$(grep -c -F "$CRM_ID" <<< "$crm_out" | tr -d ' ')" "1"
git -C "$CRM" commit -q --allow-empty -m "the fix"
CRM_H2="$(git -C "$CRM" rev-parse HEAD)"
printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$CRM_H2" >> "$CRM_LED"
crm_out="$(crm_check "$CRM_H2")"; crm_rc=$?
check "CRM1 after the fix commit, the unanswered row still holds the marker" "$([ "$crm_rc" -ne 0 ] && echo held)" "held"
(cd "$CRM" && env HOME="$CRM/home" CR_LEDGER="$CRM_LED" bash "$CRM/scripts/cr/ledger-append.sh" amend --head "$CRM_H" --branch feat/x --id "$CRM_ID" --set verdict=fixed --reason "fixed in $CRM_H2") >/dev/null 2>&1
check "CRM1 the amend is signed" "$(grep -c '"amend_mac"' "$CRM_LED" | tr -d ' ')" "1"
crm_out="$(crm_check "$CRM_H2")"; crm_rc=$?
check "CRM1 a signed fixed amend on that row clears it" "$crm_rc" "0"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
