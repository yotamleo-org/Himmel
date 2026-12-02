#!/usr/bin/env bash
# Tests for scripts/lib/review-merge-gate.sh. Hermetic: gh is stubbed.
set -uo pipefail

# An --automerge-armed launching shell carries ARMAUTOMERGE=1 +
# CR_MERGE_GATE_OK=1 by design; an ambient value in the operator's shell must
# not decide the result (the 34e/34f precedent in test-check-ci.sh,
# generalized). cr_merge_gate short-circuits to allow on CR_MERGE_GATE_OK=1
# (review-merge-gate.sh:166) before any gh call, so without this scrub every
# block-case below inherits the bypass and reads rc 0.
unset ARMAUTOMERGE CR_MERGE_GATE_OK

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export GH_READ_ENV_ROOT="$HOME" GH_READ_QUIET=1

# ── stub gh ──────────────────────────────────────────────────────────────────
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
    printf '{"number":42,"headRefOid":"%s","headRefName":"%s","author":{"login":"%s"},"url":"https://github.com/o/r/pull/42"}\n' "${GH_STUB_HEAD:-abc123}" "${GH_STUB_BRANCH:-feat/x}" "${GH_STUB_AUTHOR:-yotamleo}" ;;
  "api graphql")
    case "$GH_STUB_MODE" in
      api-error) exit 1 ;;
      # pageInfo mirrors the real API: the gate's query requests it, so GitHub
      # always returns it (fixtures without it hit the
      # page-completeness BLOCK and mis-fail the allow cases).
      unresolved|cr-degraded-unresolved|cr-absent-unresolved) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
      other-author) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"someuser"}}]}}]}}}}}' ;;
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
# ── the repo the gate runs IN ──────────────────────────────────
# Availability is now a repo-scoped, non-versioned git config, and the gate only
# answers for the repo it is standing in. Every case below calls
# `cr_merge_gate 42 o/r`, so the cwd must BE o/r and must be armed — otherwise
# the gate short-circuits to "allow" and every block-case would pass vacuously.
# Pinned explicitly rather than inherited from the real checkout: the suite must
# not change meaning with the ambient repo's config.
mkdir -p "$TMP/repo"
git -C "$TMP/repo" init --quiet >/dev/null 2>&1
git -C "$TMP/repo" remote add origin https://github.com/o/r.git
git -C "$TMP/repo" config --local himmel.coderabbit true
cd "$TMP/repo" || { echo "FATAL: cannot cd to the test repo"; exit 1; }

# ── the reviewer set ─────────────────────────────────────────────
# The gate reads which reviewers must pass from critics.json and the critic
# states from the CR ledger. Pin a config shaped like the shipped one (codex
# hard + required, claude hard, coderabbit best-effort) and an overlay path that
# does not exist, so the real checkout's critics.local.json never decides a
# case; every case below starts from both critics clean at abc123.
cat > "$TMP/critics.json" <<'JSON'
{"panel":[
 {"slug":"codex","model":"m","provider":"openai-codex","mode":"hard","required":true},
 {"slug":"claude","model":"m","provider":"claude-api","mode":"hard","required":false},
 {"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}
JSON
export CRITICS_BASE_JSON="$TMP/critics.json" CRITICS_LOCAL_JSON="$TMP/no-overlay.json"
unset CRITICS_JSON CR_PROFILE
LEDGER="$TMP/repo/.git/cr-critic-scores.jsonl"
av() { # av <head> <model> <status> [reason] [detail] — one avail ledger row
  printf '{"kind":"avail","head":"%s","model":"%s","status":"%s","reason":"%s","detail":"%s"}' "$1" "$2" "$3" "${4:-}" "${5:-}"
}
CRIT_OK="$(av abc123 codex ok)
$(av abc123 claude ok)"
led() { printf '%s\n' "$@" > "$LEDGER" || { echo "FAIL led: cannot write the fixture ledger $LEDGER"; exit 1; }; }
led "$CRIT_OK"

# hermeticity probe — when this suite re-execs itself under the
# armed bypass env (see the guard at the end), short-circuit here: the startup
# unset has already scrubbed ARMAUTOMERGE/CR_MERGE_GATE_OK, so a block fixture
# must STILL block. Exit 0 = scrub held (rc EXACTLY 2, the block code); any
# other rc — 0 = the bypass leaked and cr_merge_gate failed open, else = a
# broken fixture/gate — exits 1 so an errored probe can never falsely validate
# the guard. Keeps the reinvoked copy to ONE gate call.
if [ "${HIMMEL_1495_SELF:-0}" = "1" ]; then
    export GH_STUB_LOG="$TMP/armed-probe.log"; : > "$GH_STUB_LOG"
    export GH_STUB_MODE=unresolved
    probe_rc=0
    cr_merge_gate 42 o/r >/dev/null 2>&1 || probe_rc=$?
    [ "$probe_rc" = "2" ] || exit 1
    exit 0
fi

t() { # t <name> <expected-rc> — runs cr_merge_gate 42 o/r with current env
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_merge_gate 42 o/r >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}

GH_STUB_MODE=unresolved   t unresolved-cr-thread-blocks 2
GH_STUB_MODE=clean        t resolved-threads-allow 0
GH_STUB_MODE=other-author t other-author-unresolved-allows 0
# zero unresolved on page one + hasNextPage:true = threads the single-page
# query never counted -> BLOCK, not a pass (980-r3)
GH_STUB_MODE=paged        t incomplete-page-blocks 2
# CodeRabbit's commit-status state is
# advisory only — every state below (pending/absent/skipped/failure/paged/an
# identity mismatch reading as absent) prints a NOTE and ALLOWS; only the
# thread + body-findings gates below can still BLOCK.
GH_STUB_MODE=inflight      t cr-status-pending-allows 0
grep -q "^NOTE: CodeRabbit pending" "$TMP/out-cr-status-pending-allows" || { echo "FAIL cr-status-pending NOTE missing"; fail=$((fail+1)); }
# (a) RED case: no CodeRabbit signal at all + 0 threads must now ALLOW (was
# the #1243 regression fixture; supersedes the earlier stance).
GH_STUB_MODE=cr-absent     t cr-status-absent-allows 0
grep -q "^NOTE: CodeRabbit absent" "$TMP/out-cr-status-absent-allows" || { echo "FAIL cr-status-absent NOTE missing"; fail=$((fail+1)); }
grep -q "^BLOCK:" "$TMP/out-cr-status-absent-allows" && { echo "FAIL cr-status-absent-allows unexpectedly BLOCKed"; fail=$((fail+1)); }
GH_STUB_MODE=cr-skipped    t cr-status-skipped-allows 0
GH_STUB_MODE=cr-completed  t cr-status-completed-allows 0
# mirror check-ci's 34d near-miss guard here. Both gates read
# the same coderabbit-signal.sh, so a loosened skip regex must fail in BOTH suites —
# and this is the gate that actually stops a merge.
GH_STUB_MODE=cr-nearmiss   t cr-status-skipish-wording-allows 0
GH_STUB_MODE=cr-failure    t cr-status-failure-allows 0
# Identity, not display name: a status carrying the CodeRabbit
# context + login but a foreign creator.id reads as absent (no identity match)
# — advisory only, same as any other absent read.
GH_STUB_MODE=cr-spoofed    t cr-status-wrong-creator-id-allows 0
# Newest-first ordering: an older pending superseded by success is a pass.
GH_STUB_MODE=cr-superseded t cr-status-superseded-pending-allows 0
# coderabbit-2: a full page with no CodeRabbit on it used to be treated as
# indeterminate and BLOCK; now it is advisory too.
GH_STUB_MODE=cr-paged       t cr-status-page-limit-allows 0
# ...and a match ON the full page is unaffected — still success, still allow.
GH_STUB_MODE=cr-paged-found t cr-status-found-on-full-page-allows 0
# (b) RED case: a rate-limited decline (skip-classified description mentions
# "rate limit") with NO ledger/panel evidence at all + 0 threads must ALLOW —
# the panel-carry lookup that used to gate this is gone entirely
# (cr_ledger_carries_gate is deleted from this file; no ledger fixture is written
# anywhere in this block, proving the read no longer happens).
GH_STUB_MODE=cr-ratelimited t cr-status-ratelimited-allows 0
grep -q "^NOTE: CodeRabbit rate_limited" "$TMP/out-cr-status-ratelimited-allows" || { echo "FAIL cr-status-ratelimited NOTE missing"; fail=$((fail+1)); }
grep -q "^BLOCK:" "$TMP/out-cr-status-ratelimited-allows" && { echo "FAIL cr-status-ratelimited-allows unexpectedly BLOCKed"; fail=$((fail+1)); }
# ...same for the other skip wordings (auto-reviews-disabled, and an
# unenumerated one) — the state collapses to `skipped` regardless of wording,
# and wording no longer decides the verdict at all (advisory either way).
GH_STUB_MODE=cr-skipped       t cr-status-autoreviews-disabled-allows 0
GH_STUB_MODE=cr-skipped-other t cr-status-other-skip-wording-allows 0

# ORDER: the verdict must still be read BEFORE the thread query (coderabbit-10)
# — once CodeRabbit has concluded, the thread set the query below sees is
# final. Assert the ORDER on the gh call log, not just the rc: pair it with an
# unresolved thread so the run still BLOCKs, exercising the order check on a
# non-trivial path.
GH_STUB_MODE=unresolved t cr-order-probe 2
statuses_ln=$(grep -n 'commits/abc123/statuses' "$TMP/calls-cr-order-probe.log" | head -1 | cut -d: -f1)
graphql_ln=$(grep -n 'api graphql' "$TMP/calls-cr-order-probe.log" | head -1 | cut -d: -f1)
if [ -n "$statuses_ln" ] && { [ -z "$graphql_ln" ] || [ "$statuses_ln" -lt "$graphql_ln" ]; }; then
  pass=$((pass+1)); echo "ok   cr-verdict-read-before-threads"
else
  fail=$((fail+1)); echo "FAIL cr-verdict-read-before-threads (statuses@${statuses_ln:-none} graphql@${graphql_ln:-none})"
fi
# (d) RED case: absent CR status + ONE unresolved CodeRabbit thread must still
# BLOCK — the advisory NOTE never suppresses positive thread evidence.
GH_STUB_MODE=cr-absent-unresolved t cr-status-absent-with-unresolved-thread-still-blocks 2
grep -qi "unresolved" "$TMP/out-cr-status-absent-with-unresolved-thread-still-blocks" || { echo "FAIL absent+unresolved-thread block reason missing"; fail=$((fail+1)); }
# pr view itself fails -> rc=3 (selector unresolvable; still an allow, but
# lets the hook retry with a better anchor - codex-1/codex-adv-1 CR round)
GH_STUB_MODE=error        t gh-error-selector-unresolvable 3
# pr view succeeds, downstream graphql fails -> plain rc=0 fail-open
GH_STUB_MODE=api-error    t downstream-api-error-fails-open 0
# codex-1: a DEGRADED verdict query must not short-circuit past the independent
# thread evidence. Verdict-first ordering (coderabbit-10) introduced exactly that
# regression — the early `return 0` on a status-query failure skipped the thread
# check and failed open over an unresolved coderabbit thread. A broken query is
# not evidence; an unresolved thread is.
GH_STUB_MODE=cr-degraded-unresolved t degraded-verdict-still-blocks-on-threads 2

# bypass env short-circuits BEFORE any gh call
GH_STUB_MODE=unresolved CR_MERGE_GATE_OK=1 t bypass-env-allows 0
[ -s "$TMP/calls-bypass-env-allows.log" ] && { echo "FAIL bypass called gh"; fail=$((fail+1)); }
unset CR_MERGE_GATE_OK

GH_STUB_MODE=unresolved CR_PROFILE=none t cr-profile-none-allows 0
[ -s "$TMP/calls-cr-profile-none-allows.log" ] && { echo "FAIL profile-none called gh"; fail=$((fail+1)); }
unset CR_PROFILE

# — the adopter WITHOUT CodeRabbit, at the surface that actually
# blocks `gh pr merge`. This whole gate is CodeRabbit-specific, so with no
# CodeRabbit the coderabbit row is absent: the gate still reads the PR head
# for the critics, but spends no CodeRabbit call (no status, no threads).
# Pre-1125 this shape BLOCKED every merge on "absent", forever, until the
# adopter discovered CR_PROFILE=none.
GH_STUB_MODE=unresolved CR_APP=0 t cr-app-absent-allows 0
grep -qE 'statuses|api graphql' "$TMP/calls-cr-app-absent-allows.log" && { echo "FAIL cr-app-absent made a CodeRabbit call"; fail=$((fail+1)); }
unset CR_APP

# The marker is what arms this suite, so prove the gate is really
# keyed on it: same blocking fixture, marker off -> allow. Default-disarmed is
# the posture, and an unarmed repo is now the DEFAULT an adopter lands on.
git -C "$TMP/repo" config --local --unset himmel.coderabbit
GH_STUB_MODE=unresolved t unarmed-repo-allows 0
grep -qE 'statuses|api graphql' "$TMP/calls-unarmed-repo-allows.log" && { echo "FAIL unarmed repo made a CodeRabbit call"; fail=$((fail+1)); }
git -C "$TMP/repo" config --local himmel.coderabbit true

# codex-adv-2 — availability describes THIS clone, so it must not be applied to a
# foreign --repo target. Local is armed (o/r); the merge targets other/thing,
# which we hold no signal for -> no gate, and no gh call spent guessing. Before
# this, the local answer leaked onto any --repo target: it would falsely BLOCK a
# target without CodeRabbit and falsely PASS one that uses it.
GH_STUB_LOG="$TMP/calls-foreign.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
foreign_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 other/thing >/dev/null 2>&1 || foreign_rc=$?
if [ "$foreign_rc" = 0 ]; then pass=$((pass+1)); echo "ok   foreign-repo-target-not-gated"
else fail=$((fail+1)); echo "FAIL foreign-repo-target-not-gated (rc=$foreign_rc want=0)"; fi
[ -s "$TMP/calls-foreign.log" ] && { echo "FAIL foreign target called gh"; fail=$((fail+1)); }

# ...but ONLY a well-formed owner/name is a foreign target. A MIS-TOKENIZED repo
# value (here: the quotes survived extraction) must NOT be
# read as "some other repo" and waved through — treating garbage as foreign would
# let `--repo "o/r"` silently disable this gate, a worse bypass than the one the
# foreign check closes. Real gh rejects such a value, so the faithful outcome is
# the rc=3 re-anchor path (coderabbit-10): the gate did NOT wave it through, and
# the hook re-anchors on the cwd branch. The property under test is "not 0".
GH_STUB_LOG="$TMP/calls-malformed.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
malformed_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 '"o/r"' >/dev/null 2>&1 || malformed_rc=$?
if [ "$malformed_rc" = 3 ]; then pass=$((pass+1)); echo "ok   malformed-repo-value-reanchors-not-waved-through"
else fail=$((fail+1)); echo "FAIL malformed-repo-value-reanchors-not-waved-through (rc=$malformed_rc want=3)"; fi

# coderabbit-9 — a mere SPELLING of the local repo must not read as foreign and
# skip the gate. Both are `o/r`, gh's own accepted forms:
#   O/R            GitHub owner/name is case-INSENSITIVE
#   github.com/o/r gh accepts [HOST/]OWNER/REPO
# Each must still BLOCK on the unresolved thread (rc 2), not be waved through.
for spelling in 'O/R' 'github.com/o/r' 'GitHub.com/O/r'; do
    GH_STUB_LOG="$TMP/calls-spell.log"; : > "$GH_STUB_LOG"
    export GH_STUB_LOG
    spell_rc=0
    GH_STUB_MODE=unresolved cr_merge_gate 42 "$spelling" >/dev/null 2>&1 || spell_rc=$?
    if [ "$spell_rc" = 2 ]; then pass=$((pass+1)); echo "ok   local-repo-spelling-still-gated ($spelling)"
    else fail=$((fail+1)); echo "FAIL local-repo-spelling-still-gated ($spelling) (rc=$spell_rc want=2)"; fi
done

# coderabbit-11 — the flip side of coderabbit-9: same owner/name on a DIFFERENT
# host is a DIFFERENT repo. Origin is github.com/o/r (armed); a merge targeting
# ghe.example.com/o/r must be treated FOREIGN (no signal, no gate), not gated
# with the local github answer. Dropping the host made these collide.
GH_STUB_LOG="$TMP/calls-crosshost.log"; : > "$GH_STUB_LOG"
export GH_STUB_LOG
crosshost_rc=0
GH_STUB_MODE=unresolved cr_merge_gate 42 ghe.example.com/o/r >/dev/null 2>&1 || crosshost_rc=$?
if [ "$crosshost_rc" = 0 ]; then pass=$((pass+1)); echo "ok   cross-host-same-nwo-not-gated"
else fail=$((fail+1)); echo "FAIL cross-host-same-nwo-not-gated (rc=$crosshost_rc want=0)"; fi
[ -s "$TMP/calls-crosshost.log" ] && { echo "FAIL cross-host target called gh"; fail=$((fail+1)); }

# coderabbit-15 — an ssh://git@HOST/o/r origin must still identify the LOCAL
# repo, so a merge targeting its OWN o/r is gated, not waved through as foreign.
# The `git@` userinfo used to survive into the canonical form, whose `@` failed
# the charset check -> local unidentifiable -> every --repo bypassed the gate.
# Fresh armed repo with an ssh origin (the shared o/r stub repo uses https).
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

# CodeRabbit port-normalization finding, PR #1470 — a scheme-style origin with
# an explicit PORT must still identify the LOCAL repo. `ssh://git@ghe.example.
# com:2222/o/r` left ":2222" glued onto the host segment; _cmg_canon_nwo's
# charset check rejects ':', so the local clone became unidentifiable and a
# matching `--repo ghe.example.com/o/r` was waved through as foreign. `--repo`
# itself never carries a port, so the two must still compare equal once the
# origin's port is stripped.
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

# Same finding, https origin on a custom port (no userinfo, so this exercises
# the plain scheme-style path rather than the `@`-stripping added by
# coderabbit-15).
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

# ── review-BODY findings (S1) — checks/threads clean on
# every mode below (default graphql/statuses fixtures), so these exercise
# the body gate in isolation ────────────────────────────────────────────────
GH_STUB_MODE=body-outside t body-outside-diff-blocks 2
GH_STUB_MODE=body-nitpick t body-nitpick-allows-with-note 0
# rc 2 anti-drift canary: the body SHOWS "Outside diff" but the count won't
# parse — positive evidence of an unparseable finding, BLOCKS (spec §4),
# unlike the rc 1 infra case below which fails OPEN.
GH_STUB_MODE=body-drift   t body-drift-canary-blocks 2
# rc 1 infrastructure failure (the reviews query itself errors) fails OPEN,
# mirroring cr_degraded — a broken query is not evidence.
GH_STUB_MODE=body-error   t body-infra-error-fails-open 0

# The count-only stub ("Outside diff range comments (2)", no parseable finding
# bodies) is header/extraction MISMATCH — format drift, so it BLOCKS
# as unparseable, not as a listed finding.
grep -qi "format drift\|cannot count" "$TMP/out-body-outside-diff-blocks" || { echo "FAIL body-outside block reason missing"; fail=$((fail+1)); }
# the note rides stderr, NOT stdout (codex CR round): block-unresolved-
# cr-merge.sh only captures+prints `reason=$(cr_merge_gate ...)` on a BLOCK
# (rc 2) — a stdout echo on the allow path would be captured into $reason
# and silently dropped on every allow.
grep -qi "nitpick=1" "$TMP/err-body-nitpick-allows-with-note" || { echo "FAIL body-nitpick ALLOW note missing on stderr"; fail=$((fail+1)); }
[ -s "$TMP/out-body-nitpick-allows-with-note" ] && { echo "FAIL body-nitpick note leaked onto stdout"; fail=$((fail+1)); }
grep -qi "format drift\|cannot count" "$TMP/out-body-drift-canary-blocks" || { echo "FAIL body-drift block reason missing"; fail=$((fail+1)); }
grep -qi "degraded" "$TMP/err-body-infra-error-fails-open" || { echo "FAIL body-infra degradation note missing"; fail=$((fail+1)); }

# ── an outside-diff finding can be DISPOSITIONED (a ledger row at
# THIS head: deferred + tracked ticket + reason, or disproved + reason) instead
# of costing a commit + a discarded CodeRabbit review. The passing row is R11's
# control; every negative is ONE field of it changed (a blanket failure would
# otherwise make every block pass vacuously). ─────────────────────────────────
FIXD="$SCRIPT_DIR/fixtures/cr-body"
OD_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl"
OD_ROW='{"kind":"finding","ts":"2026-09-19T00:00:00Z","branch":"feat/x","head":"abc123","model":"coderabbit-outside","finding_id":"cr-od-39c3193c8945","severity":"sug","file":".pre-commit-config.yaml","line":459,"verdict":"deferred","artifact":"diff","perspective":"off","deferred_to":"HIMMEL-9001","reason":"tracked separately"}'
od_ledger() { printf '%s\n' "$CRIT_OK" "$@" > "$OD_LEDGER"; }
od_variant() { printf '%s' "$OD_ROW" | jq -c "$1"; }
export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"

od_ledger
GH_STUB_MODE=body-file t od-undispositioned-blocks 2
grep -qi "outside-diff-range finding" "$TMP/out-od-undispositioned-blocks" || { echo "FAIL od-undispositioned block reason missing"; fail=$((fail+1)); }
# the recipe hint names --branch so a ledger-append run from a worker resolves the PR branch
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

# header (2) but ONE finding parses out: format drift, blocks even WITH a row.
sed 's/Outside diff range comments (1)/Outside diff range comments (2)/' "$GH_STUB_BODY_FILE" > "$TMP/od-count2.txt"
od_ledger "$OD_ROW"
GH_STUB_BODY_FILE="$TMP/od-count2.txt" GH_STUB_MODE=body-file t od-header-count-mismatch-blocks 2
grep -qi "format drift\|cannot count" "$TMP/out-od-header-count-mismatch-blocks" || { echo "FAIL od-mismatch block reason missing"; fail=$((fail+1)); }

# gate integrity: the ledger path is fixed; an env-pointed forged ledger is ignored.
od_ledger
printf '%s\n' "$OD_ROW" > "$TMP/forged-ledger.jsonl"
CR_LEDGER="$TMP/forged-ledger.jsonl" GH_STUB_MODE=body-file t od-env-forged-ledger-ignored-blocks 2
od_ledger
export -n GH_STUB_BODY_FILE; unset GH_STUB_BODY_FILE

# ── operator ruling: best effort covers ABSENCE
# only. This head (abc123) carries no CodeRabbit review of its own, but a
# PRIOR head (shaOLD) carries a real outside-diff finding CodeRabbit DID
# post — that finding still blocks until dispositioned; the gate reads the
# governing prior review instead of the silent current head. ───────────────
export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"

od_ledger
GH_STUB_MODE=body-a2-file t a2-prior-head-undispositioned-blocks 2
grep -qi "not dispositioned" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block reason missing 'not dispositioned'"; fail=$((fail+1)); }
grep -q "shaOLD" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block does not name the governing prior head"; fail=$((fail+1)); }
grep -q "cr-od-39c3193c8945" "$TMP/out-a2-prior-head-undispositioned-blocks" || { echo "FAIL a2-prior-head-undispositioned block does not list the finding id"; fail=$((fail+1)); }

od_ledger "$(od_variant '.head="shaOLD"')"
GH_STUB_MODE=body-a2-file t a2-dispositioned-at-prior-head-allows 0
grep -qi "dispositioned=1" "$TMP/err-a2-dispositioned-at-prior-head-allows" || { echo "FAIL a2-dispositioned-at-prior-head ALLOW note missing on stderr"; fail=$((fail+1)); }

# the SAME finding disposed at the WRONG head (abc123, the certified head that
# carries no review) instead of the governing prior head (shaOLD): still blocks.
od_ledger "$(od_variant '.head="abc123"')"
GH_STUB_MODE=body-a2-file t a2-dispositioned-at-wrong-head-blocks 2

od_ledger
GH_STUB_MODE=body-a2-drift t a2-unparseable-prior-body-blocks 2
grep -qi "format drift" "$TMP/out-a2-unparseable-prior-body-blocks" || { echo "FAIL a2-unparseable-prior-body block reason missing 'format drift'"; fail=$((fail+1)); }

# TWO prior heads carry outside-diff findings (shaOLD older,
# shaOLD2 newer; abc123 has no review). Every prior head governs, each finding
# dispositioned at the head that raised it — the newer prior review must never
# mask the older one's finding (mirrors check-ci's 39e..39h).
export GH_STUB_BODY_FILE2="$FIXD/pr-777-outside-the-diff-range.body.txt"
OD_A3_ROW_OLD=$(od_variant '.head="shaOLD"')
OD_A3_ROW_NEW=$(od_variant '.finding_id="cr-od-2b1a31ba0692" | .severity="imp" | .file="marketplace/plugins/himmel-ops/README.md" | .line="80-91" | .head="shaOLD2"')

od_ledger
GH_STUB_MODE=body-a3-file t a3-two-prior-heads-nothing-dispositioned-blocks 2
grep -q "cr-od-39c3193c8945" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not list the older head's finding"; fail=$((fail+1)); }
grep -q "cr-od-2b1a31ba0692" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not list the newer head's finding"; fail=$((fail+1)); }
grep -q "shaOLD2" "$TMP/out-a3-two-prior-heads-nothing-dispositioned-blocks" || { echo "FAIL a3-nothing-dispositioned block does not name the newer prior head"; fail=$((fail+1)); }

# the RED case: only the NEWER prior head dispositioned — the older head's
# finding must still block (at base the gate reads only the latest prior head
# and allows this).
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

# the review-FRESHNESS mechanism (cr_review_freshness
# / cr_review_walkthrough in cr-review-freshness.sh) is removed from this gate
# entirely — CodeRabbit's verdict, including a stale-anchored review object, is
# advisory only. Regression pin: a "stale" freshness fixture has zero effect
# (allow, not block) and — the stronger claim — the freshness endpoint itself
# is never even queried anymore.
GH_STUB_MODE=clean GH_STUB_FRESHNESS=stale t freshness-stale-no-longer-blocks 0
grep -qi "reviews(last:" "$TMP/calls-freshness-stale-no-longer-blocks.log" && { echo "FAIL freshness-stale-no-longer-blocks still queries the removed freshness endpoint"; fail=$((fail+1)); }

# block reason lands on stdout
grep -qi "unresolved" "$TMP/out-unresolved-cr-thread-blocks" || { echo "FAIL block reason missing"; fail=$((fail+1)); }
# degradation notes land on stderr on both fail-open shapes
grep -qi "degraded" "$TMP/err-gh-error-selector-unresolvable" || { echo "FAIL degradation note missing (rc3)"; fail=$((fail+1)); }
grep -qi "degraded" "$TMP/err-downstream-api-error-fails-open" || { echo "FAIL degradation note missing (rc0)"; fail=$((fail+1)); }

# ── reviewer modes — hard / best-effort, a distinct rate-limited
# state, config error vs degraded. Rows RL0, M1-M23 and H16 of the plan's RED
# tables; cr_reviewer_gate is the shared predicate, cr_merge_gate its merge
# caller (HOLD reads as BLOCK there). ─────────────────────────────────────────
rg() { # rg <name> <expected-rc> — cr_reviewer_gate 42 <head> o/r with current env
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_reviewer_gate 42 "${GH_STUB_HEAD:-abc123}" o/r >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
has() { # has <file> <ERE> <label>
  if grep -qE -- "$2" "$1" 2>/dev/null; then pass=$((pass+1)); echo "ok   $3"
  else fail=$((fail+1)); echo "FAIL $3 (no /$2/ in $(basename "$1"))"; fi
}
hasnt() { # hasnt <file> <ERE> <label>
  if grep -qE -- "$2" "$1" 2>/dev/null; then fail=$((fail+1)); echo "FAIL $3 (/$2/ in $(basename "$1"))"
  else pass=$((pass+1)); echo "ok   $3"; fi
}
alerts() { grep -c '^ALERT:' "$1" 2>/dev/null || true; }
cfg() { # cfg <file> <json> — write a config file for CRITICS_JSON / the overlay
  printf '%s\n' "$2" > "$1"
}
RL_COMMENTS="$SCRIPT_DIR/fixtures/cr-ratelimit/pr-3215-comments.json"
ABSENT_DETAIL='critic-first-pass.sh: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)) - clean no-op'
led "$CRIT_OK"

# RL0 — the #2214 status shape is rate_limited, never clean, never absent.
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-ratelimited GH_STUB_LOG="$TMP/calls-rl0.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ "$rl_out" = rate_limited ]; then pass=$((pass+1)); echo "ok   RL0-status-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0-status-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
# RL0b — the #3215 comment shape: the bot's "Rate Limit Exceeded" reply after
# this head's trigger comment, with no rate-limited status at the head.
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" GH_STUB_LOG="$TMP/calls-rl0b.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ "$rl_out" = rate_limited ]; then pass=$((pass+1)); echo "ok   RL0b-comment-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0b-comment-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
# ...the same reply BEFORE this head was committed belongs to an older head.
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" GH_STUB_COMMIT_DATE=2026-10-19T20:00:00Z GH_STUB_LOG="$TMP/calls-rl0c.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ -z "$rl_out" ]; then pass=$((pass+1)); echo "ok   RL0c-older-head-comment-not-this-head"
else fail=$((fail+1)); echo "FAIL RL0c-older-head-comment-not-this-head (rc=$rl_rc out=[$rl_out])"; fi
# ...and a completed review is not rate-limited.
rl_rc=0; rl_out=$(GH_STUB_MODE=cr-completed GH_STUB_LOG="$TMP/calls-rl0d.log" cr_signal_rate_limit o r 42 abc123) || rl_rc=$?
if [ "$rl_rc" = 0 ] && [ -z "$rl_out" ]; then pass=$((pass+1)); echo "ok   RL0d-completed-not-rate-limited"
else fail=$((fail+1)); echo "FAIL RL0d-completed-not-rate-limited (rc=$rl_rc out=[$rl_out])"; fi
# RL1 — the comment shape on the first round, critics clean: relaxed, GO.
GH_STUB_MODE=cr-absent GH_STUB_COMMENTS_FILE="$RL_COMMENTS" rg RL1-comment-rate-limited-relaxed-go 0
has "$TMP/err-RL1-comment-rate-limited-relaxed-go" 'coderabbit best-effort relaxed\(rate_limited\)' "RL1 state line names rate_limited"

# M1 — H/H/BE, all clean.
GH_STUB_MODE=clean rg M1-all-clean-go 0
has "$TMP/err-M1-all-clean-go" 'codex hard pass · claude hard pass · coderabbit best-effort pass' "M1 state line"
GH_STUB_MODE=clean t M1-merge-all-clean-allows 0
# Resolver stderr (a node warning) never mixes into the config JSON.
printf '%s\n' 'process.stderr.write("(node) warning noise\n");' > "$TMP/noise.js"
NODE_OPTIONS="--require $TMP/noise.js" GH_STUB_MODE=clean rg resolver-stderr-kept-apart-go 0
has "$TMP/err-resolver-stderr-kept-apart-go" 'codex hard pass · claude hard pass' "resolver stderr kept apart: state line"
NODE_OPTIONS="--require $TMP/noise.js" GH_STUB_MODE=clean t resolver-stderr-merge-allows 0
hasnt "$TMP/err-resolver-stderr-merge-allows" 'degraded' "resolver stderr kept apart: merge not degraded"
# M2 — codex unavailable: HOLD + one alert; the merge blocks.
led "$(av abc123m2 codex unavailable timeout)" "$(av abc123m2 claude ok)"
GH_STUB_HEAD=abc123m2 GH_STUB_MODE=clean rg M2-codex-unavailable-holds 1
has "$TMP/out-M2-codex-unavailable-holds" '^HOLD: .*codex' "M2 HOLD names codex"
if [ "$(alerts "$TMP/err-M2-codex-unavailable-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M2 one alert"; else fail=$((fail+1)); echo "FAIL M2 one alert"; fi
GH_STUB_HEAD=abc123m2 GH_STUB_MODE=clean t M2-merge-blocks 2
has "$TMP/out-M2-merge-blocks" '^BLOCK: .*codex' "M2 merge BLOCK names codex"
# M3 — claude unavailable (bank not PROCEED is a refusal, not absence): HOLD;
# the second call at the same head does not alert again.
led "$(av abc123m3 codex ok)" "$(av abc123m3 claude unavailable critic-skipped 'claude critic SKIPPED (bank not PROCEED) - clean no-op')"
GH_STUB_HEAD=abc123m3 GH_STUB_MODE=clean rg M3-claude-unavailable-holds 1
GH_STUB_HEAD=abc123m3 GH_STUB_MODE=clean rg M3-second-call-holds 1
a1=$(alerts "$TMP/err-M3-claude-unavailable-holds"); a2=$(alerts "$TMP/err-M3-second-call-holds")
if [ "$a1" = 1 ] && [ "$a2" = 0 ]; then pass=$((pass+1)); echo "ok   M3 alert once per head"; else fail=$((fail+1)); echo "FAIL M3 alert once per head (first=$a1 second=$a2)"; fi
# M4 — coderabbit rate-limited (status), critics clean: relaxed, GO.
led "$CRIT_OK"
GH_STUB_MODE=cr-ratelimited rg M4-coderabbit-rate-limited-go 0
has "$TMP/err-M4-coderabbit-rate-limited-go" 'relaxed\(rate_limited\)' "M4 relaxed(rate_limited)"
# M5 — a posted, unresolved coderabbit finding holds in best-effort mode too.
GH_STUB_MODE=unresolved rg M5-coderabbit-finding-holds 1
has "$TMP/out-M5-coderabbit-finding-holds" '^HOLD: .*unresolved CodeRabbit review thread' "M5 HOLD names the thread"
GH_STUB_MODE=clean rg M5-resolved-go 0
# M6 — every row best-effort: no hard reviewer, config error.
cfg "$TMP/m6.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"},{"slug":"claude","provider":"claude-api","mode":"best-effort"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
CRITICS_JSON="$TMP/m6.json" GH_STUB_MODE=clean rg M6-all-best-effort-config-error 2
has "$TMP/out-M6-all-best-effort-config-error" '^cr-reviewer-gate: config error: .*m6\.json: .*no hard reviewer' "M6 names the file"
CRITICS_JSON="$TMP/m6.json" GH_STUB_MODE=clean t M6-merge-blocks 2
# M7 — claude absent (lane off) + coderabbit rate-limited: the set is codex.
led "$(av abc123 codex ok)" "$(av abc123 claude unavailable critic-skipped "$ABSENT_DETAIL")"
GH_STUB_MODE=cr-ratelimited rg M7-claude-absent-codex-only-go 0
has "$TMP/err-M7-claude-absent-codex-only-go" 'claude hard absent\(api lane is OFF\)' "M7 claude absent(api lane is OFF)"
# M8' — neither critic configured, no review value: config error.
cfg "$TMP/m8.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"hard"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
led "$(av abc123 codex unavailable critic-skipped 'refused: no ANTHROPIC_API_KEY and no key file')" "$(av abc123 claude unavailable critic-skipped "$ABSENT_DETAIL")"
CRITICS_JSON="$TMP/m8.json" GH_STUB_MODE=clean rg "M8p-none-configured-config-error" 2
# M8'' — the same with review: no_code_review: GO on CI alone, a NOTE, no gh.
cfg "$TMP/m8b.json" '{"review":"no_code_review","panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"hard"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=unresolved rg "M8pp-no-code-review-go" 0
has "$TMP/out-M8pp-no-code-review-go" '^NOTE: .*no_code_review' "M8'' NOTE names no_code_review"
if [ -s "$TMP/calls-M8pp-no-code-review-go.log" ]; then fail=$((fail+1)); echo "FAIL M8'' called gh"; else pass=$((pass+1)); echo "ok   M8'' no gh call"; fi
# M9 — overlay makes coderabbit hard (full row): rate-limited holds + alerts.
led "$(av abc123m9 codex ok)" "$(av abc123m9 claude ok)"
cfg "$TMP/m9.json" '{"panel":[{"slug":"coderabbit","provider":"github-app","mode":"hard"}]}'
CRITICS_LOCAL_JSON="$TMP/m9.json" GH_STUB_HEAD=abc123m9 GH_STUB_MODE=cr-ratelimited rg M9-hard-coderabbit-rate-limited-holds 1
if [ "$(alerts "$TMP/err-M9-hard-coderabbit-rate-limited-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M9 one alert"; else fail=$((fail+1)); echo "FAIL M9 one alert"; fi
# M10 — H/BE/BE: claude's open finding still holds (a posted finding blocks).
cfg "$TMP/m10.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"hard"},{"slug":"claude","provider":"claude-api","mode":"best-effort"},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}'
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-1","severity":"imp","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-best-effort-claude-finding-holds 1
has "$TMP/out-M10-best-effort-claude-finding-holds" '^HOLD: .*claude.*claude-1' "M10 HOLD names the finding"
# ...a tracked deferral disposes it.
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-1","severity":"imp","verdict":"deferred","deferred_to":"HIMMEL-9001","reason":"tracked"}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-deferred-finding-go 0
# ...a posted finding holds whatever the reviewer's availability row says.
led "$(av abc123 codex ok)" "$(av abc123 claude unavailable claude-credit-exhausted)" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-2","severity":"imp","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-finding-without-ok-row-holds 1
has "$TMP/out-M10-finding-without-ok-row-holds" '^HOLD: .*claude.*claude-2' "M10 HOLD names the finding without an ok row"
led "$(av abc123 codex ok)" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-3","severity":"crit","verdict":""}'
CRITICS_JSON="$TMP/m10.json" GH_STUB_MODE=clean rg M10-finding-without-avail-row-holds 1
# Advisory findings stay visible without holding; precision at the floor restores hard mode.
led "$CRIT_OK" '{"kind":"finding","head":"abc123","model":"claude","finding_id":"claude-advisory-critical","severity":"crit","verdict":""}'
GH_STUB_MODE=clean t advisory-hard-claude-control-blocks 2
has_no_claude_row="$(jq '[.panel[] | select(.slug == "claude")] | length' "$SCRIPT_DIR/../cr/critics.json")"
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
CRITICS_JSON="$SCRIPT_DIR/../cr/critics.json" GH_STUB_MODE=clean t advisory-codex-after-blocks 2
CRITICS_JSON="$TMP/advisory.json" GH_STUB_MODE=clean t advisory-config-codex-still-blocks 2
has "$TMP/out-advisory-codex-after-blocks" '^BLOCK: .*codex.*codex-advisory-control' "codex finding still blocks with shipped config"
led "$CRIT_OK"
export GH_STUB_BODY_FILE="$FIXD/pr-777-outside-diff-blockquote.body.txt"
CRITICS_JSON="$SCRIPT_DIR/../cr/critics.json" GH_STUB_MODE=body-file t advisory-shipped-outside-finding-note 0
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
# M11 — overlay drops claude: the Codex-only gate.
led "$(av abc123 codex ok)"
cfg "$TMP/m11.json" '{"panel":[{"slug":"claude","drop":true}]}'
CRITICS_LOCAL_JSON="$TMP/m11.json" GH_STUB_MODE=cr-ratelimited rg M11-drop-claude-codex-only-go 0
hasnt "$TMP/err-M11-drop-claude-codex-only-go" 'claude' "M11 claude not in the set"
# M12 — mode soft: config error.
cfg "$TMP/m12.json" '{"panel":[{"slug":"codex","mode":"soft"}]}'
CRITICS_LOCAL_JSON="$TMP/m12.json" GH_STUB_MODE=clean rg M12-mode-soft-config-error 2
has "$TMP/out-M12-mode-soft-config-error" '^cr-reviewer-gate: config error: .*m12\.json: .*soft' "M12 names file and value"
# M13 — field-wise overlay keeps provider github-app: hard + rate-limited holds.
led "$(av abc123m13 codex ok)" "$(av abc123m13 claude ok)"
cfg "$TMP/m13.json" '{"panel":[{"slug":"coderabbit","mode":"hard"}]}'
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_HEAD=abc123m13 GH_STUB_MODE=cr-ratelimited rg M13-fieldwise-hard-coderabbit-holds 1
has "$TMP/err-M13-fieldwise-hard-coderabbit-holds" 'coderabbit hard unavailable\(rate_limited\)' "M13 coderabbit hard unavailable(rate_limited)"
# M14 — CR_PROFILE=none resolves to no_code_review: GO, NOTE, no gh.
led "$CRIT_OK"
CR_PROFILE=none GH_STUB_MODE=unresolved rg M14-cr-profile-none-go 0
has "$TMP/out-M14-cr-profile-none-go" 'no_code_review' "M14 NOTE names no_code_review"
if [ -s "$TMP/calls-M14-cr-profile-none-go.log" ]; then fail=$((fail+1)); echo "FAIL M14 called gh"; else pass=$((pass+1)); echo "ok   M14 no gh call"; fi
# M15 — docs-audit lane: both critics tier-excluded.
led "$(av abc123 codex unavailable tier-excluded)" "$(av abc123 claude unavailable tier-excluded)"
GH_STUB_MODE=clean rg M15-docs-audit-no-value-config-error 2
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=clean rg M15-docs-audit-no-code-review-go 0
# M16 — both critics keep-one-skipped.
led "$(av abc123 codex unavailable keep-one-skipped)" "$(av abc123 claude unavailable keep-one-skipped)"
GH_STUB_MODE=clean rg M16-keep-one-no-value-config-error 2
CRITICS_JSON="$TMP/m8b.json" GH_STUB_MODE=clean rg M16-keep-one-no-code-review-go 0
# M17 — no critic rows at the head (a .github/ one-liner is never trivial, so
# nothing carries): codex and claude must pass, so it holds.
led "$(av otherhead codex ok)"
GH_STUB_MODE=clean rg M17-no-critic-rows-holds 1
has "$TMP/err-M17-no-critic-rows-holds" 'codex hard not-yet-run' "M17 codex not-yet-run"
# M18 — required codex with no key anywhere: unavailable, HOLD + alert.
led "$(av abc123m18 codex unavailable critic-skipped 'refused: no ANTHROPIC_API_KEY and no key file')" "$(av abc123m18 claude ok)"
GH_STUB_HEAD=abc123m18 GH_STUB_MODE=clean rg M18-required-codex-absent-holds 1
if [ "$(alerts "$TMP/err-M18-required-codex-absent-holds")" = 1 ]; then pass=$((pass+1)); echo "ok   M18 one alert"; else fail=$((fail+1)); echo "FAIL M18 one alert"; fi
# M19 — an overlay that does not parse: config error naming the file.
printf '{"panel":[{"slug":"codex",}]}\n' > "$TMP/m19.json"
led "$CRIT_OK"
CRITICS_LOCAL_JSON="$TMP/m19.json" GH_STUB_MODE=clean rg M19-overlay-syntax-config-error 2
has "$TMP/out-M19-overlay-syntax-config-error" 'm19\.json: does not parse' "M19 names the file"
CRITICS_LOCAL_JSON="$TMP/m19.json" GH_STUB_MODE=clean t M19-merge-blocks 2
# M21 — hard coderabbit, armed, no status at the head: hold.
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=cr-absent rg M21-hard-coderabbit-no-status-holds 1
# M22 — best-effort CodeRabbit still reviewing: relaxed with a NOTE.
GH_STUB_MODE=inflight rg M22-best-effort-pending-relaxed 0
has "$TMP/out-M22-best-effort-pending-relaxed" '^NOTE: CodeRabbit pending' "M22 NOTE"
has "$TMP/err-M22-best-effort-pending-relaxed" 'relaxed\(in-progress\)' "M22 relaxed(in-progress)"
# M23 — gh API error: the release never fails open (rc 3), the merge does.
GH_STUB_MODE=api-error rg M23-api-error-degraded 3
GH_STUB_MODE=api-error t M23-merge-allows-degraded 0
has "$TMP/err-M23-merge-allows-degraded" 'degraded' "M23 merge degraded note"
# Armed clone, critic ledger unreadable (a torn line, or no ledger): every hard
# or required critic holds; the merge blocks instead of failing open.
led "$CRIT_OK" '{"kind":"avail","head":"abc123","model":"codex"'
GH_STUB_MODE=clean rg armed-torn-ledger-holds 1
has "$TMP/out-armed-torn-ledger-holds" '^HOLD: codex .*malformed critic ledger' "armed torn ledger HOLD names codex"
has "$TMP/out-armed-torn-ledger-holds" '^HOLD: claude ' "armed torn ledger holds hard claude"
GH_STUB_MODE=clean t armed-torn-ledger-merge-blocks 2
rm -f "$LEDGER"
GH_STUB_MODE=clean t armed-no-ledger-merge-blocks 2
led "$CRIT_OK"
# ...and a hard CodeRabbit row whose reads fail holds the same way.
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=api-error rg armed-hard-coderabbit-unreadable-holds 1
CRITICS_LOCAL_JSON="$TMP/m13.json" GH_STUB_MODE=api-error t armed-hard-coderabbit-unreadable-merge-blocks 2
# An overlay cannot drop a required row.
cfg "$TMP/drop-codex.json" '{"panel":[{"slug":"codex","drop":true}]}'
CRITICS_LOCAL_JSON="$TMP/drop-codex.json" GH_STUB_MODE=clean rg overlay-drop-required-config-error 2
has "$TMP/out-overlay-drop-required-config-error" '^cr-reviewer-gate: config error: .*drop-codex\.json: .*codex is required' "drop-required names file and row"
# Armed clone, the resolver cannot run (no node, or node exits 1) or the ledger
# reader crashes: the merge blocks instead of failing open; unarmed degrades.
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
# node off PATH is still found where run-node.sh would find it.
mkdir -p "$TMP/nopath"
nd=$(command -v node)
off_rc=0
PATH="$TMP/nopath" RESOLVE_NODE_PROBE_DIRS="${nd%/*}" RESOLVE_NODE_NVM4W_DIR="" RESOLVE_NODE_NVM_ROOT="$TMP/nopath" \
    CRITICS_JSON="$TMP/critics.json" critics_config_resolve >"$TMP/out-node-off-path" 2>&1 || off_rc=$?
if [ "$off_rc" = 0 ]; then pass=$((pass+1)); echo "ok   node-off-path-resolves"
else fail=$((fail+1)); echo "FAIL node-off-path-resolves (rc=$off_rc)"; sed 's/^/  out: /' "$TMP/out-node-off-path"; fi
# The base critics.json is main's in the primary checkout: a branch's own
# critics.json never decides its own gate.
anc="$TMP/anchor"
mkdir -p "$anc/scripts/lib" "$anc/scripts/cr"
cp "$SCRIPT_DIR/critics-config.sh" "$anc/scripts/lib/critics-config.sh"
cp "$TMP/critics.json" "$anc/scripts/cr/critics.json"
git -C "$anc" init --quiet -b main >/dev/null 2>&1
git -C "$anc" add -A >/dev/null 2>&1
git -C "$anc" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit --quiet -m base >/dev/null 2>&1
git -C "$anc" worktree add --quiet -b pr "$TMP/anchor-wt" >/dev/null 2>&1
cfg "$TMP/anchor-wt/scripts/cr/critics.json" '{"panel":[{"slug":"codex","provider":"openai-codex","mode":"best-effort"}]}'
# shellcheck disable=SC2016  # $1 expands in the child shell
anc_out=$(env -u CRITICS_BASE_JSON -u CRITICS_JSON CRITICS_LOCAL_JSON="$TMP/no-overlay.json" \
  bash -c '. "$1/scripts/lib/critics-config.sh" && critics_config_resolve' _ "$TMP/anchor-wt" 2>&1) || true
anc_got=$(printf '%s' "$anc_out" | jq -r '[.files.base, (.panel[] | select(.slug == "codex") | .mode)] | join(" ")' 2>/dev/null || true)
anc_real="$(cd "$anc" && pwd -P)"
if [ "$anc_got" = "$anc_real/scripts/cr/critics.json@main hard" ]; then pass=$((pass+1)); echo "ok   base-critics-json-anchored-to-main"
else fail=$((fail+1)); echo "FAIL base-critics-json-anchored-to-main (got [$anc_got]; out: $anc_out)"; fi
# A trivial-descendant carry row reads the reviewed head's critic states. As
# clear-review-marker.sh writes it (#3311): ONE row, model claude, for the whole
# head; codex has no row of its own at the tip.
led "$(av abc123 claude ok '' 'trivial-descendant of reviewed head 3b73550718cda10fd83ff5bf4191d9dc78225e71 (carried by clear-cr-marker)')" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 codex ok)" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 claude unavailable critic-skipped "$ABSENT_DETAIL")"
GH_STUB_MODE=clean rg carry-reads-reviewed-head 0
has "$TMP/err-carry-reads-reviewed-head" 'claude hard absent\(api lane is OFF\)' "carry reads the reviewed head's rows"
has "$TMP/err-carry-reads-reviewed-head" 'codex hard pass' "carry is head-wide: codex reads the reviewed head"
# ...but a finding posted at the tip itself still holds.
led "$(av abc123 claude ok '' 'trivial-descendant of reviewed head 3b73550718cda10fd83ff5bf4191d9dc78225e71 (carried by clear-cr-marker)')" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 codex ok)" \
    "$(av 3b73550718cda10fd83ff5bf4191d9dc78225e71 claude unavailable critic-skipped "$ABSENT_DETAIL")" \
    '{"kind":"finding","head":"abc123","model":"codex","finding_id":"codex-9","severity":"imp","verdict":""}'
GH_STUB_MODE=clean rg carry-tip-finding-holds 1
has "$TMP/out-carry-tip-finding-holds" '^HOLD: .*codex.*codex-9' "carry: the tip's own finding holds"
# An abbreviated reviewed head in the carry row still finds the full-SHA rows.
git -C "$TMP/repo" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t commit --quiet --allow-empty -m carry >/dev/null 2>&1
carry_full=$(git -C "$TMP/repo" rev-parse HEAD)
led "$(av abc123 claude ok '' "trivial-descendant of reviewed head ${carry_full:0:7} (carried by clear-cr-marker)")" \
    "$(av "$carry_full" codex ok)" \
    "$(av "$carry_full" claude unavailable critic-skipped "$ABSENT_DETAIL")"
GH_STUB_MODE=clean rg carry-short-sha-reads-reviewed-head 0
has "$TMP/err-carry-short-sha-reads-reviewed-head" 'codex hard pass' "short carry SHA resolves to the reviewed head"
# Unarmed clone: the critic read is unreadable (no ledger) -> fail open with a
# degraded note at merge; a readable clean ledger allows with no CodeRabbit call.
git -C "$TMP/repo" config --local --unset himmel.coderabbit
rm -f "$LEDGER"
GH_STUB_MODE=unresolved t unarmed-no-ledger-fails-open 0
has "$TMP/err-unarmed-no-ledger-fails-open" 'degraded' "unarmed no-ledger degraded note"
GH_STUB_MODE=error t unarmed-gh-error-fails-open 3
led "$CRIT_OK"
GH_STUB_MODE=unresolved t unarmed-clean-ledger-allows 0
hasnt "$TMP/calls-unarmed-clean-ledger-allows.log" 'statuses|api graphql' "unarmed makes no CodeRabbit call"
git -C "$TMP/repo" config --local himmel.coderabbit true

# H16 — merge GO (not degraded) implies the release predicate GO at the same
# head and config, across every CodeRabbit shape this suite stubs.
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

# G1-G3 — CodeRabbit reads the same at release as at merge (decision 1066): a
# best-effort row in state in-progress (status pending) relaxes with the NOTE,
# and a posted, unresolved CodeRabbit thread holds in both modes.
rgr() { # rgr <name> <expected-rc> — like rg, with --release
  local name="$1" want="$2" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  cr_reviewer_gate 42 abc123 o/r --release >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  out: /' "$TMP/out-$name"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
GH_STUB_MODE=inflight rgr G1-release-coderabbit-in-progress-relaxed 0
has "$TMP/out-G1-release-coderabbit-in-progress-relaxed" '^NOTE: CodeRabbit pending' "G1 release mode relaxes the in-progress review with the NOTE"
hasnt "$TMP/out-G1-release-coderabbit-in-progress-relaxed" '^HOLD:' "G1 release mode: no HOLD line"
GH_STUB_MODE=unresolved rgr G1b-release-posted-finding-holds 1
has "$TMP/out-G1b-release-posted-finding-holds" '^HOLD: [0-9]+ unresolved CodeRabbit review thread' "G1b release mode: a posted CodeRabbit finding still holds"
GH_STUB_MODE=inflight rg G2-merge-mode-in-progress-relaxed 0
has "$TMP/out-G2-merge-mode-in-progress-relaxed" '^NOTE: CodeRabbit pending' "G2 merge mode keeps the NOTE"
GH_STUB_MODE=cr-ratelimited rgr G3-release-rate-limited-relaxed 0
GH_STUB_MODE=clean rgr G3b-release-clean-go 0
GH_STUB_MODE=cr-absent rgr G3c-release-absent-relaxed 0
# J1-J6 — `--release` changes one cell: a judge-go row (status ok, exact
# head, bound to the PR's branch) stands in for each hard reviewer that is not
# pass, so a PR past the round cap releases ci:go without the carry row (which
# only green CI writes). The merge gate never reads it. JG_ROW is a judge-go
# line copied from a station cr-critic-scores.jsonl.
JG_HEAD=abc1230000000000000000000000000000000000
JG_BRANCH=feat/himmel-5512-lean-claude-md-bench
JG_ROW='{"kind":"judge-go","ts":"2026-10-19T01:06:35Z","branch":"feat/himmel-5512-lean-claude-md-bench","head":"867b2983f503401e4515acf71da87f08de01bd62","status":"ok","source":"judge:jC3125f/judge"}'
JG_ROW=${JG_ROW/867b2983f503401e4515acf71da87f08de01bd62/$JG_HEAD}  # the stub's statuses arm keys on the abc123 prefix
rgj() { # rgj <name> <expected-rc> [--release] — like rgr, at GH_STUB_HEAD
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
# D1-D9 — a dependabot-go row (scripts/cr/dependabot-go.sh: a signed judge GO at the
# head on a Dependabot manifest-only PR) stands in for each hard reviewer that has not
# passed, in the MERGE gate as well as the release, and only for that head, that
# PR branch and an app/dependabot author. DG_ROW is the judge-go line above with the
# kind the writer stamps and the PR number.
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
# J7 — an inherited _CRG_RELEASE=1 never loosens the merge gate: cr_merge_gate pins it.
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
has "$TMP/out-F2-fixed-carried-finding-no-judge-go-holds" '^HOLD: codex has open finding.*codex-1' "F2 HOLD names the fixed finding"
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
unset GH_STUB_HEAD GH_STUB_BRANCH GH_STUB_MODE
led "$CRIT_OK"
# G4 — the release flag is scoped to the call: after a --release gate, whether it
# ran through the evaluation or returned early, the shell holds no flag for the
# merge gate to read.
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
mkdir -p "$TMP/g9/lib" "$TMP/g9/cr" "$TMP/g9/guardrails"
cp "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/*.cjs "$TMP/g9/lib/"
cp "$SCRIPT_DIR/../cr/critics.json" "$SCRIPT_DIR/../cr/ledger-amend-auth.js" "$TMP/g9/cr/"
printf '%s\n' '_load_dotenv_primary_for() { printf .; }' > "$TMP/g9/lib/load-dotenv.sh"
g9_rc=0
( . "$TMP/g9/lib/review-merge-gate.sh" && GH_STUB_LOG="$TMP/calls-G9.log" cr_reviewer_gate 42 abc123 o/r ) >"$TMP/out-G9" 2>"$TMP/err-G9" || g9_rc=$?
if [ "$g9_rc" = 1 ]; then pass=$((pass+1)); echo "ok   G9-policy-reader-missing-holds"; else fail=$((fail+1)); echo "FAIL G9-policy-reader-missing-holds (rc=$g9_rc want=1)"; fi
has "$TMP/out-G9" '^HOLD: .*load_policy cannot be loaded' "G9 the hold names the missing policy reader"
rm -f "$HOME/.himmel/config.json"
g_case google gemini-4-neon "$(g_un codex quota-5h)" "$(g_ok std-a claude-haiku-5-5)"
rg G-key-unset-legacy-holds 1
has "$TMP/out-G-key-unset-legacy-holds" '^HOLD: codex \(hard\) is unavailable' "G key unset: codex holds as today"
hasnt "$TMP/out-G-key-unset-legacy-holds" 'cross-family' "G key unset: no family text"
unset CRITICS_JSON GH_STUB_MODE
led "$CRIT_OK"

for _lib in review-merge-gate.sh coderabbit-signal.sh; do
    _bare=$(grep -vE '^[[:space:]]*#' "$SCRIPT_DIR/$_lib" | grep -cE '(\$\(|! |^[[:space:]]*)gh (api|pr|run|repo|issue)|\$\{GH_CMD:-gh\}')
    if [ "$_bare" = 0 ]; then pass=$((pass+1)); echo "ok   gh-read-routed-$_lib no bare gh call"
    else fail=$((fail+1)); echo "FAIL gh-read-routed-$_lib has $_bare bare gh call(s)"; fi
done

# hermeticity guard — prove the startup scrub holds. Re-run this
# whole suite in a subprocess EXPORTING the exact armed bypass env an
# --automerge-armed shell carries; the reinvoked copy's own startup unset must
# neutralize it, so its block-cases still block and it exits 0. Remove the
# startup `unset ARMAUTOMERGE CR_MERGE_GATE_OK` and this reinvocation instead
# fails its block-cases (rc 0) and exits non-zero. Recursion-safe: the sentinel
# suppresses the guard in the reinvoked copy.
if [ "${HIMMEL_1495_SELF:-0}" != "1" ]; then
    if CR_MERGE_GATE_OK=1 ARMAUTOMERGE=1 HIMMEL_1495_SELF=1 bash "$SCRIPT_DIR/test-cr-merge-gate.sh" >"$TMP/armed.log" 2>&1; then
        pass=$((pass+1)); echo "ok   hermetic-to-armed-env (self-reinvoke exits 0)"
    else
        fail=$((fail+1)); echo "FAIL hermetic-to-armed-env (startup scrub missing?)"; sed 's/^/  armed: /' "$TMP/armed.log"
    fi
fi

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
