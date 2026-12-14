#!/usr/bin/env bash
# Smoke test for scripts/hooks/trigger-cr-on-pr-create.sh.
#
# A PostToolUse hook guarantees that a successful `gh pr create`
# is always followed by an `@coderabbitai review` comment, because CodeRabbit's
# auto_review is OFF on this repo and triggering had been left to agent
# discretion. This test exercises the hook with a STUBBED `gh` on PATH (no
# network): the stub returns canned existing comments for `gh api …/comments`
# and records `gh pr comment` calls to a log the assertions read.
#
# Covers (acceptance):
#   1. happy path: gh pr create + a PR URL in tool_response -> POSTS the trigger.
#   2. no PR URL in the response (failed / already-exists / dry-run) -> no post.
#   3. unrelated command (no `gh pr create`) -> fast-path exit, no post.
#   4. idempotency: a `@coderabbitai review` comment already exists -> no post.
#   4b. idempotency: a `@coderabbitai full review` comment already exists -> no post.
#   5. anchoring: `echo "gh pr create …"` (string literal) -> no post.
#   6. post-failure: the comment post fails -> hook stays non-blocking (rc 0).
#   7. subshell anchoring: `$(gh pr create …)` -> POSTS (command-position match).
#   8. multi-line command, INDENTED `gh pr create` line -> POSTS.
#   9. jq absent -> no post + a manual-trigger warning (never guess a PR URL
#      from tool_input).
#
# Matcher re-converged with the PreToolUse twin; adds:
#  14. `{ … ; }`, `if`, `!`, a leading reserved word, and the wrapper commands
#      (`sudo`/`env`/`timeout`/`xargs`) all trigger -> POSTS.
#  15. the widening is not "match anywhere": a grep search, a commit message, a
#      pipeline grep and a comment stay negative -> no post.
#  16. an argument-less invocation ending on a metacharacter (`gh pr create;`,
#      `>`, `&&`) triggers -> POSTS (this twin had the whitespace-only
#      end-of-token class until now).
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/trigger-cr-on-pr-create.sh"

if ! command -v jq >/dev/null 2>&1; then
    echo "SKIP: jq not found — this suite needs jq to build JSON-escaped test payloads" >&2
    exit 0
fi

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if type git_test_env_cleanup >/dev/null 2>&1; then git_test_env_cleanup; fi
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMP_ROOT=$(mktemp -d)

GHSTUB_DIR="$TMP_ROOT/ghbin"
mkdir -p "$GHSTUB_DIR"
cat > "$GHSTUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "api" ]; then
    case "${2:-}" in
        */statuses*) cat "${FAKE_GH_STATUSES_FILE:-/dev/null}" 2>/dev/null || true ;;
        *) cat "${FAKE_GH_COMMENTS_FILE:-/dev/null}" 2>/dev/null || true ;;
    esac
    exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
    case "$*" in
        "pr view 7000 --repo github.com/yotamleo-org/"[Hh]immel" --json isCrossRepository"*) # leak-allow: hostname  # env-literal-ok: the query under test
            [ -n "${FAKE_GH_CROSS:-}" ] || exit 1
            printf '%s\n' "$FAKE_GH_CROSS"
            exit 0
            ;;
    esac
    if [ -n "${FAKE_GH_HEAD_SHA:-}" ]; then
        printf '%s\n' "$FAKE_GH_HEAD_SHA"
        exit 0
    fi
    exit 1
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "comment" ]; then
    if [ "${FAKE_GH_COMMENT_FAIL:-0}" = "1" ]; then
        echo "fake gh: simulated comment failure" >&2
        exit 1
    fi
    body=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --body) body="${2:-}"; shift ;;
        esac
        shift
    done
    printf '%s\n' "$body" >> "${FAKE_GH_COMMENT_LOG:?}"
    if [ -n "${FAKE_GH_COMMENT_URL:-}" ]; then printf '%s\n' "$FAKE_GH_COMMENT_URL"; fi
    exit 0
fi
exit 0
STUB
chmod +x "$GHSTUB_DIR/gh"
export PATH="$GHSTUB_DIR:$PATH"

COMMENT_LOG="$TMP_ROOT/comment.log"
COMMENTS_FILE="$TMP_ROOT/existing.txt"
STATUSES_FILE="$TMP_ROOT/statuses.json"
export FAKE_GH_COMMENT_LOG="$COMMENT_LOG"
export FAKE_GH_COMMENTS_FILE="$COMMENTS_FILE"
export FAKE_GH_STATUSES_FILE="$STATUSES_FILE"

LEDGER_PATH="$TMP_ROOT/cr-triggered-heads"
export CR_TRIGGER_LEDGER_PATH="$LEDGER_PATH"

export CR_TRIGGER_REPOS="acme/widget"
export PR_POLL_STATE_DIR="$TMP_ROOT/pr-poll"
OWN_LEDGER="$PR_POLL_STATE_DIR/own-comments.tsv"

# shellcheck source=../lib/git-test-env.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/git-test-env.sh"
git_test_env_pin_perf

reset_state() {
    : > "$COMMENT_LOG"
    : > "$COMMENTS_FILE"
    : > "$STATUSES_FILE"
    echo "[]" > "$STATUSES_FILE"
    export FAKE_GH_COMMENT_FAIL=0
    rm -f "$LEDGER_PATH"
    rm -rf "$PR_POLL_STATE_DIR"
    unset FAKE_GH_COMMENT_URL 2>/dev/null || true
    unset FAKE_GH_HEAD_SHA 2>/dev/null || true
}

run_hook() {
    local command_str="$1"
    local response_stdout="$2"
    local payload
    payload=$(jq -nc \
        --arg cmd "$command_str" \
        --arg out "$response_stdout" \
        '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:$out,stderr:""}}')
    rc=0
    out=$(printf '%s' "$payload" | bash "$HOOK" 2>&1) || rc=$?
}

posted_count() { wc -l < "$COMMENT_LOG" 2>/dev/null | tr -d ' ' || echo 0; }

echo "TEST: gh pr create with a PR URL in tool_response -> POSTS @coderabbitai review"
reset_state
run_hook "gh pr create --base main --title t --body b" "https://github.com/acme/widget/pull/1461"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    if grep -q '@coderabbitai review' "$COMMENT_LOG"; then
        pass "posted exactly one @coderabbitai review on PR #1461"
    else
        fail "posted, but body was not '@coderabbitai review'" "$(cat "$COMMENT_LOG")"
    fi
else
    fail "expected rc=0 and 1 posted comment, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: gh pr create with NO PR URL in tool_response -> no post"
reset_state
run_hook "gh pr create --base main" "pull request create failed: a pull request for branch feat/x already exists"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "posted nothing when no PR URL is present"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: unrelated command -> fast-path exit, no post"
reset_state
run_hook "git status" "https://github.com/acme/widget/pull/99"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "posted nothing for a non-gh-pr-create command"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: existing @coderabbitai review comment -> no double-post"
reset_state
printf '@coderabbitai review\n' > "$COMMENTS_FILE"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/42"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "did not double-post when a review trigger already exists"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: existing @coderabbitai full review comment -> no double-post"
reset_state
printf '@coderabbitai full review\n' > "$COMMENTS_FILE"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/43"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "did not double-post when a 'full review' trigger already exists"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: existing trigger comment -> no post AND the head is NOT recorded"
reset_state
export FAKE_GH_HEAD_SHA="deadbeef0004"
printf '@coderabbitai review\n' > "$COMMENTS_FILE"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/204"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] \
   && ! grep -qF "deadbeef0004" "$LEDGER_PATH" 2>/dev/null; then
    pass "did not post, and left the head unrecorded so a later push can re-trigger"
else
    fail "expected rc=0, 0 posts, and NO ledger row for deadbeef0004" \
        "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
fi

echo "TEST: CR_TRIGGER_SUPPRESS=1 -> no post, head not recorded"
reset_state
export FAKE_GH_HEAD_SHA="cafef00d0001"
CR_TRIGGER_SUPPRESS=1 run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/301"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] \
   && ! grep -qF "cafef00d0001" "$LEDGER_PATH" 2>/dev/null; then
    pass "CR_TRIGGER_SUPPRESS=1 suppressed the trigger and left the head unrecorded"
else
    fail "expected rc=0, 0 posts, and NO ledger row for cafef00d0001" \
        "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
fi
unset FAKE_GH_HEAD_SHA

echo "TEST: CR_TRIGGER_SUPPRESS unset -> the trigger still fires (default ON)"
reset_state
unset CR_TRIGGER_SUPPRESS 2>/dev/null || true
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/302"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "unset CR_TRIGGER_SUPPRESS left the default trigger behaviour intact"
else
    fail "expected rc=0 and 1 post with CR_TRIGGER_SUPPRESS unset, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: a rate-limited PRIOR head for this repo -> no post for the NEW head, logged why"
reset_state
printf 'acme/widget 300 deadbeef00000000000000000000000000000300\n' >> "$LEDGER_PATH"
printf '[{"state":"success","description":"Review rate limited","context":"CodeRabbit","creator":{"id":136622811,"type":"Bot","login":"coderabbitai[bot]"},"created_at":"%s"}]\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$STATUSES_FILE"
export FAKE_GH_HEAD_SHA="cafef00d00000000000000000000000000000301"
run_hook "gh pr create --base main --title t --body b" "https://github.com/acme/widget/pull/301"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] \
   && ! grep -qF "cafef00d00000000000000000000000000000301" "$LEDGER_PATH" 2>/dev/null \
   && grepq "$out" -iE 'rate.?limit'; then
    pass "skipped the post while the account reads rate-limited, and logged why"
else
    fail "expected rc=0, 0 posts, no new ledger row, and a rate-limit warning" \
        "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
fi
unset FAKE_GH_HEAD_SHA

echo "TEST: a CLEAN prior head for this repo -> the new head still posts"
reset_state
printf 'acme/widget 300 deadbeef00000000000000000000000000000300\n' >> "$LEDGER_PATH"
cat > "$STATUSES_FILE" <<'JSON'
[{"state":"success","description":"Review completed","context":"CodeRabbit","creator":{"id":136622811,"type":"Bot","login":"coderabbitai[bot]"},"created_at":"2026-09-26T00:00:00Z"}]
JSON
export FAKE_GH_HEAD_SHA="cafef00d00000000000000000000000000000302"
run_hook "gh pr create --base main --title t --body b" "https://github.com/acme/widget/pull/303"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "a clean prior head does not suppress the new trigger"
else
    fail "expected rc=0 and 1 post with a clean prior head, got rc=$rc posted=$(posted_count)" "out: $out"
fi
unset FAKE_GH_HEAD_SHA

echo "TEST: a rate-limited PRIOR head older than the TTL -> the new head posts (unstuck)"
reset_state
printf 'acme/widget 300 deadbeef00000000000000000000000000000300\n' >> "$LEDGER_PATH"
cat > "$STATUSES_FILE" <<'JSON'
[{"state":"success","description":"Review rate limited","context":"CodeRabbit","creator":{"id":136622811,"type":"Bot","login":"coderabbitai[bot]"},"created_at":"2020-01-01T00:00:00Z"}]
JSON
export FAKE_GH_HEAD_SHA="cafef00d00000000000000000000000000000304"
run_hook "gh pr create --base main --title t --body b" "https://github.com/acme/widget/pull/305"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "a stale (past-TTL) rate-limited status no longer suppresses the trigger"
else
    fail "expected rc=0 and 1 post once the prior head's status is past the TTL" \
        "out: $out; posted=$(posted_count)"
fi
unset FAKE_GH_HEAD_SHA

echo "TEST: echo \"gh pr create …\" (string literal, not command position) -> no post"
reset_state
run_hook 'echo "gh pr create docs"' "https://github.com/acme/widget/pull/7"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "did not post for a gh-pr-create string inside echo"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

# shellcheck disable=SC2016  # literal $( in the command under test
for q in 'echo "; gh pr create docs"' "echo '; gh pr create docs'" "echo '\$(gh pr create docs)'" 'echo "x | gh pr create"' 'echo "a && gh pr create"' "gh'x' pr create" 'gh pr create"x"'; do
    echo "TEST: quoted separator ($q) -> no post"
    reset_state
    run_hook "$q" "https://github.com/acme/widget/pull/7"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
        pass "did not post for a separator inside quotes: $q"
    else
        fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal $( in the command under test
for q in 'echo "x"; gh pr create -t t' 'echo "$(gh pr create -t t)"' 'echo "`gh pr create -t t`"' "echo 'x' && gh pr create" 'echo "it'"'"'s"; gh pr create' 'echo \"; gh pr create' 'echo "unterminated; gh pr create' 'echo "$(printf "%s" x; gh pr create)"' 'gh pr create"" -t t' 'gh pr "create" -t t' "gh '' pr create -t t"; do
    echo "TEST: real invocation beside quotes ($q) -> POSTS"
    reset_state
    run_hook "$q" "https://github.com/acme/widget/pull/7"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for a real invocation: $q"
    else
        fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal $' and quotes in the commands under test
HASH_CH='#'
for q in "# don't skip this
gh pr create -t t
${HASH_CH} that's all" "echo \$'\\'' ; gh pr create -t t ; echo \\'" "cat <<EOF
don't
EOF
gh pr create -t t
cat <<EOF
it's
EOF"; do
    echo "TEST: balanced-quote misparse ($q) -> POSTS"
    reset_state
    run_hook "$q" "https://github.com/acme/widget/pull/7"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted despite a balanced quote misparse: $q"
    else
        fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal quotes in the commands under test
for q in "bash \"-c\" 'true; gh pr create -t t'" "bash	-c 'true; gh pr create -t t'" "eval	\"true; gh pr create -t t\"" 'bash -c"cd x && gh pr create -t t"' "sh -c'true; gh pr create -t t'" 'e\val '"'true; gh pr create -t t'" 'bash -\c '"'true; gh pr create -t t'"; do
    echo "TEST: disguised nested-shell body ($q) -> POSTS"
    reset_state
    run_hook "$q" "https://github.com/acme/widget/pull/7"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for a disguised nested-shell body: $q"
    else
        fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "cmd: $q out: $out"
    fi
done
# shellcheck disable=SC2016  # literal quotes in the commands under test
for q in "bash -c 'cd x && gh pr create -t t'" 'eval "true; gh pr create -t t"' 'timeout 60 bash -c "true && gh pr create -t t"' "sh -c '(gh pr create -t t)'" "bash -euc 'true; gh pr create -t t'" 'sh -ec "cd x && gh pr create -t t"'; do
    echo "TEST: nested-shell body ($q) -> POSTS"
    reset_state
    run_hook "$q" "https://github.com/acme/widget/pull/7"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for a nested-shell body: $q"
    else
        fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "cmd: $q out: $out"
    fi
done

echo "TEST: comment post fails -> hook stays non-blocking (rc 0), records warning"
reset_state
export FAKE_GH_COMMENT_FAIL=1
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/55"
if [ "$rc" -eq 0 ]; then
    if [ "$(posted_count)" -eq 0 ]; then
        pass "post-failure is non-blocking (rc 0) and records nothing"
    else
        fail "rc 0 but a comment was recorded despite the simulated failure" "$(cat "$COMMENT_LOG")"
    fi
else
    fail "expected rc=0 (non-blocking) on post failure, got rc=$rc" "out: $out"
fi
export FAKE_GH_COMMENT_FAIL=0

echo "TEST: \$(gh pr create …) (command substitution) -> POSTS"
reset_state
# shellcheck disable=SC2016  # single quotes are intentional: pass the LITERAL '$(gh pr create …)' string, not its expansion
run_hook '$(gh pr create -t foo)' "https://github.com/acme/widget/pull/9"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "posted the trigger for gh pr create inside command substitution"
else
    fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: multi-line command with an INDENTED gh pr create line -> POSTS"
reset_state
run_hook 'git add . && \
  gh pr create --title x' "https://github.com/acme/widget/pull/12"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "posted for an indented gh pr create line in a multi-line command"
else
    fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: jq absent -> no post, warns (never guess a PR URL from tool_input)"
reset_state
NOJQ_BIN="$TMP_ROOT/nojqbin"
mkdir -p "$NOJQ_BIN"
REAL_BASH=$(command -v bash)
for tool in bash cat grep head tail sed dirname; do
    real=$(command -v "$tool")
    printf '#!%s\nexec %s "$@"\n' "$REAL_BASH" "$real" > "$NOJQ_BIN/$tool"
    chmod +x "$NOJQ_BIN/$tool"
done
nojq_payload=$(jq -nc \
    --arg cmd 'gh pr create --title "closes https://github.com/acme/widget/pull/999"' \
    '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:"",stderr:""}}')
rc=0
out=$(printf '%s' "$nojq_payload" | env PATH="$NOJQ_BIN:$GHSTUB_DIR" "$REAL_BASH" "$HOOK" 2>&1) || rc=$?
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] && grepq "$out" 'jq not in PATH'; then
    pass "no-jq run posted nothing and warned about the missing jq"
else
    fail "expected rc=0, 0 posts, and a 'jq not in PATH' warning; got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: 'gh  pr create' (extra whitespace) -> POSTS"
reset_state
run_hook "gh  pr create --base main" "https://github.com/acme/widget/pull/77"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "posted despite extra whitespace between argv words"
else
    fail "expected rc=0 and 1 post for 'gh  pr create', got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: 'gh pr  create' (whitespace in the other gap) -> POSTS"
reset_state
run_hook "gh pr  create --base main" "https://github.com/acme/widget/pull/78"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "posted with whitespace between 'pr' and 'create'"
else
    fail "expected rc=0 and 1 post for 'gh pr  create', got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: resolvable head SHA -> posts via the ledger path and records the SHA"
reset_state
export FAKE_GH_HEAD_SHA="deadbeef0001"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/201"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && grep -qxF "acme/widget 201 deadbeef0001" "$LEDGER_PATH"; then
    pass "posted once and recorded the head SHA in the ledger"
else
    fail "expected rc=0, 1 post, and the SHA in the ledger" "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
fi

echo "TEST: second gh pr create for the SAME head SHA -> ledger no-op, no second post"
reset_state
export FAKE_GH_HEAD_SHA="deadbeef0002"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/202"
first_rc=$rc
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/202"
if [ "$first_rc" -eq 0 ] && [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "the same head SHA triggered exactly one post across two create events"
else
    fail "expected exactly 1 post across two events for the same head, got posted=$(posted_count)" "out: $out"
fi

echo "TEST: brace/reserved-word/wrapper command positions -> POSTS"
pos_pr=300
# shellcheck disable=SC2016  # literal shell syntax in a command STRING
for pos_cmd in \
    '{ gh pr create --base main; }' \
    'if gh pr create --base main; then echo ok; fi' \
    '! gh pr create --base main' \
    'then gh pr create --base main' \
    'sudo gh pr create --base main' \
    'env FOO=1 gh pr create --base main' \
    'timeout 60 gh pr create --base main' \
    'xargs -I{} gh pr create --base main'
do
    reset_state
    pos_pr=$((pos_pr + 1))
    run_hook "$pos_cmd" "https://github.com/acme/widget/pull/$pos_pr"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for '$pos_cmd'"
    else
        fail "'$pos_cmd' did not trigger (rc=$rc posted=$(posted_count))" "out: $out"
    fi
done

echo "TEST: quoted/searched occurrences stay negative after the widening"
neg_pr=400
for neg_cmd in \
    'grep -n "gh pr create" scripts/hooks/x.sh' \
    'git commit -m "fix gh pr create matcher"' \
    "cat foo | grep 'gh pr create'" \
    '# TODO: gh pr create later'
do
    reset_state
    neg_pr=$((neg_pr + 1))
    run_hook "$neg_cmd" "https://github.com/acme/widget/pull/$neg_pr"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
        pass "posted nothing for '$neg_cmd'"
    else
        fail "'$neg_cmd' triggered a post (rc=$rc posted=$(posted_count))" "out: $out"
    fi
done

echo "TEST: metacharacter end-of-token invocations -> POSTS"
meta_pr=500
# shellcheck disable=SC2016  # literal $( in a command STRING, not an expansion
for meta_cmd in 'gh pr create;' 'gh pr create>out.txt' 'gh pr create&&echo done'; do
    reset_state
    meta_pr=$((meta_pr + 1))
    run_hook "$meta_cmd" "https://github.com/acme/widget/pull/$meta_pr"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for '$meta_cmd'"
    else
        fail "'$meta_cmd' did not trigger (rc=$rc posted=$(posted_count))" "out: $out"
    fi
done


echo "TEST: PR URL on a FOREIGN repo -> no post, advisory on stderr"
reset_state
saved_allow="$CR_TRIGGER_REPOS"
export CR_TRIGGER_REPOS="acme/widget"
run_hook "gh pr create --base main --title t --body b" "https://github.com/upstream/notours/pull/896"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] && grepq "$out" -F 'not triggering CodeRabbit'; then
    if grepq "$out" -F 'hermes/codex critic'; then
        pass "foreign-repo PR: posted nothing, named the sanctioned critic path in the advisory"
    else
        fail "foreign-repo PR refused, but the advisory did not name the critic fallback" "out: $out"
    fi
else
    fail "expected rc=0, 0 posts and a foreign-repo advisory, got rc=$rc posted=$(posted_count)" "out: $out"
fi

armed_repo="$TMP_ROOT/armedrepo"
mkdir -p "$armed_repo"
git -C "$armed_repo" init -q
git -C "$armed_repo" remote add origin "https://github.com/acme/widget.git"
git -C "$armed_repo" config --local himmel.coderabbit true

run_hook_in() {
    local dir="$1" command_str="$2" response_stdout="$3" payload
    payload=$(jq -nc --arg cmd "$command_str" --arg out "$response_stdout"         '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:$out,stderr:""}}')
    rc=0
    out=$(cd "$dir" && printf '%s' "$payload" | bash "$HOOK" 2>&1) || rc=$?
}

echo "TEST: armed origin (himmel.coderabbit=true) + PR on that origin -> posts"
reset_state
saved_allow="$CR_TRIGGER_REPOS"
unset CR_TRIGGER_REPOS
run_hook_in "$armed_repo" "gh pr create --base main" "https://github.com/acme/widget/pull/900"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "an armed clone posts on its OWN origin with no allowlist entry"
else
    fail "expected rc=0 and 1 post from an armed clone on its own origin, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: armed origin + PR on a DIFFERENT repo -> no post (arming alone is not enough)"
reset_state
run_hook_in "$armed_repo" "gh pr create --base main" "https://github.com/upstream/notours/pull/901"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] && grepq "$out" -F 'not triggering CodeRabbit'; then
    pass "an armed clone still refuses a PR opened on someone else's repo"
else
    fail "expected rc=0, 0 posts and an advisory for a cross-repo PR from an armed clone, got rc=$rc posted=$(posted_count)" "out: $out"
fi
export CR_TRIGGER_REPOS="$saved_allow"

echo "TEST: a foreign repo NAMED in CR_TRIGGER_REPOS -> posts"
reset_state
export CR_TRIGGER_REPOS="acme/widget, upstream/notours"
run_hook "gh pr create --base main --title t --body b" "https://github.com/Upstream/NotOurs/pull/897"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
    pass "an allowlisted repo posts, and the match is case-insensitive"
else
    fail "expected rc=0 and 1 post for an allowlisted repo, got rc=$rc posted=$(posted_count)" "out: $out"
fi
export CR_TRIGGER_REPOS="$saved_allow"

echo "TEST: gh global options and the pr new alias -> POSTS"
for gopt_cmd in \
    'gh --repo a/b pr create --base main' \
    'gh -R a/b pr create --base main' \
    'gh --repo=a/b pr create --base main' \
    'gh --repo a/b --hostname h.example pr create --base main' \
    'gh pr new --base main' \
    'gh -R a/b pr new --base main' \
    'sudo gh --repo a/b pr create --base main'
do
    reset_state
    run_hook "$gopt_cmd" "https://github.com/acme/widget/pull/2201"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "posted for '$gopt_cmd'"
    else
        fail "expected 1 post for '$gopt_cmd', got rc=$rc posted=$(posted_count)" "out: $out"
    fi
done

echo "TEST: gh global options on other subcommands stay negative"
for gneg_cmd in \
    'gh --repo a/b pr view 12' \
    'gh -R a/b pr newest' \
    'gh --repo a/b release create v1' \
    'gh api -X POST pr create' \
    'gh --version; echo pr create' \
    'gh --version && echo pr new' \
    'gh --version | grep pr create'
do
    reset_state
    run_hook "$gneg_cmd" "https://github.com/acme/widget/pull/2202"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
        pass "no post for '$gneg_cmd'"
    else
        fail "expected 0 posts for '$gneg_cmd', got rc=$rc posted=$(posted_count)" "out: $out"
    fi
done

run_hook_full() {
    local command_str="$1" response_stdout="$2" payload
    if [ "${3:-}" = "nopr" ]; then
        payload=$(jq -nc --arg cmd "$command_str" --arg out "$response_stdout" \
            '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:$out,stderr:"",interrupted:false,isImage:false,noOutputExpected:false}}')
    else
        payload=$(jq -nc --arg cmd "$command_str" --arg out "$response_stdout" \
            '{tool_name:"Bash",tool_input:{command:$cmd},tool_response:{stdout:$out,stderr:"",interrupted:false,isImage:false,noOutputExpected:false,gitOperation:{pr:{number:6158,url:"https://github.com/acme/widget/pull/6158"}}}}')
    fi
    rc=0
    out=$(printf '%s' "$payload" | bash "$HOOK" 2>&1) || rc=$?
}

FULL_STDOUT=$'https://github.com/acme/widget/pull/6158\n\nhint: To view the pull request in your browser, run:\nhint:   gh pr view 6158 --web\n'
FULL_HEAD="feedface00006158"

echo "TEST: an rtk-wrapped gh pr create (full response shape) -> POSTS and records the head"
for rtk_cmd in \
    'rtk gh pr create --repo acme/widget --base main --head fix/x --title "t" --body-file /tmp/b' \
    'rtk git push -u origin fix/x && rtk gh pr create --title t --body b' \
    'rtk proxy gh pr create --title t' \
    'cd /tmp/x && rtk gh pr create --title t' \
    'nohup rtk gh pr create --title t' \
    'exec rtk gh pr create --title t' \
    'rtk gh pr create -t x # note' \
    $'rtk git push\nrtk gh pr create --title t'
do
    reset_state
    export FAKE_GH_HEAD_SHA="$FULL_HEAD"
    run_hook_full "$rtk_cmd" "$FULL_STDOUT"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && grep -qxF "acme/widget 6158 $FULL_HEAD" "$LEDGER_PATH" 2>/dev/null; then
        pass "posted and recorded the head for '$rtk_cmd'"
    else
        fail "expected rc=0, 1 post and the ledger row for '$rtk_cmd', got rc=$rc posted=$(posted_count)" "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
    fi
done

echo "TEST: rtk text that runs no gh pr create stays negative"
for rtk_neg in \
    'echo "rtk gh pr create"' \
    "rtk grep -n 'gh pr create' notes.md" \
    'rtk gh release create v1' \
    'rtkx gh pr create' \
    'myrtk gh pr create'
do
    reset_state
    export FAKE_GH_HEAD_SHA="$FULL_HEAD"
    run_hook_full "$rtk_neg" "$FULL_STDOUT"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
        pass "no post for '$rtk_neg'"
    else
        fail "expected rc=0 and 0 posts for '$rtk_neg', got rc=$rc posted=$(posted_count)" "out: $out"
    fi
done

echo "TEST: an rtk-wrapped create whose response carries no PR URL -> no post (URL only from the response)"
reset_state
export FAKE_GH_HEAD_SHA="$FULL_HEAD"
run_hook_full 'rtk gh pr create --title "see https://github.com/acme/widget/pull/1"' "pull request create failed: GraphQL: No commits between main and fix/x" nopr
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ]; then
    pass "no post when the response has no PR URL, though the command names one"
else
    fail "expected rc=0 and 0 posts, got rc=$rc posted=$(posted_count)" "out: $out"
fi

echo "TEST: an unwrapped gh pr create (full response shape, control) -> POSTS and records the head"
reset_state
export FAKE_GH_HEAD_SHA="$FULL_HEAD"
run_hook_full 'gh pr create --title t' "$FULL_STDOUT"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && grep -qxF "acme/widget 6158 $FULL_HEAD" "$LEDGER_PATH" 2>/dev/null; then
    pass "control: posted and recorded the head"
else
    fail "expected rc=0, 1 post and the ledger row, got rc=$rc posted=$(posted_count)" "out: $out; ledger: $(cat "$LEDGER_PATH" 2>/dev/null)"
fi

echo "TEST: a failing sed first on PATH -> rc 0 and the trigger still posts"
FAILSED_DIR="$TMP_ROOT/failsed"
mkdir -p "$FAILSED_DIR"
printf '#!/bin/sh\nexit 1\n' > "$FAILSED_DIR/sed"
chmod +x "$FAILSED_DIR/sed"
reset_state
export FAKE_GH_HEAD_SHA="$FULL_HEAD"
saved_path="$PATH"
export PATH="$FAILSED_DIR:$PATH"
run_hook_full 'gh pr create --title t' "$FULL_STDOUT"
export PATH="$saved_path"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && grep -qxF "acme/widget 6158 $FULL_HEAD" "$LEDGER_PATH" 2>/dev/null; then
    pass "a failing sed kept the pre-strip text: rc 0 and one post"
else
    fail "expected rc=0, 1 post and the ledger row with a failing sed, got rc=$rc posted=$(posted_count)" "out: $out"
fi

internal_url="https://github.com/yotamleo-org/Himmel/pull/7000"
saved_allow="$CR_TRIGGER_REPOS"
export CR_TRIGGER_REPOS="yotamleo-org/Himmel"
for internal_head in "feedface00007000" ""; do
    echo "TEST: internal Himmel PR (head '${internal_head:-unresolvable}') -> no trigger, head not recorded"
    reset_state
    export FAKE_GH_CROSS=false
    [ -z "$internal_head" ] || export FAKE_GH_HEAD_SHA="$internal_head"
    run_hook "gh pr create --base main" "$internal_url"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 0 ] && [ ! -s "$LEDGER_PATH" ]; then
        pass "internal PR posted nothing"
    else
        fail "expected rc=0, 0 posts and no ledger row for an internal PR, got rc=$rc posted=$(posted_count)" "out: $out"
    fi
done

for cross in true ""; do
    echo "TEST: Himmel PR with isCrossRepository='${cross:-unknown}' -> still triggers"
    reset_state
    export FAKE_GH_CROSS="$cross"
    export FAKE_GH_HEAD_SHA="feedface00007001"
    run_hook "gh pr create --base main" "$internal_url"
    if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ]; then
        pass "an outside-contributor or unclassified PR still gets the trigger"
    else
        fail "expected rc=0 and 1 post, got rc=$rc posted=$(posted_count)" "out: $out"
    fi
done
unset FAKE_GH_CROSS
export CR_TRIGGER_REPOS="$saved_allow"

echo "TEST: the posted trigger comment id is written to the own-comment ledger (head-SHA path)"
reset_state
export FAKE_GH_HEAD_SHA="deadbeef0501"
export FAKE_GH_COMMENT_URL="https://github.com/acme/widget/pull/501#issuecomment-7700501"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/501"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && awk -F'\t' '$1 == "7700501" { f = 1 } END { exit !f }' "$OWN_LEDGER" 2>/dev/null; then
    pass "ledgered comment id 7700501"
else
    fail "expected the posted comment id in the own-comment ledger, got rc=$rc" "out: $out"
fi

echo "TEST: the posted trigger comment id is written to the own-comment ledger (no-head fallback)"
reset_state
export FAKE_GH_COMMENT_URL="https://github.com/acme/widget/pull/502#issuecomment-7700502"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/502"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && awk -F'\t' '$1 == "7700502" { f = 1 } END { exit !f }' "$OWN_LEDGER" 2>/dev/null; then
    pass "ledgered comment id 7700502"
else
    fail "expected the posted comment id in the own-comment ledger, got rc=$rc" "out: $out"
fi

echo "TEST: a post with no parseable id still succeeds and writes no ledger row"
reset_state
export FAKE_GH_COMMENT_URL="posted"
run_hook "gh pr create --base main" "https://github.com/acme/widget/pull/503"
if [ "$rc" -eq 0 ] && [ "$(posted_count)" -eq 1 ] && [ ! -s "$OWN_LEDGER" ]; then
    pass "unparseable output leaves the ledger empty and the hook non-blocking"
else
    fail "expected rc=0, 1 post and no ledger row, got rc=$rc" "out: $out"
fi

echo "TEST: the rtk step keys on the matcher's own command-position class and head list"
step_line=$(grep -F 'rtk[[:space:]]+(proxy' "$HOOK" || true)
match_line=$(grep -F 'pr[[:space:]]+(create|new)' "$HOOK" || true)
if [ -z "$step_line" ]; then
    fail "rtk step not found in $HOOK"
else
    step_class=$(grep -oE '\(\^\|\[[^]]*\]\)' <<< "$step_line" | head -1 || true)
    match_class=$(grep -oE '\(\^\|\[[^]]*\]\)' <<< "$match_line" | head -1 || true)
    step_heads=$(grep -oE '\(\(if\|[a-z|]*\)' <<< "$step_line" | head -1 || true)
    match_heads=$(grep -oE '\(\(if\|[a-z|]*\)' <<< "$match_line" | head -1 || true)
    if [ -n "$step_class" ] && [ "$step_class" = "$match_class" ] \
        && [ -n "$step_heads" ] && [ "$step_heads" = "$match_heads" ]; then
        pass "the rtk step's class and head list equal the matcher's"
    else
        fail "the rtk step's class or head list differ from the matcher's" \
            "step: $step_class $step_heads; matcher: $match_class $match_heads"
    fi
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
