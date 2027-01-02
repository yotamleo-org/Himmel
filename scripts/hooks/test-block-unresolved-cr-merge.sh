#!/usr/bin/env bash
# Tests for scripts/hooks/block-unresolved-cr-merge.sh. Hermetic.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/../lib/testlib-stand-in-program.sh"

unset ARMAUTOMERGE CR_MERGE_GATE_OK

unset HIMMEL_CONSOLE_LEG

unset HIMMEL_REPO

GIT_LEAK_PRE=""; for _p in /tmp/.git "${TMPDIR:-/tmp}/.git"; do [ -e "$_p" ] && GIT_LEAK_PRE="$GIT_LEAK_PRE $_p"; done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-unresolved-cr-merge.sh"
# shellcheck source=../lib/portable-timeout.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/portable-timeout.sh"
ALL_TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$ALL_TMP"' EXIT

harness_checkout() {
mkdir -p "$1/scripts/handover/chief-kit"
ln -s "$SCRIPT_DIR/../lib" "$1/scripts/lib"
: > "$1/scripts/handover/chief-kit/${3:-chief-wait.sh}"
git init -q "$1"
[ -z "$2" ] || git -C "$1" remote add origin "$2"
}

new_fixture() {
TMP="$1"; mkdir -p "$TMP"
export HOME="$TMP/home"; mkdir -p "$HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$TMP/ghread-none" "$TMP/ghread-pool"
: > "$TMP/ghread-none/.env"
printf 'himmel_github_token_vm2=hookpooltoken\n' > "$TMP/ghread-pool/.env"
export GH_READ_ENV_ROOT="$TMP/ghread-none"
export CRITICS_BASE_JSON="$SCRIPT_DIR/../handover/critics.json" CRITICS_LOCAL_JSON="$TMP/codex-required.json"
printf '{"panel":[{"slug":"codex","mode":"hard"}]}\n' > "$CRITICS_LOCAL_JSON"
unset CRITICS_JSON CR_PROFILE

mkdir -p "$TMP/repo"
git -C "$TMP/repo" init --quiet >/dev/null 2>&1
git -C "$TMP/repo" remote add origin https://github.com/o/r.git
git -C "$TMP/repo" config --local himmel.coderabbit true
CRIT_LEDGER="$TMP/repo/.git/cr-critic-scores.jsonl"
printf '%s\n' '{"kind":"avail","head":"abc123","model":"codex","status":"ok"}' \
    '{"kind":"avail","head":"abc123","model":"claude","status":"ok"}' > "$CRIT_LEDGER"
cd "$TMP/repo" || { echo "FATAL: cannot cd to the test repo"; exit 1; }
harness_checkout "$TMP/harness-other" https://github.com/h/himmel.git
export HIMMEL_REPO="$TMP/harness-other"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${GH_STUB_LOG:?}"
[ -z "${GH_TOKEN:-}" ] || echo "$GH_TOKEN $*" >> "$GH_STUB_LOG.tok"
[ -n "${GH_STUB_SLOW:-}" ] && sleep "$GH_STUB_SLOW"
repo_mode() { case "$1" in *"repos/o/r/"*) printf '%s' "$GH_STUB_MODE" ;; *) printf '%s' "${GH_STUB_FORK_MODE:-$GH_STUB_MODE}" ;; esac; }
case "${GH_STUB_MODE:?}" in
  error) exit 1 ;;
esac
# CodeRabbit's review-FRESHNESS query — a SEPARATE GraphQL
# query from the reviewThreads one below (both are `gh api graphql`), so this
# is intercepted on QUERY TEXT first. Default 'fresh' (anchored to abc123, the
# fixed head every case here resolves to) so every UNRELATED case is
# unaffected.
#
# Every BOT node carries a non-empty `body` and a non-zero `comments.totalCount`
# on purpose: the reader DROPs empty review shells
# (`chat.auto_reply` and incremental passes mint COMMENTED objects with neither),
# so a bodyless fixture classifies as `none` no matter which oid it names — which
# silently disarmed BOTH arms here (the default `fresh` turned every allow-case
# into a zero-reviews-ever BLOCK, and `stale` stopped reaching the
# stale-anchor arm at all). Same repair as test-cr-merge-gate.sh in #1763
# (found 2026-08-20).
case "$*" in
  *"reviews(last:"*)
    case "${GH_STUB_FRESHNESS:-fresh}" in
      fresh) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"abc123"},"state":"COMMENTED","body":"looks fine","comments":{"totalCount":1}}]}}}}}' ;;
      stale) echo '{"data":{"repository":{"pullRequest":{"reviews":{"totalCount":1,"nodes":[{"author":{"login":"coderabbitai","__typename":"Bot"},"commit":{"oid":"shaOLD"},"state":"COMMENTED","body":"found something earlier","comments":{"totalCount":2}}]}}}}}' ;;
      fail)  echo "reviews boom" >&2; exit 1 ;;
    esac
    exit 0 ;;
esac
case "$1 $2" in
  "pr view")
    # deadbeef simulates a mis-extracted selector (a value-taking flag's
    # argument) that resolves to no PR - drives the rc=3 re-anchor path.
    [ "${3:-}" = "deadbeef" ] && exit 1
    # lookup-only faults (the CR/CI reads stay healthy).
    case "${GH_STUB_PRVIEW:-}" in
      fail) exit 1 ;;
      nourl) echo '{"number":42,"headRefOid":"abc123","reviewDecision":""}'; exit 0 ;;
      numfail) case "${3:-}" in *[!0-9]*) ;; *) exit 1 ;; esac ;;
      hang) sleep 30; exit 1 ;;
    esac
    echo '{"number":42,"title":"'"${GH_STUB_TITLE-fix: a softer jump}"'","headRefOid":"abc123","baseRefName":"'"${GH_STUB_BASE-main}"'","reviewDecision":"'"${GH_STUB_REVIEW_DECISION:-}"'","url":"https://github.com/'"${GH_STUB_PR_NWO:-o/r}"'/pull/42"}' ;;
  "api graphql")
    case "${GH_STUB_THREADS:-}" in
      fail) exit 1 ;;
      garbage) echo 'not json'; exit 0 ;;
    esac
    case "$GH_STUB_MODE" in
      cr-ci-api-error) exit 1 ;;
      threads-api-error) exit 1 ;;
      cr-hang) sleep 30; exit 1 ;;
      cr-hang-noterm) trap '' TERM; sleep 30; exit 1 ;;
      unresolved) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
      other-author) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"someuser"}}]}}]}}}}}' ;;
      *) echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":true,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}' ;;
    esac ;;
  # The tests/lint/build signal the CI gate reads.
  "api repos/"*"/commits/abc123/check-runs"*)
    case "$(repo_mode "$*")" in
      cr-ci-api-error) exit 1 ;;
      ci-api-error) exit 1 ;;
      ci-hang)  sleep 30; exit 1 ;;
      ci-red)   echo '{"check_runs":[{"name":"tests","status":"completed","conclusion":"failure"}]}' ;;
      ci-green) echo '{"check_runs":[{"name":"tests","status":"completed","conclusion":"success"}]}' ;;
      ci-many-green|ci-page2-fail)
        page=$(printf '%s' "$2" | sed -n 's/.*[?&]page=\([0-9][0-9]*\).*/\1/p'); page=${page:-1}
        [ "$GH_STUB_MODE" = ci-page2-fail ] && [ "$page" != 1 ] && exit 1
        jq -nc --argjson p "$page" '[range(137) | {id: (100000 - .), name: "job-\(.)", status: "completed", conclusion: "success", app: {id: 15368}, check_suite: {id: 1}}] | {total_count: length, check_runs: .[(($p - 1) * 100):($p * 100)]}' ;;
      *)        echo '{"check_runs":[]}' ;;
    esac ;;
  # CodeRabbit's real signal: a commit STATUS with creator identity. Glob the
  # tail — the gates query `/statuses?per_page=100`, and an exact-match arm
  # silently falls through to the `*)` catch-all and degrades the gate open.
  "api repos/"*"/commits/abc123/check-suites"*) echo '{"check_suites":[{"created_at":"2026-07-16T19:00:00Z"}]}' ;;
  "api repos/"*"/commits/abc123/statuses"*)
    case "${GH_STUB_CRSTATUS:-}" in
      skipped) echo '[{"context":"CodeRabbit","state":"success","description":"Review skipped","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]'; exit 0 ;;
      absent) echo '[]'; exit 0 ;;
      paused) echo 'QUOTA-PAUSE github core nothing-was-judged' >&2; exit 75 ;;
    esac
    case "$(repo_mode "$*")" in
      cr-ci-api-error) exit 1 ;;
      inflight)   echo '[{"context":"CodeRabbit","state":"pending","created_at":"2026-07-16T19:08:46Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      cr-absent)  echo '[]' ;;
      cr-spoofed) echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":999999,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
      ci-green)   echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}},{"context":"ci","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]' ;;
      *)          echo '[{"context":"CodeRabbit","state":"success","description":"Review completed","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}}]' ;;
    esac ;;
  # the hook resolves this repo's nwo to bind the GO mac.
  # GH_STUB_NWO overrides the default (o/r, matching the fixture repo's
  # origin); repo-view-timeout/repo-view-fail simulate an unresolvable repo
  # so the timeout-bound refusal path can be exercised.
  # the trust-path gate (gate 4) reads the trust list from the
  # default branch, the PR's head + changed-file count, and its file listing.
  # Default: a one-pattern list and a PR touching only README.md (no hit), so
  # every unrelated case passes gate 4. GH_STUB_TRUST_FILE names the one
  # changed file (GH_STUB_TRUST_PREV its pre-rename name);
  # GH_STUB_TRUST=list-fail/list-404/files-fail break a read.
  "api repos/o/r/contents/scripts/ci/ci-trust-paths.txt"*)
    case "${GH_STUB_TRUST:-}" in
      list-fail) echo "HTTP 502: Bad Gateway" >&2; exit 1 ;;
      list-404)  echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    esac
    printf '# trust paths\n^scripts/ci/\n' ;;
  # GH_STUB_SETTINGS is the default branch's .claude/settings.json (default {}).
  "api repos/o/r/contents/.claude/settings.json"*)
    printf '%s\n' "${GH_STUB_SETTINGS:-"{}"}" ;;
  # Any other name (another repo, or a `github.com/o/r` spelling) has no list.
  "api repos/"*"/contents/scripts/ci/ci-trust-paths.txt"*)
    echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  "api repos/o/r/pulls/42/files"*)
    [ "${GH_STUB_TRUST:-}" = files-fail ] && exit 1
    printf '%s\t%s\n' "${GH_STUB_TRUST_FILE:-README.md}" "${GH_STUB_TRUST_PREV:-}" ;;
  "api repos/o/r/pulls/42/reviews"*|"api repos/x/y/pulls/42/reviews"*|"api repos/zz-fixture/home-only/pulls/42/reviews"*)
    case "$GH_STUB_MODE" in
      cr-ci-api-error|body-api-error) exit 1 ;;
    esac
    echo '[]' ;;
  "api repos/o/r/pulls/42"|"api repos/x/y/pulls/42")
    case "$*" in *--jq*) echo 'abc123|1' ;; *) echo '{"created_at":"2026-07-16T19:00:00Z"}' ;; esac ;;
  "repo view")
    case "$GH_STUB_MODE" in
      repo-view-timeout) sleep 30 ;;
      repo-view-fail)    exit 1 ;;
    esac
    case "$*" in
      *defaultBranchRef*) printf '%s' "${GH_STUB_DEFAULT_BRANCH-main}"; exit "${GH_STUB_RC_BRANCH:-0}" ;;
    esac
    # a directory carrying .stub-nwo is a DIFFERENT repo's checkout.
    [ -f "$PWD/.stub-nwo" ] && { cat "$PWD/.stub-nwo"; exit 0; }
    # --json url answers the repo URL (the hook compares hosts too).
    case "$*" in *"json url"*) printf 'https://%s/%s' "${GH_STUB_HOST:-github.com}" "${GH_STUB_NWO:-o/r}"; exit 0 ;; esac
    printf '%s' "${GH_STUB_NWO:-o/r}"; exit "${GH_STUB_RC_NWO:-0}" ;;
  *) echo '{}' ;;
esac
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

git init -q -b trunk "$TMP" 2>/dev/null || git init -q "$TMP"
}

payload() {
  printf '{"tool_name":"%s","tool_input":{"command":"%s"},"cwd":"%s"}' "$1" "$2" "${PAYLOAD_CWD:-$TMP}"
}

cp_crgate_deps() {
  local _d
  for _d in coderabbit-signal coderabbit-body-findings coderabbit-available review-ledger-evidence review-merge-gate nwo timeout-bin critics-config resolve-node check-pr-title ticket-id-internal project-mode; do
    cp "$SCRIPT_DIR/../lib/$_d.sh" "$1/"
  done
  mkdir -p "$1/../cr" "$1/../handover" "$1/../hooks"
  cp "$SCRIPT_DIR/check-commit-msg.sh" "$1/../hooks/"
  cp "$SCRIPT_DIR/../handover/critics.json" "$1/../handover/"
  cp "$SCRIPT_DIR/../cr/ledger-amend-auth.js" "$1/../cr/"
}

pass=0; fail=0
t() {
  local name="$1" want="$2" tool="$3" cmd="$4" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  payload "$tool" "$cmd" | bash "$HOOK" >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
err_has() {
  if grep -q -- "$2" "$TMP/err-$1"; then pass=$((pass+1)); echo "ok   $1-names-$2"; else fail=$((fail+1)); echo "FAIL $1: stderr lacks '$2': $(cat "$TMP/err-$1")"; fi
}
err_lacks() {
  if grep -q -- "$2" "$TMP/err-$1"; then fail=$((fail+1)); echo "FAIL $1: stderr has '$2': $(cat "$TMP/err-$1")"; else pass=$((pass+1)); echo "ok   $1-omits-$2"; fi
}
PIN="--match-head-commit abc123"

go_fixture() {
GOROOT="$TMP/handover_root"
mkdir -p "$GOROOT/.locks/go"
mkdir -p "$HOME/.config/himmel"
( umask 077; printf '%064d\n' 3543 > "$HOME/.config/himmel/go-hmac.key" )
GO_MAC_42="$(bash -c '. "$1"; go_mac 42 abc123 o/r' _ "$SCRIPT_DIR/../lib/go-gate.sh")"
[ "${#GO_MAC_42}" -eq 64 ] || { fail=$((fail+1)); echo "FAIL setup: could not compute the scratch GO mac"; }
}

if [ "${HIMMEL_1495_SELF:-0}" = "1" ]; then
    new_fixture "$ALL_TMP/self"
    export GH_STUB_LOG="$TMP/armed-probe.log"; : > "$GH_STUB_LOG"
    export GH_STUB_MODE=unresolved
    probe_rc=0
    payload Bash "gh pr merge 42 --squash" | bash "$HOOK" >/dev/null 2>&1 || probe_rc=$?
    [ "$probe_rc" = "2" ] || exit 1
    exit 0
fi

g_xrepo() {
mkdir -p "$TMP/other"; printf 'x/y' > "$TMP/other/.stub-nwo"
PIN2141="--match-head-commit abc123"
PAYLOAD_CWD="$TMP/other" GH_STUB_MODE=clean t xrepo-cwd-other-refuses 2 Bash "gh pr merge 42 --squash $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-cwd-other-refuses"; then pass=$((pass+1)); echo "ok   xrepo-cwd-other-names-repos"; else fail=$((fail+1)); echo "FAIL xrepo-cwd-other-names-repos"; fi
[ -r "$TMP/calls-xrepo-cwd-other-refuses.log" ] || { fail=$((fail+1)); echo "FAIL xrepo-calls-log-unreadable"; }
if grep -q "^pr view" "$TMP/calls-xrepo-cwd-other-refuses.log"; then fail=$((fail+1)); echo "FAIL xrepo-cwd-other-never-looked-up-pr"; else pass=$((pass+1)); echo "ok   xrepo-cwd-other-never-looked-up-pr"; fi
mkdir -p "$TMP/otherhost"; printf 'https://enterprise.example/o/r' > "$TMP/otherhost/.stub-nwo"
PAYLOAD_CWD="$TMP/otherhost" GH_STUB_MODE=clean t xrepo-cwd-other-host-same-nwo-refuses 2 Bash "gh pr merge 42 --squash $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-cwd-other-host-same-nwo-refuses"; then pass=$((pass+1)); echo "ok   xrepo-cwd-other-host-names-repos"; else fail=$((fail+1)); echo "FAIL xrepo-cwd-other-host-names-repos"; fi
GH_STUB_MODE=clean t xrepo-dash-R-other-refuses 2 Bash "gh pr merge 42 --squash -R x/y $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-dash-R-other-refuses"; then pass=$((pass+1)); echo "ok   xrepo-dash-R-other-refuses-names-repos"; else fail=$((fail+1)); echo "FAIL xrepo-dash-R-other-refuses-names-repos"; fi
GH_STUB_MODE=clean t xrepo-long-repo-other-refuses 2 Bash "gh --repo x/y pr merge 42 --squash $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-long-repo-other-refuses"; then pass=$((pass+1)); echo "ok   xrepo-long-repo-other-refuses-names-repos"; else fail=$((fail+1)); echo "FAIL xrepo-long-repo-other-refuses-names-repos"; fi
GH_STUB_MODE=clean t xrepo-cd-chain-refuses 2 Bash "cd $TMP/other && gh pr merge 42 --squash $PIN2141"
GH_STUB_MODE=clean t xrepo-same-repo-R-allows 0 Bash "gh pr merge 42 --squash -R o/r $PIN2141"
if grep -q "^pr view" "$TMP/calls-xrepo-same-repo-R-allows.log"; then pass=$((pass+1)); echo "ok   xrepo-lookup-matcher-detects-pr-view"; else fail=$((fail+1)); echo "FAIL xrepo-lookup-matcher-detects-pr-view"; fi
GH_STUB_MODE=clean t xrepo-other-host-same-nwo-refuses 2 Bash "gh pr merge 42 --squash -R enterprise.example/o/r $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-other-host-same-nwo-refuses"; then pass=$((pass+1)); echo "ok   xrepo-other-host-names-repos"; else fail=$((fail+1)); echo "FAIL xrepo-other-host-names-repos"; fi
GH_STUB_MODE=clean t xrepo-same-repo-R-host-allows 0 Bash "gh pr merge 42 --squash -R github.com/O/R $PIN2141"
CR_MERGE_GATE_OK=1 PAYLOAD_CWD="$TMP/other" GH_STUB_MODE=clean t xrepo-bypass-skips-refusal 2 Bash "gh pr merge 42 --squash $PIN2141"
if grep -q "project repo" "$TMP/err-xrepo-bypass-skips-refusal"; then fail=$((fail+1)); echo "FAIL xrepo-bypass-names-no-refusal"; else pass=$((pass+1)); echo "ok   xrepo-bypass-names-no-refusal"; fi

FORK_SHA="0123456789abcdef0123456789abcdef01234567"
GH_STUB_MODE=clean t fork-bare-merge-refuses 2 Bash "gh pr merge 18 --repo yotamleo-org/qmd --squash --match-head-commit $FORK_SHA"
if grep -q "project repo" "$TMP/err-fork-bare-merge-refuses"; then pass=$((pass+1)); echo "ok   fork-bare-merge-names-repos"; else fail=$((fail+1)); echo "FAIL fork-bare-merge-names-repos"; fi
GH_STUB_MODE=clean t fork-chokepoint-passes 0 Bash "bash scripts/handover/merge-fork-pr.sh yotamleo-org/qmd 18 $FORK_SHA"
}

g_title() {
title_row() { GH_STUB_MODE=clean GH_STUB_TITLE="$3" CONVENTIONAL_COMMITS="$4" t "$1" "$2" Bash "gh pr merge 42 --squash $PIN"; }
title_row title-free-by-default-refuses 2 "a softer jump" ""
err_has title-free-by-default-refuses "gh pr edit 42 --title"
title_row title-free-on-refuses 2 "a softer jump" 1
title_row title-free-pull-requests-refuses 2 "a softer jump" pull-requests
err_has title-free-pull-requests-refuses "the title of PR #42 needs the form"
err_lacks title-free-pull-requests-refuses "REJECTED"
title_row title-in-form-pull-requests-allows 0 "feat(jump): a softer jump" pull-requests
title_row title-free-off-allows 0 "a softer jump" 0
title_row title-starting-with-a-number-off-allows 0 "#12: a softer jump" 0
title_row title-not-read-refuses 2 "" pull-requests
err_has title-not-read-refuses "could not be checked"
TRACKER=github title_row title-without-ticket-allows 0 "fix: a softer jump" 1
printf 'module.exports = {};\n' > "$TMP/commitlint.config.js"
title_row title-of-a-project-with-its-own-rule-allows 0 "a softer jump" ""
}

g_own_fork() {
mkdir -p "$TMP/other"; printf 'x/y' > "$TMP/other/.stub-nwo"
OWN_PIN="--match-head-commit abc123"
set_forks() { mkdir -p "$HOME/.himmel"; printf '%s' "$1" > "$HOME/.himmel/config.json"; }
forks_json() { set_forks "{\"policy\":{\"HIMMEL_MERGE_OWN_FORKS\":\"$1\"}}"; }
forks_json "x/y"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-green-allows 0 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-long-repo-allows 0 Bash "gh --repo x/y pr merge 42 --squash $OWN_PIN"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-host-case-allows 0 Bash "gh pr merge 42 --squash -R github.com/X/Y $OWN_PIN"
PAYLOAD_CWD="$TMP/other" GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-cwd-repo-allows 0 Bash "gh pr merge 42 --squash $OWN_PIN"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-red t own-fork-listed-red-check-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-listed-red-check-refuses block-red-ci-merge
err_lacks own-fork-listed-red-check-refuses "project repo"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-red GH_STUB_FORK_MODE=ci-green t own-fork-checks-read-from-fork-allows 0 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green GH_STUB_FORK_MODE=ci-red t own-fork-checks-read-from-fork-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-checks-read-from-fork-refuses block-red-ci-merge
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green GH_STUB_REVIEW_DECISION=CHANGES_REQUESTED t own-fork-listed-changes-requested-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-listed-changes-requested-refuses "requests changes"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-no-head-pin-refuses 2 Bash "gh pr merge 42 --squash -R x/y"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-unresolved-pr-no-reanchor-refuses 2 Bash "gh pr merge deadbeef --squash -R x/y $OWN_PIN"
err_has own-fork-listed-unresolved-pr-no-reanchor-refuses "cannot resolve the PR"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-cd-chain-refuses 2 Bash "cd $TMP/other && gh pr merge 42 --squash -R x/y $OWN_PIN"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-listed-other-host-refuses 2 Bash "gh pr merge 42 --squash -R enterprise.example/x/y $OWN_PIN"
err_has own-fork-listed-other-host-refuses "project repo"
GH_STUB_MODE=ci-green t own-fork-longer-name-refuses 2 Bash "gh pr merge 42 --squash -R x/yz $OWN_PIN"
err_has own-fork-longer-name-refuses "project repo"
GH_STUB_MODE=ci-green t own-fork-longer-owner-refuses 2 Bash "gh pr merge 42 --squash -R ax/y $OWN_PIN"
forks_json "a/b, x/y"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-list-with-spaces-allows 0 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
forks_json "a/b"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-unlisted-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-unlisted-refuses "project repo"
forks_json "x/*"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-owner-wildcard-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
forks_json "*"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-star-entry-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
forks_json ""
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-empty-list-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-empty-list-refuses "project repo"
set_forks '{"policy":{}}'
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-key-absent-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
set_forks '{"policy":{"HIMMEL_MERGE_OWN_FORKS":["x/y"]}}'
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-array-value-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
set_forks '{"policy":{"HIMMEL_MERGE_OWN_FORKS":"x/y"'
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-unparseable-config-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
set_forks '{"HIMMEL_MERGE_OWN_FORKS":"x/y"}'
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-key-outside-policy-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
rm -f "$HOME/.himmel/config.json"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-no-config-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-no-config-refuses "project repo"
HIMMEL_MERGE_OWN_FORKS=x/y GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-env-var-cannot-widen 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
forks_json "zz-fixture/home-only"
GH_STUB_PR_NWO=zz-fixture/home-only GH_STUB_MODE=ci-green t own-fork-home-file-read-with-seam-allows 0 Bash "gh pr merge 42 --squash -R zz-fixture/home-only $OWN_PIN"
HIMMEL_POLICY_FOLLOWS_HOME='' GH_STUB_PR_NWO=zz-fixture/home-only GH_STUB_MODE=ci-green t own-fork-home-file-ignored-without-seam 2 Bash "gh pr merge 42 --squash -R zz-fixture/home-only $OWN_PIN"
forks_json "x/ y"
GH_STUB_PR_NWO=x/y GH_STUB_MODE=ci-green t own-fork-inner-space-entry-refuses 2 Bash "gh pr merge 42 --squash -R x/y $OWN_PIN"
forks_json "x/y"
fork_row() { GH_STUB_PR_NWO=x/y GH_STUB_MODE="$1" GH_STUB_FORK_MODE=ci-green t "$2" "$3" Bash "$4"; }
fork_row unresolved own-fork-open-finding-short-refuses 2 "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-open-finding-short-refuses "unresolved CodeRabbit"
fork_row unresolved own-fork-open-finding-host-refuses 2 "gh pr merge 42 --squash -R github.com/X/Y $OWN_PIN"
err_has own-fork-open-finding-host-refuses "unresolved CodeRabbit"
fork_row unresolved own-fork-open-finding-long-repo-refuses 2 "gh --repo x/y pr merge 42 --squash $OWN_PIN"
err_has own-fork-open-finding-long-repo-refuses "unresolved CodeRabbit"
fork_row unresolved own-fork-open-finding-url-refuses 2 "gh pr merge 42 --squash -R https://github.com/x/y $OWN_PIN"
err_has own-fork-open-finding-url-refuses "unresolved CodeRabbit"
PAYLOAD_CWD="$TMP/other" fork_row unresolved own-fork-open-finding-cwd-refuses 2 "gh pr merge 42 --squash $OWN_PIN"
err_has own-fork-open-finding-cwd-refuses "unresolved CodeRabbit"
GH_STUB_NWO=x/y fork_row unresolved own-fork-open-finding-gh-default-refuses 2 "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-open-finding-gh-default-refuses "unresolved CodeRabbit"
GH_STUB_PRVIEW=nourl fork_row ci-green own-fork-no-address-refuses 2 "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-no-address-refuses "cannot read the address of PR #42"
fork_row ci-green own-fork-finished-reviews-allows 0 "gh pr merge 42 --squash -R x/y $OWN_PIN"
if grep -q "^api graphql" "$TMP/calls-own-fork-finished-reviews-allows.log"; then pass=$((pass+1)); echo "ok   own-fork-finished-reviews-were-read"; else fail=$((fail+1)); echo "FAIL own-fork-finished-reviews-were-read"; fi
GH_STUB_NWO=x/y fork_row ci-green own-fork-gh-default-finished-allows 0 "gh pr merge 42 --squash -R x/y $OWN_PIN"
GH_STUB_CRSTATUS=absent fork_row ci-green own-fork-no-coderabbit-status-allows 0 "gh pr merge 42 --squash -R x/y $OWN_PIN"
cp "$CRIT_LEDGER" "$CRIT_LEDGER.keep"
printf '%s\n' '{"kind":"avail","head":"def456","model":"codex","status":"ok"}' > "$CRIT_LEDGER"
fork_row ci-green own-fork-no-review-record-refuses 2 "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-no-review-record-refuses "no finished /pr-check is recorded"
rm -f "$CRIT_LEDGER"
fork_row ci-green own-fork-no-review-ledger-refuses 2 "gh pr merge 42 --squash -R x/y $OWN_PIN"
err_has own-fork-no-review-ledger-refuses "no finished /pr-check is recorded"
mv "$CRIT_LEDGER.keep" "$CRIT_LEDGER"
GH_STUB_MODE=unresolved t project-named-open-finding-refuses 2 Bash "gh pr merge 42 --squash -R o/r $OWN_PIN"
err_has project-named-open-finding-refuses "unresolved CodeRabbit"
rm -f "$HOME/.himmel/config.json"
}

g_read_failures() {
GH_STUB_MODE=unresolved t merge-with-unresolved-blocks   2 Bash "gh pr merge 42 --squash"
GH_STUB_MODE=clean      t merge-clean-allows             0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
mv "$CRIT_LEDGER" "$CRIT_LEDGER.off"
GH_STUB_MODE=clean      t armed-no-critic-ledger-holds   2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
printf '%s\n' '{"kind":"avail","head":"def456","model":"codex","status":"ok"}' > "$CRIT_LEDGER"
GH_STUB_MODE=clean      t merge-before-the-reviews-holds 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
err_has merge-before-the-reviews-holds "no finished /pr-check is recorded"
for _row in "number|gh pr merge 42 --disable-auto" \
            "flag-first|gh pr merge --disable-auto 42" \
            "url|gh pr merge https://github.com/o/r/pull/42 --disable-auto" \
            "branch|gh pr merge fix/some-branch --disable-auto" \
            "short-repo|gh pr merge 42 -R o/r --disable-auto" \
            "long-repo|gh pr merge 42 --disable-auto --repo o/r" \
            "repo-equals|gh pr merge 42 --disable-auto --repo=o/r" \
            "repo-before-verb|gh -R o/r pr merge 42 --disable-auto"; do
    GH_STUB_MODE=clean t "disarm-${_row%%|*}-allows" 0 Bash "${_row#*|}"
done
for _row in "s|-s" "squash|--squash" "m|-m" "merge|--merge" "r|-r" "rebase|--rebase" "d|-d" "delete-branch|--delete-branch" \
            "pin|$PIN" "pin-equals|--match-head-commit=abc123"; do
    GH_STUB_MODE=clean t "disarm-with-${_row%%|*}-refuses" 2 Bash "gh pr merge 42 --disable-auto ${_row#*|}"
    err_has "disarm-with-${_row%%|*}-refuses" "no finished /pr-check is recorded"
done
for _row in "auto|gh pr merge 42 --disable-auto --auto" \
            "auto-first|gh pr merge 42 --auto --disable-auto" \
            "admin|gh pr merge 42 --disable-auto --admin" \
            "false|gh pr merge 42 --disable-auto=false" \
            "then-false|gh pr merge 42 --disable-auto --disable-auto=false" \
            "as-pin-value|gh pr merge 42 --match-head-commit --disable-auto" \
            "as-repo-value|gh pr merge 42 -R --disable-auto" \
            "flag-as-repo-value|gh pr merge 42 --disable-auto -R --squash" \
            "repo-without-value|gh pr merge 42 --disable-auto -R" \
            "then-merge|gh pr merge 42 --disable-auto; gh pr merge 42 --squash $PIN" \
            "and-merge|gh pr merge 42 --disable-auto && gh pr merge 42 --squash $PIN" \
            "after-merge|gh pr merge 42 --squash $PIN; gh pr merge 42 --disable-auto" \
            "newline-merge|gh pr merge 42 --disable-auto\\ngh pr merge 42 --squash $PIN"; do
    GH_STUB_MODE=clean t "disarm-${_row%%|*}-refuses" 2 Bash "${_row#*|}"
done
mv "$CRIT_LEDGER.off" "$CRIT_LEDGER"
grep -q "BLOCK: no finished /pr-check is recorded for commit abc123" "$TMP/out-armed-no-critic-ledger-holds" "$TMP/err-armed-no-critic-ledger-holds" || { echo "FAIL armed-no-critic-ledger-holds: not the reviewer HOLD: $(cat "$TMP/out-armed-no-critic-ledger-holds" "$TMP/err-armed-no-critic-ledger-holds")"; fail=$((fail+1)); }
GH_STUB_MODE=error      t api-error-lookup-fails-closed  2 Bash "gh pr merge 42 --squash"
GH_STUB_MODE=cr-ci-api-error t cr-ci-api-error-fails-closed 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "could not read what it needs" "$TMP/err-cr-ci-api-error-fails-closed" || { echo "FAIL cr-ci-api-error-fails-closed: no read-failure diagnostic"; fail=$((fail+1)); }
GH_STUB_CRSTATUS=paused GH_STUB_MODE=clean t cr-status-quota-pause-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
err_has cr-status-quota-pause-blocks "paused to save quota"
GH_STUB_MODE=ci-api-error t ci-checkruns-api-error-fails-closed 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "ci-green-gate: degraded (check-runs page 1 query failed)" "$TMP/err-ci-checkruns-api-error-fails-closed" || { echo "FAIL ci-checkruns-api-error-fails-closed: not the CI check-runs read failure"; fail=$((fail+1)); }
GH_STUB_MODE=threads-api-error t review-threads-api-error-fails-closed 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "reviewThreads query failed\|threads query failed" "$TMP/err-review-threads-api-error-fails-closed" || { echo "FAIL review-threads-api-error-fails-closed: not the review-threads read failure"; fail=$((fail+1)); }
for _crst in skipped absent; do
  for _thr in fail garbage; do
    GH_STUB_MODE=ci-green GH_STUB_CRSTATUS=$_crst GH_STUB_THREADS=$_thr t "review-threads-$_thr-cr-$_crst-fails-closed" 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
    grep -q "could not read what it needs" "$TMP/err-review-threads-$_thr-cr-$_crst-fails-closed" || { echo "FAIL review-threads-$_thr-cr-$_crst-fails-closed: no read-failure diagnostic"; fail=$((fail+1)); }
  done
done
GH_STUB_MODE=body-api-error t body-api-error-fails-closed 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "could not read what it needs" "$TMP/err-body-api-error-fails-closed" || { echo "FAIL body-api-error-fails-closed: no diagnostic"; fail=$((fail+1)); }
GH_STUB_MODE=clean t merge-healthy-negative-control-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -qi "unresolved" "$TMP/err-merge-with-unresolved-blocks" || { echo "FAIL stderr reason missing"; fail=$((fail+1)); }
}

g_lookup() {
mkdir -p "$TMP/nojq-bin"
for _tool in sed tr grep cat dirname mktemp rm head sleep git pgrep kill awk; do
    _p=$(type -P "$_tool" 2>/dev/null) && ln -sf "$_p" "$TMP/nojq-bin/$_tool"
done
nojq_t() {
  local name="$1" want="$2" cmd="$3" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  payload Bash "$cmd" | PATH="$TMP/nojq-bin:$TMP/bin" GH_STUB_MODE=clean "$BASH" "$HOOK" >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
nojq_t no-jq-merge-denies 2 "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "jq is not on PATH" "$TMP/err-no-jq-merge-denies" || { echo "FAIL no-jq-merge-denies: diagnostic does not name jq"; fail=$((fail+1)); }
nojq_t no-jq-flag-first-merge-denies 2 "gh -R o/r pr merge 42"
nojq_t no-jq-quote-split-gh-merge-denies 2 "g\\\"\\\"h pr merge 42"
nojq_t no-jq-gh-api-merge-field-view-allows 0 "gh pr view 42 --json mergeStateStatus"
mkdir -p "$TMP/nojq-empty"
nojq_empty_rc=0
payload Bash "gh pr merge 42 --squash" | PATH="$TMP/nojq-empty" GH_STUB_MODE=clean "$BASH" "$HOOK" >/dev/null 2>"$TMP/err-no-jq-no-scanner-tools" || nojq_empty_rc=$?
if [ "$nojq_empty_rc" = 2 ] && grep -q "jq is not on PATH" "$TMP/err-no-jq-no-scanner-tools"; then pass=$((pass+1)); echo "ok   no-jq-no-scanner-tools-merge-denies"; else fail=$((fail+1)); echo "FAIL no-jq-no-scanner-tools-merge-denies (rc=$nojq_empty_rc)"; fi
nojq_t no-jq-git-status-allows 0 "git status"
nojq_t no-jq-git-merge-allows 0 "git merge main"
nojq_t no-jq-ghc-merge-allows 0 "ghc pr merge 42"
GH_STUB_MODE=clean GH_STUB_PRVIEW=numfail t explicit-number-failed-lookup-not-reanchored 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "^pr view 42" "$TMP/calls-explicit-number-failed-lookup-not-reanchored.log"; looked_up=$?
grep -q "^pr view trunk" "$TMP/calls-explicit-number-failed-lookup-not-reanchored.log"; reanchored=$?
if [ "$looked_up" = 0 ] && [ "$reanchored" = 1 ]; then pass=$((pass+1)); echo "ok   explicit-number-never-reads-the-cwd-branch-pr"; else fail=$((fail+1)); echo "FAIL explicit-number-failed-lookup-not-reanchored: lookup of 42 rc=$looked_up (want 0), lookup of the cwd branch rc=$reanchored (want 1)"; fi
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t lookup-fail-selector-and-reanchor-denies 2 Bash "gh pr merge 42 --squash"
grep -q "cannot resolve the PR" "$TMP/err-lookup-fail-selector-and-reanchor-denies" || { echo "FAIL lookup-fail deny names no lookup reason"; fail=$((fail+1)); }
grep -q "merge-on-green.sh" "$TMP/err-lookup-fail-selector-and-reanchor-denies" || { echo "FAIL lookup-fail deny does not name merge-on-green.sh"; fail=$((fail+1)); }
hang_t0=$SECONDS
GH_STUB_MODE=clean GH_STUB_PRVIEW=hang t lookup-timeout-denies 2 Bash "gh pr merge trunk --squash"
[ $((SECONDS - hang_t0)) -lt 25 ] || { echo "FAIL lookup-timeout took $((SECONDS - hang_t0))s - lookup is not bounded"; fail=$((fail+1)); }
grep -q "cannot resolve the PR" "$TMP/err-lookup-timeout-denies" || { echo "FAIL lookup-timeout deny names no lookup reason"; fail=$((fail+1)); }
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t lookup-fail-pr-view-passthrough 0 Bash "gh pr view 42"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-help-fails-closed 2 Bash "gh pr merge 42 --help"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-short-help-fails-closed 2 Bash "gh pr merge 42 -h"
grep -q "gh help pr merge" "$TMP/err-merge-help-fails-closed" || { echo "FAIL deny text does not point at gh help pr merge"; fail=$((fail+1)); }
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t gh-help-pr-merge-allowed 0 Bash "gh help pr merge"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-escaped-space-h-gated 2 Bash "gh pr merge 42 --squash --body x\\\\ -h"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-body-eq-escaped-h-gated 2 Bash "gh pr merge 42 --squash --body=x\\\\ -h"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-subject-escaped-help-gated 2 Bash "gh pr merge 42 -t a\\\\ --help"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-ansi-c-quote-h-gated 2 Bash "gh pr merge 42 --squash --body \$'a\\\\' -h \\\\'b'"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-pipe-h-still-gated 2 Bash "gh pr merge 42 --squash | sort -h"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-bg-h-still-gated 2 Bash "gh pr merge 42 --squash & ls -h"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-redirect-help-still-gated 2 Bash "gh pr merge 42 > --help"
GH_STUB_MODE=clean GH_STUB_PRVIEW=fail t merge-help-then-real-merge-gated 2 Bash "gh pr merge --help; gh pr merge 42 --squash"
}

g_detector() {
GH_STUB_MODE=unresolved t flag-before-verb-gated          2 Bash "gh pr -R o/r merge 42 --squash $PIN"
GH_STUB_MODE=unresolved t flag-before-pr-gated            2 Bash "gh -R o/r pr merge 42 --squash $PIN"
GH_STUB_MODE=unresolved t repo-long-before-pr-gated       2 Bash "gh --repo o/r pr merge 42 --squash $PIN"
GH_STUB_MODE=unresolved t repo-eq-before-verb-gated       2 Bash "gh pr --repo=o/r merge 42 --squash $PIN"
GH_STUB_MODE=clean      t flag-before-verb-clean-allows   0 Bash "gh pr -R o/r merge 42 --squash $PIN"
GH_STUB_MODE=clean      t flag-before-pr-clean-allows     0 Bash "gh -R o/r pr merge 42 --squash $PIN"
GH_STUB_MODE=clean      t flag-before-verb-other-repo     2 Bash "gh pr -R o/other merge 42 --squash $PIN"
for _row in "api-put|gh api -X PUT repos/o/r/pulls/42/merge" \
            "api-method-flag|gh api repos/o/r/pulls/42/merge --method PUT" \
            "api-graphql-merge|gh api graphql -f query=mergePullRequest" \
            "alias-set|gh alias set mm pr merge" \
            "alias-set-quoted|gh alias set mm 'pr merge'" \
            "alias-import|gh alias import merge.yml" \
            "bash-c|bash -c 'gh pr merge 42 --squash $PIN'" \
            "sh-c-split|sh -c 'gh pr mer\\\"\\\"ge 42 $PIN'" \
            "eval|eval 'gh pr merge 42 $PIN'" \
            "env-prefix|env X=1 gh pr merge 42 $PIN" \
            "brace|gh pr {merge,42} $PIN" \
            "empty-backticks|gh pr mer\`\`ge 42 $PIN" \
            "var-before|gh pr \${X}merge 42 $PIN" \
            "var-inside|gh pr m\${X}erge 42 $PIN" \
            "quote-split|gh pr mer''ge 42 $PIN" \
            "quote-split-gh|g\\\"h\\\" pr merge 42 $PIN" \
            "chain-after-other|git status; gh -R o/r pr merge 42 $PIN" \
            "second-verb|gh pr merge merge 42 $PIN" \
            "pr-twice|gh pr pr merge 42 $PIN" \
            "r2-graphql|G=gh; \\\"\$G\\\" api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:1}){clientMutationId}}'" \
            "b2-graphql-vars|gh api graphql -f 'query=mutation(\$id:ID!){mergePullRequest(input:{pullRequestId:\$id}){clientMutationId}}' -F id=ID" \
            "b2-graphql-vars-eq|gh api graphql -f query='mutation(\$id:ID!){mergePullRequest(input:{pullRequestId:\$id}){clientMutationId}}' -F id=ID" \
            "c1-var-dq|C=\\\"gh pr merge 42\\\"; \$C" \
            "c1-var-sq|C='gh pr merge 42'; \$C" \
            "c1-eval|C=\\\"gh pr merge 42\\\"; eval \\\"\$C\\\"" \
            "c1-bash-c|C=\\\"gh pr merge 42\\\"; bash -c \\\"\$C\\\"" \
            "c1-dot-gh|./gh pr merge 42 $PIN" \
            "c1-bin-gh|bin/gh pr merge 42 $PIN" \
            "c1-alias|gh alias set mm \\\"pr merge\\\"; gh mm 8" \
            "graphql-nospace|gh api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:\\\"X\\\"}){clientMutationId}}'" \
            "verb-first|gh merge pr 42 $PIN"; do
    GH_STUB_MODE=clean t "detector-${_row%%|*}-denies" 2 Bash "${_row#*|}"
done
GH_STUB_MODE=unresolved t allow-gh-pr-view        0 Bash "gh pr view 42"
GH_STUB_MODE=unresolved t allow-gh-pr-list        0 Bash "gh pr list --state open"
GH_STUB_MODE=unresolved t allow-gh-run-list       0 Bash "gh run list"
GH_STUB_MODE=unresolved t allow-gh-api-pr         0 Bash "gh api repos/o/r/pulls/42"
GH_STUB_MODE=unresolved t allow-git-merge-then-gh 0 Bash "git merge main && gh pr view 42"
GH_STUB_MODE=unresolved t allow-gh-alias-list     0 Bash "gh alias list"
GH_STUB_MODE=unresolved t allow-gh-pr-view-mergeable 0 Bash "gh pr view 42 --json mergeable,mergeStateStatus"
GH_STUB_MODE=unresolved t allow-i1-view-var 0 Bash "gh pr view \\\"\$PR\\\""
GH_STUB_MODE=unresolved t allow-i1-checks-var 0 Bash "gh pr checks \\\"\$PR\\\""
GH_STUB_MODE=unresolved t allow-i1-view-subst 0 Bash "gh pr view \\\"\$(git branch --show-current)\\\""
GH_STUB_MODE=unresolved t allow-i1-diff-grep 0 Bash "gh pr diff 42 | grep merge"
GH_STUB_MODE=unresolved t allow-i1-list-search 0 Bash "gh pr list --search \\\"merge conflict\\\""
GH_STUB_MODE=unresolved t allow-bare-bracket 0 Bash "[ -f x ]"
GH_STUB_MODE=unresolved t allow-ls-star 0 Bash "ls *"
GH_STUB_MODE=unresolved t allow-gh-pr-view-quoted-jq 0 Bash "gh pr view 42 --jq '.[0]'"
GH_STUB_MODE=unresolved t allow-abs-gh-pr-view 0 Bash "/usr/bin/gh pr view 42 --json mergeable"
GH_STUB_MODE=unresolved t allow-computed-prog     0 Bash "\\\"\$PY\\\" x.py"
GH_STUB_MODE=unresolved t allow-computed-prog-path 0 Bash "\\\"\$HOME/bin/tool\\\" run"
GH_STUB_MODE=clean      t allow-mog-argv          0 Bash "gh pr merge 42 --repo o/r --squash $PIN"
}

g_plain_command() {
GH_STUB_MODE=clean t pin-missing-denies 2 Bash "gh pr merge 42 --squash"
grep -q "must pin --match-head-commit abc123" "$TMP/err-pin-missing-denies" || { echo "FAIL pin-missing deny text does not name the head to pin"; fail=$((fail+1)); }
GH_STUB_MODE=clean t pin-mismatch-denies 2 Bash "gh pr merge 42 --squash --match-head-commit deadbeef"
grep -q "does not equal the head abc123" "$TMP/err-pin-mismatch-denies" || { echo "FAIL pin-mismatch deny text"; fail=$((fail+1)); }
GH_STUB_MODE=clean t pin-eq-form-allows 0 Bash "gh pr merge 42 --squash --match-head-commit=abc123"
for _row in "redir-fd-dup|gh pr merge 2>&1 42 $PIN" \
            "redir-fd-dup-noselector|gh pr merge 2>&1 --match-head-commit abc123" \
            "redir-devnull|gh pr merge 2>/dev/null 42 --squash $PIN" \
            "redir-spaced|gh pr merge > f 42 $PIN" \
            "redir-attached|gh pr merge >f 42 $PIN" \
            "redir-amp-both|gh pr merge &>/dev/null 42 $PIN" \
            "redir-append-spaced|gh pr merge --squash >> f 42 $PIN" \
            "redir-input|gh pr merge < f 42 $PIN" \
            "redir-target-42|gh pr merge > 42 $PIN" \
            "redir-selector-fd|gh pr merge 42>x $PIN" \
            "redir-target-pipe|gh pr merge 42 > f|cat $PIN" \
            "redir-chained|gh pr merge >a> b 42 $PIN" \
            "redir-chained-pin-first|gh pr merge $PIN >a> b 42" \
            "redir-spaced-chained|gh pr merge $PIN > a> b 42" \
            "redir-before-gh-assign|FOO=1 >/dev/null gh pr merge 42 $PIN" \
            "redir-before-gh|>/dev/null gh pr merge 42 $PIN" \
            "redir-dup-before-gh|2>&1 gh pr merge 42 $PIN" \
            "redir-pipe-then-redirect|gh pr merge $PIN 42|base64>x" \
            "redir-amp-then-fd|gh pr merge $PIN 42&2>x" \
            "prefix-env|env gh pr merge 42 --squash $PIN" \
            "prefix-env-flags|env -i FOO=1 gh pr merge 42 $PIN" \
            "prefix-command|command gh pr merge 42 $PIN" \
            "prefix-builtin|builtin gh pr merge 42 $PIN" \
            "prefix-exec|exec gh pr merge 42 $PIN" \
            "prefix-nohup|nohup gh pr merge 42 $PIN" \
            "prefix-assign|FOO=1 gh pr merge 42 $PIN" \
            "prefix-assign-two|A=1 B=2 gh pr merge 42 $PIN" \
            "prefix-path-gh|/usr/bin/gh pr merge 42 $PIN" \
            "prefix-after-pipe|true | env gh pr merge 42 $PIN" \
            "prefix-after-and|true && command gh pr merge 42 $PIN" \
            "chain-after-bg-amp|sleep 1 & gh pr merge 42 --squash $PIN" \
            "chain-after-pipe|echo x | gh pr merge 42 --squash $PIN" \
            "chain-after-and|git -C /tmp status && gh pr merge 42 $PIN" \
            "chain-then-more|gh pr merge 42 $PIN && echo done" \
            "chain-semicolon|gh pr merge 42 $PIN; echo done" \
            "chain-bare-semicolon|gh pr merge; true" \
            "chain-bare-amp|gh pr merge& true" \
            "chain-bare-redirect|gh pr merge>x" \
            "chain-bare-pipe|gh pr merge|cat" \
            "chain-backtick|echo \`gh pr merge 42 $PIN\`" \
            "chain-subst|echo \$(gh pr merge 42 $PIN)" \
            "chain-newline|true\\ngh pr merge 42 $PIN" \
            "hash-selector|gh pr merge #5 $PIN" \
            "hash-comment-drops-pin|gh pr merge 5 # $PIN" \
            "contin-space|gh pr \\\\\\nmerge 5 $PIN" \
            "contin-mid-word|gh pr mer\\\\\\nge 5 $PIN" \
            "backslash-mid-word|gh pr mer\\\\ge 5 $PIN" \
            "quote-b1a|gh pr merge --body \\\"it's\\\" 7 --subject 'a 5 $PIN" \
            "quote-b1b|gh pr merge --body \\\"x\\\\\\\" 5 $PIN \\\" 7" \
            "quote-b1c|gh pr merge --body \$'\\\\'' 7 $PIN" \
            "quote-body-hash|gh pr merge 42 $PIN --body \\\"fixes #5\\\"" \
            "grouped-flags-dt-sb|gh pr merge -dt 5 -sb --match-head-commit=aaa5" \
            "grouped-flags-cross-repo|gh pr merge -dt 5 -sR o/other -sb --match-head-commit=aaa5 8" \
            "grouped-flags-two-positional|gh pr merge -sb 5 8 --match-head-commit aaa5" \
            "attached-repo-flag|gh pr merge 42 -Ro/r $PIN" \
            "auto-flag-denies|gh pr merge 42 --auto --squash $PIN" \
            "admin-flag-denies|gh pr merge 42 --squash --admin $PIN" \
            "body-flag-denies|gh pr merge 42 -b x $PIN" \
            "subject-flag-denies|gh pr merge 42 --subject x $PIN" \
            "unknown-flag-denies|gh pr merge 42 --frobnicate $PIN" \
            "second-positional-denies|gh pr merge 42 43 $PIN" \
            "quote-split-verb-empty|gh pr m\\\"\\\"erge 42 --squash" \
            "quote-split-verb-single|gh pr mer''ge 42 --squash" \
            "quote-wrapped-verb|gh pr \\\"merge\\\" 42 --squash" \
            "quote-dollar-verb|gh pr \$'merge' 42 --squash" \
            "cd-and|cd /tmp && gh pr merge 42 $PIN" \
            "cd-semicolon|cd /tmp; gh pr merge 42 $PIN" \
            "cd-subshell|(cd /tmp; gh pr merge 42 $PIN)" \
            "cd-pushd|pushd /tmp >/dev/null && gh pr merge 42 $PIN" \
            "cd-builtin|builtin cd /tmp && gh pr merge 42 $PIN"; do
    _n=${_row%%|*}; _c=${_row#*|}
    GH_STUB_MODE=clean t "$_n" 2 Bash "$_c"
    grep -q "single plain command" "$TMP/err-$_n" || { echo "FAIL $_n deny text is not the plain-command refusal"; fail=$((fail+1)); }
done
GH_STUB_MODE=clean t plain-merge-allows 0 Bash "gh pr merge 42 --squash $PIN"
GH_STUB_MODE=clean t plain-merge-delete-branch-allows 0 Bash "gh pr merge 42 --squash --delete-branch $PIN"
GH_STUB_MODE=clean t plain-merge-disable-auto-allows 0 Bash "gh pr merge 42 --disable-auto $PIN"
GH_STUB_MODE=clean t plain-merge-repo-allows 0 Bash "gh pr merge 42 -R o/r --squash $PIN"
GH_STUB_MODE=clean t plain-merge-40hex-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "^pr view 42 " "$TMP/calls-plain-merge-allows.log" || { echo "FAIL plain-merge-allows did not look up selector 42"; fail=$((fail+1)); }
GH_STUB_MODE=clean t merge-on-green-allows 0 Bash "bash /opt/himmel/scripts/handover/merge-on-green.sh --jira-transition"
GH_STUB_MODE=clean t prefix-lookalike-nonmerge-allows 0 Bash "env gh pr view 42"
GH_STUB_MODE=clean t prefix-lookalike-quoted-denies 2 Bash "git commit -m \\\"env gh pr merge 42\\\""
GH_STUB_MODE=clean t cd-word-quoted-denies 2 Bash "gh pr merge 42 $PIN --body \\\"cd here\\\""
GH_STUB_MODE=clean t hash-quoted-denies 2 Bash "gh pr merge 42 $PIN --body \\\"fixes #5\\\""
}

g_slow_gh() {
_t0=$SECONDS
GH_STUB_SLOW=9 GH_STUB_MODE=clean t slow-gh-budget-denies 2 Bash "gh pr merge 42 --squash $PIN"
[ $((SECONDS - _t0)) -lt 55 ] || { echo "FAIL slow-gh-budget-denies took $((SECONDS - _t0))s - past the hook budget"; fail=$((fail+1)); }
}

g_hang() {
for _row in "cr-graphql-hang|cr-hang" "ci-checkruns-hang|ci-hang"; do
    _n=${_row%%|*}; _m=${_row#*|}
    _t0=$SECONDS
    GH_STUB_MODE=$_m t "$_n" 2 Bash "gh pr merge 42 --squash $PIN"
    [ $((SECONDS - _t0)) -lt 25 ] || { echo "FAIL $_n took $((SECONDS - _t0))s - the gate's gh calls are not bounded"; fail=$((fail+1)); }
    grep -q "timed out (10s bound)" "$TMP/err-$_n" || { echo "FAIL $_n deny text is not the gate-timeout refusal"; fail=$((fail+1)); }
done
GH_STUB_MODE=clean GH_STUB_RC_NWO=3 t nwo-fallback-nonzero-exit-denies 2 Bash "gh pr merge 42 --squash $PIN"
grep -q "cannot resolve this repo's owner/name for PR #42" "$TMP/err-nwo-fallback-nonzero-exit-denies" || { echo "FAIL nwo-fallback-nonzero-exit-denies: not refused by the fallback rule"; fail=$((fail+1)); }
GH_STUB_MODE=clean GH_STUB_RC_BRANCH=3 t default-branch-nonzero-exit-denies 2 Bash "gh pr merge 42 --squash $PIN"
grep -q "default branch" "$TMP/err-default-branch-nonzero-exit-denies" || { echo "FAIL default-branch-nonzero-exit-denies: not refused by the default-branch rule"; fail=$((fail+1)); }
_t0=$SECONDS
GH_STUB_MODE=cr-hang-noterm t gh-ignores-sigterm-denies 2 Bash "gh pr merge 42 --squash $PIN"
[ $((SECONDS - _t0)) -lt 25 ] || { echo "FAIL gh-ignores-sigterm-denies took $((SECONDS - _t0))s - a SIGTERM-proof gh outlived its bound"; fail=$((fail+1)); }
grep -q "timed out (10s bound)" "$TMP/err-gh-ignores-sigterm-denies" || { echo "FAIL gh-ignores-sigterm-denies: not the gate-timeout refusal"; fail=$((fail+1)); }
if grep -n 'command gh' "$HOOK"; then fail=$((fail+1)); echo "FAIL hook-no-bare-gh-binary: the hook runs the gh binary past gh_read"; else pass=$((pass+1)); echo "ok   hook-no-bare-gh-binary"; fi
}

g_pool() {
GH_READ_ENV_ROOT="$TMP/ghread-pool" GH_STUB_MODE=clean t pool-clean-allows 0 Bash "gh pr merge 42 --squash $PIN"
if grep -q "^hookpooltoken pr view 42" "$TMP/calls-pool-clean-allows.log.tok" 2>/dev/null \
        && grep -q "^hookpooltoken api graphql" "$TMP/calls-pool-clean-allows.log.tok"; then
    pass=$((pass+1)); echo "ok   pool-clean-reads-on-pool-token"
else fail=$((fail+1)); echo "FAIL pool-clean-reads-on-pool-token: the hook's reads did not carry the pool token"; fi
for _row in "pool-cr-graphql-hang|cr-hang" "pool-gh-ignores-sigterm-denies|cr-hang-noterm"; do
    _n=${_row%%|*}; _m=${_row#*|}
    _t0=$SECONDS
    GH_READ_ENV_ROOT="$TMP/ghread-pool" GH_STUB_MODE=$_m t "$_n" 2 Bash "gh pr merge 42 --squash $PIN"
    [ $((SECONDS - _t0)) -lt 25 ] || { echo "FAIL $_n took $((SECONDS - _t0))s - the pool path is not bounded"; fail=$((fail+1)); }
    grep -q "timed out (10s bound)" "$TMP/err-$_n" || { echo "FAIL $_n: not the gate-timeout refusal"; fail=$((fail+1)); }
    grep -q "^hookpooltoken api graphql" "$TMP/calls-$_n.log.tok" 2>/dev/null || { echo "FAIL $_n: the hung read did not ride the pool token"; fail=$((fail+1)); }
    if pgrep -f "$TMP/bin/gh api graphql" >/dev/null 2>&1; then
        fail=$((fail+1)); echo "FAIL $_n-no-survivor: a gh outlived the bound"; pkill -9 -f "$TMP/bin/gh api graphql" 2>/dev/null
    else pass=$((pass+1)); echo "ok   $_n-no-survivor"; fi
done
GH_STUB_MODE=clean t quoted-pin-dq-allows 0 Bash "gh pr merge 42 --squash --match-head-commit \\\"abc123\\\""
GH_STUB_MODE=clean t quoted-pin-sq-allows 0 Bash "gh pr merge 42 --squash --match-head-commit 'abc123'"
GH_STUB_MODE=clean t quoted-pin-eq-allows 0 Bash "gh pr merge 42 --squash --match-head-commit=\\\"abc123\\\""
GH_STUB_MODE=clean t quoted-pin-mismatch-denies 2 Bash "gh pr merge 42 --squash --match-head-commit \\\"deadbeef\\\""
grep -q "does not equal the head abc123" "$TMP/err-quoted-pin-mismatch-denies" || { echo "FAIL quoted-pin-mismatch-denies: not the pin-mismatch refusal"; fail=$((fail+1)); }
GH_STUB_MODE=clean t quoted-pin-with-space-denies 2 Bash "gh pr merge 42 --squash --match-head-commit \\\"abc123 --admin\\\""
GH_STUB_MODE=clean t quoted-other-word-denies 2 Bash "gh pr merge 42 --squash \\\"--admin\\\" $PIN"
GH_STUB_MODE=unresolved t ghc-is-not-gh-allows 0 Bash "ghc pr merge 42 --squash"
GH_STUB_MODE=unresolved t xgh-is-not-gh-allows 0 Bash "xgh pr merge 42 --squash"
}

g_missing_lib() {
for _lib in review-merge-gate ci-green-gate; do
    _root="$TMP/nolib-$_lib"
    mkdir -p "$_root/scripts/hooks"
    cp -R "$SCRIPT_DIR/../lib" "$_root/scripts/lib"
    cp_crgate_deps "$_root/scripts/lib"
    cp "$HOOK" "$_root/scripts/hooks/block-unresolved-cr-merge.sh"
    rm -f "$_root/scripts/lib/$_lib.sh"
    _rc=0
    payload Bash "gh pr merge 42 --squash $PIN" | GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-nolib-$_lib.log" \
        bash "$_root/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>"$TMP/err-nolib-$_lib" || _rc=$?
    if [ "$_rc" = "2" ] && grep -q "cannot load scripts/lib/$_lib.sh" "$TMP/err-nolib-$_lib"; then
        pass=$((pass+1)); echo "ok   lib-missing-$_lib-denies"
    else
        fail=$((fail+1)); echo "FAIL lib-missing-$_lib-denies (rc=$_rc want 2) err=$(cat "$TMP/err-nolib-$_lib")"
    fi
    printf 'if this is not valid bash (((\n' > "$_root/scripts/lib/$_lib.sh"
    _rc=0
    payload Bash "gh pr merge 42 --squash $PIN" | GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-badlib-$_lib.log" \
        bash "$_root/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>"$TMP/err-badlib-$_lib" || _rc=$?
    if [ "$_rc" = "2" ] && grep -q "cannot load scripts/lib/$_lib.sh" "$TMP/err-badlib-$_lib"; then
        pass=$((pass+1)); echo "ok   lib-unparseable-$_lib-denies"
    else
        fail=$((fail+1)); echo "FAIL lib-unparseable-$_lib-denies (rc=$_rc want 2) err=$(cat "$TMP/err-badlib-$_lib")"
    fi
done
for _row in "coderabbit-signal|review-merge-gate" "coderabbit-body-findings|review-merge-gate" "coderabbit-available|review-merge-gate" \
            "review-ledger-evidence|review-merge-gate" "review-merge-gate|review-merge-gate" "nwo|review-merge-gate" "timeout-bin|timeout-bin"; do
    _lib=${_row%%|*}; _want=${_row#*|}
    _root="$TMP/nolib-nested-$_lib"
    mkdir -p "$_root/scripts/hooks"
    cp -R "$SCRIPT_DIR/../lib" "$_root/scripts/lib"
    cp_crgate_deps "$_root/scripts/lib"
    cp "$HOOK" "$_root/scripts/hooks/block-unresolved-cr-merge.sh"
    rm -f "$_root/scripts/lib/$_lib.sh"
    _rc=0
    payload Bash "gh pr merge 42 --squash $PIN" | GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-nolib-nested-$_lib.log" \
        bash "$_root/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>"$TMP/err-nolib-nested-$_lib" || _rc=$?
    if [ "$_rc" = "2" ] && grep -q "cannot load scripts/lib/$_want.sh" "$TMP/err-nolib-nested-$_lib"; then
        pass=$((pass+1)); echo "ok   nested-lib-missing-$_lib-denies"
    else
        fail=$((fail+1)); echo "FAIL nested-lib-missing-$_lib-denies (rc=$_rc want 2) err=$(cat "$TMP/err-nolib-nested-$_lib")"
    fi
done
}

g_review_state() {
GH_STUB_MODE=inflight   t inflight-review-allows         0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GH_STUB_MODE=cr-absent  t absent-review-allows           0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GH_STUB_MODE=cr-spoofed t spoofed-creator-id-allows      0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GH_STUB_MODE=other-author t other-author-thread-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GH_STUB_MODE=clean GH_STUB_FRESHNESS=stale t freshness-stale-no-longer-blocks 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -qi "reviews(last:" "$TMP/calls-freshness-stale-no-longer-blocks.log" && { echo "FAIL freshness-stale-no-longer-blocks still queries the removed freshness endpoint"; fail=$((fail+1)); }
GH_STUB_MODE=ci-red   t merge-over-red-ci-blocks    2 Bash "gh pr merge 42 --squash"
GH_STUB_MODE=ci-green t merge-over-green-ci-allows  0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GH_STUB_MODE=ci-many-green t merge-over-100-green-checks-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "check-runs?filter=all&per_page=100&page=2" "$TMP/calls-merge-over-100-green-checks-allows.log" || { echo "FAIL merge-over-100-green-checks-allows never read page 2"; fail=$((fail+1)); }
GH_STUB_MODE=ci-page2-fail t merge-check-runs-page-2-fail-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -q "block-red-ci-merge: BLOCK.*read incomplete" "$TMP/err-merge-check-runs-page-2-fail-blocks" || { echo "FAIL merge-check-runs-page-2-fail-blocks stderr lacks the incomplete-read block"; fail=$((fail+1)); }
CR_MERGE_GATE_OK=1 GH_STUB_MODE=ci-red t cr-bypass-still-ci-blocks      2 Bash "gh pr merge 42 --squash"
CR_PROFILE=none    GH_STUB_MODE=ci-red t cr-profile-none-still-ci-blocks 2 Bash "gh pr merge 42 --squash"
GH_STUB_MODE=unresolved t non-merge-passthrough          0 Bash "gh pr view 42"
GH_STUB_MODE=unresolved t string-literal-denies         2 Bash "echo \\\"gh pr merge 42\\\""
GH_STUB_MODE=unresolved t merge-with-repo-flag-blocks    2 Bash "gh pr merge 42 --squash --repo o/r"
GH_STUB_MODE=unresolved t compound-earlier-merge-blocks  2 Bash "git merge main && gh pr merge 42 --squash"
GH_STUB_MODE=unresolved t double-space-merge-blocks      2 Bash "gh  pr  merge 42 --squash"
GH_STUB_MODE=unresolved t quoted-selector-blocks         2 Bash "gh pr merge \\\"42\\\" --squash"
GH_STUB_MODE=unresolved t flag-value-selector-reanchors  2 Bash "gh pr merge --match-head-commit deadbeef 42 --squash"
GH_STUB_MODE=unresolved t quoted-merge-text-denies       2 Bash "git commit -m \\\"done; gh pr merge 42\\\""
GH_STUB_MODE=unresolved t quoted-repo-value-blocks       2 Bash "gh pr merge --repo \\\"o/r\\\" 42 --squash"
GH_STUB_MODE=unresolved CR_MERGE_GATE_OK=1 t bypass-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
unset CR_MERGE_GATE_OK
GH_STUB_MODE=unresolved CR_PROFILE=none t profile-none-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
unset CR_PROFILE

for pt in non-merge-passthrough string-literal-passthrough quoted-merge-text-passthrough; do
    [ -s "$TMP/calls-$pt.log" ] && { echo "FAIL $pt called gh"; fail=$((fail+1)); }
done
grep -q "block-red-ci-merge" "$TMP/err-merge-over-red-ci-blocks" || { echo "FAIL ci-block stderr reason missing"; fail=$((fail+1)); }
grep -qiE "BLOCK.*has not reviewed" "$TMP/err-absent-review-allows" && { echo "FAIL absent-review-allows still blocks with the removed absent-review wording"; fail=$((fail+1)); }
grep -qi "shaOLD\|never re-reviewed" "$TMP/err-freshness-stale-no-longer-blocks" && { echo "FAIL freshness-stale-no-longer-blocks still blocks with the removed stale-anchor wording"; fail=$((fail+1)); }
}

g_worker_go() {
go_fixture

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-no-go-blocks 2 Bash "gh pr merge 42 --squash"

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-valid-go-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"

HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-valid-go-no-pin-blocks 2 Bash "gh pr merge 42 --squash"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-valid-go-wrong-pin-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit WRONGSHA"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-valid-go-pin-eq-form-allows 0 Bash "gh pr merge 42 --squash --match-head-commit=abc123"
rm -f "$GOROOT/.locks/go/42.abc123"

printf 'pr=42\nhead=abc123\nby=worker\nat=now\n' > "$GOROOT/.locks/go/42.abc123"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-go-without-mac-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
rm -f "$GOROOT/.locks/go/42.abc123"

printf 'pr=42\nhead=OLDSHA\nby=test\nat=now\n' > "$GOROOT/.locks/go/42.abc123"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-stale-go-blocks 2 Bash "gh pr merge 42 --squash"
rm -f "$GOROOT/.locks/go/42.abc123"

HIMMEL_CONSOLE_LEG=0 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-marker-falsy-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
HIMMEL_CONSOLE_LEG=0 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-marker-falsy-with-go-present-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
rm -f "$GOROOT/.locks/go/42.abc123"

GH_STUB_MODE=clean t non-worker-untouched-by-go-gate 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"

grep -qi "no chief GO" "$TMP/err-worker-no-go-blocks" || { echo "FAIL worker-no-go reason missing"; fail=$((fail+1)); }
grep -q "42.abc123" "$TMP/err-worker-no-go-blocks" || { echo "FAIL worker-no-go reason missing GO path"; fail=$((fail+1)); }
grep -qi "no chief GO" "$TMP/err-worker-stale-go-blocks" || { echo "FAIL worker-stale-go reason missing"; fail=$((fail+1)); }
grep -qi "must pin" "$TMP/err-worker-valid-go-no-pin-blocks" || { echo "FAIL worker-valid-go-no-pin reason missing"; fail=$((fail+1)); }
grep -qi "does not match" "$TMP/err-worker-valid-go-wrong-pin-blocks" || { echo "FAIL worker-valid-go-wrong-pin reason missing"; fail=$((fail+1)); }

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
CR_MERGE_GATE_OK=1 HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_PR_NWO=other/repo t worker-cross-repo-go-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123 --repo other/repo"
grep -qi "mac" "$TMP/err-worker-cross-repo-go-blocks" || { echo "FAIL worker-cross-repo-go-blocks reason missing"; fail=$((fail+1)); }

V1_MAC="$(printf 'himmel-go-v1|42|abc123' | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$HOME/.config/himmel/go-hmac.key")" | awk '{print $NF}')"
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$V1_MAC" > "$GOROOT/.locks/go/42.abc123"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean t worker-v1-mac-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
grep -qi "mac" "$TMP/err-worker-v1-mac-blocks" || { echo "FAIL worker-v1-mac-blocks reason missing"; fail=$((fail+1)); }
rm -f "$GOROOT/.locks/go/42.abc123"
}

g_himmel_go() {
go_fixture
export HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean
MERGE="gh pr merge 42 --squash"
PINNED="$MERGE --match-head-commit abc123"
OTHER="$HIMMEL_REPO"
HIMMEL="$TMP/harness-himmel"
harness_checkout "$HIMMEL" https://github.com/o/r.git
valid_go() { printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"; }
drop_go() { rm -f "$GOROOT/.locks/go/42.abc123"; }

HIMMEL_REPO="$HIMMEL" t himmel-session-no-go-refuses 2 Bash "$PINNED"
HIMMEL_REPO="$HIMMEL" t himmel-session-merge-program-call-allows 0 Bash "bash scripts/handover/merge-on-green.sh 42 --go $GOROOT/.locks/go/42.abc123"
err_has himmel-session-no-go-refuses "no chief GO"
err_has himmel-session-no-go-refuses "go.sh --contract yes|no 42 abc123"
err_has himmel-session-no-go-refuses "merge-on-green.sh 42 --go <GO file>"
err_lacks himmel-session-no-go-refuses "chief-spawned worker"
HIMMEL_REPO="$HIMMEL" t himmel-session-no-go-named-repo-refuses 2 Bash "$PINNED -R o/r"
err_has himmel-session-no-go-named-repo-refuses "no chief GO"
HIMMEL_CONSOLE_LEG=0 HIMMEL_REPO="$HIMMEL" t himmel-session-falsy-marker-no-go-refuses 2 Bash "$PINNED"
HIMMEL_CONSOLE_LEG=1 HIMMEL_REPO="$HIMMEL" t himmel-worker-no-go-refuses 2 Bash "$PINNED"
err_has himmel-worker-no-go-refuses "chief-spawned worker"
CR_MERGE_GATE_OK=1 CI_MERGE_GATE_OK=1 HIMMEL_REPO="$HIMMEL" t himmel-session-other-bypasses-no-go-refuses 2 Bash "$PINNED"
err_has himmel-session-other-bypasses-no-go-refuses "no chief GO"

valid_go
HIMMEL_REPO="$HIMMEL" t himmel-session-valid-go-allows 0 Bash "$PINNED"
HIMMEL_REPO="$HIMMEL" t himmel-session-valid-go-no-pin-refuses 2 Bash "$MERGE"
err_has himmel-session-valid-go-no-pin-refuses "must pin"
HIMMEL_REPO="$HIMMEL" t himmel-session-valid-go-wrong-pin-refuses 2 Bash "$MERGE --match-head-commit def456"
err_has himmel-session-valid-go-wrong-pin-refuses "does not match"
printf 'pr=42\nhead=abc123\nby=me\nat=now\n' > "$GOROOT/.locks/go/42.abc123"
HIMMEL_REPO="$HIMMEL" t himmel-session-go-without-mac-refuses 2 Bash "$PINNED"
err_has himmel-session-go-without-mac-refuses "mac"
printf 'pr=42\nhead=OLDSHA\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
HIMMEL_REPO="$HIMMEL" t himmel-session-go-of-another-head-refuses 2 Bash "$PINNED"
drop_go

local n=0 url
for url in git@github.com:O/R.git ssh://git@github.com/o/r https://github.com/o/r/ "" /srv/mirror/r.git; do
    n=$((n+1))
    harness_checkout "$TMP/harness-url-$n" "$url"
    HIMMEL_REPO="$TMP/harness-url-$n" t "himmel-origin-form-$n-no-go-refuses" 2 Bash "$PINNED"
    err_has "himmel-origin-form-$n-no-go-refuses" "no chief GO"
done

for url in go.sh ready-check.sh worker-token.sh; do
    harness_checkout "$TMP/harness-only-$url" https://github.com/o/r.git "$url"
    HIMMEL_REPO="$TMP/harness-only-$url" t "himmel-known-by-$url-alone-no-go-refuses" 2 Bash "$PINNED"
    err_has "himmel-known-by-$url-alone-no-go-refuses" "no chief GO"
done

HIMMEL_REPO="$OTHER" t other-repository-no-go-allows 0 Bash "$PINNED"
harness_checkout "$TMP/harness-bare" ""
rm -r "$TMP/harness-bare/scripts/handover/chief-kit"
HIMMEL_REPO="$TMP/harness-bare" t anchor-without-the-chief-kit-allows 0 Bash "$PINNED"
HIMMEL_REPO="$OTHER" t other-repository-no-pin-still-refuses 2 Bash "$MERGE"
err_lacks other-repository-no-pin-still-refuses "chief GO"

harness_checkout "$TMP/clone" https://github.com/o/r.git
git -C "$TMP/clone" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
git -C "$TMP/clone" worktree add -q "$TMP/clone-tree" -b side
PAYLOAD_CWD="$TMP/clone" t himmel-checkout-no-go-refuses 2 Bash "$PINNED"
err_has himmel-checkout-no-go-refuses "no chief GO"
PAYLOAD_CWD="$TMP/clone-tree" t himmel-worktree-no-go-refuses 2 Bash "$PINNED"
err_has himmel-worktree-no-go-refuses "no chief GO"
valid_go
PAYLOAD_CWD="$TMP/clone-tree" t himmel-worktree-valid-go-allows 0 Bash "$PINNED"
drop_go

mkdir -p "$HOME/.himmel"
printf '{"policy":{"HIMMEL_MERGE_OWN_FORKS":"x/y"}}' > "$HOME/.himmel/config.json"
if cd "$TMP/clone"; then
    PAYLOAD_CWD="$TMP/clone" t himmel-checkout-named-repo-no-go-refuses 2 Bash "$PINNED -R o/r"
    err_has himmel-checkout-named-repo-no-go-refuses "no chief GO"
    PAYLOAD_CWD="$TMP/clone" GH_STUB_PR_NWO=x/y t own-fork-from-himmel-checkout-no-go-allows 0 Bash "$PINNED -R x/y"
    cd "$TMP/repo" || exit 1
else
    fail=$((fail+1)); echo "FAIL setup: cannot enter the checkout"
fi
rm -f "$HOME/.himmel/config.json"

sed -n -e '/^holds_chief_kit() {$/,/^}$/p' -e '/^for_himmel() {$/,/^}$/p' "$HOOK" > "$TMP/rule-hook"
sed -n -e '/^holds_chief_kit() {$/,/^}$/p' -e '/^for_himmel() {$/,/^}$/p' "$SCRIPT_DIR/../handover/merge-on-green.sh" > "$TMP/rule-chokepoint"
if [ -s "$TMP/rule-chokepoint" ] && cmp -s "$TMP/rule-hook" "$TMP/rule-chokepoint"; then
    pass=$((pass+1)); echo "ok   himmel-rule-equals-the-chokepoints-rule"
else
    fail=$((fail+1)); echo "FAIL himmel-rule-equals-the-chokepoints-rule"
fi
unset HANDOVER_DIR GH_STUB_MODE
}

g_agy() {
go_fixture
AGYW="$TMP/agy-chain"; mkdir -p "$AGYW"
stand_in_program "$(command -v bash)" "$AGYW/agy"
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
[ "$("$AGYW/agy" -c '. "$1"; agy_lane_role; :' agy "$SCRIPT_DIR/../lib/go-gate.sh" 2>/dev/null)" = worker ] || { echo "FAIL: calibration: the worker chain does not print worker"; exit 1; }
agy_t() {
  local name="$1" want="$2" cmd="$3" hook="${4:-$HOOK}" rc=0
  export GH_STUB_LOG="$TMP/calls-$name.log"; : > "$GH_STUB_LOG"
  # shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
  payload Bash "$cmd" | "$AGYW/agy" -c 'bash "$1"; rc=$?; exit $rc' agy "$hook" >"$TMP/out-$name" 2>"$TMP/err-$name" || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (rc=$rc want=$want)"; sed 's/^/  err: /' "$TMP/err-$name"; fi
}
rm -f "$GOROOT/.locks/go/42.abc123"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean agy_t agy-worker-no-go-blocks 2 "gh pr merge 42 --squash --match-head-commit abc123"
grep -qi "no chief GO" "$TMP/err-agy-worker-no-go-blocks" || { echo "FAIL agy-worker-no-go reason missing"; fail=$((fail+1)); }
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean agy_t agy-worker-valid-go-allows 0 "gh pr merge 42 --squash --match-head-commit abc123"
rm -f "$GOROOT/.locks/go/42.abc123"
AGY_NOGATE="$TMP/nogate-agy"
mkdir -p "$AGY_NOGATE/scripts/hooks"
cp -R "$SCRIPT_DIR/../lib" "$AGY_NOGATE/scripts/lib"
cp_crgate_deps "$AGY_NOGATE/scripts/lib"
cp "$HOOK" "$AGY_NOGATE/scripts/hooks/block-unresolved-cr-merge.sh"
rm -f "$AGY_NOGATE/scripts/lib/go-gate.sh"
_rc=0
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" | GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-agy-nogate.log" \
    bash "$AGY_NOGATE/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>"$TMP/err-agy-nogate" || _rc=$?
if [ "$_rc" = "2" ] && grep -q "cannot load scripts/lib/go-gate.sh" "$TMP/err-agy-nogate"; then
    pass=$((pass+1)); echo "ok   agy-lib-missing-go-gate-denies-without-marker"
else
    fail=$((fail+1)); echo "FAIL agy-lib-missing-go-gate-denies-without-marker (rc=$_rc want 2) err=$(cat "$TMP/err-agy-nogate")"
fi
# shellcheck disable=SC2329  # invoked indirectly
agy_lane_role() { printf none; }
export -f agy_lane_role
_rc=0
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" | GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-agy-stale.log" \
    bash "$AGY_NOGATE/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>"$TMP/err-agy-stale" || _rc=$?
unset -f agy_lane_role
if [ "$_rc" = "2" ]; then
    pass=$((pass+1)); echo "ok   agy-stale-export-denies"
else
    fail=$((fail+1)); echo "FAIL agy-stale-export-denies (rc=$_rc want 2) err=$(cat "$TMP/err-agy-stale")"
fi
}

g_no_timeout() {
go_fixture
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
GO_TIMEOUT_START=$(date +%s)
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=repo-view-timeout t worker-nwo-timeout-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GO_TIMEOUT_ELAPSED=$(( $(date +%s) - GO_TIMEOUT_START ))
if [ "$GO_TIMEOUT_ELAPSED" -ge 15 ]; then
    fail=$((fail+1)); echo "FAIL worker-nwo-timeout-blocks took ${GO_TIMEOUT_ELAPSED}s — the hook's own gh-repo-view timeout did not bound the stub's 30s sleep"
fi
grep -qi "cannot resolve this repo" "$TMP/err-worker-nwo-timeout-blocks" || { echo "FAIL worker-nwo-timeout-blocks reason missing"; fail=$((fail+1)); }
rm -f "$GOROOT/.locks/go/42.abc123"

NOTB_BIN="$TMP/bin-no-timeout"
mkdir -p "$NOTB_BIN"
for _fake in timeout gtimeout; do
    printf '#!/usr/bin/env bash\nexit 1\n' > "$NOTB_BIN/$_fake"
    chmod +x "$NOTB_BIN/$_fake"
done
NOTB_PATH="$NOTB_BIN:$PATH"
bounded_run() {
    local _secs="$1" _in="$2" _pid _killer _flag _rc
    shift 2
    _flag="$TMP/bounded-run.$$.killed"
    rm -f "$_flag"
    set -m
    "$@" < "$_in" &
    _pid=$!
    set +m
    ( sleep "$_secs"; : > "$_flag"; kill -TERM -- "-$_pid" 2>/dev/null; sleep 1; kill -KILL -- "-$_pid" 2>/dev/null ) &
    _killer=$!
    wait "$_pid"; _rc=$?
    kill "$_killer" 2>/dev/null; wait "$_killer" 2>/dev/null
    if [ -e "$_flag" ]; then
        sleep 1
        kill -KILL -- "-$_pid" 2>/dev/null
        rm -f "$_flag"
        return 124
    fi
    return "$_rc"
}

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"

RED_NOTB_ROOT="$TMP/no-timeout-red"
mkdir -p "$RED_NOTB_ROOT/scripts/hooks" "$RED_NOTB_ROOT/scripts/lib"
cp_crgate_deps "$RED_NOTB_ROOT/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$RED_NOTB_ROOT/scripts/lib/ci-green-gate.sh"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$RED_NOTB_ROOT/scripts/lib/handover-path.sh"
cp "$SCRIPT_DIR/../lib/go-gate.sh" "$RED_NOTB_ROOT/scripts/lib/go-gate.sh"
cp "$SCRIPT_DIR/../lib/timeout-bin.sh" "$RED_NOTB_ROOT/scripts/lib/timeout-bin.sh"
cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-gen2.sh" \
    "$RED_NOTB_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
RED_NOTB_PAYLOAD="$TMP/no-timeout-red-payload.json"
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" > "$RED_NOTB_PAYLOAD"
RED_NOTB_OUT="$TMP/no-timeout-red-out"; RED_NOTB_ERR="$TMP/no-timeout-red-err"
PATH="$NOTB_PATH" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" \
    GH_STUB_MODE=repo-view-timeout GH_STUB_LOG="$TMP/calls-no-timeout-red.log" \
    bounded_run 8 "$RED_NOTB_PAYLOAD" bash "$RED_NOTB_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
    > "$RED_NOTB_OUT" 2>"$RED_NOTB_ERR"
red_notb_rc=$?
if [ "$red_notb_rc" -eq 124 ]; then
    pass=$((pass+1)); echo "ok   red-control-no-timeout-bin-hangs (base hook ran unbounded past 8s with no timeout/gtimeout on PATH, as expected pre-fix)"
else
    fail=$((fail+1)); echo "FAIL red-control-no-timeout-bin-hangs rc=$red_notb_rc (want 124 -- expected the hook from before its time limit was added to hang unbounded)"
fi
if ! command -v pgrep >/dev/null 2>&1; then
    fail=$((fail+1)); echo "FAIL red-control-no-timeout-bin-hook-reaped: pgrep is not available, cannot prove the hook was reaped"
elif pgrep -f "$RED_NOTB_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" >/dev/null 2>&1; then
    fail=$((fail+1)); echo "FAIL red-control-no-timeout-bin-hook-reaped: the killed hook (or its stub) is still running"
else
    pass=$((pass+1)); echo "ok   red-control-no-timeout-bin-hook-reaped"
fi
DF_MARK="bounded-run-double-fork-$$"
DF_SCRIPT="$TMP/double-fork.sh"
DF_READY="$TMP/double-fork.ready"
rm -f "$DF_READY"
printf '( trap "" TERM; exec -a "%s" sleep 300 & )\nsleep 1\npgrep -f "%s" >/dev/null 2>&1 && : > "%s"\nsleep 300\n' "$DF_MARK" "$DF_MARK" "$DF_READY" > "$DF_SCRIPT"
: > "$TMP/double-fork.in"
bounded_run 3 "$TMP/double-fork.in" bash "$DF_SCRIPT" >/dev/null 2>&1
df_rc=$?
if ! command -v pgrep >/dev/null 2>&1; then
    fail=$((fail+1)); echo "FAIL bounded-run-reaps-double-forked-descendant: pgrep is not available"
elif [ ! -e "$DF_READY" ]; then
    fail=$((fail+1)); echo "FAIL bounded-run-reaps-double-forked-descendant: the marked orphan never started, the absence check would be vacuous"
    pkill -f "$DF_MARK" 2>/dev/null
elif [ "$df_rc" -ne 124 ]; then
    fail=$((fail+1)); echo "FAIL bounded-run-reaps-double-forked-descendant rc=$df_rc (want 124)"
else
    pgrep -f "$DF_MARK" >/dev/null 2>&1
    df_pgrep_rc=$?
    if [ "$df_pgrep_rc" -eq 1 ]; then
        pass=$((pass+1)); echo "ok   bounded-run-reaps-double-forked-descendant"
    elif [ "$df_pgrep_rc" -eq 0 ]; then
        fail=$((fail+1)); echo "FAIL bounded-run-reaps-double-forked-descendant: a double-forked, TERM-ignoring descendant survived the kill"
        pkill -f "$DF_MARK" 2>/dev/null
    else
        fail=$((fail+1)); echo "FAIL bounded-run-reaps-double-forked-descendant: pgrep failed rc=$df_pgrep_rc, cannot prove the descendant was reaped"
    fi
fi

GREEN_NOTB_START=$(date +%s)
PATH="$NOTB_PATH" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=repo-view-timeout \
    t worker-no-timeout-bin-hang-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123"
GREEN_NOTB_ELAPSED=$(( $(date +%s) - GREEN_NOTB_START ))
if [ "$GREEN_NOTB_ELAPSED" -ge 15 ]; then
    fail=$((fail+1)); echo "FAIL worker-no-timeout-bin-hang-blocks took ${GREEN_NOTB_ELAPSED}s — the bash-native bound did not cap the hang without a timeout binary"
fi
grep -qi "cannot resolve this repo" "$TMP/err-worker-no-timeout-bin-hang-blocks" || { echo "FAIL worker-no-timeout-bin-hang-blocks reason missing"; fail=$((fail+1)); }
rm -f "$GOROOT/.locks/go/42.abc123"

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
PATH="$NOTB_PATH" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
    t worker-no-timeout-bin-clean-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"
rm -f "$GOROOT/.locks/go/42.abc123"

NOGOMAC_GOGATE="$TMP/go-gate-no-go-mac.sh"
cat > "$NOGOMAC_GOGATE" <<'EOF'
#!/usr/bin/env bash
chief_worker() { return 0; }
go_gate() { echo "stub allow — go_mac never defined"; return 0; }
EOF
NOGOMAC_ROOT="$TMP/no-go-mac-hook"
mkdir -p "$NOGOMAC_ROOT/scripts/hooks" "$NOGOMAC_ROOT/scripts/lib"
cp "$HOOK" "$NOGOMAC_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
cp_crgate_deps "$NOGOMAC_ROOT/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$NOGOMAC_ROOT/scripts/lib/ci-green-gate.sh"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$NOGOMAC_ROOT/scripts/lib/handover-path.sh"
cp "$NOGOMAC_GOGATE" "$NOGOMAC_ROOT/scripts/lib/go-gate.sh"
NOGOMAC_PAYLOAD="$TMP/no-go-mac-payload.json"
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" > "$NOGOMAC_PAYLOAD"
NOGOMAC_OUT="$TMP/no-go-mac-out"; NOGOMAC_ERR="$TMP/no-go-mac-err"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-no-go-mac.log" \
    bash "$NOGOMAC_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$NOGOMAC_PAYLOAD" > "$NOGOMAC_OUT" 2>"$NOGOMAC_ERR"
nogomac_rc=$?
if [ "$nogomac_rc" -eq 2 ] && grep -qi "go_gate is not defined" "$NOGOMAC_ERR"; then
    pass=$((pass+1)); echo "ok   go-gate-stub-without-go-mac-refuses"
else
    fail=$((fail+1)); echo "FAIL go-gate-stub-without-go-mac-refuses rc=$nogomac_rc (want 2, 'go_gate is not defined' on stderr) err=$(cat "$NOGOMAC_ERR")"
fi
}

g_red_control() {
go_fixture
RESOLVE_ROOT_ANCHOR="$TMP/resolve-root-anchor"
mkdir -p "$RESOLVE_ROOT_ANCHOR/scripts/hooks" "$RESOLVE_ROOT_ANCHOR/scripts/lib"
cp_crgate_deps "$RESOLVE_ROOT_ANCHOR/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$RESOLVE_ROOT_ANCHOR/scripts/lib/ci-green-gate.sh"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$RESOLVE_ROOT_ANCHOR/scripts/lib/handover-path.sh"
cp "$SCRIPT_DIR/../lib/go-gate.sh" "$RESOLVE_ROOT_ANCHOR/scripts/lib/go-gate.sh"
cp "$SCRIPT_DIR/../lib/load-dotenv.sh" "$RESOLVE_ROOT_ANCHOR/scripts/lib/load-dotenv.sh"
TRUE_ROOT="$TMP/true-handover-root"
mkdir -p "$TRUE_ROOT/.locks/go"
printf 'HANDOVER_DIR=%s\n' "$TRUE_ROOT" > "$RESOLVE_ROOT_ANCHOR/.env"
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$TRUE_ROOT/.locks/go/42.abc123"
cp "$CRIT_LEDGER" "$TMP/.git/cr-critic-scores.jsonl"
RESOLVE_ROOT_PAYLOAD="$TMP/resolve-root-payload.json"
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" > "$RESOLVE_ROOT_PAYLOAD"

cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-gen1.sh" \
    "$RESOLVE_ROOT_ANCHOR/scripts/hooks/block-unresolved-cr-merge.sh"
RESOLVE_ROOT_PRE_OUT="$TMP/resolve-root-pre-out"; RESOLVE_ROOT_PRE_ERR="$TMP/resolve-root-pre-err"
( unset HANDOVER_DIR HIMMEL_REPO; cd "$RESOLVE_ROOT_ANCHOR" && \
    HIMMEL_CONSOLE_LEG=1 GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-resolve-root-pre.log" \
    bash scripts/hooks/block-unresolved-cr-merge.sh < "$RESOLVE_ROOT_PAYLOAD" \
    > "$RESOLVE_ROOT_PRE_OUT" 2>"$RESOLVE_ROOT_PRE_ERR" )
resolve_root_pre_rc=$?
if [ "$resolve_root_pre_rc" -eq 2 ] && grep -q "has no chief GO" "$RESOLVE_ROOT_PRE_ERR" \
    && ! grep -q "cannot load scripts/lib/go-gate.sh" "$RESOLVE_ROOT_PRE_ERR"; then
    pass=$((pass+1)); echo "ok   red-control-resolve-root-pre-fix-false-refuses"
else
    fail=$((fail+1)); echo "FAIL red-control-resolve-root-pre-fix-false-refuses rc=$resolve_root_pre_rc (want 2) err=$(cat "$RESOLVE_ROOT_PRE_ERR")"
fi

cp "$HOOK" "$RESOLVE_ROOT_ANCHOR/scripts/hooks/block-unresolved-cr-merge.sh"
RESOLVE_ROOT_POST_OUT="$TMP/resolve-root-post-out"; RESOLVE_ROOT_POST_ERR="$TMP/resolve-root-post-err"
( unset HANDOVER_DIR HIMMEL_REPO; cd "$RESOLVE_ROOT_ANCHOR" && \
    HIMMEL_CONSOLE_LEG=1 GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-resolve-root-post.log" \
    bash scripts/hooks/block-unresolved-cr-merge.sh < "$RESOLVE_ROOT_PAYLOAD" \
    > "$RESOLVE_ROOT_POST_OUT" 2>"$RESOLVE_ROOT_POST_ERR" )
resolve_root_post_rc=$?
if [ "$resolve_root_post_rc" -eq 0 ]; then
    pass=$((pass+1)); echo "ok   red-control-resolve-root-post-fix-allows"
else
    fail=$((fail+1)); echo "FAIL red-control-resolve-root-post-fix-allows rc=$resolve_root_post_rc (want 0) err=$(cat "$RESOLVE_ROOT_POST_ERR")"
fi
rm -f "$TRUE_ROOT/.locks/go/42.abc123"

export RED_CONTROL_TMPDIR="$TMP"
# shellcheck source=scripts/lib/red-control.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/red-control.sh"

PRE_FIX_SHA=6ac483e4ad49d66e5760a2ea632871bcab029576
PRE_FIX_PAYLOAD="$TMP/red-control-payload.json"
payload Bash "gh pr merge 42 --squash" > "$PRE_FIX_PAYLOAD"

PRE_FIX_ROOT="$TMP/pre-fix-hook"
mkdir -p "$PRE_FIX_ROOT/scripts/hooks" "$PRE_FIX_ROOT/scripts/lib"
cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-fix.sh" \
    "$PRE_FIX_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" 2>/dev/null
cp_crgate_deps "$PRE_FIX_ROOT/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$PRE_FIX_ROOT/scripts/lib/ci-green-gate.sh"
cat > "$PRE_FIX_ROOT/run.sh" <<RUNEOF
#!/usr/bin/env bash
bash "$PRE_FIX_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$PRE_FIX_PAYLOAD"
echo "rc=\$?"
RUNEOF
chmod +x "$PRE_FIX_ROOT/run.sh"

if [ ! -s "$PRE_FIX_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" ]; then
    fail=$((fail+1)); echo "FAIL red-control setup: could not extract the pre-fix hook from base $PRE_FIX_SHA"
else
    red_control_run \
        --env HIMMEL_CONSOLE_LEG=1 --env "HANDOVER_DIR=$GOROOT" --env GH_STUB_MODE=clean \
        --env "GH_STUB_LOG=$TMP/calls-red-control-pre.log" \
        -- bash "$PRE_FIX_ROOT/run.sh"
    if red_control_assert --label "ACME-3142-RC" --expect-rc 0 \
        --observed     "$RED_CONTROL_OUT" \
        --expect-wrong "rc=0" \
        --correct      "rc=2" \
        --note "pre-fix block-unresolved-cr-merge.sh (base $PRE_FIX_SHA) had no chief-GO gate at all, so it let a chief-spawned worker with NO GO file merge straight through; the shipped hook's worker-no-go-blocks case (above, same fixture) refuses it"
    then
        pass=$((pass+1)); echo "ok   red-control-pre-fix-allowed-post-fix-refuses"
    else
        fail=$((fail+1)); echo "FAIL red-control-pre-fix-allowed-post-fix-refuses"
    fi
fi

PRE_PIN_SHA=ef6f995aabf01bae0e19a1cefa04de2ae2977d18
PRE_PIN_PAYLOAD="$TMP/red-control-pin-payload.json"
payload Bash "gh pr merge 42 --squash" > "$PRE_PIN_PAYLOAD"

PRE_PIN_ROOT="$TMP/pre-pin-hook"
mkdir -p "$PRE_PIN_ROOT/scripts/hooks" "$PRE_PIN_ROOT/scripts/lib"
cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-pin.sh" \
    "$PRE_PIN_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" 2>/dev/null
cp_crgate_deps "$PRE_PIN_ROOT/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$PRE_PIN_ROOT/scripts/lib/ci-green-gate.sh"
cp "$SCRIPT_DIR/../lib/go-gate.sh" "$PRE_PIN_ROOT/scripts/lib/go-gate.sh"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$PRE_PIN_ROOT/scripts/lib/handover-path.sh"

cat > "$PRE_PIN_ROOT/run.sh" <<RUNEOF
#!/usr/bin/env bash
bash "$PRE_PIN_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$PRE_PIN_PAYLOAD"
echo "rc=\$?"
RUNEOF
chmod +x "$PRE_PIN_ROOT/run.sh"

printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
if [ ! -s "$PRE_PIN_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" ]; then
    fail=$((fail+1)); echo "FAIL red-control setup: could not extract the pre-pin hook from head $PRE_PIN_SHA"
else
    red_control_run \
        --env HIMMEL_CONSOLE_LEG=1 --env "HANDOVER_DIR=$GOROOT" --env GH_STUB_MODE=clean \
        --env "GH_STUB_LOG=$TMP/calls-red-control-pin.log" \
        -- bash "$PRE_PIN_ROOT/run.sh"
    if red_control_assert --label "ACME-3142-PIN-RC" --expect-rc 0 \
        --observed     "$RED_CONTROL_OUT" \
        --expect-wrong "rc=0" \
        --correct      "rc=2" \
        --note "pre-pin block-unresolved-cr-merge.sh (head $PRE_PIN_SHA) confirmed a GO was bound to \$go_sha but never checked the merge command's own --match-head-commit, so a worker with a valid GO and no pin at all merged straight through; the shipped hook's worker-valid-go-no-pin-blocks case (above, same fixture) refuses it"
    then
        pass=$((pass+1)); echo "ok   red-control-pin-pre-fix-allowed-post-fix-refuses"
    else
        fail=$((fail+1)); echo "FAIL red-control-pin-pre-fix-allowed-post-fix-refuses"
    fi
fi
rm -f "$GOROOT/.locks/go/42.abc123"

fixture_no_go_row() {
    local root="$TMP/no-go-$1" err="$TMP/no-go-$1.err" rc
    mkdir -p "$root/scripts/hooks" "$root/scripts/lib"
    cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.$1.sh" \
        "$root/scripts/hooks/block-unresolved-cr-merge.sh"
    cp_crgate_deps "$root/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$SCRIPT_DIR/../lib/go-gate.sh" "$SCRIPT_DIR/../lib/handover-path.sh" "$root/scripts/lib/"
    HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-no-go-$1.log" bash "$root/scripts/hooks/block-unresolved-cr-merge.sh" < "$RESOLVE_ROOT_PAYLOAD" >/dev/null 2>"$err" # old-term-ok: the frozen fixture reads this name
    rc=$?
    if [ "$rc" -eq 2 ] && grep -q "has no chief GO" "$err"; then
        pass=$((pass+1)); echo "ok   red-control-$1-fixture-reaches-go-gate"
    else
        fail=$((fail+1)); echo "FAIL red-control-$1-fixture-reaches-go-gate rc=$rc (want 2, 'has no chief GO' on stderr) err=$(< "$err")"
    fi
}
fixture_no_go_row pre-pin
fixture_no_go_row pre-rc127-fix
fixture_no_go_row pre-rc4-fix

TRUNC_GOGATE="$TMP/go-gate-truncated.sh"
sed '/^}/q' "$SCRIPT_DIR/../lib/go-gate.sh" > "$TRUNC_GOGATE"
if grep -q '^go_gate()' "$TRUNC_GOGATE"; then
    fail=$((fail+1)); echo "FAIL red-control setup: the cut at go-gate.sh's first closing brace still defines go_gate, so this control no longer exercises a missing-symbol source"
elif ! grep -q '^chief_worker()' "$TRUNC_GOGATE"; then
    fail=$((fail+1)); echo "FAIL red-control setup: go-gate.sh's chief_worker() is not before its first closing brace — the truncated copy would fail the new chief_worker lib-missing check instead of exercising the go_gate missing-symbol source this control targets"
else
    RC127_PAYLOAD="$TMP/red-control-rc127-payload.json"
    payload Bash "gh pr merge 42 --squash --match-head-commit abc123" > "$RC127_PAYLOAD"

    PRE_RC127_SHA=6749462a6c22911d748b8a39254fbd86bdf14ece
    PRE_RC127_ROOT="$TMP/pre-rc127-hook"
    mkdir -p "$PRE_RC127_ROOT/scripts/hooks" "$PRE_RC127_ROOT/scripts/lib"
    cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-rc127-fix.sh" \
        "$PRE_RC127_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" 2>/dev/null
    cp_crgate_deps "$PRE_RC127_ROOT/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$PRE_RC127_ROOT/scripts/lib/ci-green-gate.sh"
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$PRE_RC127_ROOT/scripts/lib/handover-path.sh"
    cp "$TRUNC_GOGATE" "$PRE_RC127_ROOT/scripts/lib/go-gate.sh"

    cat > "$PRE_RC127_ROOT/run.sh" <<RUNEOF
#!/usr/bin/env bash
bash "$PRE_RC127_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$RC127_PAYLOAD"
echo "rc=\$?"
RUNEOF
    chmod +x "$PRE_RC127_ROOT/run.sh"

    if [ ! -s "$PRE_RC127_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" ]; then
        fail=$((fail+1)); echo "FAIL red-control setup: could not extract the pre-rc127-fix hook from head $PRE_RC127_SHA"
    else
        red_control_run \
            --env HIMMEL_CONSOLE_LEG=1 --env "HANDOVER_DIR=$GOROOT" --env GH_STUB_MODE=clean \
            --env "GH_STUB_LOG=$TMP/calls-red-control-rc127.log" \
            -- bash "$PRE_RC127_ROOT/run.sh"
        if red_control_assert --label "ACME-3142-RC127-RC" --expect-rc 0 \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=0" \
            --correct      "rc=2" \
            --note "pre-round-3-fix block-unresolved-cr-merge.sh (head $PRE_RC127_SHA) tested go_rc = \"2\" only; a truncated go-gate.sh sources cleanly but never defines go_gate, so the call fails with rc=127 (command not found), the test is false, and the hook falls through to a pin check it can satisfy with its own gh pr view read — no GO file needed at all"
        then
            pass=$((pass+1)); echo "ok   red-control-rc127-pre-fix-allowed"
        else
            fail=$((fail+1)); echo "FAIL red-control-rc127-pre-fix-allowed"
        fi
    fi

    POST_RC127_ROOT="$TMP/post-rc127-hook"
    mkdir -p "$POST_RC127_ROOT/scripts/hooks" "$POST_RC127_ROOT/scripts/lib"
    cp "$HOOK" "$POST_RC127_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
    cp_crgate_deps "$POST_RC127_ROOT/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$POST_RC127_ROOT/scripts/lib/ci-green-gate.sh"
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$POST_RC127_ROOT/scripts/lib/handover-path.sh"
    cp "$TRUNC_GOGATE" "$POST_RC127_ROOT/scripts/lib/go-gate.sh"

    POST_RC127_OUT="$TMP/post-rc127-out"
    POST_RC127_ERR="$TMP/post-rc127-err"
    HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
        GH_STUB_LOG="$TMP/calls-red-control-rc127-post.log" \
        bash "$POST_RC127_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
        < "$RC127_PAYLOAD" > "$POST_RC127_OUT" 2>"$POST_RC127_ERR"
    post_rc127_rc=$?
    if [ "$post_rc127_rc" -eq 2 ] && grep -qi "not defined" "$POST_RC127_ERR"; then
        pass=$((pass+1)); echo "ok   red-control-rc127-post-fix-refuses"
    else
        fail=$((fail+1)); echo "FAIL red-control-rc127-post-fix-refuses rc=$post_rc127_rc (want 2, stderr naming 'not defined')"
    fi
fi

BROKEN_GOGATE="$TMP/go-gate-unparseable.sh"
printf '#!/usr/bin/env bash\nif this is not valid bash (((\n' > "$BROKEN_GOGATE"
BROKEN_GOGATE_ROOT="$TMP/broken-gogate-hook"
mkdir -p "$BROKEN_GOGATE_ROOT/scripts/hooks" "$BROKEN_GOGATE_ROOT/scripts/lib"
cp "$HOOK" "$BROKEN_GOGATE_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
cp_crgate_deps "$BROKEN_GOGATE_ROOT/scripts/lib"
cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$BROKEN_GOGATE_ROOT/scripts/lib/ci-green-gate.sh"
cp "$SCRIPT_DIR/../lib/handover-path.sh" "$BROKEN_GOGATE_ROOT/scripts/lib/handover-path.sh"
cp "$BROKEN_GOGATE" "$BROKEN_GOGATE_ROOT/scripts/lib/go-gate.sh"

BROKEN_GOGATE_PAYLOAD="$TMP/broken-gogate-payload.json"
payload Bash "gh pr merge 42 --squash" > "$BROKEN_GOGATE_PAYLOAD"

BROKEN_GOGATE_NONLEG_OUT="$TMP/broken-gogate-nonleg-out"
BROKEN_GOGATE_NONLEG_ERR="$TMP/broken-gogate-nonleg-err"
GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-broken-gogate-nonleg.log" \
    bash "$BROKEN_GOGATE_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
    < "$BROKEN_GOGATE_PAYLOAD" > "$BROKEN_GOGATE_NONLEG_OUT" 2>"$BROKEN_GOGATE_NONLEG_ERR"
broken_gogate_nonleg_rc=$?
if [ "$broken_gogate_nonleg_rc" -eq 2 ] && grep -q "cannot load trust_path_check" "$BROKEN_GOGATE_NONLEG_ERR" \
        && ! grep -q "chief-worker marker" "$BROKEN_GOGATE_NONLEG_ERR"; then
    pass=$((pass+1)); echo "ok   broken-go-gate-nonleg-refused-by-trust-gate-only"
else
    fail=$((fail+1)); echo "FAIL broken-go-gate-nonleg-refused-by-trust-gate-only rc=$broken_gogate_nonleg_rc (want 2, gate 4's 'cannot load trust_path_check', not gate 3's marker refusal) err=$(cat "$BROKEN_GOGATE_NONLEG_ERR")"
fi

BROKEN_GOGATE_WORKER_OUT="$TMP/broken-gogate-worker-out"
BROKEN_GOGATE_WORKER_ERR="$TMP/broken-gogate-worker-err"
HIMMEL_CONSOLE_LEG=1 GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-broken-gogate-worker.log" \
    bash "$BROKEN_GOGATE_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
    < "$BROKEN_GOGATE_PAYLOAD" > "$BROKEN_GOGATE_WORKER_OUT" 2>"$BROKEN_GOGATE_WORKER_ERR"
broken_gogate_worker_rc=$?
if [ "$broken_gogate_worker_rc" -eq 2 ] && grep -qi "cannot load" "$BROKEN_GOGATE_WORKER_ERR"; then
    pass=$((pass+1)); echo "ok   broken-go-gate-worker-still-fails-closed"
else
    fail=$((fail+1)); echo "FAIL broken-go-gate-worker-still-fails-closed rc=$broken_gogate_worker_rc (want 2, 'cannot load' on stderr) err=$(cat "$BROKEN_GOGATE_WORKER_ERR")"
fi

PRE_RC4_SHA=6fe4ad205612f59c71c8354ff9f5981c5d23bb5f
RC4_PAYLOAD="$TMP/red-control-rc4-payload.json"
payload Bash "gh pr merge 42 --squash --match-head-commit abc123" > "$RC4_PAYLOAD"

rc4_extract_hook() {
    mkdir -p "$1/scripts/hooks" "$1/scripts/lib"
    cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-rc4-fix.sh" \
        "$1/scripts/hooks/block-unresolved-cr-merge.sh" 2>/dev/null
    cp_crgate_deps "$1/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$1/scripts/lib/ci-green-gate.sh"
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$1/scripts/lib/handover-path.sh"
    cp "$TRUNC_GOGATE" "$1/scripts/lib/go-gate.sh"
}

if [ ! -s "$TRUNC_GOGATE" ] || grep -q '^go_gate()' "$TRUNC_GOGATE"; then
    fail=$((fail+1)); echo "FAIL red-control setup: TRUNC_GOGATE unusable for round-4 controls"
else
    RC4A_BIN="$TMP/rc4a-bin"
    mkdir -p "$RC4A_BIN"
    cat > "$RC4A_BIN/go_gate" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$RC4A_BIN/go_gate"

    PRE_RC4A_ROOT="$TMP/pre-rc4a-hook"
    rc4_extract_hook "$PRE_RC4A_ROOT"
    if [ ! -s "$PRE_RC4A_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" ]; then
        fail=$((fail+1)); echo "FAIL red-control setup: could not extract the pre-rc4-fix hook from head $PRE_RC4_SHA"
    else
        cat > "$PRE_RC4A_ROOT/run.sh" <<RUNEOF
#!/usr/bin/env bash
bash "$PRE_RC4A_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$RC4_PAYLOAD"
echo "rc=\$?"
RUNEOF
        chmod +x "$PRE_RC4A_ROOT/run.sh"
        red_control_run \
            --env HIMMEL_CONSOLE_LEG=1 --env "HANDOVER_DIR=$GOROOT" --env GH_STUB_MODE=clean \
            --env "GH_STUB_LOG=$TMP/calls-red-control-rc4a.log" \
            --env "PATH=$RC4A_BIN:$PATH" \
            -- bash "$PRE_RC4A_ROOT/run.sh"
        if red_control_assert --label "ACME-3142-RC4A-RC" --expect-rc 0 \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=0" \
            --correct      "rc=2" \
            --note "round-3-shipped block-unresolved-cr-merge.sh (head $PRE_RC4_SHA) used \`command -v go_gate\`, which finds a PATH executable named go_gate exactly as readily as a sourced function; against a truncated go-gate.sh plus a PATH-executable go_gate that exits 0, the hook calls that executable, treats go_rc=0 as a real GO, and merges with no go_gate function ever having run"
        then
            pass=$((pass+1)); echo "ok   red-control-rc4a-pre-fix-allowed"
        else
            fail=$((fail+1)); echo "FAIL red-control-rc4a-pre-fix-allowed"
        fi
    fi

    POST_RC4A_ROOT="$TMP/post-rc4a-hook"
    mkdir -p "$POST_RC4A_ROOT/scripts/hooks" "$POST_RC4A_ROOT/scripts/lib"
    cp "$HOOK" "$POST_RC4A_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
    cp_crgate_deps "$POST_RC4A_ROOT/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$POST_RC4A_ROOT/scripts/lib/ci-green-gate.sh"
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$POST_RC4A_ROOT/scripts/lib/handover-path.sh"
    cp "$TRUNC_GOGATE" "$POST_RC4A_ROOT/scripts/lib/go-gate.sh"

    POST_RC4A_OUT="$TMP/post-rc4a-out"
    POST_RC4A_ERR="$TMP/post-rc4a-err"
    HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
        GH_STUB_LOG="$TMP/calls-red-control-rc4a-post.log" \
        PATH="$RC4A_BIN:$PATH" \
        bash "$POST_RC4A_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
        < "$RC4_PAYLOAD" > "$POST_RC4A_OUT" 2>"$POST_RC4A_ERR"
    post_rc4a_rc=$?
    if [ "$post_rc4a_rc" -eq 2 ] && grep -qi "not defined" "$POST_RC4A_ERR"; then
        pass=$((pass+1)); echo "ok   red-control-rc4a-post-fix-refuses"
    else
        fail=$((fail+1)); echo "FAIL red-control-rc4a-post-fix-refuses rc=$post_rc4a_rc (want 2, stderr naming 'not defined')"
    fi

    # shellcheck disable=SC2329,SC2317  # invoked indirectly via export -f in a child bash process (rc4b fixture)
    go_gate() { exit 0; }
    export -f go_gate

    PRE_RC4B_ROOT="$TMP/pre-rc4b-hook"
    rc4_extract_hook "$PRE_RC4B_ROOT"
    if [ ! -s "$PRE_RC4B_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" ]; then
        fail=$((fail+1)); echo "FAIL red-control setup: could not extract the pre-rc4-fix hook from head $PRE_RC4_SHA (control B)"
    else
        cat > "$PRE_RC4B_ROOT/run.sh" <<RUNEOF
#!/usr/bin/env bash
bash "$PRE_RC4B_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" < "$RC4_PAYLOAD"
echo "rc=\$?"
RUNEOF
        chmod +x "$PRE_RC4B_ROOT/run.sh"
        red_control_run \
            --env HIMMEL_CONSOLE_LEG=1 --env "HANDOVER_DIR=$GOROOT" --env GH_STUB_MODE=clean \
            --env "GH_STUB_LOG=$TMP/calls-red-control-rc4b.log" \
            -- bash "$PRE_RC4B_ROOT/run.sh"
        if red_control_assert --label "ACME-3142-RC4B-RC" --expect-rc 0 \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=0" \
            --correct      "rc=2" \
            --note "round-3-shipped block-unresolved-cr-merge.sh (head $PRE_RC4_SHA) used \`command -v go_gate\` with no unset -f before sourcing; an inherited export -f go_gate in the launching shell is a real bash function, so command -v finds it exactly like one the file just defined, and a truncated go-gate.sh never overrides it"
        then
            pass=$((pass+1)); echo "ok   red-control-rc4b-pre-fix-allowed"
        else
            fail=$((fail+1)); echo "FAIL red-control-rc4b-pre-fix-allowed"
        fi
    fi

    POST_RC4B_ROOT="$TMP/post-rc4b-hook"
    mkdir -p "$POST_RC4B_ROOT/scripts/hooks" "$POST_RC4B_ROOT/scripts/lib"
    cp "$HOOK" "$POST_RC4B_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"
    cp_crgate_deps "$POST_RC4B_ROOT/scripts/lib"
    cp "$SCRIPT_DIR/../lib/ci-green-gate.sh" "$POST_RC4B_ROOT/scripts/lib/ci-green-gate.sh"
    cp "$SCRIPT_DIR/../lib/handover-path.sh" "$POST_RC4B_ROOT/scripts/lib/handover-path.sh"
    cp "$TRUNC_GOGATE" "$POST_RC4B_ROOT/scripts/lib/go-gate.sh"

    POST_RC4B_OUT="$TMP/post-rc4b-out"
    POST_RC4B_ERR="$TMP/post-rc4b-err"
    HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
        GH_STUB_LOG="$TMP/calls-red-control-rc4b-post.log" \
        bash "$POST_RC4B_ROOT/scripts/hooks/block-unresolved-cr-merge.sh" \
        < "$RC4_PAYLOAD" > "$POST_RC4B_OUT" 2>"$POST_RC4B_ERR"
    post_rc4b_rc=$?
    if [ "$post_rc4b_rc" -eq 2 ] && grep -qi "not defined" "$POST_RC4B_ERR"; then
        pass=$((pass+1)); echo "ok   red-control-rc4b-post-fix-refuses"
    else
        fail=$((fail+1)); echo "FAIL red-control-rc4b-post-fix-refuses rc=$post_rc4b_rc (want 2, stderr naming 'not defined')"
    fi

    unset -f go_gate
fi
}

trust_fixture() {
unset HIMMEL_REPO
go_fixture
TRUST_ANCHOR="$TMP/trust-anchor"
mkdir -p "$TRUST_ANCHOR/scripts/hooks"
cp -R "$SCRIPT_DIR/../lib" "$TRUST_ANCHOR/scripts/lib"
cp_crgate_deps "$TRUST_ANCHOR/scripts/lib"
cp "$HOOK" "$TRUST_ANCHOR/scripts/hooks/block-unresolved-cr-merge.sh"
git -C "$TRUST_ANCHOR" init -q
git -C "$TRUST_ANCHOR" add -A
git -C "$TRUST_ANCHOR" -c user.name=t -c user.email=t@t commit -qm anchor
git clone -q --bare "$TRUST_ANCHOR" "$TMP/trust-origin.git"
git -C "$TRUST_ANCHOR" remote add origin https://github.com/o/r.git
git -C "$TRUST_ANCHOR" config "url.$TMP/trust-origin.git.insteadOf" https://github.com/o/r.git
TRUST_GO="$GOROOT/.locks/go/42.abc123"
TRUST_MAC_42="$(bash -c '. "$1"; go_mac 42 abc123 o/r judge-3910' _ "$SCRIPT_DIR/../lib/go-gate.sh")"
[ "${#TRUST_MAC_42}" -eq 64 ] || { fail=$((fail+1)); echo "FAIL setup: could not mint the trust-reviewed GO mac"; }
write_ordinary_go() { printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$TRUST_GO"; }
write_trust_go() { printf 'pr=42\nhead=abc123\nby=test\nat=now\ntrust-reviewed=judge-3910\nmac=%s\n' "$TRUST_MAC_42" > "$TRUST_GO"; }
PIN="gh pr merge 42 --squash --match-head-commit abc123"
MAIN_HOOK="$HOOK"
HOOK="$TRUST_ANCHOR/scripts/hooks/block-unresolved-cr-merge.sh"

}

g_trust_path() {
trust_fixture
cp "$SCRIPT_DIR/fixtures/red-control/block-unresolved-cr-merge.pre-gen3.sh" "$HOOK"
write_ordinary_go
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t red-control-3910-pre-fix-worker-ordinary-go-allowed 0 Bash "$PIN"
rm -f "$TRUST_GO"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t red-control-3910-pre-fix-operator-no-go-allowed 0 Bash "$PIN"
cp "$MAIN_HOOK" "$HOOK"

write_ordinary_go
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-worker-ordinary-go-blocks 2 Bash "$PIN"
grep -q "not trust-reviewed" "$TMP/err-trust-path-worker-ordinary-go-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-path-worker-ordinary-go-blocks: reason does not name the missing trust review"; }
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-operator-ordinary-go-blocks 2 Bash "$PIN"
rm -f "$TRUST_GO"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-operator-no-go-blocks 2 Bash "$PIN"
grep -q "no chief GO" "$TMP/err-trust-path-operator-no-go-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-path-operator-no-go-blocks: reason does not name the missing GO"; }
write_ordinary_go
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=docs/run.sh GH_STUB_TRUST_PREV=scripts/ci/run.sh \
    t trust-path-renamed-away-blocks 2 Bash "$PIN"
grep -q "trust path scripts/ci/run.sh" "$TMP/err-trust-path-renamed-away-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-path-renamed-away-blocks: reason does not name the matched old path"; }

write_trust_go
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-worker-trust-go-allows 0 Bash "$PIN"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-operator-trust-go-allows 0 Bash "$PIN"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-operator-unpinned-blocks 2 Bash "gh pr merge 42 --squash"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-operator-wrong-pin-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit def456"
}

g_trust_read() {
trust_fixture
write_ordinary_go
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
    t non-trust-worker-ordinary-go-allows 0 Bash "$PIN"
rm -f "$TRUST_GO"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean \
    t non-trust-operator-no-go-allows 0 Bash "gh pr merge 42 --squash --match-head-commit abc123"

write_ordinary_go
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST=list-fail \
    t trust-list-unreadable-worker-blocks 2 Bash "$PIN"
grep -q "cannot read scripts/ci/ci-trust-paths.txt" "$TMP/err-trust-list-unreadable-worker-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-list-unreadable-worker-blocks: reason missing"; }
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST=list-fail \
    t trust-list-unreadable-operator-blocks 2 Bash "gh pr merge 42 --squash"
HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST=files-fail \
    t trust-files-unreadable-worker-blocks 2 Bash "$PIN"
grep -q "cannot list PR #42's changed files" "$TMP/err-trust-files-unreadable-worker-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-files-unreadable-worker-blocks: reason missing"; }
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST=files-fail \
    t trust-files-unreadable-operator-blocks 2 Bash "gh pr merge 42 --squash"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST=list-404 \
    t trust-list-404-unproven-blocks 2 Bash "gh pr merge 42 --squash"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_DEFAULT_BRANCH='' \
    t trust-default-branch-unreadable-blocks 2 Bash "gh pr merge 42 --squash"

rm -f "$TRUST_GO"
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-host-prefixed-repo-blocks 2 Bash "gh pr merge 42 --squash --match-head-commit abc123 -R github.com/o/r"
grep -q "no chief GO" "$TMP/err-trust-path-host-prefixed-repo-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-path-host-prefixed-repo-blocks: not refused by the trust gate"; }
HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-path-quoted-host-repo-blocks 2 Bash "gh pr merge --repo \\\"github.com/o/r\\\" 42 --squash --match-head-commit abc123"
grep -q "single plain command" "$TMP/err-trust-path-quoted-host-repo-blocks" \
    || { fail=$((fail+1)); echo "FAIL trust-path-quoted-host-repo-blocks: a quoted repo is not refused by the plain-command rule"; }
CR_MERGE_GATE_OK=1 HANDOVER_DIR="$GOROOT" GH_STUB_MODE=clean GH_STUB_PR_NWO=other/repo GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t trust-other-repo-not-adopted-allows 0 Bash "gh pr merge 42 --squash --repo other/repo --match-head-commit abc123"
tp_rc=0
tp_out=$(GH_STUB_MODE=clean GH_STUB_LOG="$TMP/calls-trust-lib.log" bash -c '. "$1/scripts/lib/go-gate.sh"; trust_path_check github.com/o/r 42 abc123 main "$1"' _ "$TRUST_ANCHOR" 2>&1) || tp_rc=$?
if [ "$tp_rc" -eq 2 ] && case "$tp_out" in "list "*"does not prove it is another repo") true ;; *) false ;; esac; then
    pass=$((pass+1)); echo "ok   trust-lib-noncanonical-nwo-404-refuses"
else
    fail=$((fail+1)); echo "FAIL trust-lib-noncanonical-nwo-404-refuses rc=$tp_rc out=$tp_out"
fi
}

g_harness() {
trust_fixture
HARNESS="$TMP/harness"; ROOT_B="$TMP/root-b"
mkdir -p "$HARNESS/scripts" "$ROOT_B/.locks/go"
cp -R "$SCRIPT_DIR/../lib" "$HARNESS/scripts/lib"
cp_crgate_deps "$HARNESS/scripts/lib"
printf 'HANDOVER_DIR=%s\n' "$ROOT_B" > "$HARNESS/.env"
git -C "$HARNESS" init -q
git -C "$HARNESS" add -A
git -C "$HARNESS" -c user.name=t -c user.email=t@t commit -qm harness
git clone -q --bare "$HARNESS" "$TMP/harness-origin.git"
git -C "$HARNESS" remote add origin https://github.com/h/himmel.git
git -C "$HARNESS" config "url.$TMP/harness-origin.git.insteadOf" https://github.com/h/himmel.git
rm -f "$TRUST_GO"
printf 'pr=42\nhead=abc123\nby=test\nat=now\ntrust-reviewed=judge-3910\nmac=%s\n' "$TRUST_MAC_42" > "$ROOT_B/.locks/go/42.abc123"
r8_hd=${HANDOVER_DIR-}; r8_hd_set=${HANDOVER_DIR+1}
unset HANDOVER_DIR
HIMMEL_REPO="$HARNESS" GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t r8-adopted-hook-reads-the-harness-go-root 0 Bash "$PIN"
GH_STUB_MODE=clean GH_STUB_TRUST_FILE=scripts/ci/run.sh \
    t r8-no-harness-anchor-finds-no-go 2 Bash "$PIN"
HIMMEL_REPO="$HARNESS" GH_STUB_MODE=clean GH_STUB_TRUST=list-404 \
    GH_STUB_SETTINGS='{"env":{"HIMMEL_REPO":"/h"}}' \
    t r8-adopted-missing-list-refuses-without-core 2 Bash "$PIN"
grep -q "an adopted repo" "$TMP/err-r8-adopted-missing-list-refuses-without-core" \
    || { fail=$((fail+1)); echo "FAIL r8-adopted-missing-list-refuses-without-core: reason missing"; }
r8_root=$(bash -c '. "$1/scripts/lib/handover-path.sh"; . "$1/scripts/lib/go-gate.sh"; go_resolve_root "$1"' _ "$HARNESS" 2>/dev/null)
if [ "$r8_root" = "$ROOT_B" ]; then
    pass=$((pass+1)); echo "ok   r8-merge-on-green-root-is-the-harness-env-root"
else
    fail=$((fail+1)); echo "FAIL r8-merge-on-green-root-is-the-harness-env-root got '$r8_root' want '$ROOT_B'"
fi
[ -z "$r8_hd_set" ] || export HANDOVER_DIR="$r8_hd"
rm -f "$ROOT_B/.locks/go/42.abc123"
}

g_interaction() {
MAIN_HOOK="$HOOK"
HK="$TMP/hk-anchor"
HKPIN="gh pr merge 42 --squash --match-head-commit abc123"
HKLOG="$TMP/hk-helper.log"
: > "$HKLOG"
go_fixture
export HANDOVER_DIR="$GOROOT"
printf 'pr=42\nhead=abc123\nby=test\nat=now\nmac=%s\n' "$GO_MAC_42" > "$GOROOT/.locks/go/42.abc123"
mkdir -p "$HK/scripts/handover/chief-kit"
cp -R "$SCRIPT_DIR/../lib" "$HK/scripts/lib"
cp_crgate_deps "$HK/scripts/lib"
: > "$HK/scripts/handover/chief-kit/chief-wait.sh"
printf '#!/usr/bin/env bash\necho called >> "%s"\n' "$HKLOG" > "$HK/scripts/handover/chief-kit/current-base-interaction.sh"
git -C "$HK" init -q
git -C "$HK" remote add origin https://github.com/o/r.git
git -C "$HK" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m base
git -C "$HK" update-ref refs/remotes/origin/main HEAD
git -C "$HK" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
hk_phase() { sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$1/" "$HK/scripts/lib/interaction-gate.sh"; rm -f "$HK/scripts/lib/interaction-gate.sh.bak"; }
hk_err_has() {
    if grep -q -- "$2" "$TMP/err-$1"; then pass=$((pass+1)); echo "ok   $1-names-$2"; else fail=$((fail+1)); echo "FAIL $1: stderr lacks '$2': $(cat "$TMP/err-$1")"; fi
}
hk_err_lacks() {
    if grep -q -- "$2" "$TMP/err-$1"; then fail=$((fail+1)); echo "FAIL $1: stderr has '$2': $(cat "$TMP/err-$1")"; else pass=$((pass+1)); echo "ok   $1-omits-$2"; fi
}

hk_phase enforce
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK1-enforce-denies-raw-himmel-main-merge 2 Bash "$HKPIN"
hk_err_has HK1-enforce-denies-raw-himmel-main-merge "scripts/handover/merge-on-green.sh"
hk_err_has HK1-enforce-denies-raw-himmel-main-merge "current-base interaction gate"
hk_phase shadow
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK2-shadow-allows-with-a-note 0 Bash "$HKPIN"
hk_err_has HK2-shadow-allows-with-a-note "shadow"
hk_err_has HK2-shadow-allows-with-a-note "merge-on-green.sh"

hk_phase enforce
HIMMEL_REPO="$HK" GH_STUB_BASE=release GH_STUB_MODE=clean t HK3-enforce-non-default-base-allows 0 Bash "$HKPIN"
hk_err_lacks HK3-enforce-non-default-base-allows "current-base interaction gate"
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK3-enforce-other-repo-bound-by-existing-gate 2 Bash "gh pr merge 42 --squash -R x/y --match-head-commit abc123"
hk_err_has HK3-enforce-other-repo-bound-by-existing-gate "project repo"

HK_AD="$TMP/hk-adopted"
mkdir -p "$HK_AD/scripts/hooks" "$HK_AD/scripts/cr"
cp -R "$SCRIPT_DIR/lib" "$HK_AD/scripts/hooks/lib"
cp "$SCRIPT_DIR/block-unresolved-cr-merge.sh" "$HK_AD/scripts/hooks/"
cp -R "$SCRIPT_DIR/../lib" "$HK_AD/scripts/lib"
cp_crgate_deps "$HK_AD/scripts/lib"
rm -f "$HK_AD/scripts/lib/interaction-call.sh"
git -C "$HK_AD" init -q
git -C "$HK_AD" remote add origin https://github.com/o/r.git
HOOK="$HK_AD/scripts/hooks/block-unresolved-cr-merge.sh"
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK4-library-unreadable-denies-on-a-harness-anchor 2 Bash "$HKPIN"
hk_err_has HK4-library-unreadable-denies-on-a-harness-anchor "merge-on-green.sh"
hk_err_has HK4-library-unreadable-denies-on-a-harness-anchor "library cannot be loaded"
git -C "$HK" remote set-url origin https://github.com/h/elsewhere.git
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK4-library-unreadable-allows-when-the-pr-repo-differs-from-the-anchor-origin 0 Bash "$HKPIN"
git -C "$HK" remote set-url origin https://github.com/o/r.git
mv "$HK/scripts/handover/chief-kit" "$HK/scripts/handover/kit.off"
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK4-library-unreadable-allows-on-a-non-harness-anchor 0 Bash "$HKPIN"
mv "$HK/scripts/handover/kit.off" "$HK/scripts/handover/chief-kit"
GH_STUB_MODE=clean t HK4-adopted-anchor-without-the-library-and-go-allows 0 Bash "$HKPIN"
HOOK="$MAIN_HOOK"

hk_phase enforce
HIMMEL_REPO="$HK" GH_STUB_BASE="" GH_STUB_MODE=clean t HK5-enforce-unreadable-base-denies 2 Bash "$HKPIN"
hk_err_has HK5-enforce-unreadable-base-denies "merge-on-green.sh"
hk_phase shadow
HIMMEL_REPO="$HK" GH_STUB_BASE="" GH_STUB_MODE=clean t HK5-shadow-unreadable-base-notes-and-allows 0 Bash "$HKPIN"
hk_err_has HK5-shadow-unreadable-base-notes-and-allows "shadow"

hk_phase bogus
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK7-malformed-phase-with-a-yes-target-denies 2 Bash "$HKPIN"
hk_err_has HK7-malformed-phase-with-a-yes-target-denies "merge-on-green.sh"
git -C "$HK" remote set-url origin https://github.com/h/elsewhere.git
HIMMEL_REPO="$HK" GH_STUB_MODE=clean t HK7-malformed-phase-with-another-repo-allows 0 Bash "$HKPIN"
git -C "$HK" remote set-url origin https://github.com/o/r.git
hk_phase enforce
if [ ! -s "$HKLOG" ]; then pass=$((pass+1)); echo "ok   HK6-the-helper-is-never-run"; else fail=$((fail+1)); echo "FAIL HK6-the-helper-was-run: $(cat "$HKLOG")"; fi

hk8_out=$(HIMMEL_HOOK_INTEGRITY_DIR="$TMP/hk8-pins" node -e '
const fs = require("fs"), path = require("path");
fs.mkdirSync(process.argv[2]);
const [root, copy] = process.argv.slice(1, 3).map((p) => fs.realpathSync(p));
const integrity = require(path.join(root, "scripts/hooks/hook-integrity.js"));
const hook = "scripts/hooks/block-unresolved-cr-merge.sh", pins = {}, queue = [hook];
while (queue.length) {
  const rel = queue.shift(), from = path.join(root, rel), to = path.join(copy, rel);
  if (pins[rel]) continue;
  pins[rel] = integrity.gitBlobSha1(fs.readFileSync(from));
  fs.mkdirSync(path.dirname(to), { recursive: true });
  fs.copyFileSync(from, to);
  for (const lib of integrity.sourcedClosure(from, root).libs) queue.push(path.relative(root, lib));
}
fs.mkdirSync(process.env.HIMMEL_HOOK_INTEGRITY_DIR);
fs.writeFileSync(integrity.integrityRecordPath("hk8"), JSON.stringify({ pins }));
process.env.CLAUDE_PROJECT_DIR = copy;
const verdict = () => { const v = integrity.verifyProjectHookIntegrity(path.join(copy, hook), "hk8"); return v.ok ? "ok" : "refused " + v.relPath; };
const before = verdict();
const planted = path.join(copy, "scripts/lib/interaction-call.sh");
fs.writeFileSync(planted, fs.readFileSync(planted, "utf8") + "planted=1\n");
console.log(before + ", then " + verdict());
' "$SCRIPT_DIR/../.." "$TMP/hk8-copy" 2>&1)
if [ "$hk8_out" = "ok, then refused scripts/lib/interaction-call.sh" ]; then
    pass=$((pass+1)); echo "ok   HK8-a-planted-change-to-the-interaction-library-is-refused"
else
    fail=$((fail+1)); echo "FAIL HK8-a-planted-change-to-the-interaction-library-is-refused: $hk8_out"
fi
}

g_bitbucket() {
if [ "${HIMMEL_1495_SELF:-0}" != "1" ]; then
    if CR_MERGE_GATE_OK=1 ARMAUTOMERGE=1 HIMMEL_1495_SELF=1 bash "$SCRIPT_DIR/test-block-unresolved-cr-merge.sh" >"$TMP/armed.log" 2>&1; then
        pass=$((pass+1)); echo "ok   hermetic-to-armed-env (self-reinvoke exits 0)"
    else
        fail=$((fail+1)); echo "FAIL hermetic-to-armed-env (startup scrub missing?)"; sed 's/^/  armed: /' "$TMP/armed.log"
    fi
fi

t bb-merge-plain-cli-denied 2 Bash "bitbucket pr merge 7"
t bb-merge-node-dist-denied 2 Bash "node /x/scripts/bitbucket/dist/index.js pr merge 7"
t bb-merge-flag-before-pr-denied 2 Bash "node /x/scripts/bitbucket/dist/index.js --json pr merge 7"
t bb-merge-forge-fn-denied 2 Bash "source scripts/lib/forge.sh; forge_pr_merge 7"
if grep -q 'scripts/handover/pr-merge.sh' "$TMP/err-bb-merge-plain-cli-denied"; then
    pass=$((pass+1)); echo "ok   bb-merge-deny-names-pr-merge-sh"
else
    fail=$((fail+1)); echo "FAIL bb-merge-deny-names-pr-merge-sh"; sed 's/^/  err: /' "$TMP/err-bb-merge-plain-cli-denied"
fi
CR_MERGE_GATE_OK=1 t bb-merge-cr-bypass-only-denied 2 Bash "bitbucket pr merge 7"
CI_MERGE_GATE_OK=1 t bb-merge-ci-bypass-only-denied 2 Bash "bitbucket pr merge 7"
CR_MERGE_GATE_OK=1 CI_MERGE_GATE_OK=1 t bb-merge-bypass-pair-allows 0 Bash "bitbucket pr merge 7"
CR_MERGE_GATE_OK=1 CI_MERGE_GATE_OK=1 t bb-merge-bypass-pair-still-gates-gh 2 Bash "bitbucket pr merge 7 && gh pr merge 42 --squash"
t bb-merge-env-prefix-denied 2 Bash "FOO=1 node /x/scripts/bitbucket/dist/index.js pr merge 7"
t bb-merge-after-separator-denied 2 Bash "echo hi; forge_pr_merge 7"
t bb-merge-env-wrapper-denied 2 Bash "env bitbucket pr merge 7"
t bb-merge-command-wrapper-denied 2 Bash "command forge_pr_merge 7"
t bb-merge-shell-c-denied 2 Bash 'bash -c \"bitbucket pr merge 7\"'
t bb-merge-nohup-denied 2 Bash "nohup bitbucket pr merge 7"
t bb-merge-after-newline-denied 2 Bash 'echo ready\nbitbucket pr merge 7'
t bb-merge-forge-fn-after-newline-denied 2 Bash 'echo ready\nforge_pr_merge 7'
t bb-merge-leading-redirect-denied 2 Bash ">merge.log bitbucket pr merge 7"
t bb-merge-spaced-redirect-denied 2 Bash "> merge.log bitbucket pr merge 7"
t bb-merge-fd-redirect-denied 2 Bash "2>&1 bitbucket pr merge 7"
t bb-text-mention-grep-not-denied 0 Bash "git grep -n forge_pr_merge scripts"
t bb-text-mention-commit-not-denied 0 Bash "git commit -m bitbucket pr merge notes"
t bb-pr-view-not-denied 0 Bash "node /x/scripts/bitbucket/dist/index.js pr get 7"
t bb-pr-merge-sh-not-denied 0 Bash "bash scripts/handover/pr-merge.sh"
}

run_group() {
  local t0=$SECONDS
  new_fixture "$ALL_TMP/$1"
  "g_$1"
  echo "group $1: $((SECONDS - t0))s"
  echo "$pass $fail" > "$ALL_TMP/$1.count"
}
lane() { local g; for g in "$@"; do (run_group "$g") > "$ALL_TMP/$g.out" 2>&1; done; }
lane slow_gh &
lane hang &
lane pool xrepo title &
lane own_fork &
lane read_failures lookup &
lane detector plain_command &
lane red_control missing_lib bitbucket &
lane review_state agy &
lane worker_go no_timeout &
lane interaction &
lane himmel_go &
lane trust_path &
lane trust_read harness &
wait
for g in $(declare -F | sed -n 's/^declare -f g_//p'); do
    cat "$ALL_TMP/$g.out"
    if read -r g_pass g_fail 2>/dev/null < "$ALL_TMP/$g.count"; then
        pass=$((pass+g_pass))
        fail=$((fail+g_fail))
    else
        fail=$((fail+1)); echo "FAIL group $g did not run to its last case"
    fi
done

shim_libs=$(find "$ALL_TMP" -name cr-merge-gate.sh) # old-term-ok: the retired name is the input under test
if [ -n "$(find "$ALL_TMP" -name review-merge-gate.sh | head -n 1)" ] && [ -z "$shim_libs" ]; then
    pass=$((pass+1)); echo "ok   no-fixture-lib-dir-holds-a-retired-gate-shim"
else
    fail=$((fail+1)); echo "FAIL no-fixture-lib-dir-holds-a-retired-gate-shim: $shim_libs"
fi
shim_fns=$(find "$ALL_TMP" -name go-gate.sh -exec grep -l '^console_leg()' {} +) # old-term-ok: the retired name is the input under test
if [ -n "$(find "$ALL_TMP" -name go-gate.sh | head -n 1)" ] && [ -z "$shim_fns" ]; then
    pass=$((pass+1)); echo "ok   no-fixture-go-gate-defines-the-retired-function"
else
    fail=$((fail+1)); echo "FAIL no-fixture-go-gate-defines-the-retired-function: $shim_fns"
fi

if grep -Eq 'git[[:space:]]+(-C[[:space:]]+\S+[[:space:]]+)?show[[:space:]].*:scripts/' \
    < <(grep -vE '^[[:space:]]*#' "$SCRIPT_DIR/test-block-unresolved-cr-merge.sh"); then
    fail=$((fail+1)); echo "FAIL lint: this file extracts a historical blob via git show <ref>:<path> — use a committed fixtures/red-control/ snapshot instead"
else
    pass=$((pass+1)); echo "ok   lint-no-historical-git-show-extraction"
fi

for _p in /tmp/.git "${TMPDIR:-/tmp}/.git"; do
    case " $GIT_LEAK_PRE " in *" $_p "*) continue ;; esac
    if [ -e "$_p" ]; then fail=$((fail+1)); echo "FAIL suite created $_p"; fi
done

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
