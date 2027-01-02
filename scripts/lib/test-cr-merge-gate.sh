#!/usr/bin/env bash
# Tests for scripts/lib/review-merge-gate.sh. Hermetic: gh is stubbed.
set -uo pipefail

unset ARMAUTOMERGE CR_MERGE_GATE_OK HIMMEL_REPO

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export GH_READ_ENV_ROOT="$HOME" GH_READ_QUIET=1

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_STUB_LOG:?}"
case "${GH_STUB_MODE:?}" in
  error) exit 1 ;;
esac
# CodeRabbit's review-FRESHNESS query — a SEPARATE GraphQL query
# from the reviewThreads one below (both are `gh api graphql`), so this is
# intercepted on QUERY TEXT, before the "$1 $2" dispatch (which would
# otherwise route every graphql call through the reviewThreads fixtures keyed
# on GH_STUB_MODE). Driven by GH_STUB_FRESHNESS, default 'fresh' (anchored to
# abc123, this suite's head) so every UNRELATED case below is unaffected —
# same "default keeps old assertions" convention coderabbit-body-findings.sh's tests
# use for the reviews REST endpoint.
#
# Every BOT node carries a non-empty `body` and a non-zero `comments.totalCount`
# on purpose: taught the reader to DROP empty review shells
# (`chat.auto_reply` and incremental passes mint COMMENTED objects with neither),
# so a bodyless fixture classifies as `none` no matter which oid it names. That
# is what silently disarmed the `fresh`/`stale` fixtures here — the stale-anchor
# BLOCK stopped firing and the suite went red.
case "$*" in
  *"reviews(last:"*)
    case "${GH_STUB_FRESHNESS:-fresh}" in
      fresh)   echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"abc123"},"state":"COMMENTED","body":"looks fine","comments":{"totalCount":1}}]}}}}}' ;;
      stale)   echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"shaOLD"},"state":"COMMENTED","body":"found something earlier","comments":{"totalCount":2}}]}}}}}' ;;
      none)    echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"human","__typename":"User"},"commit":{"oid":"abc123"},"state":"COMMENTED","body":"a human review","comments":{"totalCount":1}}]}}}}}' ;;
      paged)   echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":150,"nodes":[]}}}}}' ;;
      fail)    echo "reviews boom" >&2; exit 1 ;;
    esac
    exit 0 ;;
esac
# The commit read (no /statuses suffix) the rate-limit reader uses to date the
# head; GH_STUB_COMMIT_DATE moves it past the fixture's comments.
case "$1 $2" in
  "api repos/o/r/commits/"*)
    case "$2" in
      */statuses*) ;;
      */check-runs*) [ "$GH_STUB_MODE" = api-error ] && exit 1
         echo '{"check_runs":[]}'
         exit 0 ;;
      *) [ "$GH_STUB_MODE" = api-error ] && exit 1
         printf '{"sha":"%s","commit":{"committer":{"date":"%s"}}}\n' "${GH_STUB_HEAD:-abc123}" "${GH_STUB_COMMIT_DATE:-2026-10-19T19:30:00Z}"
         exit 0 ;;
    esac ;;
esac
case "$1 $2" in
  "pr view")
    # A malformed --repo value (quotes survived tokenization) is what real gh
    # REJECTS — reproduce that so the malformed-repo case exercises the actual
    # rc=3 re-anchor path instead of an incidental success (coderabbit-10).
    case "$*" in *'"'*) exit 1 ;; esac
    # api-error mode: pr view SUCCEEDS, later api calls fail (distinguishes
    # rc=3 selector-unresolvable from rc=0 downstream-API fail-open).
    # GH_STUB_HEAD lets a case pick a REAL 40-hex head: the
    # walkthrough reader only accepts a >=7-hex commit token, which this
    # suite's default 6-char "abc123" can never satisfy. Every other case
    # keeps the default, and the statuses arm below matches on the "abc123"
    # PREFIX so both spellings reach the same fixtures.
    # GH_STUB_BRANCH_RC: the branch-only read prints its JSON, then fails.
    # GH_STUB_AUTHOR: the PR author's login (a real PR 3861 read prints app/dependabot).
    case "$*" in *'--json headRefName'*) if [ -n "${GH_STUB_BRANCH_RC:-}" ]; then printf '{"headRefName":"%s","author":{"login":"%s"}}\n' "${GH_STUB_BRANCH:-feat/x}" "${GH_STUB_AUTHOR:-yotamleo}"; exit "$GH_STUB_BRANCH_RC"; fi ;; esac
    printf '{"number":42,"headRefOid":"%s","headRefName":"%s","author":{"login":"%s"},"baseRefOid":"%s","url":"https://github.com/o/r/pull/42"}\n' "${GH_STUB_HEAD:-abc123}" "${GH_STUB_BRANCH:-feat/x}" "${GH_STUB_AUTHOR:-yotamleo}" "${GH_STUB_BASE:-}" ;;
  "api graphql")
    case "$GH_STUB_MODE" in
      api-error) exit 1 ;;
      # pageInfo mirrors the real API: the gate's query requests it, so GitHub
      # always returns it (fixtures without it hit the
      # page-completeness BLOCK and mis-fail the allow cases).
      unresolved|cr-degraded-unresolved|cr-absent-unresolved) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
      other-author) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"someuser"}}]}}]}}}}}' ;;
      followup|answered|silent|bot-only|bot-after-dev|fifth|sixth|other-opener|paged-followup|paged-clean|paged-error|paged-stuck)
        case "$GH_STUB_MODE" in
          silent) authors=coderabbitai ;;
          bot-only) authors=coderabbitai,some-app ;;
          bot-after-dev) authors=coderabbitai,dev,some-app ;;
          fifth) authors=coderabbitai,dev,app,app,app,app ;;
          sixth) authors=coderabbitai,dev,app,app,app,app,app ;;
          answered|paged-clean) authors=coderabbitai,dev ;;
          other-opener) authors=dev,coderabbitai ;;
          *) authors='coderabbitai,dev,coderabbitai[bot]' ;;
        esac
        case "$GH_STUB_MODE $*" in
          paged-error*'endCursor=next'*) exit 1 ;;
          paged-clean*'endCursor=next'*|paged-followup*'endCursor=next'*) ;;
          paged-*)
            jq -nc '{data:{repository:{pullRequest:{reviewThreads:{
              pageInfo:{hasNextPage:true,endCursor:"next"},
              nodes:[range(6) | {isResolved:true,comments:{nodes:[{author:{login:"dev"}}]}}]}}}}}'
            exit 0 ;;
        esac
        jq -nc --arg authors "$authors" '
          ($authors | split(",") | map({author:{login:., __typename:(if . == "dev" then "User" else "Bot" end)}})) as $comments
          | {data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false},
            nodes:[{id:"PRRT_7",path:"src/a.sh",line:17,isResolved:true,
            comments:{nodes:[$comments[0]]},
            lastComments:{totalCount:($comments|length),nodes:$comments[-5:]}}]}}}}}' ;;
      paged) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":true},"nodes":[{"isResolved":true,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
      *) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":true,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
    esac ;;
  # CodeRabbit publishes a commit STATUS, never a check-run.
  # These fixtures previously mocked it as a check-run, which is why the suite
  # stayed green over a gate that could not fire: nothing in production ever
  # matched `select(.name=="CodeRabbit")` on .check_runs. Shape below is copied
  # from a live /statuses response (newest-first; creator.id 136622811 =
  # coderabbitai[bot]).
  "api repos/o/r/commits/abc123"*|"api repos/o/r/commits/${GH_STUB_HEAD:-abc123}"*)
    case "$GH_STUB_MODE" in
      api-error) exit 1 ;;
      # the status read DEGRADES while threads/body stay clean —
      # the fail-open half of the zero-PR-wide-reviews composition. Distinct
      # from cr-degraded-unresolved, which also carries blocking thread
      # evidence and would mask the fail-open with a legitimate block.
      cr-degraded-clean) echo "statuses boom" >&2; exit 1 ;;
      status-quota-pause) echo 'QUOTA-PAUSE github core nothing-was-judged' >&2; exit 75 ;;
      # The verdict query flakes (a real 503 was observed live on this endpoint)
      # WHILE a coderabbit thread sits unresolved. The degraded verdict must not
      # short-circuit past that evidence (codex-1).
      cr-degraded-unresolved) echo "statuses boom" >&2; exit 1 ;;
      inflight) echo '[{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:08:46Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      cr-absent|cr-absent-unresolved) echo '[]' ;;
      # what a repo with automatic reviews DISABLED posts on every
      # untriggered PR — state=success, refusal only in .description. Reading
      # .state alone made a declined review identical to a clean one, and this
      # gate's case statement had no catch-all, so the unhandled state fell
      # straight through to the merge path: fail-open by omission.
      cr-skipped) echo '[{"context":"CodeRabbit","state":"success","description":"Review skipped: automatic reviews are disabled","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # Positive control: same state, a real review — must still ALLOW, so the
      # block above cannot be satisfied by breaking `success` wholesale.
      cr-completed) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # the false-positive guard must exist in BOTH gate suites.
      # check-ci and cr-merge-gate consume the same reader, so a loosened skip
      # regex would be caught by only one of them — and the merge gate is the one
      # that actually stops a merge. A completed review whose wording merely
      # CONTAINS skip-ish words must not block.
      cr-nearmiss) echo '[{"context":"CodeRabbit","state":"success","description":"No review changes requested","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      cr-failure) echo '[{"context":"CodeRabbit","state":"failure","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # the rate-limit decline — same skipped-state projection as
      # cr-skipped. It was the ONE wording a clean critic panel could carry
      # until this gate got check-ci.sh's every-skip-wording parity.
      cr-ratelimited) echo '[{"context":"CodeRabbit","state":"success","description":"Review rate limited","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # a THIRD skip wording, matching neither the rate-limit nor
      # the automatic-reviews-disabled label arm ("review disabled" is its own
      # _CRS_SKIP_RE alternative). Pins the contract as "every skip-classified
      # description is panel-carriable" rather than "these two are" — the exact
      # over-narrowing this ticket exists to undo. A future CodeRabbit skip
      # phrasing lands here, and must behave like the enumerated ones.
      cr-skipped-other) echo '[{"context":"CodeRabbit","state":"success","description":"Review disabled for this repository","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # An impostor: right context + right login, WRONG creator.id. The whole
      # point of the identity match — display names are spoofable,
      # the bot's user id is not.
      cr-spoofed) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":999999,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # Superseded pending: newest-first, so the success at the head wins.
      cr-superseded) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}},{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:08:46Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      # A FULL page (100) of unrelated statuses and no CodeRabbit among them —
      # its verdict may be on page two, so this is indeterminate, NOT absent
      # (coderabbit-2). Must block rather than degrade (a degrade fails open).
      cr-paged) jq -nc '[range(100) | {context: "ci/ctx\(.)", state: "success", created_at: "2026-07-16T19:10:05Z", creator: {id: 1, login: "ci", type: "Bot"}}]' ;;
      # 100 unrelated statuses but CodeRabbit IS on the page: newest-first means
      # a match on page one is the newest by construction — no paging needed.
      cr-paged-found) jq -nc '[{context: "CodeRabbit", state: "success", description: "Review completed", created_at: "2026-07-16T19:10:05Z", creator: {id: 136622811, login: "coderabbitai[bot]", type: "Bot"}}] + [range(99) | {context: "ci/ctx\(.)", state: "success", created_at: "2026-07-16T19:09:00Z", creator: {id: 1, login: "ci", type: "Bot"}}]' ;;
      *) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
    esac ;;
  # CodeRabbit's review-BODY findings — a separate
  # endpoint from the commit status above. Default '[]' (no review posted
  # yet at this head) keeps every UNRELATED test case above reaching this
  # point rc-0/all-zero, so their assertions stay exactly as they were before
  # this gate existed.
  "api repos/o/r/pulls/42") echo '{"created_at":"2026-07-16T19:00:00Z"}' ;;
  "api repos/o/r/pulls/42/reviews"*)
    case "$GH_STUB_MODE" in
      body-outside) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"abc123","body":"Outside diff range comments (2)"}]' ;;
      body-nitpick) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"abc123","body":"Nitpick comments (1)"}]' ;;
      body-drift)   echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"abc123","body":"Outside diff range comments were noted but the count did not survive a format change"}]' ;;
      # a REAL captured review body (fixture file) at the head.
      body-file)    jq -n --rawfile b "$GH_STUB_BODY_FILE" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"abc123",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b}]' ;;
      # a REAL captured review body at a PRIOR head (shaOLD, not
      # abc123) — the governing-prior-head branch reads this via
      # cr_body_outside_findings called with head=shaOLD.
      body-a2-file) jq -n --rawfile b "$GH_STUB_BODY_FILE" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b}]' ;;
      # TWO prior heads, each carrying its own REAL captured review
      # body — shaOLD (older, GH_STUB_BODY_FILE) and shaOLD2 (newer,
      # GH_STUB_BODY_FILE2); nothing at abc123.
      body-a3-file) jq -n --rawfile b "$GH_STUB_BODY_FILE" --rawfile c "$GH_STUB_BODY_FILE2" '[{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD",submitted_at:"2026-07-16T19:10:00Z",id:1,body:$b},{user:{id:136622811,login:"coderabbitai[bot]"},commit_id:"shaOLD2",submitted_at:"2026-07-16T19:20:00Z",id:2,body:$c}]' ;;
      # Same shape, unparseable: a header count with no per-finding items —
      # format drift, at the prior head.
      body-a2-drift) echo '[{"user":{"id":136622811,"login":"coderabbitai[bot]"},"commit_id":"shaOLD","body":"Outside diff range comments (2)"}]' ;;
      body-error)   exit 1 ;;
      body-quota-pause) echo 'QUOTA-PAUSE github core nothing-was-judged' >&2; exit 75 ;;
      *)            echo '[]' ;;
    esac ;;
  # CodeRabbit's WALKTHROUGH issue comment — its second delivery
  # channel, the one a CLEAN pass uses when it mints no review object at all.
  # Default 'none' (an empty comment list) leaves every unrelated case exactly
  # as it was; only the zero-PR-wide-reviews arm reads it.
  "api repos/o/r/issues/42/comments"*)
    # the real #3215 "Rate Limit Exceeded" reply to our trigger comment.
    if [ -n "${GH_STUB_COMMENTS_FILE:-}" ]; then cat "$GH_STUB_COMMENTS_FILE"; exit 0; fi
    case "${GH_STUB_WALKTHROUGH:-none}" in
      clean) echo '[{"user":{"login":"coderabbitai[bot]","type":"Bot"},"body":"<!-- This is an auto-generated comment: summarize by coderabbit.ai -->\nNo actionable comments were generated in the recent review.\n\nMerge Risk: Low - up to `abc123d`"}]' ;;
      *)     echo '[]' ;;
    esac ;;
  *) echo '{}' ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

# shellcheck disable=SC1091
. "$SCRIPT_DIR/review-merge-gate.sh"

pass=0; fail=0
mkdir -p "$TMP/repo"
git -C "$TMP/repo" init --quiet >/dev/null 2>&1
git -C "$TMP/repo" remote add origin https://github.com/o/r.git
git -C "$TMP/repo" config --local himmel.coderabbit true
mkdir -p "$TMP/repo/scripts/handover/chief-kit"
cd "$TMP/repo" || { echo "FATAL: cannot cd to the test repo"; exit 1; }

cat > "$TMP/critics.json" <<'JSON'
{"panel":[
 {"slug":"codex","model":"m","provider":"openai-codex","mode":"hard","required":true},
 {"slug":"claude","model":"m","provider":"claude-api","mode":"hard","required":false},
 {"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}
JSON
export CRITICS_BASE_JSON="$TMP/critics.json" CRITICS_LOCAL_JSON="$TMP/no-overlay.json"
unset CRITICS_JSON CR_PROFILE
LEDGER="$TMP/repo/.git/cr-critic-scores.jsonl"
av() {
  printf '{"kind":"avail","head":"%s","model":"%s","status":"%s","reason":"%s","detail":"%s"}' "$1" "$2" "$3" "${4:-}" "${5:-}"
}
CRIT_OK="$(av abc123 codex ok)
$(av abc123 claude ok)"
led() { printf '%s\n' "$@" > "$LEDGER" || { echo "FAIL led: cannot write the fixture ledger $LEDGER"; exit 1; }; }
led "$CRIT_OK"

if [ "${HIMMEL_1495_SELF:-0}" = "1" ]; then
    export GH_STUB_LOG="$TMP/armed-probe.log"; : > "$GH_STUB_LOG"
    export GH_STUB_MODE=unresolved
    probe_rc=0
    cr_merge_gate 42 o/r >/dev/null 2>&1 || probe_rc=$?
    [ "$probe_rc" = "2" ] || exit 1
    exit 0
fi

t() {
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_merge_gate 42 o/r >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}

GH_STUB_MODE=unresolved   t unresolved-cr-thread-blocks 2
GH_STUB_MODE=clean        t resolved-threads-allow 0
GH_STUB_MODE=other-author t other-author-unresolved-allows 0
GH_STUB_MODE=paged        t incomplete-page-blocks 2
GH_STUB_MODE=inflight      t cr-status-pending-allows 0
grep -q "^NOTE: CodeRabbit has not reviewed commit abc123 of PR #42: it does not answer" "$TMP/out-cr-status-pending-allows" || { echo "FAIL cr-status-pending NOTE missing"; fail=$((fail+1)); }
GH_STUB_MODE=cr-absent     t cr-status-absent-allows 0
grep -q "^NOTE: CodeRabbit has not reviewed" "$TMP/out-cr-status-absent-allows" || { echo "FAIL cr-status-absent NOTE missing"; fail=$((fail+1)); }
grep -q "^BLOCK:" "$TMP/out-cr-status-absent-allows" && { echo "FAIL cr-status-absent-allows unexpectedly BLOCKed"; fail=$((fail+1)); }
GH_STUB_MODE=cr-skipped    t cr-status-skipped-allows 0
GH_STUB_MODE=cr-completed  t cr-status-completed-allows 0
GH_STUB_MODE=cr-nearmiss   t cr-status-skipish-wording-allows 0
GH_STUB_MODE=cr-failure    t cr-status-failure-allows 0
GH_STUB_MODE=cr-spoofed    t cr-status-wrong-creator-id-allows 0
GH_STUB_MODE=cr-superseded t cr-status-superseded-pending-allows 0
GH_STUB_MODE=cr-paged       t cr-status-page-limit-allows 0
GH_STUB_MODE=cr-paged-found t cr-status-found-on-full-page-allows 0
GH_STUB_MODE=cr-ratelimited t cr-status-ratelimited-allows 0
grep -q "^NOTE: CodeRabbit has not reviewed commit abc123 of PR #42: its review limit is used up" "$TMP/out-cr-status-ratelimited-allows" || { echo "FAIL cr-status-ratelimited NOTE missing"; fail=$((fail+1)); }
grep -q "^BLOCK:" "$TMP/out-cr-status-ratelimited-allows" && { echo "FAIL cr-status-ratelimited-allows unexpectedly BLOCKed"; fail=$((fail+1)); }
GH_STUB_MODE=cr-skipped       t cr-status-autoreviews-disabled-allows 0
GH_STUB_MODE=cr-skipped-other t cr-status-other-skip-wording-allows 0

GH_STUB_MODE=unresolved t cr-order-probe 2
statuses_ln=$(grep -n 'commits/abc123/statuses' "$TMP/calls-cr-order-probe.log" | head -1 | cut -d: -f1)
graphql_ln=$(grep -n 'api graphql' "$TMP/calls-cr-order-probe.log" | head -1 | cut -d: -f1)
if [ -n "$statuses_ln" ] && { [ -z "$graphql_ln" ] || [ "$statuses_ln" -lt "$graphql_ln" ]; }; then
  pass=$((pass+1)); echo "ok   cr-verdict-read-before-threads"
else
  fail=$((fail+1)); echo "FAIL cr-verdict-read-before-threads (statuses@${statuses_ln:-none} graphql@${graphql_ln:-none})"
fi
GH_STUB_MODE=cr-absent-unresolved t cr-status-absent-with-unresolved-thread-still-blocks 2
grep -qi "unresolved" "$TMP/out-cr-status-absent-with-unresolved-thread-still-blocks" || { echo "FAIL absent+unresolved-thread block reason missing"; fail=$((fail+1)); }
GH_STUB_MODE=error        t gh-error-selector-unresolvable 3
GH_STUB_MODE=api-error    t downstream-api-error-fails-open 0
GH_STUB_MODE=cr-degraded-unresolved t degraded-verdict-still-blocks-on-threads 2

GH_STUB_MODE=unresolved CR_MERGE_GATE_OK=1 t bypass-env-allows 0
[ -s "$TMP/calls-bypass-env-allows.log" ] && { echo "FAIL bypass called gh"; fail=$((fail+1)); }
unset CR_MERGE_GATE_OK

GH_STUB_MODE=unresolved CR_PROFILE=none t cr-profile-none-allows 0
[ -s "$TMP/calls-cr-profile-none-allows.log" ] && { echo "FAIL profile-none called gh"; fail=$((fail+1)); }
unset CR_PROFILE

GH_STUB_MODE=unresolved CR_APP=0 t cr-app-absent-allows 0
grep -qE 'statuses|api graphql' "$TMP/calls-cr-app-absent-allows.log" && { echo "FAIL cr-app-absent made a CodeRabbit call"; fail=$((fail+1)); }
unset CR_APP

git -C "$TMP/repo" config --local --unset himmel.coderabbit
GH_STUB_MODE=unresolved t unarmed-repo-allows 0
grep -q "^NOTE: CodeRabbit: 1 unresolved .*does not hold a merge here" "$TMP/out-unarmed-repo-allows" || { echo "FAIL unarmed repo does not show CodeRabbit's finding"; fail=$((fail+1)); }
git -C "$TMP/repo" config --local himmel.coderabbit true

GH_STUB_LOG="$TMP/calls-foreign.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
foreign_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 other/thing >/dev/null 2>&1 || foreign_rc=$?
if [ "$foreign_rc" = 0 ]; then pass=$((pass+1)); echo "ok   foreign-repo-target-not-gated"
else fail=$((fail+1)); echo "FAIL foreign-repo-target-not-gated (rc=$foreign_rc want=0)"; fi
[ -s "$TMP/calls-foreign.log" ] && { echo "FAIL foreign target called gh"; fail=$((fail+1)); }

GH_STUB_LOG="$TMP/calls-malformed.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
malformed_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 '"o/r"' >/dev/null 2>&1 || malformed_rc=$?
if [ "$malformed_rc" = 3 ]; then pass=$((pass+1)); echo "ok   malformed-repo-value-reanchors-not-waved-through"
else fail=$((fail+1)); echo "FAIL malformed-repo-value-reanchors-not-waved-through (rc=$malformed_rc want=3)"; fi

for spelling in 'O/R' 'github.com/o/r' 'GitHub.com/O/r'; do
    GH_STUB_LOG="$TMP/calls-spell.log"; : > "$GH_STUB_LOG"
    export GH_STUB_LOG
    spell_rc=0
    GH_STUB_MODE=unresolved cr_merge_gate 42 "$spelling" >/dev/null 2>&1 || spell_rc=$?
    if [ "$spell_rc" = 2 ]; then pass=$((pass+1)); echo "ok   local-repo-spelling-still-gated ($spelling)"
    else fail=$((fail+1)); echo "FAIL local-repo-spelling-still-gated ($spelling) (rc=$spell_rc want=2)"; fi
done

GH_STUB_LOG="$TMP/calls-crosshost.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
crosshost_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 ghe.example.com/o/r >/dev/null 2>&1 || crosshost_rc=$?
if [ "$crosshost_rc" = 0 ]; then pass=$((pass+1)); echo "ok   cross-host-same-nwo-not-gated"
else fail=$((fail+1)); echo "FAIL cross-host-same-nwo-not-gated (rc=$crosshost_rc want=0)"; fi
[ -s "$TMP/calls-crosshost.log" ] && { echo "FAIL cross-host target called gh"; fail=$((fail+1)); }

mkdir -p "$TMP/sshrepo"
git -C "$TMP/sshrepo" init --quiet >/dev/null 2>&1
git -C "$TMP/sshrepo" remote add origin ssh://git@github.com/o/r.git
git -C "$TMP/sshrepo" config --local himmel.coderabbit true
GH_STUB_LOG="$TMP/calls-ssh.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
ssh_rc=0
( cd "$TMP/sshrepo" && GH_STUB_MODE=unresolved cr_merge_gate 42 o/r ) >/dev/null 2>&1 || ssh_rc=$?
if [ "$ssh_rc" = 2 ]; then pass=$((pass+1)); echo "ok   ssh-origin-identifies-local-repo (gated, not bypassed)"
else fail=$((fail+1)); echo "FAIL ssh-origin-identifies-local-repo (rc=$ssh_rc want=2)"; fi

mkdir -p "$TMP/sshportrepo"
git -C "$TMP/sshportrepo" init --quiet >/dev/null 2>&1
git -C "$TMP/sshportrepo" remote add origin ssh://git@ghe.example.com:2222/o/r.git
git -C "$TMP/sshportrepo" config --local himmel.coderabbit true
GH_STUB_LOG="$TMP/calls-sshport.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
sshport_rc=0
( cd "$TMP/sshportrepo" && GH_STUB_MODE=unresolved cr_merge_gate 42 ghe.example.com/o/r ) >/dev/null 2>&1 || sshport_rc=$?
if [ "$sshport_rc" = 2 ]; then pass=$((pass+1)); echo "ok   ssh-origin-with-port-identifies-local-repo (gated, not bypassed)"
else fail=$((fail+1)); echo "FAIL ssh-origin-with-port-identifies-local-repo (rc=$sshport_rc want=2)"; fi

mkdir -p "$TMP/httpsportrepo"
git -C "$TMP/httpsportrepo" init --quiet >/dev/null 2>&1
git -C "$TMP/httpsportrepo" remote add origin https://ghe.example.com:8443/o/r.git
git -C "$TMP/httpsportrepo" config --local himmel.coderabbit true
GH_STUB_LOG="$TMP/calls-httpsport.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
httpsport_rc=0
( cd "$TMP/httpsportrepo" && GH_STUB_MODE=unresolved cr_merge_gate 42 ghe.example.com/o/r ) >/dev/null 2>&1 || httpsport_rc=$?
if [ "$httpsport_rc" = 2 ]; then pass=$((pass+1)); echo "ok   https-origin-with-port-identifies-local-repo (gated, not bypassed)"
else fail=$((fail+1)); echo "FAIL https-origin-with-port-identifies-local-repo (rc=$httpsport_rc want=2)"; fi

GH_STUB_MODE=body-outside t body-outside-diff-blocks 2
GH_STUB_MODE=body-nitpick t body-nitpick-allows-with-note 0
GH_STUB_MODE=body-drift   t body-drift-canary-blocks 2
GH_STUB_MODE=body-error   t body-infra-error-fails-open 0
GH_STUB_MODE=body-quota-pause t body-quota-pause-blocks 2
grep -q "paused to save quota" "$TMP/out-body-quota-pause-blocks" || { echo "FAIL body-quota-pause reason missing"; fail=$((fail+1)); }
GH_STUB_MODE=status-quota-pause t status-quota-pause-blocks 2
grep -q "paused to save quota" "$TMP/out-status-quota-pause-blocks" || { echo "FAIL status-quota-pause reason missing"; fail=$((fail+1)); }

grep -qi "format drift\|cannot count" "$TMP/out-body-outside-diff-blocks" || { echo "FAIL body-outside block reason missing"; fail=$((fail+1)); }
grep -qi "nitpick=1" "$TMP/err-body-nitpick-allows-with-note" || { echo "FAIL body-nitpick ALLOW note missing on stderr"; fail=$((fail+1)); }
[ -s "$TMP/out-body-nitpick-allows-with-note" ] && { echo "FAIL body-nitpick note leaked onto stdout"; fail=$((fail+1)); }
grep -qi "format drift\|cannot count" "$TMP/out-body-drift-canary-blocks" || { echo "FAIL body-drift block reason missing"; fail=$((fail+1)); }
grep -qi "degraded" "$TMP/err-body-infra-error-fails-open" || { echo "FAIL body-infra degradation note missing"; fail=$((fail+1)); }

FIXD="$SCRIPT_DIR/fixtures/cr-body"
OD_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl"
OD_ROW='{"kind":"finding","ts":"2026-09-19T00:00:00Z","branch":"feat/x","head":"abc123","model":"coderabbit-outside","finding_id":"cr-od-39c3193c8945","severity":"sug","file":".pre-commit-config.yaml","line":459,"verdict":"deferred","artifact":"diff","perspective":"off","deferred_to":"ACME-9001","reason":"tracked separately"}'
od_ledger() { printf '%s\n' "$CRIT_OK" "$@" > "$OD_LEDGER"; }
od_variant() { printf '%s' "$OD_ROW" | jq -c "$1"; }
export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"

od_ledger
GH_STUB_MODE=body-file t od-undispositioned-blocks 2
grep -qi "outside-diff-range finding" "$TMP/out-od-undispositioned-blocks" || { echo "FAIL od-undispositioned block reason missing"; fail=$((fail+1)); }
grep -q "ledger-append.sh finding --branch <pr-branch>" "$TMP/out-od-undispositioned-blocks" || { echo "FAIL od-undispositioned hint missing --branch <pr-branch>"; fail=$((fail+1)); }
grep -q "cr-od-39c3193c8945" "$TMP/out-od-undispositioned-blocks" || { echo "FAIL od-undispositioned block does not list the finding id"; fail=$((fail+1)); }
grep -q ".pre-commit-config.yaml:459" "$TMP/out-od-undispositioned-blocks" || { echo "FAIL od-undispositioned block does not list file:line"; fail=$((fail+1)); }

od_ledger "$OD_ROW"
GH_STUB_MODE=body-file t od-dispositioned-allows 0
grep -qi "dispositioned=1" "$TMP/err-od-dispositioned-allows" || { echo "FAIL od-dispositioned ALLOW note missing on stderr"; fail=$((fail+1)); }
od_ledger "$(od_variant '.verdict="disproved" | del(.deferred_to)')"
GH_STUB_MODE=body-file t od-disproved-with-reason-allows 0

for v in \
    'od-different-line|.line=460' \
    'od-different-file|.file="other/file.yaml"' \
    'od-different-head|.head="zzz999"' \
    'od-empty-reason|.reason=""' \
    'od-deferred-no-ticket|del(.deferred_to)' \
    'od-verdict-fixed|.verdict="fixed"' \
    'od-different-id|.finding_id="cr-od-000000000000"'; do
    od_ledger "$(od_variant "${v#*|}")"
    GH_STUB_MODE=body-file t "${v%%|*}-blocks" 2
done

sed 's/Outside diff range comments (1)/Outside diff range comments (2)/' "$GH_STUB_BODY_FILE" > "$TMP/od-count2.txt"
od_ledger "$OD_ROW"
GH_STUB_BODY_FILE="$TMP/od-count2.txt" GH_STUB_MODE=body-file t od-header-count-mismatch-blocks 2
grep -qi "format drift\|cannot count" "$TMP/out-od-header-count-mismatch-blocks" || { echo "FAIL od-mismatch block reason missing"; fail=$((fail+1)); }

od_ledger
printf '%s\n' "$OD_ROW" > "$TMP/forged-ledger.jsonl"
CR_LEDGER="$TMP/forged-ledger.jsonl" GH_STUB_MODE=body-file t od-env-forged-ledger-ignored-blocks 2
od_ledger
export -n GH_STUB_BODY_FILE; unset GH_STUB_BODY_FILE

export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"

od_ledger
GH_STUB_MODE=body-a2-file t a2-prior-head-undispositioned-blocks 2
grep -qi "not dispositioned" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block reason missing 'not dispositioned'"; fail=$((fail+1)); }
grep -q "shaOLD" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block does not name the governing prior head"; fail=$((fail+1)); }
grep -q "cr-od-39c3193c8945" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block does not list the finding id"; fail=$((fail+1)); }

od_ledger "$(od_variant '.head="shaOLD"')"
GH_STUB_MODE=body-a2-file t a2-dispositioned-at-prior-head-allows 0
grep -qi "dispositioned=1" "$TMP/err-a2-dispositioned-at-prior-head-allows" || { echo "FAIL a2-dispositioned-at-prior-head ALLOW note missing on stderr"; fail=$((fail+1)); }

od_ledger "$(od_variant '.head="abc123"')"
GH_STUB_MODE=body-a2-file t a2-dispositioned-at-wrong-head-blocks 2

od_ledger
GH_STUB_MODE=body-a2-drift t a2-unparseable-prior-body-blocks 2
grep -qi "format drift" "$TMP/out-a2-unparseable-prior-body-blocks" || { echo "FAIL a2-unparseable-prior-body block reason missing 'format drift'"; fail=$((fail+1)); }

export GH_STUB_BODY_FILE2="$FIXD/pr-777-outside-the-diff-range.body.txt"
OD_A3_ROW_OLD=$(od_variant '.head="shaOLD"')
OD_A3_ROW_NEW=$(od_variant '.finding_id="cr-od-2b1a31ba0692" | .severity="imp" | .file="marketplace/plugins/himmel-ops/README.md" | .line="80-91" | .head="shaOLD2"')

od_ledger
GH_STUB_MODE=body-a3-file t a3-two-prior-heads-nothing-dispositioned-blocks 2
grep -q "cr-od-39c3193c8945" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not list the older head's finding"; fail=$((fail+1)); }
grep -q "cr-od-2b1a31ba0692" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not list the newer head's finding"; fail=$((fail+1)); }
grep -q "shaOLD2" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not name the newer prior head"; fail=$((fail+1)); }

od_ledger "$OD_A3_ROW_NEW"
GH_STUB_MODE=body-a3-file t a3-only-newer-prior-head-dispositioned-blocks 2
grep -q "cr-od-39c3193c8945" "$TMP/out-a3-only-newer-prior-head-dispositioned-blocks" || { echo "FAIL a3-only-newer block does not name the older head's undispositioned finding"; fail=$((fail+1)); }
grep -q "shaOLD" "$TMP/out-a3-only-newer-prior-head-dispositioned-blocks" || { echo "FAIL a3-only-newer block does not name the older prior head"; fail=$((fail+1)); }
grep -q "cr-od-2b1a31ba0692" "$TMP/out-a3-only-newer-prior-head-dispositioned-blocks" && { echo "FAIL a3-only-newer block lists the dispositioned newer finding"; fail=$((fail+1)); }

od_ledger "$OD_A3_ROW_OLD"
GH_STUB_MODE=body-a3-file t a3-only-older-prior-head-dispositioned-blocks 2
grep -q "cr-od-2b1a31ba0692" "$TMP/out-a3-only-older-prior-head-dispositioned-blocks" || { echo "FAIL a3-only-older block does not name the newer head's undispositioned finding"; fail=$((fail+1)); }

od_ledger "$OD_A3_ROW_OLD" "$OD_A3_ROW_NEW"
GH_STUB_MODE=body-a3-file t a3-both-prior-heads-dispositioned-allows 0
grep -qi "dispositioned=" "$TMP/err-a3-both-prior-heads-dispositioned-allows" || { echo "FAIL a3-both-dispositioned ALLOW note missing on stderr"; fail=$((fail+1)); }

od_ledger
export -n GH_STUB_BODY_FILE2; unset GH_STUB_BODY_FILE2
export -n GH_STUB_BODY_FILE; unset GH_STUB_BODY_FILE

GH_STUB_MODE=clean GH_STUB_FRESHNESS=stale t freshness-stale-no-longer-blocks 0
grep -qi "reviews(last:" "$TMP/calls-freshness-stale-no-longer-blocks.log" && { echo "FAIL freshness-stale-no-longer-blocks still queries the removed freshness endpoint"; fail=$((fail+1)); }

grep -qi "unresolved" "$TMP/out-unresolved-cr-thread-blocks" || { echo "FAIL block reason missing"; fail=$((fail+1)); }
grep -qi "degraded" "$TMP/err-gh-error-selector-unresolvable" || { echo "FAIL degradation note missing (rc3)"; fail=$((fail+1)); }
grep -qi "degraded" "$TMP/err-downstream-api-error-fails-open" || { echo "FAIL degradation note missing (rc0)"; fail=$((fail+1)); }

rg() {
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_reviewer_gate 42 "${GH_STUB_HEAD:-abc123}" o/r >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
has() {
  if grep -qE -- "$2" "$1" 2>/dev/null; then pass=$((pass+1)); echo "ok   $3"
  else fail=$((fail+1)); echo "FAIL $3 (no /$2/ in $(basename "$1"))"; fi
}
hasnt() {
  if grep -qE -- "$2" "$1" 2>/dev/null; then fail=$((fail+1)); echo "FAIL $3 (/$2/ in $(basename "$1"))"
  else pass=$((pass+1)); echo "ok   $3"; fi
}
alerts() { grep -c '^ALERT:' "$1" 2>/dev/null || true; }
cfg() {
  printf '%s\n' "$2" > "$1"
}
RL_COMMENTS="$SCRIPT_DIR/fixtures/cr-ratelimit/pr-3215-comments.json"
ABSENT_DETAIL='critic-first-pass.sh: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)) - clean no-op'
led "$CRIT_OK"

rl_rc=0; rl_out=$(GH_STUB_MODE=cr-ratelimited GH_STUB_LOG="$TMP/calls-rl0.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ "$rl_out" = rate_limited ]; then pass=$((pass+1)); echo "ok   RL0-status-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0-status-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" GH_STUB_LOG="$TMP/calls-rl0b.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ "$rl_out" = rate_limited ]; then pass=$((pass+1)); echo "ok   RL0b-comment-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0b-comment-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" GH_STUB_COMMIT_DATE=2026-10-19T20:00:00Z GH_STUB_LOG="$TMP/calls-rl0c.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ -z "$rl_out" ]; then pass=$((pass+1)); echo "ok   RL0c-older-head-comment-not-this-head"
else fail=$((fail+1)); echo "FAIL RL0c-older-head-comment-not-this-head (rc=$rl_rc out=[$rl_out])"; fi
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-completed GH_STUB_LOG="$TMP/calls-rl0d.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ -z "$rl_out" ]; then pass=$((pass+1)); echo "ok   RL0d-completed-not-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0d-completed-not-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" rg RL1-comment-rate-limited-relaxed-go 0
has "$TMP/err-RL1-comment-rate-limited-relaxed-go" 'coderabbit hold unavailable' "RL1 state line"

GH_STUB_MODE=followup t resolved-cr-followup 2
has "$TMP/out-resolved-cr-followup" 'src/a.sh:17 thread PRRT_7 .*follow-up' "resolved follow-up names path, id and reason"
has "$TMP/calls-resolved-cr-followup.log" 'lastComments:comments\(last:5\).*totalCount.*author.*__typename' "merge reads the same reply window as CI"
GH_STUB_MODE=answered t resolved-agent-last 0
GH_STUB_MODE=bot-only t resolved-only-another-bot 2
GH_STUB_MODE=bot-after-dev t resolved-another-bot-after-dev 0
GH_STUB_MODE=fifth t fifth-last-human-reply-allows 0
GH_STUB_MODE=sixth t sixth-last-human-reply-outside-window 2
GH_STUB_MODE=other-opener t resolved-human-opener 0
GH_STUB_MODE=silent t resolved-no-reply 2
has "$TMP/out-resolved-no-reply" 'PRRT_7 .*no reply' "zero replies have a separate reason"
GH_STUB_MODE=paged-followup t seventh-thread-followup 2
has "$TMP/out-seventh-thread-followup" 'PRRT_7 .*follow-up' "second page identifies the actual blocker"
GH_STUB_MODE=paged-clean t second-page-clean 0
GH_STUB_MODE=paged-error t second-page-failure-blocks 2
GH_STUB_MODE=paged-stuck t stuck-cursor-blocks 2

GH_STUB_MODE=clean rg M1-all-clean-go 0
has "$TMP/err-M1-all-clean-go" 'codex hard pass · claude hard pass · coderabbit hold pass' "M1 state line"
GH_STUB_MODE=clean t M1-merge-all-clean-allows 0
printf '%s\n' 'process.stderr.write("(node) warning noise\n");' > "$TMP/noise.js"
NODE_OPTIONS="--require $TMP/noise.js" GH_STUB_MODE=clean rg resolver-stderr-kept-apart-go 0
has "$TMP/err-resolver-stderr-kept-apart-go" 'codex hard pass · claude hard pass' "resolver stderr kept apart: state line"
NODE_OPTIONS="--require $TMP/noise.js" GH_STUB_MODE=clean t resolver-stderr-merge-allows 0
hasnt "$TMP/err-resolver-stderr-merge-allows" 'degraded' "resolver stderr kept apart: merge not degraded"
led "$(av abc123m2 codex unavailable timeout)" "$(av abc123m2 claude ok)"
GH_STUB_HEAD=abc123m2 GH_STUB_MODE=clean rg M2-codex-unavailable-holds 1
has "$TMP/out-M2-codex-unavailable-holds" '^HOLD: .*codex' "M2 HOLD names codex"
if [ "$(alerts "$TMP/err-M2-codex-unavailable-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M2 one alert"; else fail=$((fail+1)); echo "FAIL M2 one alert"; fi
GH_STUB_HEAD=abc123m2 GH_STUB_MODE=clean t M2-merge-blocks 2
has "$TMP/out-M2-merge-blocks" '^BLOCK: .*codex' "M2 merge BLOCK names codex"
led "$(av abc123m3 codex ok)" "$(av abc123m3 claude unavailable critic-skipped 'claude critic SKIPPED (bank not PROCEED) - clean no-op')"
GH_STUB_HEAD=abc123m3 GH_STUB_MODE=clean rg M3-claude-unavailable-holds 1
GH_STUB_HEAD=abc123m3 GH_STUB_MODE=clean rg M3-second-call-holds 1
a1=$(alerts "$TMP/err-M3-claude-unavailable-holds"); a2=$(alerts "$TMP/err-M3-second-call-holds")
if [ "$a1" = 1 ] && [ "$a2" = 0 ]; then pass=$((pass+1)); echo "ok   M3 alert once per head"; else fail=$((fail+1)); echo "FAIL M3 alert once per head (first=$a1 second=$a2)"; fi
led "$CRIT_OK"
GH_STUB_MODE=cr-ratelimited rg M4-coderabbit-rate-limited-go 0
has "$TMP/err-M4-coderabbit-rate-limited-go" 'coderabbit hold unavailable' "M4 state line"
GH_STUB_MODE=unresolved rg M5-coderabbit-finding-holds 1
has "$TMP/out-M5-coderabbit-finding-holds" '^HOLD: .*unresolved CodeRabbit review thread' "M5 HOLD names the thread"
GH_STUB_MODE=clean rg M5-resolved-go 0
cfg "$TMP/m6.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"},{"slug":"claude","provider":"claude-api","mode":"best-effort"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
CRITICS_JSON="$TMP/m6.json" GH_STUB_MODE=clean rg M6-all-best-effort-config-error 2
has "$TMP/out-M6-all-best-effort-config-error" '^cr-reviewer-gate: config error: .*m6\.json: .*no hard reviewer' "M6 names the file"
CRITICS_JSON="$TMP/m6.json" GH_STUB_MODE=clean t M6-merge-blocks 2
led "$(av abc123 codex ok)" "$(av abc123 claude unavailable critic-skipped "$ABSENT_DETAIL")"
GH_STUB_MODE=cr-ratelimited rg M7-claude-absent-codex-only-go 0
has "$TMP/err-M7-claude-absent-codex-only-go" 'claude hard absent\(api lane is OFF\)' "M7 claude absent(api lane is OFF)"
cfg "$TMP/m8.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"hard"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
led "$(av abc123 codex unavailable critic-skipped 'refused: no ANTHROPIC_API_KEY and no key file')" "$(av abc123 claude unavailable critic-skipped "$ABSENT_DETAIL")"
CRITICS_JSON="$TMP/m8.json" GH_STUB_MODE=clean rg "M8p-none-configured-config-error" 2
cfg "$TMP/m8b.json" '{"review":"no_code_review","panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"hard"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=unresolved rg "M8pp-no-code-review-go" 0
has "$TMP/out-M8pp-no-code-review-go" '^NOTE: .*no_code_review' "M8'' NOTE names no_code_review"
if [ -s "$TMP/calls-M8pp-no-code-review-go.log" ]; then fail=$((fail+1)); echo "FAIL M8'' called gh"; else pass=$((pass+1)); echo "ok   M8'' no gh call"; fi
led "$(av abc123m9 codex ok)" "$(av abc123m9 claude ok)"
cfg "$TMP/m9.json" '{"panel":[{"slug":"coderabbit","provider":"github-app","mode":"hard"}]}'
CRITICS_LOCAL_JSON="$TMP/m9.json" GH_STUB_HEAD=abc123m9 GH_STUB_MODE=cr-ratelimited rg M9-hard-coderabbit-rate-limited-holds 1
if [ "$(alerts "$TMP/err-M9-hard-coderabbit-rate-limited-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M9 one alert"; else fail=$((fail+1)); echo "FAIL M9 one alert"; fi
cfg "$TMP/m10.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"best-effort"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-1","severity":"imp","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-best-effort-claude-finding-holds 1
has "$TMP/out-M10-best-effort-claude-finding-holds" '^HOLD: .*claude.*claude-1' "M10 HOLD names the finding"
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-1","severity":"imp","verdict":"deferred","deferred_to":"ACME-9001","reason":"tracked"}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-deferred-finding-go 0
led "$(av abc123 codex ok)" "$(av abc123 claude unavailable claude-credit-exhausted)" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-2","severity":"imp","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-finding-without-ok-row-holds 1
has "$TMP/out-M10-finding-without-ok-row-holds" '^HOLD: .*claude.*claude-2' "M10 HOLD names the finding without an ok row"
led "$(av abc123 codex ok)" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-3","severity":"crit","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-finding-without-avail-row-holds 1
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-advisory-critical","severity":"crit","verdict":""}'
GH_STUB_MODE=clean t advisory-hard-claude-control-blocks 2
has_no_claude_row="$(jq '[.panel[] | select(.slug == "claude")] | length' "$SCRIPT_DIR/../handover/critics.json")"
if [ "$has_no_claude_row" = 0 ]; then pass=$((pass+1)); echo "ok   the shipped critics.json has no claude panel row"
else fail=$((fail+1)); echo "FAIL the shipped critics.json has no claude panel row (got $has_no_claude_row)"; fi
cfg "$TMP/advisory-old-shipped.json" '{"advisory_precision_floor":0.60,"coderabbit_outside_precision":0.55,"panel":[{"slug":"codex","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","mode":"hard","required":true},{"slug":"claude","provider":"claude-api","route_provider":"claude-api","tier":"paid","mode":"advisory","precision":0.482,"required":false},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
CRITICS_JSON="$TMP/advisory-old-shipped.json" GH_STUB_MODE=clean t advisory-shipped-claude-finding-note 0
has "$TMP/out-advisory-shipped-claude-finding-note" '^NOTE: .*claude.*claude-advisory-critical' "advisory Critical finding is surfaced"
has "$TMP/err-advisory-shipped-claude-finding-note" '^NOTE: .*claude.*claude-advisory-critical' "advisory Critical finding survives hook stdout capture"
has "$LEDGER" '"finding_id":"claude-advisory-critical","severity":"crit"' "advisory Critical finding stays recorded"
cfg "$TMP/advisory.json" '{"advisory_precision_floor":0.60,"coderabbit_outside_precision":0.55,"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard","required":true},{"slug":"claude","provider":"claude-api","mode":"advisory","precision":0.482},{"slug":"coderabbit","provider":"github-app","mode":"advisory","precision":0.55}]}'
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=clean rg advisory-claude-finding-note 0
has "$TMP/out-advisory-claude-finding-note" '^NOTE: .*claude.*claude-advisory-critical' "advisory NOTE identifies the finding"
hasnt "$TMP/out-advisory-claude-finding-note" '^HOLD:' "advisory critic has no HOLD"
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=unresolved t advisory-app-thread-still-blocks 2
has "$TMP/out-advisory-app-thread-still-blocks" '^BLOCK: .*unresolved CodeRabbit review thread' "advisory app cannot suppress a thread"
for precision in 0.60 0.75; do
    jq --argjson p "$precision" '(.panel[] | select(.slug == "claude")).precision=$p' "$TMP/advisory.json" > "$TMP/advisory-promoted.json"
    CRITICS_JSON="$TMP/advisory-promoted.json" GH_STUB_MODE=clean rg "advisory-claude-precision-$precision-holds" 1
    has "$TMP/err-advisory-claude-precision-$precision-holds" 'claude hard findings-open' "precision $precision restores hard mode"
done
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"codex","finding_id":"codex-advisory-control","severity":"imp","verdict":""}'
GH_STUB_MODE=clean t advisory-codex-before-blocks 2
CRITICS_JSON="$SCRIPT_DIR/../handover/critics.json" GH_STUB_MODE=clean t advisory-codex-after-blocks 2
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=clean t advisory-config-codex-still-blocks 2
has "$TMP/out-advisory-codex-after-blocks" '^BLOCK: .*codex.*codex-advisory-control' "codex finding still blocks with shipped config"
led "$CRIT_OK"
export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"
CRITICS_JSON="$SCRIPT_DIR/../handover/critics.json" GH_STUB_MODE=body-file t advisory-shipped-outside-finding-note 0
has "$TMP/err-advisory-shipped-outside-finding-note" '^NOTE: .*coderabbit-outside.*outside-diff' "outside-diff advisory NOTE is visible on stderr"
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=body-file t advisory-outside-finding-note 0
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=body-a2-file t advisory-prior-outside-finding-note 0
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=body-drift t advisory-outside-drift-still-blocks 2
for precision in 0.60 0.75; do
    jq --argjson p "$precision" '.coderabbit_outside_precision=$p' "$TMP/advisory.json" > "$TMP/outside-promoted.json"
    CRITICS_JSON="$TMP/outside-promoted.json" GH_STUB_MODE=body-file t "advisory-outside-precision-$precision-blocks" 2
    has "$TMP/out-advisory-outside-precision-$precision-blocks" '^BLOCK: .*not dispositioned' "outside precision $precision restores disposition gate"
done
unset GH_STUB_BODY_FILE
led "$(av abc123 codex ok)"
cfg "$TMP/m11.json" '{"panel":[{"slug":"claude","drop":true}]}'
CRITICS_LOCAL_JSON="$TMP/m11.json" GH_STUB_MODE=cr-ratelimited rg M11-drop-claude-codex-only-go 0
hasnt "$TMP/err-M11-drop-claude-codex-only-go" 'claude' "M11 claude not in the set"
cfg "$TMP/m12.json" '{"panel":[{"slug":"codex","mode":"soft"}]}'
CRITICS_LOCAL_JSON="$TMP/m12.json" GH_STUB_MODE=clean rg M12-mode-soft-config-error 2
has "$TMP/out-M12-mode-soft-config-error" '^cr-reviewer-gate: config error: .*m12\.json: .*soft' "M12 names file and value"
led "$(av abc123m13 codex ok)" "$(av abc123m13 claude ok)"
cfg "$TMP/m13.json" '{"panel":[{"slug":"coderabbit","mode":"hard"}]}'
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_HEAD=abc123m13 GH_STUB_MODE=cr-ratelimited rg M13-fieldwise-hard-coderabbit-holds 1
has "$TMP/err-M13-fieldwise-hard-coderabbit-holds" 'coderabbit hold-and-wait unavailable' "M13 state line"
led "$CRIT_OK"
CR_PROFILE=none GH_STUB_MODE=unresolved rg M14-cr-profile-none-go 0
has "$TMP/out-M14-cr-profile-none-go" 'no_code_review' "M14 NOTE names no_code_review"
if [ -s "$TMP/calls-M14-cr-profile-none-go.log" ]; then fail=$((fail+1)); echo "FAIL M14 called gh"; else pass=$((pass+1)); echo "ok   M14 no gh call"; fi
led "$(av abc123 codex unavailable tier-excluded)" "$(av abc123 claude unavailable tier-excluded)"
GH_STUB_MODE=clean rg M15-docs-audit-no-value-config-error 2
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=clean rg M15-docs-audit-no-code-review-go 0
led "$(av abc123 codex unavailable keep-one-skipped)" "$(av abc123 claude unavailable keep-one-skipped)"
GH_STUB_MODE=clean rg M16-keep-one-no-value-config-error 2
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=clean rg M16-keep-one-no-code-review-go 0
led "$(av otherhead codex ok)"
GH_STUB_MODE=clean rg M17-no-critic-rows-holds 1
has "$TMP/err-M17-no-critic-rows-holds" 'codex hard not-yet-run' "M17 codex not-yet-run"
led "$(av abc123m18 codex unavailable critic-skipped 'refused: no ANTHROPIC_API_KEY and no key file')" "$(av abc123m18 claude ok)"
GH_STUB_HEAD=abc123m18 GH_STUB_MODE=clean rg M18-required-codex-absent-holds 1
if [ "$(alerts "$TMP/err-M18-required-codex-absent-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M18 one alert"; else fail=$((fail+1)); echo "FAIL M18 one alert"; fi
printf '{"panel":[{"slug":"codex",}]}\n' > "$TMP/m19.json"
led "$CRIT_OK"
CRITICS_LOCAL_JSON="$TMP/m19.json" GH_STUB_MODE=clean rg M19-overlay-syntax-config-error 2
has "$TMP/out-M19-overlay-syntax-config-error" 'm19\.json: does not parse' "M19 names the file"
CRITICS_LOCAL_JSON="$TMP/m19.json" GH_STUB_MODE=clean t M19-merge-blocks 2
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=cr-absent rg M21-hard-coderabbit-no-status-holds 1
GH_STUB_MODE=inflight rg M22-best-effort-pending-relaxed 0
has "$TMP/out-M22-best-effort-pending-relaxed" '^NOTE: CodeRabbit has not reviewed' "M22 NOTE"
has "$TMP/err-M22-best-effort-pending-relaxed" 'coderabbit hold unavailable' "M22 state line"
GH_STUB_MODE=api-error rg M23-api-error-degraded 3
GH_STUB_MODE=api-error t M23-merge-allows-degraded 0
has "$TMP/err-M23-merge-allows-degraded" 'degraded' "M23 merge degraded note"
led "$CRIT_OK" '{"kind":"avail","head":"abc123","model":"codex"'
GH_STUB_MODE=clean rg armed-torn-ledger-holds 1
has "$TMP/out-armed-torn-ledger-holds" '^HOLD: codex .*malformed critic ledger' "armed torn ledger HOLD names codex"
has "$TMP/out-armed-torn-ledger-holds" '^HOLD: claude ' "armed torn ledger holds hard claude"
GH_STUB_MODE=clean t armed-torn-ledger-merge-blocks 2
rm -f "$LEDGER"
GH_STUB_MODE=clean t armed-no-ledger-merge-blocks 2
led "$CRIT_OK"
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=api-error rg armed-hard-coderabbit-unreadable-holds 1
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=api-error t armed-hard-coderabbit-unreadable-merge-blocks 2
cfg "$TMP/drop-codex.json" '{"panel":[{"slug":"codex","drop":true}]}'
CRITICS_LOCAL_JSON="$TMP/drop-codex.json" GH_STUB_MODE=clean rg overlay-drop-required-config-error 2
has "$TMP/out-overlay-drop-required-config-error" '^cr-reviewer-gate: config error: .*drop-codex\.json: .*codex is required' "drop-required names file and row"
# shellcheck disable=SC2329  # called by cr_merge_gate
critics_config_resolve() { echo "node not found" >&2; return 3; }
GH_STUB_MODE=clean t armed-resolver-no-node-merge-blocks 2
has "$TMP/out-armed-resolver-no-node-merge-blocks" '^BLOCK: .*critics config cannot be resolved .*node not found' "armed no-node BLOCK names the reason"
git -C "$TMP/repo" config --local --unset himmel.coderabbit
GH_STUB_MODE=clean t unarmed-resolver-no-node-fails-open 0
has "$TMP/err-unarmed-resolver-no-node-fails-open" 'degraded' "unarmed no-node degraded note"
git -C "$TMP/repo" config --local himmel.coderabbit true
# shellcheck source=scripts/lib/critics-config.sh
. "$SCRIPT_DIR/critics-config.sh"
printf '%s\n' 'process.exit(1);' > "$TMP/die.js"
NODE_OPTIONS="--require $TMP/die.js" GH_STUB_MODE=clean t armed-resolver-node-exit1-merge-blocks 2
led "$CRIT_OK" '{"kind":"avail","model":"codex","head":{"toString":1}}'
GH_STUB_MODE=clean rg armed-reader-throws-holds 1
has "$TMP/out-armed-reader-throws-holds" '^HOLD: codex ' "armed reader crash holds codex"
GH_STUB_MODE=clean t armed-reader-throws-merge-blocks 2
led "$CRIT_OK"
mkdir -p "$TMP/nopath"
nd=$(command -v node)
off_rc=0
PATH="$TMP/nopath" RESOLVE_NODE_PROBE_DIRS="${nd%/*}" RESOLVE_NODE_NVM_ROOT="$TMP/nopath" \
    CRITICS_JSON="$TMP/critics.json" critics_config_resolve >"$TMP/out-node-off-path" 2>&1 || off_rc=$?
if [ "$off_rc" = 0 ]; then pass=$((pass+1)); echo "ok   node-off-path-resolves"
else fail=$((fail+1)); echo "FAIL node-off-path-resolves (rc=$off_rc)"; sed 's/^/  out: /' "$TMP/out-node-off-path"; fi
anc="$TMP/anchor"
mkdir -p "$anc/scripts/lib" "$anc/scripts/cr"
cp "$SCRIPT_DIR/critics-config.sh" "$anc/scripts/lib/critics-config.sh"
cp "$TMP/critics.json" "$anc/scripts/cr/critics.json"
git -C "$anc" init --quiet -b main >/dev/null 2>&1
git -C "$anc" add -A >/dev/null 2>&1
git -C "$anc" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit --quiet -m base >/dev/null 2>&1
git -C "$anc" worktree add --quiet -b pr "$TMP/anchor-wt" >/dev/null 2>&1
cfg "$TMP/anchor-wt/scripts/cr/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
mkdir -p "$TMP/anchor-wt/scripts/handover"
cfg "$TMP/anchor-wt/scripts/handover/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_out=$(env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$TMP/anchor-wt" 2>&1) || true
anc_got=$(printf '%s' "$anc_out" | jq -r '[.files.base, (.panel[] | select(.slug == "codex") | .mode)] | join(" ")' 2>/dev/null || true)
anc_real="$(cd "$anc" && pwd -P)"
if [ "$anc_got" = "$anc_real/scripts/cr/critics.json@main hard" ]; then pass=$((pass+1)); echo "ok   base-critics-json-anchored-to-main"
else fail=$((fail+1)); echo "FAIL base-critics-json-anchored-to-main (got [$anc_got]; out: $anc_out)"; fi
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_base() { env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$1" 2>&1 |
  jq -r '[.files.base, (.panel[] | select(.slug == "codex") | .mode)] | join(" ")' 2>/dev/null || true; }
anc_is() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1 (got [$2], want [$3])"; fi; }
anc_save() {
  local tree commit
  git -C "$anc" add -A && tree=$(git -C "$anc" write-tree) &&
    commit=$(git -C "$anc" -c user.name=t -c user.email=t@t commit-tree "$tree" -p refs/heads/main -m "$1") &&
    git -C "$anc" update-ref refs/heads/main "$commit"
}
mkdir -p "$anc/scripts/handover"
cfg "$anc/scripts/handover/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
cfg "$TMP/anchor-wt/scripts/handover/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"}]}'
anc_save both
anc_is base-critics-json-new-place-wins "$(anc_base "$TMP/anchor-wt")" "$anc_real/scripts/handover/critics.json@main best-effort"
rm -f "$anc/.git/objects/$(git -C "$anc" rev-parse refs/heads/main:scripts/handover/critics.json | sed 's|^..|&/|')"
anc_rc=0
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_out=$(env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$TMP/anchor-wt" 2>&1) || anc_rc=$?
anc_is base-critics-json-unreadable-on-main-is-an-error "$anc_rc $anc_out" "2 scripts/handover/critics.json on main cannot be read"
mv "$anc/scripts/cr/critics.json" "$anc/scripts/handover/critics.json"
cfg "$TMP/anchor-wt/scripts/handover/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
anc_save moved
anc_is base-critics-json-read-at-new-place "$(anc_base "$TMP/anchor-wt")" "$anc_real/scripts/handover/critics.json@main hard"
anc_moved=$(git -C "$anc" rev-parse refs/heads/main)
git -C "$anc" update-ref refs/heads/main "$(git -C "$anc" rev-list --max-parents=0 refs/heads/main)"
mkdir -p "$TMP/flip"
cat > "$TMP/flip/git" <<'EOF'
#!/usr/bin/env bash
PATH=${PATH#*:}
git "$@"
rc=$?
case " $* " in *scripts/handover/critics.json*) git -C "$FLIP_REPO" update-ref refs/heads/main "$FLIP_TO" ;; esac
exit "$rc"
EOF
chmod +x "$TMP/flip/git"
anc_is base-critics-json-main-moves-between-two-reads "$(PATH="$TMP/flip:$PATH" FLIP_REPO="$anc" FLIP_TO="$anc_moved" anc_base "$TMP/anchor-wt")" "$anc_real/scripts/cr/critics.json@main hard"
anc_is base-critics-json-main-did-move "$(git -C "$anc" rev-parse refs/heads/main)" "$anc_moved"
mkdir -p "$TMP/anchor-plain/scripts/cr"
cfg "$TMP/anchor-plain/scripts/cr/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
cp -R "$anc/scripts/lib" "$anc/scripts/handover" "$TMP/anchor-plain/scripts/"
anc_is base-critics-json-new-place-wins-outside-git "$(anc_base "$TMP/anchor-plain" | sed 's|.*/scripts/lib/../cr/||')" "../handover/critics.json hard"
printf 'broken\n' > "$anc/.git/refs/heads/main"
anc_rc=0
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_out=$(env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$TMP/anchor-wt" 2>&1) || anc_rc=$?
anc_is base-critics-json-broken-main-is-an-error "$anc_rc $anc_out" "2 the reviewer list on main cannot be read"
rm -f "$anc/.git/refs/heads/main" "$anc/.git/packed-refs"
mkdir "$anc/.git/packed-refs"
anc_rc=0
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_out=$(env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$TMP/anchor-wt" 2>&1) || anc_rc=$?
anc_is base-critics-json-unreadable-packed-refs-is-an-error "$anc_rc $anc_out" "2 the reviewer list on main cannot be read"
carry_rows=("$(av abc123 claude ok '' 'trivial-descendant of reviewed head 3b73550718cda10fd83ff5bf4191d9dc78225e71 (carried by clear-cr-marker)')"
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 codex ok)"
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 claude unavailable critic-skipped "$ABSENT_DETAIL")")
led "${carry_rows[@]}"
GH_STUB_MODE=clean rg 13392-carry-row-alone-holds 1
carry_go='{"kind":"judge-go","branch":"feat/x","head":"abc123","status":"ok","source":"judge:q1/judge"}'
carry_rows+=("${carry_go%/judge\"\}}/delta-noop-abc123\"}")
led "${carry_rows[@]}"
GH_STUB_MODE=clean rg 13392-carry-row-and-carry-record-hold 1
led "${carry_rows[@]}" "$carry_go"
GH_STUB_MODE=clean rg carry-reads-reviewed-head 0
has "$TMP/err-carry-reads-reviewed-head" 'claude hard absent\(api lane is OFF\)' "carry reads the reviewed head's rows"
has "$TMP/err-carry-reads-reviewed-head" 'codex hard pass' "carry is head-wide: codex reads the reviewed head"
led "$(av abc123 claude ok '' 'trivial-descendant of reviewed head 3b73550718cda10fd83ff5bf4191d9dc78225e71 (carried by clear-cr-marker)')" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 codex ok)" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 claude unavailable critic-skipped "$ABSENT_DETAIL")" "$carry_go" \
    '{"kind":"finding","head":"abc123","model":"codex","finding_id":"codex-9","severity":"imp","verdict":""}'
GH_STUB_MODE=clean rg carry-tip-finding-holds 1
has "$TMP/out-carry-tip-finding-holds" '^HOLD: .*codex.*codex-9' "carry: the tip's own finding holds"
git -C "$TMP/repo" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit --quiet --allow-empty -m carry >/dev/null 2>&1
carry_full=$(git -C "$TMP/repo" rev-parse HEAD)
led "$(av abc123 claude ok '' "trivial-descendant of reviewed head ${carry_full:0:7} (carried by clear-cr-marker)")" \
    "$(av "$carry_full" codex ok)" \
    "$(av "$carry_full" claude unavailable critic-skipped "$ABSENT_DETAIL")" "$carry_go"
GH_STUB_MODE=clean rg carry-short-sha-reads-reviewed-head 0
has "$TMP/err-carry-short-sha-reads-reviewed-head" 'codex hard pass' "short carry SHA resolves to the reviewed head"
git -C "$TMP/repo" config --local --unset himmel.coderabbit
rm -f "$LEDGER"
GH_STUB_MODE=unresolved t unarmed-no-ledger-fails-open 0
has "$TMP/err-unarmed-no-ledger-fails-open" 'degraded' "unarmed no-ledger degraded note"
GH_STUB_MODE=error t unarmed-gh-error-fails-open 3
led "$CRIT_OK"
GH_STUB_MODE=unresolved t unarmed-clean-ledger-allows 0
GH_STUB_MODE=cr-absent t unarmed-no-coderabbit-allows 0
hasnt "$TMP/calls-unarmed-no-coderabbit-allows.log" 'api graphql' "unarmed reads no threads where CodeRabbit left nothing"
hasnt "$TMP/out-unarmed-no-coderabbit-allows" 'CodeRabbit' "and says nothing about it"
git -C "$TMP/repo" config --local himmel.coderabbit true

led "$CRIT_OK"
h16_bad=""
for m in clean unresolved other-author paged inflight cr-absent cr-skipped cr-completed cr-failure cr-ratelimited cr-paged body-outside body-nitpick; do
  mrc=0; GH_STUB_MODE=$m GH_STUB_LOG="$TMP/h16.log" cr_merge_gate 42 o/r >/dev/null 2>"$TMP/h16.err" || mrc=$?
  [ "$mrc" = 0 ] || continue
  grep -q degraded "$TMP/h16.err" && continue
  rrc=0; GH_STUB_MODE=$m GH_STUB_LOG="$TMP/h16.log" cr_reviewer_gate 42 abc123 o/r >/dev/null 2>&1 || rrc=$?
  [ "$rrc" = 0 ] || h16_bad="$h16_bad $m(rc=$rrc)"
done
if [ -z "$h16_bad" ]; then pass=$((pass+1)); echo "ok   H16 merge GO implies release GO"; else fail=$((fail+1)); echo "FAIL H16 merge GO but release not GO:$h16_bad"; fi
led "$CRIT_OK"

rgr() {
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_reviewer_gate 42 abc123 o/r --release >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
GH_STUB_MODE=inflight rgr G1-release-coderabbit-in-progress-relaxed 0
has "$TMP/out-G1-release-coderabbit-in-progress-relaxed" '^NOTE: CodeRabbit has not reviewed' "G1 release mode relaxes the in-progress review with the NOTE"
hasnt "$TMP/out-G1-release-coderabbit-in-progress-relaxed" '^HOLD:' "G1 release mode: no HOLD line"
GH_STUB_MODE=unresolved rgr G1b-release-posted-finding-holds 1
has "$TMP/out-G1b-release-posted-finding-holds" '^HOLD: [0-9]+ unresolved CodeRabbit review thread' "G1b release mode: a posted CodeRabbit finding still holds"
GH_STUB_MODE=inflight rg G2-merge-mode-in-progress-relaxed 0
has "$TMP/out-G2-merge-mode-in-progress-relaxed" '^NOTE: CodeRabbit has not reviewed' "G2 merge mode keeps the NOTE"
GH_STUB_MODE=cr-ratelimited rgr G3-release-rate-limited-relaxed 0
GH_STUB_MODE=clean rgr G3b-release-clean-go 0
GH_STUB_MODE=cr-absent rgr G3c-release-absent-relaxed 0
JG_HEAD=abc1230000000000000000000000000000000000
JG_BRANCH=feat/acme-5512-lean-claude-md-bench
JG_ROW='{"kind":"judge-go","ts":"2026-10-19T01:06:35Z","branch":"feat/acme-5512-lean-claude-md-bench","head":"867b2983f503401e4515acf71da87f08de01bd62","status":"ok","source":"judge:jC3125f/judge"}'
JG_ROW=${JG_ROW/867b2983f503401e4515acf71da87f08de01bd62/$JG_HEAD}
rgj() {
  local name="$1" want="$2" rel="${3:-}" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_reviewer_gate 42 "$GH_STUB_HEAD" o/r ${rel:+"$rel"} >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
export GH_STUB_HEAD=$JG_HEAD GH_STUB_BRANCH=$JG_BRANCH GH_STUB_MODE=clean
led "$(av "$JG_HEAD" codex unavailable timeout)" "$JG_ROW"
rgj J1-release-judge-go-stands-in 0 --release
has "$TMP/out-J1-release-judge-go-stands-in" '^NOTE: .*judge GO.*jC3125f/judge' "J1 NOTE names the judge GO"
has "$TMP/err-J1-release-judge-go-stands-in" 'codex hard judge-go · claude hard judge-go' "J1 state line shows the stand-in, not a pass"
rgj J2-merge-mode-judge-go-still-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "${JG_ROW//$JG_HEAD/0000000000000000000000000000000000000001}"
rgj J3-release-judge-go-other-head-holds 1 --release
led "$(av "$JG_HEAD" codex unavailable timeout)" "$JG_ROW"
GH_STUB_BRANCH=feat/other rgj J4-release-judge-go-other-branch-holds 1 --release
led "$(av "$JG_HEAD" codex unavailable timeout)" "${JG_ROW/\"status\":\"ok\"/\"status\":\"refused\"}"
rgj J5-release-judge-go-not-ok-holds 1 --release
led "$(av "$JG_HEAD" codex unavailable timeout)" "$JG_ROW" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-7","severity":"imp","verdict":""}' "$JG_HEAD")"
rgj J6-release-judge-go-open-finding-holds 1 --release
led "$(av "$JG_HEAD" codex unavailable timeout)" "$JG_ROW"
GH_STUB_BRANCH_RC=1 rgj J8-release-judge-go-failed-branch-read-holds 1 --release
DG_BRANCH=dependabot/pip/marketplace/plugins/obsidian-triage/tools/numpy-2.5.4
DG_ROW=${JG_ROW/\"kind\":\"judge-go\"/\"kind\":\"dependabot-go\"}
DG_ROW=${DG_ROW/$JG_BRANCH/$DG_BRANCH}
DG_ROW=${DG_ROW/\"source\"/\"pr\":42,\"source\"}
export GH_STUB_BRANCH=$DG_BRANCH GH_STUB_AUTHOR=app/dependabot
led "$(av "$JG_HEAD" codex unavailable timeout)" "$DG_ROW"
rgj D1-merge-dependabot-go-stands-in 0
has "$TMP/out-D1-merge-dependabot-go-stands-in" '^NOTE: .*Dependabot.*judge:jC3125f/judge' "D1 NOTE names the judge GO"
rgj D2-release-dependabot-go-stands-in 0 --release
led "$(av "$JG_HEAD" codex unavailable timeout)" "${DG_ROW//$JG_HEAD/0000000000000000000000000000000000000001}"
rgj D3-dependabot-go-other-head-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "$DG_ROW"
GH_STUB_BRANCH=dependabot/other rgj D4-dependabot-go-other-branch-holds 1
GH_STUB_AUTHOR=yotamleo rgj D5-dependabot-go-human-author-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "${DG_ROW/\"status\":\"ok\"/\"status\":\"refused\"}"
rgj D6-dependabot-go-not-ok-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "$DG_ROW" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-7","severity":"imp","verdict":""}' "$JG_HEAD")"
rgj D7-dependabot-go-open-finding-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "$DG_ROW"
GH_STUB_BRANCH_RC=1 rgj D8-dependabot-go-failed-read-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "${DG_ROW/dependabot-go/judge-go}"
rgj D9-merge-judge-go-row-still-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "${DG_ROW/\"pr\":42/\"pr\":43}"
rgj D10-dependabot-go-other-pr-holds 1
led "$(av "$JG_HEAD" codex unavailable timeout)" "${DG_ROW/\"pr\":42,/}"
rgj D11-dependabot-go-no-pr-holds 1
export GH_STUB_BRANCH=$JG_BRANCH; unset GH_STUB_AUTHOR
led "$(av "$JG_HEAD" codex unavailable timeout)" "$JG_ROW"
export _CRG_RELEASE=1
t J7-merge-gate-ignores-inherited-release-flag 2
unset _CRG_RELEASE
unset GH_STUB_HEAD GH_STUB_BRANCH
led "$CRIT_OK"
fx_commit() { git -C "$TMP/repo" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
fx_commit commit --quiet --allow-empty -m fx-reviewed
FX_R=$(git -C "$TMP/repo" rev-parse HEAD)
fx_commit commit --quiet --allow-empty -m fx-tip
FX_T=$(git -C "$TMP/repo" rev-parse HEAD)
FX_O=$(git -C "$TMP/repo" -c user.name=t -c user.email=t@t commit-tree "$(git -C "$TMP/repo" rev-parse 'HEAD^{tree}')" -m fx-unrelated 2>/dev/null)
fx_finding() { printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","verdict":"%s"}' "$1" "${2:-}"; }
fx_amend() { printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","set":{"verdict":"fixed"}}' "$1"; }
fx_carry() { av "$FX_T" claude ok '' "trivial-descendant of reviewed head $1"; }
fx_jg() { printf '{"kind":"judge-go","branch":"feat/x","head":"%s","status":"ok","source":"judge:WQ-j9264-2/judge-ro"}' "$FX_T"; }
export GH_STUB_HEAD=$FX_T GH_STUB_BRANCH=feat/x GH_STUB_MODE=clean
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(fx_jg)"
rgj F1-fixed-carried-finding-judge-go-passes 0
has "$TMP/err-F1-fixed-carried-finding-judge-go-passes" 'codex hard pass' "F1 codex reads pass, not findings-open"
has "$TMP/out-F1-fixed-carried-finding-judge-go-passes" '^NOTE: .*codex.*codex-1.*judge:WQ-j9264-2/judge-ro' "F1 NOTE names the fixed finding and the judge"
rgj F1b-release-fixed-carried-finding-judge-go-passes 0 --release
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")"
rgj F2-fixed-carried-finding-no-judge-go-holds 1
has "$TMP/out-F2-fixed-carried-finding-no-judge-go-holds" '^HOLD: codex ' "F2 HOLD names the slot with no review at the tip"
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_T")" "$(fx_amend "$FX_T")" "$(fx_jg)"
rgj F3-fixed-finding-at-the-tip-itself-holds 1
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R" agreed)" "$(fx_jg)"
rgj F4-unfixed-imp-finding-judge-go-holds 1
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(fx_jg)"
GH_STUB_BRANCH=feat/other rgj F5-fixed-finding-judge-go-other-branch-holds 1
led "$(av "$FX_O" codex ok)" "$(av "$FX_O" claude ok)" "$(fx_carry "$FX_O")" "$(fx_finding "$FX_O")" "$(fx_amend "$FX_O")" "$(fx_jg)"
rgj F6-fixed-finding-tip-not-a-descendant-holds 1
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(fx_finding "$FX_R" agreed | sed 's/codex-1/codex-2/')" "$(fx_jg)"
rgj F7-fixed-and-unfixed-finding-together-holds 1
has "$TMP/out-F7-fixed-and-unfixed-finding-together-holds" '^HOLD: codex has open finding.*codex-2' "F7 HOLD names the unfixed finding"
led "$(av "$FX_R" codex unavailable timeout)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(fx_jg)"
rgj F8-fixed-finding-codex-unavailable-at-carried-head-holds 1
led "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(fx_jg)"
rgj F9-fixed-finding-no-codex-row-at-carried-head-holds 1
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_amend "$FX_R")" "$(printf '{"kind":"amend","target_head":"%s","finding_id":"codex-1","set":{"verdict":"agreed"}}' "$FX_R")" "$(fx_jg)"
rgj F10-fixed-finding-reopened-by-later-amend-holds 1
has "$TMP/out-F10-fixed-finding-reopened-by-later-amend-holds" '^HOLD: codex has open finding.*codex-1' "F10 HOLD names the reopened finding"
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_jg)"
rgj P4a-control-own-branch-judge-go-carries 0
GH_STUB_BRANCH=feat/other rgj P4-other-branch-judge-go-does-not-carry 1
GH_STUB_BRANCH_RC=1 rgj P4c-unreadable-branch-does-not-carry 1
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")"
rgj P4b-no-judge-go-does-not-carry 1
mkdir -p "$HOME/.config/himmel"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"
fx_signed() { fx_amend "$1" | sed "s/codex-1/$2/" | node -e 'const a=require(process.argv[1]);process.stdout.write(JSON.stringify(a.sign(JSON.parse(require("fs").readFileSync(0,"utf8")))))' "$SCRIPT_DIR/../cr/ledger-amend-auth.js"; }
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_signed "$FX_R" codex-1)" "$(fx_jg)"
rgj F11-signed-amend-counts 0
led "$(av "$FX_R" codex ok)" "$(av "$FX_R" claude ok)" "$(fx_carry "$FX_R")" "$(fx_finding "$FX_R")" "$(fx_signed "$FX_R" codex-9)" "$(fx_amend "$FX_R")" "$(fx_jg)"
rgj F12-unsigned-amend-after-a-signed-one-does-not-count 1
has "$TMP/out-F12-unsigned-amend-after-a-signed-one-does-not-count" '^HOLD: codex has open finding.*codex-1' "F12 HOLD names the finding"
printf 'x\n' > "$HOME/.config/himmel/go-hmac.key"
git -C "$TMP/repo" config --local --unset himmel.coderabbit
led "$(av "$FX_T" codex ok)" "$(av "$FX_T" claude ok)" "$(fx_finding "$FX_T")"
rg F13-open-finding-still-holds 1
has "$TMP/out-F13-open-finding-still-holds" '^HOLD: codex has open finding.*codex-1' "F13 HOLD names the finding"
led "$(av "$FX_T" codex ok)" "$(av "$FX_T" claude ok)"
rg F14-no-finding-reads-degraded 3
has "$TMP/err-F14-no-finding-reads-degraded" 'degraded' "F14 says degraded"
git -C "$TMP/repo" config --local himmel.coderabbit true
rm -f "$HOME/.config/himmel/go-hmac.key"
mf_rev() { git -C "$TMP/repo" rev-parse --verify "$1"; }
mf_file() { printf '%s\n' "$2" > "$TMP/repo/$1" && fx_commit add "$1" && fx_commit commit -qm "$1"; }
fx_commit checkout -qb mf-main
mf_file base.txt base
fx_commit checkout -qb mf-pr
mf_file pr.txt reviewed
MF_R=$(mf_rev HEAD)
fx_commit checkout -qb mf-side
mf_file side.txt side
MF_S=$(mf_rev HEAD)
fx_commit checkout -q mf-main
mf_file main.txt main
MF_B=$(mf_rev HEAD)
fx_commit checkout -q mf-pr
fx_commit merge --no-ff --no-edit mf-main
MF_T=$(mf_rev HEAD)
mf_file extra.txt extra
MF_X=$(mf_rev HEAD)
fx_commit checkout -qb mf-evil "$MF_R"
fx_commit merge --no-ff --no-commit mf-main
mf_file evil.txt evil
MF_E=$(mf_rev HEAD)
fx_commit checkout -qb mf-sided "$MF_R"
fx_commit merge --no-ff --no-edit mf-side
MF_D=$(mf_rev HEAD)
fx_commit checkout -qb mf-unread "$MF_B"
mf_file unread.txt unread
MF_U=$(mf_rev HEAD)
fx_commit checkout -qb mf-moved "$MF_R"
fx_commit merge --no-ff --no-edit mf-unread
MF_V=$(mf_rev HEAD)
mkdir -p "$TMP/repo/.git/cr-review-rounds/feat"
mf_record() { printf '%s\n' "$1" > "$TMP/repo/.git/cr-review-rounds/feat/x.head"; }
mf_rows() { led "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)" "$@"; }
git -C "$TMP/repo" update-ref refs/remotes/origin/main "$MF_B"
export GH_STUB_BRANCH=feat/x GH_STUB_MODE=clean GH_STUB_BASE=$MF_B GH_STUB_HEAD=$MF_T
mf_record "$MF_R"; mf_rows
rgj MF1-clean-merge-forward-no-carry-row-passes 0
if grep -q baseRefOid "$TMP/calls-MF1-clean-merge-forward-no-carry-row-passes.log"; then pass=$((pass+1)); echo "ok   MF1d a tip with no row looks up the carry"; else fail=$((fail+1)); echo "FAIL MF1d the carry lookup was not reached"; fi
GH_STUB_HEAD=$MF_R rgj MF1e-reviewed-tip-passes 0
if grep -q baseRefOid "$TMP/calls-MF1e-reviewed-tip-passes.log"; then fail=$((fail+1)); echo "FAIL MF1e a reviewed tip looked up the carry"; else pass=$((pass+1)); echo "ok   MF1e a reviewed tip skips the carry lookup"; fi
t MF1b-merge-gate-clean-merge-forward-allows 0
mf_rows "$(printf '{"kind":"comments","head":"%s","status":"ok"}' "$MF_T")"
rgj MF1c-merge-only-row-at-tip-still-inherits 0
mf_rows "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","verdict":"agreed"}' "$MF_R")"
rgj MF2-open-finding-at-reviewed-head-holds 1
mf_rows "$(av "$MF_T" codex unavailable timeout)"
rgj MF3-own-row-at-tip-is-not-inherited 1
mf_rows "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"sug","verdict":"agreed"}' "$MF_T")"
rgj MF4-finding-row-at-tip-is-not-inherited 1
led "$(av "$MF_R" claude ok)"
rgj MF5-unreviewed-head-holds 1
mf_stale=$(av "$MF_T" claude ok '' "trivial-descendant of reviewed head $MF_S")
mf_other=$(printf '{"kind":"judge-go","branch":"feat/other","head":"%s","status":"ok","source":"judge:WQ-j9264-2/judge-ro"}' "$MF_T")
mf_rows "$mf_stale" "$mf_other"
rgj MF15-stale-carry-row-and-other-branch-go-use-the-proved-head 0
mf_rows "$mf_stale"
rgj MF15b-stale-carry-row-without-a-go-uses-the-proved-head 0
led "$(av "$MF_R" claude ok)" "$mf_stale" "$mf_other"
rgj MF15c-proved-head-without-a-codex-review-holds 1
mf_rows "$mf_stale" "$mf_other" "$(av "$MF_S" codex ok)" "$(av "$MF_S" claude ok)" "$(printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","verdict":"agreed"}' "$MF_S")"
rgj MF15d-open-finding-at-the-stale-head-does-not-decide 0
mf_rows
GH_STUB_HEAD=$MF_X rgj MF6-merge-plus-own-commit-holds 1
if mf_rev "$MF_E^2" >/dev/null; then pass=$((pass+1)); echo "ok   MF7a the evil fixture is a merge"; else fail=$((fail+1)); echo "FAIL MF7a the evil fixture is not a merge"; fi
GH_STUB_HEAD=$MF_E rgj MF7-evil-merge-holds 1
GH_STUB_HEAD=$MF_D rgj MF8-merge-of-a-non-base-branch-holds 1
git -C "$TMP/repo" update-ref -d refs/remotes/origin/main
rgj MF9-no-origin-main-holds 1
git -C "$TMP/repo" update-ref refs/remotes/origin/main "$MF_U"
GH_STUB_HEAD=$MF_V rgj MF13-moved-origin-main-not-in-the-github-base-holds 1
GH_STUB_HEAD=$MF_V GH_STUB_BASE=$MF_U rgj MF13b-the-same-merge-in-the-github-base-passes 0
git -C "$TMP/repo" update-ref refs/remotes/origin/main "$MF_B"
GH_STUB_BASE='' rgj MF14-no-github-base-holds 1
GH_STUB_BRANCH=feat/other rgj MF10-no-record-for-branch-holds 1
mf_record "$MF_S"
rgj MF11-record-not-an-ancestor-holds 1
rm -f "$TMP/repo/.git/cr-review-rounds/feat/x.head"
rgj MF12-no-round-record-holds 1
git -C "$TMP/repo" update-ref -d refs/remotes/origin/main
unset GH_STUB_HEAD GH_STUB_BRANCH GH_STUB_MODE GH_STUB_BASE
led "$CRIT_OK"
if [ "${_CRG_RELEASE:-unset}" = unset ]; then pass=$((pass+1)); echo "ok   G4 a full --release call leaves no flag behind"; else fail=$((fail+1)); echo "FAIL G4 _CRG_RELEASE=$_CRG_RELEASE survives a --release call"; fi
cr_reviewer_gate "" "" "" --release >/dev/null 2>&1 || true
if [ "${_CRG_RELEASE:-unset}" = unset ]; then pass=$((pass+1)); echo "ok   G4b an early --release return leaves no flag behind"; else fail=$((fail+1)); echo "FAIL G4b _CRG_RELEASE=$_CRG_RELEASE survives an early --release return"; fi

mkdir -p "$HOME/.himmel" "$HOME/.config/himmel"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"
cfg "$TMP/g.json" '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard","required":true}],"standby":[{"slug":"std-a","model":"claude-haiku-5-5","provider":"test"},{"slug":"std-g","model":"gemini-4-carbon","provider":"test"}]}'
g_lineage() {
  CR_LEDGER="$LEDGER" bash "$SCRIPT_DIR/../cr/ledger-append.sh" lineage --branch feat/x --kind-of model \
    --family "$1" --model "$2" --source t3:fixture --actor launcher >/dev/null 2>&1 \
    || { fail=$((fail+1)); echo "FAIL g_lineage $1 $2 did not append"; }
}
g_ok() { printf '{"kind":"avail","branch":"feat/x","head":"abc123","model":"%s","status":"ok","responding_model":"%s"}' "$1" "$2"; }
g_un() { av abc123 "$1" unavailable "$2" "${3:-}"; }
g_case() {
  local fam="$1" model="$2"; shift 2
  led "$@"
  g_lineage "$fam" "$model"
}
printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01"}}\n' > "$HOME/.himmel/config.json"
export CRITICS_JSON="$TMP/g.json" GH_STUB_MODE=clean
g_case openai gpt-6.2-sol "$(g_un codex same-family-skipped)" "$(g_ok std-a claude-haiku-5-5)"
rg G1-same-family-codex-standby-accepted-go 0
hasnt "$TMP/out-G1-same-family-codex-standby-accepted-go" '^HOLD' "G1 no hold"
hasnt "$TMP/out-G1-same-family-codex-standby-accepted-go" 'config error' "G1 no config error"
g_case google gemini-4-neon "$(g_un codex quota-5h)" "$(g_ok std-a claude-haiku-5-5)"
rg G2-codex-quota-standby-accepted-go 0
has "$TMP/err-G2-codex-quota-standby-accepted-go" 'codex hard failed-over' "G2 codex reads failed-over"
g_case google gemini-4-neon "$(g_un codex quota-5h)"
rg G3-codex-unavailable-no-member-holds 1
has "$TMP/out-G3-codex-unavailable-no-member-holds" '^HOLD: codex \(hard\) is unavailable' "G3 codex holds as today"
g_case openai gpt-6.2-sol "$(g_un codex same-family-skipped)" "$(g_un std-a standby-skipped)" "$(g_un std-g standby-skipped)"
rg G4-every-member-skipped-holds 1
has "$TMP/out-G4-every-member-skipped-holds" '^HOLD: no cross-family reviewer passed at head abc123 \(author openai\)' "G4 the explicit hold"
hasnt "$TMP/out-G4-every-member-skipped-holds" 'config error' "G4 the hold comes before the config error"
t G4-merge-blocks 2
has "$TMP/out-G4-merge-blocks" 'no cross-family reviewer passed' "G4 merge BLOCK names the hold"
g_case google gemini-4-neon "$(g_un codex not-accepted)" "$(g_ok std-a claude-haiku-5-5)"
rg G5-codex-not-accepted-standby-accepted-go 0
g_case google gemini-4-neon "$(g_un codex not-accepted)"
rg G5-codex-not-accepted-alone-holds 1
g_case google gemini-4-neon "$(g_ok codex gemini-4-carbon)"
rg G5-codex-same-family-answer-holds 1
has "$TMP/out-G5-codex-same-family-answer-holds" 'no cross-family reviewer passed' "G5 a same-family answer is not a pass"
led "$(av abc123 codex ok)"
rg G6-uncomputable-holds 1
has "$TMP/out-G6-uncomputable-holds" '^HOLD: .*cut-date-unknown' "G6 the hold names the D3 reason"
g_case unknown auto "$(av abc123 codex ok)"
rg G6b-lineage-not-ready-holds 1
has "$TMP/out-G6b-lineage-not-ready-holds" '^HOLD: .*impl-family-unknown source=t3:fixture' "G6b the hold names the D3 reason"
g_find() { printf '{"kind":"finding","head":"abc123","model":"%s","finding_id":"%s-1","severity":"imp","verdict":""}' "$1" "$1"; }
g_case google gemini-4-neon "$(g_un codex quota-5h)" "$(g_ok std-a claude-haiku-5-5)" "$(g_find std-a)"
rg G7-accepted-standby-open-finding-holds 1
has "$TMP/out-G7-accepted-standby-open-finding-holds" '^HOLD: std-a has open finding.*std-a-1' "G7 the standby's open finding holds"
hasnt "$TMP/out-G7-accepted-standby-open-finding-holds" 'no cross-family reviewer passed' "G7 an accepted answer is not reported as no cross-family reviewer"
g_case google gemini-4-neon "$(g_ok codex gpt-6.2-sol)" "$(g_find codex)"
rg G8-accepted-codex-open-finding-holds 1
has "$TMP/out-G8-accepted-codex-open-finding-holds" '^HOLD: codex has open finding.*codex-1' "G8 codex's open finding holds"
hasnt "$TMP/out-G8-accepted-codex-open-finding-holds" 'no cross-family reviewer passed' "G8 an accepted answer is not reported as no cross-family reviewer"
mkdir -p "$TMP/g9/lib" "$TMP/g9/cr" "$TMP/g9/handover" "$TMP/g9/guardrails"
cp "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/*.cjs "$TMP/g9/lib/"
cp "$SCRIPT_DIR/../handover/critics.json" "$TMP/g9/handover/"
cp "$SCRIPT_DIR/../cr/ledger-amend-auth.js" "$TMP/g9/cr/"
printf '%s\n' '_load_dotenv_primary_for() { printf .; }' > "$TMP/g9/lib/load-dotenv.sh"
g9_rc=0
( . "$TMP/g9/lib/review-merge-gate.sh" && GH_STUB_LOG="$TMP/calls-G9.log" cr_reviewer_gate 42 abc123 o/r ) >"$TMP/out-G9" 2>"$TMP/err-G9" || g9_rc=$?
if [ "$g9_rc" = 1 ]; then pass=$((pass+1)); echo "ok   G9-policy-reader-missing-holds"; else fail=$((fail+1)); echo "FAIL G9-policy-reader-missing-holds (rc=$g9_rc want=1)"; fi
has "$TMP/out-G9" '^HOLD: .*load_policy cannot be loaded' "G9 the hold names the missing policy reader"
gf_def="$(declare -f _crg_single_floor)"
_crg_single_floor() { _CRG_SF_FAMILY=claude; return 0; }
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" "$(av abc123 claude-floor ok)"
rg GF1-valid-floor-failed-over-slot-critic-no-config-error 0
hasnt "$TMP/out-GF1-valid-floor-failed-over-slot-critic-no-config-error" 'config error' "GF1 a verified floor with a failed-over hard slot critic is no config error"
has "$TMP/out-GF1-valid-floor-failed-over-slot-critic-no-config-error" 'ON THE DECLARED SINGLE-FAMILY FLOOR' "GF1 the floor is named"
g_case anthropic claude-opus-5-5 "$(g_ok codex gpt-6.2-sol)" "$(g_find codex)" "$(av abc123 claude-floor ok)"
rg GF2-valid-floor-independent-hard-finding-holds 1
has "$TMP/out-GF2-valid-floor-independent-hard-finding-holds" '^HOLD: codex has open finding.*codex-1' "GF2 an independent hard reviewer's finding still holds beside a floor"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" '{"kind":"finding","head":"abc123","model":"claude-floor","finding_id":"cf-1","severity":"imp","verdict":""}'
rg GF4-valid-floor-open-floor-finding-holds 1
has "$TMP/out-GF4-valid-floor-open-floor-finding-holds" '^HOLD: the declared single-family floor review.*cf-1' "GF4 an unsettled claude-floor finding holds beside a verified floor"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)"
rg GF7-valid-floor-no-ledger-avail-row-holds 1
has "$TMP/out-GF7-valid-floor-no-ledger-avail-row-holds" '^HOLD: the declared single-family floor review.*floor ledger state not-yet-run' "GF7 a signed floor with no ledger avail row holds"
hasnt "$TMP/out-GF7-valid-floor-no-ledger-avail-row-holds" 'ON THE DECLARED SINGLE-FAMILY FLOOR' "GF7 the floor is not accepted"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" "$(av abc123 claude-floor unavailable record-failed)"
rg GF8-valid-floor-record-failed-holds 1
has "$TMP/out-GF8-valid-floor-record-failed-holds" '^HOLD: the declared single-family floor review.*unavailable: record-failed' "GF8 a record-failed floor row holds"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" "$(av abc123 claude-floor ok)" "$(av abc123 claude-floor unavailable record-failed)"
rg GF8b-valid-floor-ok-then-record-failed-holds 1
has "$TMP/out-GF8b-valid-floor-ok-then-record-failed-holds" '^HOLD: the declared single-family floor review.*unavailable: record-failed' "GF8b a later record-failed cancels an earlier ok floor row"
hasnt "$TMP/out-GF8b-valid-floor-ok-then-record-failed-holds" 'ON THE DECLARED SINGLE-FAMILY FLOOR' "GF8b the floor is not accepted"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" "$(av abc123 claude-floor ok)" "$(av abc123 claude-floor unavailable record-failed)" "$(av abc123 claude-floor ok)"
rg GF8c-valid-floor-record-failed-then-ok-passes 0
has "$TMP/out-GF8c-valid-floor-record-failed-then-ok-passes" 'ON THE DECLARED SINGLE-FAMILY FLOOR' "GF8c a later ok re-arms the floor"
rm -f "$HOME/.himmel/config.json"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" "$(av abc123 claude-floor ok)"
rg GF5-cutover-unset-valid-floor-failed-over-critic-go 0
hasnt "$TMP/out-GF5-cutover-unset-valid-floor-failed-over-critic-go" 'config error' "GF5 cutover unset: a verified floor with an unavailable hard critic is no config error"
has "$TMP/out-GF5-cutover-unset-valid-floor-failed-over-critic-go" 'ON THE DECLARED SINGLE-FAMILY FLOOR' "GF5 cutover unset: the floor is named"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)" '{"kind":"finding","head":"abc123","model":"claude-floor","finding_id":"cf-1","severity":"imp","verdict":""}'
rg GF6-cutover-unset-open-floor-finding-holds 1
has "$TMP/out-GF6-cutover-unset-open-floor-finding-holds" '^HOLD: the declared single-family floor review.*cf-1' "GF6 cutover unset: an unsettled floor finding holds"
printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01"}}\n' > "$HOME/.himmel/config.json"
eval "$gf_def"
g_case anthropic claude-opus-5-5 "$(g_un codex quota-5h)"
rg GF3-no-floor-failed-over-slot-critic-holds 1
hasnt "$TMP/out-GF3-no-floor-failed-over-slot-critic-holds" 'config error' "GF3 without a floor no config error"
rm -f "$HOME/.himmel/config.json"
g_case google gemini-4-neon "$(g_un codex quota-5h)" "$(g_ok std-a claude-haiku-5-5)"
rg G-key-unset-legacy-holds 1
has "$TMP/out-G-key-unset-legacy-holds" '^HOLD: codex \(hard\) is unavailable' "G key unset: codex holds as today"
hasnt "$TMP/out-G-key-unset-legacy-holds" 'cross-family' "G key unset: no family text"
unset CRITICS_JSON GH_STUB_MODE
export CRITICS_JSON="$TMP/w.json" GH_STUB_MODE=clean
W_HOLD='^HOLD: writer family'
w_case() {
  local a authors="$1"; shift
  led "$@"
  for a in $authors; do
    case "$a" in gpt-*) g_lineage openai "$a" ;; claude-*) g_lineage anthropic "$a" ;; *) g_lineage google "$a" ;; esac
  done
}
W_CODEX="$(g_ok codex gpt-6.2-sol)"; W_CLAUDE="$(g_ok claude claude-opus-5-5)"; W_GEMINI="$(g_ok gemini gemini-4-carbon)"
cfg "$TMP/w.json" '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard"},{"slug":"claude","model":"claude-opus-5-5","provider":"test","mode":"best-effort"},{"slug":"gemini","model":"gemini-4-carbon","provider":"test","mode":"best-effort"}]}'
w_case gpt-6.2-sol "$W_CODEX"
rg Wa-gpt-writer-codex-only-holds 1
has "$TMP/out-Wa-gpt-writer-codex-only-holds" "$W_HOLD 'openai' is recorded for PR #42 .*readers at head abc123: openai.*a Claude session that did not write the branch" "Wa the hold names PR, family, head and way out"
t Wa-merge-blocks 2
w_case gpt-6.2-sol "$W_CODEX" "$W_CLAUDE"
rg Wb-gpt-writer-claude-review-go 0
w_case claude-opus-5-5 "$W_CODEX"
rg Wc-claude-writer-codex-go 0
w_case "" "$W_CODEX"
rg Wd-no-record-go 0
cfg "$TMP/w.json" '{"panel":[{"slug":"claude","model":"claude-opus-5-5","provider":"test","mode":"hard"}]}'
w_case claude-opus-5-5 "$W_CLAUDE"
rg Wn-claude-only-install-go 0
w_case claude-opus-5-5 "$W_CLAUDE" "$(av abc123 codex unavailable critic-skipped)" "$(av abc123 coderabbit ok)"
rg Wn2-skip-row-and-coderabbit-go 0
w_case claude-opus-5-5 "$W_CLAUDE" "$(av abc123 codex unavailable timeout)"
rg Wn3-codex-timeout-holds 1
has "$TMP/out-Wn3-codex-timeout-holds" "$W_HOLD 'anthropic'" "Wn3 the hold names Claude"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$HOME/.himmel/config.json"
w_case claude-opus-5-5 "$W_CLAUDE"
rg Wn4-requirement-on-holds 1
has "$TMP/out-Wn4-requirement-on-holds" "$W_HOLD 'anthropic'" "Wn4 the hold names Claude"
rm -f "$HOME/.himmel/config.json"
cfg "$TMP/w.json" '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard"},{"slug":"claude","model":"claude-opus-5-5","provider":"test","mode":"best-effort"},{"slug":"gemini","model":"gemini-4-carbon","provider":"test","mode":"best-effort"}]}'
w_case gpt-6.2-sol "$W_CODEX" "$W_CLAUDE" "$(av abc123 claude unavailable record-failed)"
rg Wj-withdrawn-reading-holds 1
w_case gpt-6.2-sol "$W_CODEX"
CR_LEDGER="$LEDGER" bash "$SCRIPT_DIR/../cr/ledger-append.sh" lineage --branch feat/x --kind-of void \
  --family openai --model gpt-6.2-sol --source t3:fixture --actor chief >/dev/null 2>&1 || { fail=$((fail+1)); echo "FAIL void row did not append"; }
rg Wv-voided-writer-go 0
led "$W_CODEX"; g_lineage unknown auto
rg Wi-unknown-writer-holds 1
has "$TMP/out-Wi-unknown-writer-holds" 'writer family unknown' "Wi the hold names the row"
w_case "claude-opus-5-5 gpt-6.2-sol" "$W_CODEX" "$W_CLAUDE"
rg Wf-two-writers-one-review-each-go 0
w_case "claude-opus-5-5 gpt-6.2-sol" "$W_CODEX"
rg Wf2-two-writers-codex-only-go 0
w_case "claude-opus-5-5 gpt-6.2-sol" "$W_CLAUDE"
rg Wf3-two-writers-claude-only-holds 1
has "$TMP/out-Wf3-two-writers-claude-only-holds" "$W_HOLD 'anthropic' .*run /pr-check" "Wf3 the hold names Claude and the way out"
led "$W_CODEX" '{"kind":"lineage","branch":"feat/x","kind_of":"model","family":"openai","model":"gpt-6.2-sol","source":"t3:forged","actor":"launcher","lineage_mac":"0000000000000000000000000000000000000000000000000000000000000000"}'
rg Wh-unsigned-row-holds 1
has "$TMP/out-Wh-unsigned-row-holds" 'signature does not verify: source=t3:forged model=gpt-6.2-sol' "Wh the hold names the row"
led "$W_CODEX" '{"kind": "lineage", "branch": "feat/x", "kind_of": "model", "family": "openai", "model": "gpt-6.2-sol", "source": "t3:spaced", "actor": "launcher", "lineage_mac": "0000000000000000000000000000000000000000000000000000000000000000"}'
rg Wh2-spaced-row-is-read 1
mkdir -p "$TMP/repo/.git/cr-impl-family/feat"; printf 'gpt\n' > "$TMP/repo/.git/cr-impl-family/feat/x"
w_case gemini-4-neon "$W_CODEX"
rg Wk-record-file-adds-a-writer-holds 1
w_case claude-opus-5-5 "$W_CODEX"
rg Wk2-record-file-beside-claude-go 0
led "$W_CODEX"
rg Wk3-record-file-without-a-row-go 0
rm -f "$LEDGER"; mkdir "$LEDGER"
rg Wl-unreadable-ledger-holds 1
has "$TMP/out-Wl-unreadable-ledger-holds" '^HOLD: the writer record .* cannot be checked' "Wl the hold names the unreadable record"
rmdir "$LEDGER"; rm -rf "$TMP/repo/.git/cr-impl-family"
cfg "$TMP/w.json" '{"panel":[{"slug":"gemini","model":"gemini-4-carbon","provider":"test","mode":"hard"},{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"best-effort"}]}'
w_case gemini-4-neon "$W_GEMINI"
rg We-gemini-writer-gemini-only-holds 1
has "$TMP/out-We-gemini-writer-gemini-only-holds" "$W_HOLD 'google'" "We the hold names google"
w_case gemini-4-neon "$W_GEMINI" "$W_CODEX"
rg We2-gemini-writer-codex-go 0
cfg "$TMP/w.json" '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard"}]}'
export GH_STUB_BRANCH=feat/x GH_STUB_BASE=$MF_B GH_STUB_HEAD=$MF_T
mf_record() { mkdir -p "$TMP/repo/.git/cr-review-rounds/feat"; printf '%s\n' "$1" > "$TMP/repo/.git/cr-review-rounds/feat/x.head"; }
mf_record "$MF_R"
git -C "$TMP/repo" update-ref refs/remotes/origin/main "$MF_B"
led "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)"
g_lineage openai gpt-6.2-sol
rg Wm-carried-review-go 0
led "$(av "$MF_R" codex ok)"
g_lineage openai gpt-6.2-sol
rg Wm2-carried-codex-only-holds 1
led "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)" "$(av "$MF_R" claude unavailable record-failed)"
g_lineage openai gpt-6.2-sol
rg Wm2b-carried-withdrawn-holds 1
rm -f "$TMP/repo/.git/cr-review-rounds/feat/x.head"
W_CARRY="trivial-descendant of reviewed head $MF_R (carried by clear-cr-marker)"
led "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)" "$(av "$MF_T" codex ok '' "$W_CARRY")"
g_lineage openai gpt-6.2-sol
rg Wm3-carry-row-without-a-judge-go-holds 1
led "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)" \
  "{\"kind\":\"judge-go\",\"status\":\"ok\",\"head\":\"$MF_T\",\"branch\":\"feat/x\",\"source\":\"j\"}" "$(av "$MF_T" codex ok '' "$W_CARRY")"
g_lineage openai gpt-6.2-sol
rg Wm4-judge-go-carry-go 0
led "$(av "$MF_R" codex ok)" "$(av "$MF_T" claude ok '' "$W_CARRY")"
g_lineage openai gpt-6.2-sol
rg Wm5-carried-claude-row-is-no-reading 1
cfg "$TMP/w.json" '{"panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","mode":"hard"}]}'
unset GH_STUB_BASE
GH_STUB_HEAD=$MF_R
export CR_FLOOR_KEY_DIR="$TMP/floor-keys"
printf '{"allowFrom":["12345"]}\n' > "$TMP/access.json"; export TELEGRAM_ACCESS_PATH="$TMP/access.json"
node "$SCRIPT_DIR/../handover/claude-floor.mjs" init-key >/dev/null 2>&1 || { fail=$((fail+1)); echo "FAIL floor key init"; }
git -C "$TMP/repo" update-ref refs/remotes/origin/main "$MF_B"
w_base=$(git -C "$TMP/repo" merge-base "$MF_B" "$MF_R")
w_hash=$(git -C "$TMP/repo" -c core.abbrev=10 diff --no-color --no-ext-diff "$w_base...$MF_R" | git -C "$TMP/repo" hash-object --stdin)
mkdir -p "$TMP/repo/.git/cr-floor"
w_art="$TMP/repo/.git/cr-floor/$MF_R.json"
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' \
  "$MF_R" "$w_base" "$w_hash" > "$w_art"
printf '{"id":"00000000-0000-4000-8000-0000000000d1","status":"completed","outcome":{"is_error":false,"session_id":"00000000-0000-4000-8000-000000000001"}}\n' > "$TMP/floor-row.json"
if (cd "$TMP/repo" && node "$SCRIPT_DIR/../handover/claude-floor.mjs" sign "$w_art" "$TMP/floor-row.json" > "$w_art.signed"); then
  mv "$w_art.signed" "$w_art"
else
  fail=$((fail+1)); echo "FAIL floor artifact sign"
fi
W_SPENT="$(av "$MF_R" codex unavailable quota-long)"
W_FLOOR="$(av "$MF_R" claude-floor ok)"
W_FIND="{\"kind\":\"finding\",\"head\":\"$MF_R\",\"model\":\"claude-floor\",\"finding_id\":\"cf-1\",\"severity\":\"imp\",\"verdict\":\"\"}"
W_BOTH="claude-opus-5-5 gpt-6.2-sol"
w_case gpt-6.2-sol "$W_FLOOR" "$(av "$MF_R" codex ok)"
rg Wg10-signed-floor-is-a-reading-without-the-setting 0
w_case gpt-6.2-sol "$(av "$MF_R" codex ok)" "$(av "$MF_R" claude ok)" 'not json'
rg Wg11-damaged-ledger-line-holds 1
has "$TMP/out-Wg11-damaged-ledger-line-holds" 'writer record .* cannot be checked \(1 malformed critic ledger line' "Wg11 the writer check itself holds"
w_case claude-opus-5-5 "$W_FLOOR" "$W_SPENT"
rg Wg-floor-without-fallback-holds 1
has "$TMP/out-Wg-floor-without-fallback-holds" 'CR_FLOOR_FALLBACK' "Wg the hold names the setting"
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$HOME/.himmel/config.json"
rg Wg2-claude-writer-on-stand-in-go 0
has "$TMP/out-Wg2-claude-writer-on-stand-in-go" 'via=claude-floor same_model=1 context_free=1 exhausted=codex\(reason=quota-long\)' "Wg2 the record names the lanes"
w_case gpt-6.2-sol "$W_FLOOR" "$W_SPENT"
rg Wg3-gpt-writer-on-stand-in-go 0
w_case "$W_BOTH" "$W_FLOOR" "$W_SPENT" "$(av "$MF_R" coderabbit ok)"
rg Wg3b-both-writers-beside-coderabbit-go 0
w_case claude-opus-5-5 "$W_FLOOR" "$(av "$MF_R" codex unavailable timeout)"
rg Wg4-floor-beside-a-timeout-holds 1
w_case gpt-6.2-sol "$W_FLOOR" "$W_SPENT" "$W_FIND"
rg Wg5-open-floor-finding-holds 1
w_case gpt-6.2-sol "$W_SPENT"
rg Wg6-no-floor-row-holds 1
export GH_STUB_BASE=$MF_B; GH_STUB_HEAD=$MF_T; mf_record "$MF_R"
w_case claude-opus-5-5 "$W_FLOOR" "$W_SPENT"
rg Wg8-carried-stand-in-go 0
mv "$w_art" "$w_art.kept"
w_tip="$TMP/repo/.git/cr-floor/$MF_T.json"
w_tbase=$(git -C "$TMP/repo" merge-base "$MF_B" "$MF_T")
w_thash=$(git -C "$TMP/repo" -c core.abbrev=10 diff --no-color --no-ext-diff "$w_tbase...$MF_T" | git -C "$TMP/repo" hash-object --stdin)
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"00000000-0000-4000-8000-000000000001","dispatch_id":"00000000-0000-4000-8000-0000000000d1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' \
  "$MF_T" "$w_tbase" "$w_thash" > "$w_tip"
if (cd "$TMP/repo" && node "$SCRIPT_DIR/../handover/claude-floor.mjs" sign "$w_tip" "$TMP/floor-row.json" > "$w_tip.signed"); then
  mv "$w_tip.signed" "$w_tip"
else
  fail=$((fail+1)); echo "FAIL tip floor artifact sign"
fi
rg Wg9-artifact-of-another-head-holds 1
has "$TMP/out-Wg9-artifact-of-another-head-holds" '^HOLD: codex \(hard\) is unavailable' "Wg9 the row is carried and the stand-in is not"
rm -f "$w_tip" "$TMP/repo/.git/cr-review-rounds/feat/x.head"; mv "$w_art.kept" "$w_art"
unset GH_STUB_BASE; GH_STUB_HEAD=$MF_R
w_case "" "$W_FLOOR" "$W_SPENT"
rg Wg7-no-writer-row-stand-in-holds 1
has "$TMP/out-Wg7-no-writer-row-stand-in-holds" '^HOLD: codex \(hard\) is unavailable' "Wg7 codex holds as today"
printf '{"policy":{"CR_SINGLE_FAMILY":"claude"}}\n' > "$HOME/.himmel/config.json"
w_case gpt-6.2-sol "$W_FLOOR" "$W_SPENT"
rg Ws-declared-single-family-gpt-writer-go 0
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only","CR_IMPL_FAMILY_SINCE":"2020-01-01"}}\n' > "$HOME/.himmel/config.json"
w_case claude-opus-5-5 "$W_FLOOR" "$W_SPENT"
rg Wt-family-mode-claude-stand-in-go 0
has "$TMP/out-Wt-family-mode-claude-stand-in-go" 'ON THE CLAUDE STAND-IN' "Wt the stand-in is named"
w_case claude-opus-5-5 "$W_FLOOR" "$(av "$MF_R" codex unavailable timeout)"
rg Wt2-family-mode-timeout-holds 1
w_case claude-opus-5-5 "$W_FLOOR" "$W_SPENT" "$W_FIND"
rg Wt3-family-mode-open-finding-holds 1
w_case "$W_BOTH" "$W_FLOOR" "$W_SPENT"
rg Wt4-family-mode-two-writers-holds 1
mv "$w_art" "$w_art.keep"
jq -c '.session_id = "00000000-0000-4000-8000-000000000009"' "$w_art.keep" > "$w_art"
w_case claude-opus-5-5 "$W_FLOOR" "$W_SPENT"
rg Wt5-family-mode-bad-stamp-holds 1
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$HOME/.himmel/config.json"
w_case gpt-6.2-sol "$W_FLOOR" "$W_SPENT"
rg Wg8-bad-stamp-holds 1
rm -f "$HOME/.himmel/config.json" "$w_art" "$w_art.keep"
git -C "$TMP/repo" update-ref -d refs/remotes/origin/main
unset GH_STUB_HEAD GH_STUB_BRANCH CRITICS_JSON GH_STUB_MODE
led "$CRIT_OK"

QMR="$TMP/pairrepo"
qm_build() {
  mkdir -p "$QMR/scripts/hooks" || return 1
  cd "$QMR" || return 1
  git init -q -b main . && git config user.email t@t.t && git config user.name t || return 1
  git remote add origin https://github.com/o/r.git && git config himmel.coderabbit true || return 1
  printf 'guard_one() { return 0; }\n' > scripts/hooks/guard.sh
  git add -A && git commit -qm base && git update-ref refs/remotes/origin/main HEAD || return 1
  git checkout -qb feat/x || return 1
  printf 'guard_two() { return 1; }\n' >> scripts/hooks/guard.sh
  git commit -qam guard
}
qm_build >/dev/null 2>&1 || { echo "FATAL: cannot build the pair fixture"; exit 1; }
QMH=$(git -C "$QMR" rev-parse HEAD); QMB=$(git -C "$QMR" rev-parse origin/main)
LEDGER="$QMR/.git/cr-critic-scores.jsonl"

qm_reg() {
  printf '{"pair_scope":"%s","panel":[{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","mode":"hard","required":true},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}],"standby":[{"slug":"gemini-api","model":"gemini-4-neon","provider":"gemini-api","route_provider":"gemini-api","max_budget_usd":1,"origin_nwo":"o/r","standby_reserve_usd":25,"roles":["standby","pair"]}]}\n' "$1" > "$TMP/qm.json"
}
qm_reg blast
export CRITICS_BASE_JSON="$TMP/qm.json" GH_STUB_MODE=clean GH_STUB_HEAD="$QMH"
printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01"}}\n' > "$HOME/.himmel/config.json"

cat > "$TMP/qm-forge.js" <<'JS'
const fs = require("fs");
const [ctxFile, ledger, variant, head, base] = process.argv.slice(2);
const ctx = JSON.parse(fs.readFileSync(ctxFile, "utf8"));
const dig = (s) => ctx.base_rows.find((r) => r.slug === s).dispatch.sha256;
const MODEL = { codex: ["gpt-6.2-sol", "openai"], "gemini-api": ["gemini-4-neon", "google"] };
const rows = [];
const row = (o) => rows.push(Object.assign({ branch: "feat/x", head, run: "r1" }, o));
const ok = (s) => {
  row({ kind: "attempt", model: s, attempt: 1, dispatch: dig(s), responding_model: MODEL[s][0], status: "ok" });
  row({ kind: "avail", model: s, status: "ok", responding_model: MODEL[s][0] });
};
const out = (s) => {
  row({ kind: "attempt", model: s, attempt: 1, dispatch: dig(s), responding_model: "", status: "error", reason: "quota-5h" });
  row({ kind: "avail", model: s, status: "unavailable", reason: "quota-5h" });
};
const mem = (s) => ({ slug: s, responding_model: MODEL[s][0], family: MODEL[s][1] });
const pair = (o) => row(Object.assign({ kind: "pair", base, authors: ctx.authors, slot_sha256: ctx.slot_sha256, candidates: [] }, o));
if (variant === "single") ok("codex");
if (variant === "met" || variant === "noavail") {
  ok("codex"); ok("gemini-api");
  pair({ result: "met", first: mem("codex"), second: mem("gemini-api") });
}
if (variant === "onefam") { ok("codex"); pair({ result: "degraded", reason: "one-family", first: mem("codex") }); }
if (variant === "floor") {
  out("codex"); out("gemini-api");
  row({ kind: "avail", model: "claude-floor", status: "ok" });
  pair({ result: "degraded", reason: "floor-only", floor: { slug: "claude" },
    candidates: ["codex", "gemini-api"].map((s) => ({ slug: s, outcome: "lasting", dispatch_sha256: dig(s) })) });
}
const keep = variant === "noavail" ? rows.filter((o) => o.kind !== "avail") : rows;
fs.writeFileSync(ledger, keep.map((o) => JSON.stringify(o)).join("\n") + "\n");
JS

qm_case() {
  local variant="$1" head="${2:-$QMH}" base="${3:-$QMB}" fam
  shift; [ "$#" -eq 0 ] || shift; [ "$#" -eq 0 ] || shift
  [ "$#" -gt 0 ] || set -- anthropic
  if ! { critics_config_resolve "$SCRIPT_DIR/../cr" > "$TMP/qm-slot.json" 2>/dev/null \
    && node "$SCRIPT_DIR/../handover/critic-pair.cjs" context --root "$QMR" --branch feat/x --head "$head" \
      --slot-json "$TMP/qm-slot.json" --families "$(IFS=,; echo "$*")" --origin https://github.com/o/r.git --anchor "$SCRIPT_DIR/../.." > "$TMP/qm-ctx.json" \
    && node "$TMP/qm-forge.js" "$TMP/qm-ctx.json" "$LEDGER" "$variant" "$head" "$base"; }; then
    fail=$((fail+1)); echo "FAIL qm_case $variant did not build"; return 1
  fi
  for fam in "$@"; do
    case "$fam" in
      anthropic) g_lineage anthropic claude-opus-5-5 ;;
      google) g_lineage google gemini-4-neon ;;
    esac
  done
}
QM_HOLD='^HOLD: k=2 pair not met'

line=$(bash "$SCRIPT_DIR/pair-scope.sh" --root "$QMR" --branch feat/x --head "$QMH" --default main 2>/dev/null)
printf '%s\n' "$line" > "$TMP/out-QM4-line"
has "$TMP/out-QM4-line" "^pair (blast|trust) base=$QMB scripts/hooks/guard.sh" "QM4 the fixture head is pair scope with HIMMEL_REPO unset"

qm_case single
rg QM1-one-family-holds 1
has "$TMP/out-QM1-one-family-holds" "$QM_HOLD .*state missing: no-pair-row" "QM1 one accepted family holds"

qm_case met
rg QM2-met-go 0
has "$TMP/out-QM2-met-go" '^NOTE: k=2 met \(google,openai\)' "QM2 the met pair is noted"
hasnt "$TMP/out-QM2-met-go" '^HOLD' "QM2 no hold"
export GH_STUB_LOG="$TMP/calls-QM2-merge.log"
qm_rc=0; cr_merge_gate 42 o/r >"$TMP/out-QM2-merge" 2>"$TMP/err-QM2-merge" || qm_rc=$?
if [ "$qm_rc" = 0 ]; then pass=$((pass+1)); echo "ok   QM2-merge-go"; else fail=$((fail+1)); echo "FAIL QM2-merge-go (rc=$qm_rc want=0)"; fi
has "$TMP/out-QM2-merge" '^NOTE: k=2 met' "QM2 the merge gate notes the pair"

HIMMEL_REPO=relative/anchor rg QM4-relative-anchor-met-holds 1
has "$TMP/out-QM4-relative-anchor-met-holds" "$QM_HOLD .*anchor-unavailable" "QM4 a relative HIMMEL_REPO holds over a met row"

qm_case onefam "$QMH" "$QMB" anthropic google
rg QM3-one-family-degrade-go 0
has "$TMP/out-QM3-one-family-degrade-go" '^NOTE: k=2 degraded \(one-family\)' "QM3 the degrade is noted"
HIMMEL_REPO=relative/anchor rg QM4-relative-anchor-degrade-holds 1
has "$TMP/out-QM4-relative-anchor-degrade-holds" "$QM_HOLD .*anchor-unavailable" "QM4 a relative HIMMEL_REPO holds over a degrade row"

qm_case onefam
rg QM3-forged-degrade-holds 1
has "$TMP/out-QM3-forged-degrade-holds" "$QM_HOLD .*state incomplete: candidates-mismatch" "QM3 a degrade that omits a candidate holds"

QMX=1111111111111111111111111111111111111111
qm_case met "$QMX"
GH_STUB_HEAD=$QMX rg QM4-missing-head-met-holds 1
has "$TMP/out-QM4-missing-head-met-holds" "$QM_HOLD .*no-base" "QM4 a missing head object holds over a met row"
qm_case onefam "$QMX" "$QMB" anthropic google
GH_STUB_HEAD=$QMX rg QM4-missing-head-degrade-holds 1
has "$TMP/out-QM4-missing-head-degrade-holds" "$QM_HOLD " "QM4 a missing head object holds over a degrade row"

qm_case noavail
rg QM5-no-avail-rows-holds 1
has "$TMP/out-QM5-no-avail-rows-holds" "$QM_HOLD .*first-avail-not-ok" "QM5 a pair row without its avail rows holds"

led "$(av "$QMH" gemini-api unavailable pair-reserve)"
_CRG_FAM=anthropic _CRG_FAM_SLOT='' _crg_critic_states "$QMH" gemini-api > "$TMP/out-QM6"
has "$TMP/out-QM6" "^gemini-api.not-selected" "QM6 a pair-reserve row reads not-selected"

qm_case floor
rg QM8-floor-only-degrade-holds 1
has "$TMP/out-QM8-floor-only-degrade-holds" '^NOTE: k=2 degraded \(floor-only\)' "QM8 the floor-only degrade is noted"
has "$TMP/out-QM8-floor-only-degrade-holds" '^HOLD: no cross-family reviewer passed' "QM8 the floor adds no merge authority"

qm_reg all
( cd "$QMR" && git branch -qf main "$(git commit-tree -p "$QMB" -m local "$QMB^{tree}")" ) || { fail=$((fail+1)); echo "FAIL QM9 cannot move local main"; }
qm_case met
rg QM9-refused-met-on-base-go 0
has "$TMP/out-QM9-refused-met-on-base-go" '^NOTE: k=2 met' "QM9 a refused scope accepts a met row on its base"
qm_case met "$QMH" "$QMH"
rg QM9-refused-other-base-holds 1
has "$TMP/out-QM9-refused-other-base-holds" "$QM_HOLD .*base-changed" "QM9 a met row on another base holds"

cd "$TMP/repo" || exit 1
export CRITICS_BASE_JSON="$TMP/critics.json"
unset GH_STUB_HEAD GH_STUB_MODE
rm -f "$HOME/.himmel/config.json"
LEDGER="$TMP/repo/.git/cr-critic-scores.jsonl"
led "$CRIT_OK"

for _lib in review-merge-gate.sh coderabbit-signal.sh; do
    _bare=$(grep -vE '^[[:space:]]*#' "$SCRIPT_DIR/$_lib" | grep -cE '(\$\(|! |^[[:space:]]*)gh (api|pr|run|repo|issue)|\$\{GH_CMD:-gh\}')
    if [ "$_bare" = 0 ]; then pass=$((pass+1)); echo "ok   gh-read-routed-$_lib no bare gh call"
    else fail=$((fail+1)); echo "FAIL gh-read-routed-$_lib has $_bare bare gh call(s)"; fi
done

if [ "${HIMMEL_1495_SELF:-0}" != "1" ]; then
    if CR_MERGE_GATE_OK=1 ARMAUTOMERGE=1 HIMMEL_1495_SELF=1 bash "$SCRIPT_DIR/test-cr-merge-gate.sh" >"$TMP/armed.log" 2>&1; then
        pass=$((pass+1)); echo "ok   hermetic-to-armed-env (self-reinvoke exits 0)"
    else
        fail=$((fail+1)); echo "FAIL hermetic-to-armed-env (startup scrub missing?)"; sed 's/^/  armed: /' "$TMP/armed.log"
    fi
fi

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
