#!/usr/bin/env bash
# Tests for handover/pr-merge.sh — squash-merge guard for handover branches.
#
# pr-merge defaults to a plain `--squash` (no `--admin`) and only
# escalates to `--admin` when the plain merge fails for a non-cosmetic reason
# AND admin-merge is authorized via GH_ADMIN_MERGE_OK=1.
set -uo pipefail

unset CR_MERGE_GATE_OK CI_MERGE_GATE_OK CR_PROFILE CR_APP GH_ADMIN_MERGE_OK FORGE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PR_MERGE="$SCRIPT_DIR/pr-merge.sh"

TT_BASE="$(mktemp -d "${TMPDIR:-/tmp}/pr-merge-tt.XXXXXX")" || exit 1
trap 'rm -rf "$TT_BASE"' EXIT
READTOK=ghp_READTOKEN0123456789
mkdir -p "$TT_BASE/ttroot" "$TT_BASE/emptyroot" "$TT_BASE/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$TT_BASE/ttroot/.env"
: > "$TT_BASE/emptyroot/.env"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
export GH_READ_ENV_ROOT="$TT_BASE/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$TT_BASE/himmelcfg"
export HIMMEL_QUOTA_DIR="$TT_BASE/quota"

mkdir -p "$TT_BASE/handover"
export HANDOVER_DIR="$TT_BASE/handover" HIMMEL_TEST=1 INTERACTION_TEST_CONFIRM_GAP=0.1
unset HIMMEL_INTERACTION_ANCHOR INTERACTION_CALL_TIMEOUT 2>/dev/null || true

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

LAST_GH_LOG=""
LAST_OUT=""
LAST_ERR=""
LAST_JIRA_LOG=""
run_case() {
    local branch="$1" expected="$2" name="$3"; shift 3
    [ "${1:-}" = "--" ] && shift
    local tmp; tmp=$(mktemp -d)
    local ghlog="$tmp/gh.log"
    : > "$ghlog"

    mkdir -p "$tmp/bin"
    cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
verb="$1 $2"
COSMETIC_MSG="failed to run git: fatal: 'main' is already used by worktree at '/x'"
case "$verb" in
    "pr list")
        if [ "${STUB_LIST_FAIL:-0}" = "1" ]; then
            echo "gh: could not connect to api.github.com" >&2
            exit 1
        fi
        echo "42"
        ;;
    "pr view")
        # Four distinct `gh pr view` shapes reach this stub — matched by the
        # requested --json fields (order matters; the first two also contain
        # headRefOid, so the mergeability check must be matched FIRST):
        #   1. mergeability check: --json baseRefName,headRefOid --jq
        #   2. head-SHA bind read: --json headRefOid --jq .headRefOid
        #   3. CR-gate metadata:    --json number,headRefOid,url (no --jq)
        #   4. jira-transition title read: --json title -q .title
        if printf ' %s ' "$@" | grep -q -- 'state,headRefOid,baseRefName'; then
            [ "${STUB_RS_FAIL:-0}" = "1" ] && exit 1
            n=$(cat "$STUB_RS_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_RS_COUNT"
            st=$(printf '%s' "${STUB_RS_SEQ:-MERGED}" | cut -d, -f"$n"); [ -n "$st" ] || st=$(printf '%s' "${STUB_RS_SEQ:-MERGED}" | awk -F, '{print $NF}')
            echo "$st ${STUB_HEAD:-abc123} ${STUB_RS_BASE:-main}"
            exit 0
        fi
        title_match=$(printf ' %s ' "$@" | grep -E -- '--json[[:space:]]+title')
        if [ -n "$title_match" ]; then
            printf '%s' "${STUB_PR_TITLE:-}"
            exit 0
        fi
        case "$*" in
            *"--json baseRefName --jq"*)
                v=${STUB_BASE:-main}
                if grep -q '^pr merge' "$GH_LOG"; then v=${STUB_BASE_RETRY:-$v}; fi
                [ "$v" != FAIL ] || exit 1
                [ "${STUB_MERGE_VIEW_FAIL:-0}" = "1" ] && exit 1
                echo "$v"; exit 0 ;;
        esac
        if printf ' %s ' "$@" | grep -q 'baseRefName'; then
            # forge_pr_mergeable (github) reads base+head, then computes the
            # conflict LOCALLY with git merge-tree. Emit "<base> <headoid>":
            #   STUB_MERGE_VIEW_FAIL=1 -> gh error (backend fails open -> proceed)
            #   STUB_MERGE_UNKNOWN=1   -> a head SHA not present locally (backend
            #                             cannot verify it -> UNKNOWN -> proceed)
            #   default                -> the real current-branch tip, so
            #                             merge-tree runs against real commits
            #                             (clean by default; SETUP_MERGE_CONFLICT
            #                             built a conflicting head).
            [ "${STUB_MERGE_VIEW_FAIL:-0}" = "1" ] && { echo "gh: could not resolve PR" >&2; exit 1; }
            [ "${STUB_MERGE_UNKNOWN:-0}" = "1" ] && { echo "main deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"; exit 0; }
            echo "${STUB_BASE:-main} $(git rev-parse HEAD)"
            exit 0
        fi
        if printf ' %s ' "$@" | grep -q 'headRefOid'; then
            # STUB_CR_BLOCK=1 arms the CR gate; STUB_CI_BLOCK=1 arms the CI gate
            # (both need parseable metadata to resolve the head SHA).
            # pr-merge reads the head SHA to bind the merge to it,
            # via `pr view <n> --json headRefOid --jq .headRefOid` — which on
            # real gh prints the BARE SHA, not the JSON object. The gate's
            # metadata call (--json number,headRefOid,url, no --jq) still gets
            # the object. Distinguish on --jq.
            if printf ' %s ' "$@" | grep -q -- '--jq'; then
                # STUB_HEAD_UNREADABLE=1 fails ONLY this read, exercising the
                # refuse-rather-than-merge-unbound path.
                [ "${STUB_HEAD_UNREADABLE:-0}" = "1" ] && { echo ""; exit 0; }
                echo "${STUB_HEAD:-abc123}"
            elif [ "${STUB_META_FAIL:-0}" = "1" ]; then
                echo "gh: could not resolve to a PullRequest" >&2
                exit 1
            elif [ "${STUB_META_JUNK:-0}" = "1" ]; then
                echo "degraded-non-json"
            else
                echo '{"number":42,"headRefOid":"'"${STUB_HEAD:-abc123}"'","url":"https://github.com/o/r/pull/42"}'
            fi
            exit 0
        fi
        ;;
    "pr merge")
        is_admin=0
        for a in "$@"; do [ "$a" = "--admin" ] && is_admin=1; done
        if [ "$is_admin" -eq 0 ]; then
            # plain attempt
            [ -n "${STUB_PLAIN_OUT:-}" ]      && { echo "$STUB_PLAIN_OUT" >&2; exit 1; }
            [ "${STUB_COSMETIC:-0}" = "1" ]   && { echo "$COSMETIC_MSG" >&2; exit 1; }
            [ "${STUB_PLAIN_FAIL:-0}" = "1" ] && { echo "GraphQL: Protected branch update failed (mergePullRequest)" >&2; exit 1; }
        else
            # admin fallback attempt
            [ -n "${STUB_ADMIN_OUT:-}" ]          && { echo "$STUB_ADMIN_OUT" >&2; exit 1; }
            [ "${STUB_ADMIN_COSMETIC:-0}" = "1" ] && { echo "$COSMETIC_MSG" >&2; exit 1; }
            [ "${STUB_ADMIN_FAIL:-0}" = "1" ]     && { echo "admin merge failed" >&2; exit 1; }
        fi
        echo "merged"
        ;;
    "api graphql")
        if [ "${STUB_CR_BLOCK:-0}" = "1" ]; then
            echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}'
        else
            echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[{"isResolved":true,"comments":{"nodes":[{"author":{"login":"coderabbitai"}}]}}]}}}}}'
        fi
        ;;
    "api repos"*)
        # check-runs vs statuses, distinguished by the URL tail. Match
        # 'statuses' FIRST — '/status' is a prefix of '/statuses' and would
        # otherwise swallow it.
        # STUB_CI_BLOCK=1 returns a FAILED non-CodeRabbit check-run so the CI
        # gate blocks while the CR gate still passes.
        if printf ' %s ' "$@" | grep -q 'check-runs'; then
            [ "${STUB_CI_UNKNOWN:-0}" = "1" ] && { echo "gh: HTTP 502" >&2; exit 1; }
            if [ "${STUB_CI_BLOCK:-0}" = "1" ]; then
                echo '{"check_runs":[{"name":"tests","status":"completed","conclusion":"failure"}]}'
            else
                echo '{"check_runs":[]}'
            fi
        elif printf ' %s ' "$@" | grep -q 'statuses'; then
            [ "${STUB_CHECKLESS:-0}" = "1" ] && { echo '[]'; exit 0; }
            # CodeRabbit's real shape: a commit STATUS with creator identity
            # identity. The CR gate requires it PRESENT + success on the
            # head; the CI gate excludes it and reads the rest.
            # Under STUB_CI_BLOCK the non-CodeRabbit `ci` status goes red too, so
            # the fixture describes ONE coherent world rather than a red check-run
            # beside a green status (coderabbit-9). It does not change any verdict
            # — ci-green-gate blocks on the red check-run in step 1 and returns
            # before it ever queries statuses — but a self-contradicting fixture
            # is a trap for the next reader.
            ci_state="success"
            [ "${STUB_CI_BLOCK:-0}" = "1" ] && ci_state="failure"
            printf '[{"context":"CodeRabbit","state":"success","created_at":"2026-07-16T19:10:05Z","creator":{"id":136622811,"login":"coderabbitai[bot]","type":"Bot"}},{"context":"ci","state":"%s","created_at":"2026-07-16T19:10:05Z","creator":{"id":1,"login":"ci","type":"Bot"}}]\n' "$ci_state"
        else
            echo '{}'
        fi
        ;;
    *) ;;
esac
STUB
    chmod +x "$tmp/bin/gh"

    jiralog="$tmp/jira.log"
    if [ "${STUB_JIRA_BUILD:-0}" = "1" ]; then
        mkdir -p "$tmp/scripts/jira/dist"
        : > "$tmp/scripts/jira/dist/index.js"
        printf '{"ACME":{"targetStatus":"Done"}}\n' > "$tmp/scripts/jira/reconcile-config.json"
        : > "$jiralog"
        real_node=$(command -v node)
        cat > "$tmp/bin/node" <<STUBNODE
#!/usr/bin/env bash
if [ "\$1" = "-e" ]; then
    exec "$real_node" "\$@"
fi
case "\$1" in
    */dist/index.js)
        echo "\$*" >> "$jiralog"
        if [ "\$2" = "get" ]; then
            if [ "\${STUB_JIRA_GET_EMPTY:-0}" = "1" ]; then echo '{}'; exit 0; fi
            printf '{"fields":{"issuetype":{"name":"%s"}}}\n' "\${STUB_JIRA_ISSUE_TYPE:-Task}"
            exit 0
        fi
        if [ "\${STUB_JIRA_TRANSITION_FAIL:-0}" = "1" ] && [ "\$2" = "transition" ]; then
            echo "jira transition failed" >&2
            exit 1
        fi
        if [ "\${STUB_JIRA_COMMENT_FAIL:-0}" = "1" ] && [ "\$2" = "comment" ]; then
            echo "jira comment failed" >&2
            exit 1
        fi
        exit 0
        ;;
    *)
        exec "$real_node" "\$@"
        ;;
esac
STUBNODE
        chmod +x "$tmp/bin/node"
    fi

    local run_path="${PM_EXTRA_PATH:+$PM_EXTRA_PATH:}$tmp/bin:$PATH" tt_log="$tmp/tt.log"
    STUB_RS_COUNT="$tmp/rs-count"; export STUB_RS_COUNT
    : > "$tt_log"
    if [ -n "${TT_ROOT:-}" ]; then
        mkdir -p "$tmp/tt"
        ln -s "$SCRIPT_DIR/chief-kit/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh-two-token"
        cat > "$tmp/tt/gh" <<'FRONT'
#!/usr/bin/env bash
if [ "${TT_SPENT:-0}" = "1" ]; then
    case "$*" in
        *"--json headRefOid --jq"*|*"--json title"*) export GH_STUB_MAINFAIL=rate ;;
    esac
fi
exec "$(dirname "$0")/gh-two-token" "$@"
FRONT
        chmod +x "$tmp/tt/gh"
        run_path="$tmp/tt:$tmp/bin:$PATH"
    fi

    (
        cd "$tmp" || exit 99
        git init -q
        git config user.email t@t.t
        git config user.name t
        git commit -q --allow-empty -m init
        git branch -M main
        git checkout -q -b "$branch" 2>/dev/null || git checkout -q "$branch"
        if [ "${SETUP_CR_MARKER:-0}" = "1" ]; then
            mkdir -p ".git/cr-pending/$(dirname "$branch")"
            printf 'malformed-marker\n' > ".git/cr-pending/$branch"
        fi
        if [ "${SETUP_MERGE_CONFLICT:-0}" = "1" ]; then
            printf 'theirs\n' > cf; git add cf; git commit -q -m theirs
            git checkout -q main
            printf 'ours\n' > cf; git add cf; git commit -q -m ours
            git checkout -q "$branch"
        fi
        git remote add origin https://github.com/test/test.git
        # shellcheck disable=SC2016  # literal stub body: $1/$2 expand when the stub runs, not here
        printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >> "%s/alerts.log"\n' "$tmp" > "$tmp/bin/alert-sender"
        chmod +x "$tmp/bin/alert-sender"
        printf '{"allowFrom":["555"]}\n' > "$tmp/access.json"
        : > "$tmp/alerts.log"
        if [ -n "${TT_ROOT:-}" ]; then
            unset GH_CMD
            export GH_READ_ENV_ROOT="$TT_ROOT" GH_STUB_DELEGATE="$tmp/bin/gh" GH_STUB_READ_TOKEN="$READTOK" GHLOG="$tt_log"
        else
            export GH_CMD=gh
        fi
        [ "${STUB_CR_ARMED:-0}" = "1" ] || export CR_PROFILE=none
        GH_LOG="$ghlog" \
            MERGE_BLOCK_ALERT_DIR="$tmp/alerts" MERGE_BLOCK_ALERT_CMD="$tmp/bin/alert-sender" \
            TELEGRAM_ACCESS_PATH="$tmp/access.json" \
            TICKET_STATUS_STATE_DIR="$tmp/state" \
            PATH="$run_path" \
            bash "${PR_MERGE_ALT:-$PR_MERGE}" "$@" >"$tmp/out" 2>"$tmp/err"
    )
    local rc=$?
    LAST_GH_LOG="$ghlog"
    LAST_OUT="$tmp/out"
    local keep; keep=$(mktemp -d)
    cp "$ghlog" "$keep/gh.log" 2>/dev/null
    cp "$tmp/out" "$keep/out" 2>/dev/null
    cp "$tt_log" "$keep/tt.log" 2>/dev/null || : > "$keep/tt.log"
    LAST_TT_LOG="$keep/tt.log"
    cp "$tmp/err" "$keep/err" 2>/dev/null
    cp "$jiralog" "$keep/jira.log" 2>/dev/null || : > "$keep/jira.log"
    cp "$tmp/alerts.log" "$keep/alerts.log" 2>/dev/null || : > "$keep/alerts.log"
    cp "$tmp/state/status-events.jsonl" "$keep/status-events.jsonl" 2>/dev/null || : > "$keep/status-events.jsonl"
    LAST_STATUS_LOG="$keep/status-events.jsonl"
    LAST_ALERT_LOG="$keep/alerts.log"
    LAST_GH_LOG="$keep/gh.log"
    LAST_OUT="$keep/out"
    LAST_ERR="$keep/err"
    LAST_JIRA_LOG="$keep/jira.log"
    if [ "$rc" -ne "$expected" ]; then
        fail "$name: expected exit $expected, got $rc (err: $(cat "$keep/err"))"
        rm -rf "$tmp"
        return 1
    fi
    pass
    rm -rf "$tmp"
    return 0
}

assert_alerts() {
    local got; got=$(grep -c . "$LAST_ALERT_LOG" 2>/dev/null || true)
    if [ "${got:-0}" = "$1" ]; then pass; else fail "$2 (expected $1 DM(s), got ${got:-0})"; fi
}

assert_log_has() {
    if grep -qF -- "$1" "$LAST_GH_LOG"; then pass; else fail "$2 (log: $(cat "$LAST_GH_LOG"))"; fi
}
assert_log_lacks() {
    if grep -qF -- "$1" "$LAST_GH_LOG"; then fail "$2 (log: $(cat "$LAST_GH_LOG"))"; else pass; fi
}
assert_out_has() {
    if grep -qF -- "$1" "$LAST_OUT"; then pass; else fail "$2 (out: $(cat "$LAST_OUT"))"; fi
}
assert_out_lacks() {
    if grep -qF -- "$1" "$LAST_OUT"; then fail "$2 (out: $(cat "$LAST_OUT"))"; else pass; fi
}
assert_err_has() {
    if grep -qF -- "$1" "$LAST_ERR"; then pass; else fail "$2 (err: $(cat "$LAST_ERR"))"; fi
}
assert_err_lacks() {
    if grep -qF -- "$1" "$LAST_ERR"; then fail "$2 (err: $(cat "$LAST_ERR"))"; else pass; fi
}
assert_jira_log_has() {
    if grep -qF -- "$1" "$LAST_JIRA_LOG"; then pass; else fail "$2 (jira log: $(cat "$LAST_JIRA_LOG"))"; fi
}
assert_jira_log_lacks() {
    if grep -qF -- "$1" "$LAST_JIRA_LOG"; then fail "$2 (jira log: $(cat "$LAST_JIRA_LOG"))"; else pass; fi
}
last_merge_row() {
    jq -rs '[.[] | select(.event == "merge")] | last // {} | "\(.key // "")/\(.pr // "")/\(.head // "")/\(.contract // "")/\(.result // "")"' "$LAST_STATUS_LOG" 2>/dev/null
}
assert_merge_row() {
    local got; got=$(last_merge_row)
    if [ "$got" = "$1" ]; then pass; else fail "$2 (merge row: $got, want $1)"; fi
}

echo "test-pr-merge.sh"

run_case "feat/foo" 3 "refuses on feat/ branch"
run_case "main" 3 "refuses on main"

if run_case "handover/x-slug" 0 "plain squash succeeds"; then
    assert_log_has  "pr merge 42 --squash" "default uses --squash"
    assert_log_lacks "--admin"             "default does NOT use --admin"
fi

if run_case "handover/x-slug" 0 "dry-run exits 0" -- --dry-run; then
    assert_out_has   "would squash-merge PR #42 on github" "dry-run prints plain squash-merge intent"
    assert_out_lacks "--admin"                             "dry-run command omits --admin"
    assert_log_lacks "pr merge"                            "dry-run invokes no real merge"
fi

STUB_PLAIN_FAIL=1 GH_ADMIN_MERGE_OK=1 \
    run_case "handover/x-slug" 0 "plain-fail + authorized retries admin"
assert_log_has "--admin" "authorized fallback used --admin"

STUB_PLAIN_FAIL=1 \
    run_case "handover/x-slug" 4 "plain-fail + unauthorized exits 4"
assert_log_lacks "--admin" "unauthorized never attempts --admin"
assert_alerts 1 "refused merge: exactly one operator DM"
if grep -q '^555|MERGE-BLOCKED test/test#42' "$LAST_ALERT_LOG"; then pass; else fail "refused merge: DM names owner/repo#pr (got: $(cat "$LAST_ALERT_LOG"))"; fi

STUB_COSMETIC=1 \
    run_case "handover/x-slug" 0 "cosmetic branch-delete fail is exit 0"
assert_log_lacks "--admin" "cosmetic fail does not escalate to --admin"

STUB_PLAIN_FAIL=1 STUB_ADMIN_FAIL=1 GH_ADMIN_MERGE_OK=1 \
    run_case "handover/x-slug" 4 "admin fallback failure exits 4"
assert_log_has "--admin" "admin fallback was attempted before exit 4"

STUB_PLAIN_FAIL=1 STUB_ADMIN_COSMETIC=1 GH_ADMIN_MERGE_OK=1 \
    run_case "handover/x-slug" 0 "admin fallback cosmetic-fail is exit 0"
assert_log_has "--admin" "admin fallback ran on cosmetic path"

STUB_LIST_FAIL=1 \
    run_case "handover/x-slug" 4 "gh pr list failure exits 4 (not silent no-op)"
assert_log_lacks "pr merge" "no merge attempted when PR state is unknown"

if run_case "handover/x-slug" 0 "check: MERGEABLE merges"; then
    assert_log_has "pr view 42 --json baseRefName,headRefOid" "check queried base+head refs"
    assert_log_has "pr merge 42 --squash"                     "MERGEABLE proceeds to merge"
fi

if SETUP_MERGE_CONFLICT=1 \
    run_case "handover/x-slug" 4 "check: CONFLICTING exits 4"; then
    assert_log_lacks "pr merge" "CONFLICTING does not attempt merge"
fi

if STUB_MERGE_UNKNOWN=1 \
    run_case "handover/x-slug" 0 "check: UNKNOWN fails open to merge"; then
    assert_log_has "pr merge 42 --squash" "UNKNOWN still attempts merge"
fi

if STUB_MERGE_VIEW_FAIL=1 \
    run_case "handover/x-slug" 0 "check: gh view failure falls through to merge"; then
    assert_log_has "pr merge 42 --squash" "view failure still attempts merge"
fi

if STUB_CR_BLOCK=1 CR_APP=1 STUB_CR_ARMED=1 \
    run_case "handover/x-slug" 5 "CR-gate block exits 5 before check"; then
    assert_log_lacks "pr merge" "CR-gate block does not attempt merge"
    assert_err_has    "CR gate" "CR-gate block reports CR gate on stderr"
fi

if STUB_CI_BLOCK=1 \
    run_case "handover/x-slug" 6 "CI-gate block exits 6 before check"; then
    assert_log_lacks "pr merge" "CI-gate block does not attempt merge"
    assert_err_has    "CI gate" "CI-gate block reports CI gate on stderr"
    assert_alerts 1 "CI-gate block: exactly one operator DM"
fi

make_nolib_tree() {
    local root="$1" omit="$2" f
    mkdir -p "$root/handover" "$root/lib"
    cp "$SCRIPT_DIR/pr-merge.sh" "$root/handover/pr-merge.sh"
    for f in "$SCRIPT_DIR/../"*; do
        case "$(basename "$f")" in handover|lib) ;; *) ln -s "$f" "$root/$(basename "$f")" ;; esac
    done
    for f in "$SCRIPT_DIR/../lib/"*; do
        [ "$(basename "$f")" = "$omit" ] || ln -s "$f" "$root/lib/$(basename "$f")"
    done
}
make_nolib_tree "$TT_BASE/nolib-none" none
make_nolib_tree "$TT_BASE/nolib-ci" ci-green-gate.sh
make_nolib_tree "$TT_BASE/nolib-cr" review-merge-gate.sh

PR_MERGE_ALT="$TT_BASE/nolib-none/handover/pr-merge.sh" \
    run_case "handover/x-slug" 0 "library-tree control: all libraries present merges"

if PR_MERGE_ALT="$TT_BASE/nolib-ci/handover/pr-merge.sh" \
    run_case "handover/x-slug" 8 "missing CI gate library refuses (exit 8)"; then
    assert_log_lacks "pr merge" "missing CI gate library: no merge call"
    assert_err_has "ci-green-gate.sh" "missing CI gate library: stderr names the library"
fi
if PR_MERGE_ALT="$TT_BASE/nolib-cr/handover/pr-merge.sh" \
    run_case "handover/x-slug" 8 "missing CR gate library refuses (exit 8)"; then
    assert_log_lacks "pr merge" "missing CR gate library: no merge call"
    assert_err_has "review-merge-gate.sh" "missing CR gate library: stderr names the library"
fi

if STUB_CI_UNKNOWN=1 run_case "handover/x-slug" 9 "CI lookup unknown refuses (exit 9)"; then
    assert_log_lacks "pr merge" "CI lookup unknown: no merge call"
    assert_err_has "CI gate verdict unknown" "CI lookup unknown: stderr says the CI verdict is unknown"
fi
if STUB_CR_ARMED=1 run_case "handover/x-slug" 9 "CR gate with no readable reviewer verdict refuses (exit 9)"; then
    assert_log_lacks "pr merge" "CR verdict unknown: no merge call"
    assert_err_has "CR gate verdict unknown" "CR verdict unknown: stderr says the CR verdict is unknown"
fi
if STUB_META_FAIL=1 run_case "handover/x-slug" 9 "gate selector unresolvable refuses (exit 9)"; then
    assert_log_lacks "pr merge" "unresolvable selector: no merge call"
fi
if STUB_META_JUNK=1 run_case "handover/x-slug" 9 "unreadable PR metadata refuses (exit 9)"; then
    assert_log_lacks "pr merge" "unreadable PR metadata: no merge call"
fi

if STUB_CHECKLESS=1 run_case "handover/x-slug" 0 "exempt: a PR with no checks at all still merges"; then
    assert_log_has "pr merge 42 --squash" "checkless PR reaches the merge call"
fi
if CI_MERGE_GATE_OK=1 STUB_CI_UNKNOWN=1 run_case "handover/x-slug" 0 "exempt: an explicit CI_MERGE_GATE_OK bypass still merges"; then
    assert_log_has "pr merge 42 --squash" "CI bypass reaches the merge call"
fi

if STUB_ALL_GREEN=1 \
    run_case "handover/x-slug" 0 "all-green merges"; then
    if grep -E '^pr merge .*--match-head-commit abc123' "$LAST_GH_LOG" >/dev/null; then
        pass
    else
        fail "merge call itself carries --match-head-commit abc123 (log: $(cat "$LAST_GH_LOG"))"
    fi
    head_ln=$(grep -n -- '--jq .headRefOid' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
    gate_ln=$(grep -n 'pr view .*--json number,headRefOid,url\|api graphql\|api repos' "$LAST_GH_LOG" | head -1 | cut -d: -f1)
    if [ -n "$head_ln" ] && { [ -z "$gate_ln" ] || [ "$head_ln" -lt "$gate_ln" ]; }; then
        pass
    else
        fail "head SHA is read before the first gate call (head@${head_ln:-none} gate@${gate_ln:-none})"
    fi
fi

if STUB_ALL_GREEN=1 STUB_HEAD_UNREADABLE=1 \
    run_case "handover/x-slug" 7 "unreadable head refuses to merge unbound"; then
    assert_log_lacks "pr merge" "unbound merge is never attempted"
    assert_log_lacks "api graphql" "unreadable head runs no CR gate"
    assert_log_lacks "api repos"   "unreadable head runs no CI gate"
fi

if SETUP_CR_MARKER=1 run_case "handover/x-slug" 0 "marker present: clear attempted, merge still succeeds"; then
    assert_log_has "pr merge 42 --squash" "marker path still merges"
    assert_err_has "could not clear the CR marker for 'handover/x-slug'" \
        "a refused marker clear is reported, not swallowed"
fi
if run_case "handover/x-slug" 0 "no marker: merge path unchanged"; then
    if grep -qF -- "CR marker" "$LAST_ERR"; then
        fail "no-marker case must not mention the CR marker (err: $(cat "$LAST_ERR"))"
    else
        pass
    fi
fi

if STUB_JIRA_BUILD=1 STUB_PR_TITLE="chore: tidy things up" \
    run_case "handover/x-slug" 0 "jira: no ticket tag skips transition"; then
    assert_jira_log_lacks "comment" "no-tag case makes no jira comment call"
    assert_jira_log_lacks "transition" "no-tag case makes no jira transition call"
fi

if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: default (no --jira-transition) only reports what it would do"; then
    assert_jira_log_lacks "comment" "default case makes no jira comment call"
    assert_jira_log_lacks "transition" "default case makes no jira transition call"
    assert_err_has "skip=partial key=ACME-374 status-unchanged" "default case reports the ticket status unchanged on stderr"
    assert_err_lacks "would auto-transition" "default case no longer claims the ticket would transition"
fi

if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: --jira-transition runs comment then transition" -- --jira-transition; then
    assert_jira_log_has "comment ACME-374" "comment call carries the extracted key"
    assert_jira_log_has "transition ACME-374 Done" "transition call carries the key + configured status"
    comment_ln=$(grep -n 'dist/index.js comment ' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
    transition_ln=$(grep -n 'dist/index.js transition ' "$LAST_JIRA_LOG" | head -1 | cut -d: -f1)
    if [ -n "$comment_ln" ] && [ -n "$transition_ln" ] && [ "$comment_ln" -lt "$transition_ln" ]; then
        pass
    else
        fail "comment precedes transition (comment@${comment_ln:-none} transition@${transition_ln:-none})"
    fi
fi

if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "merge row: --jira-transition merge" -- --jira-transition; then
    assert_merge_row "ACME-374/42/abc123/yes/moved" "a --jira-transition merge writes a contract=yes row with the PR, head and result"
fi
if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "merge row: default merge"; then
    assert_merge_row "ACME-374/42/abc123/no/noop" "a default merge writes a contract=no row (the partial)"
fi
if STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "merge row: failed transition" -- --jira-transition; then
    assert_merge_row "ACME-374/42/abc123/yes/miss" "a failed transition leaves a contract=yes miss row (done-pending, never To Do)"
fi
if STUB_JIRA_BUILD=1 STUB_JIRA_GET_EMPTY=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "merge row: unverifiable issue type" -- --jira-transition; then
    assert_merge_row "ACME-374/42/abc123/yes/miss" "a merge whose ticket type cannot be read leaves a contract=yes miss row (done-pending, never To Do)"
    assert_jira_log_lacks "transition" "and makes no jira transition call"
fi
if STUB_PR_TITLE="chore: tidy things up" run_case "handover/x-slug" 0 "merge row: no ticket key"; then
    assert_merge_row "////" "a merge with no ticket key writes no row"
fi

if STUB_JIRA_BUILD=1 STUB_JIRA_TRANSITION_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: opted-in failed transition does not fail the merge" -- --jira-transition; then
    assert_err_has "Jira transition of ACME-374" "transition failure is reported on stderr"
fi

if STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Epic STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: Epic ticket is never transitioned" -- --jira-transition; then
    assert_jira_log_lacks "comment" "Epic case makes no jira comment call"
    assert_jira_log_lacks "transition" "Epic case makes no jira transition call"
    assert_err_has "never auto-transitioning" "Epic case reports the never-touch skip on stderr"
fi

if STUB_JIRA_BUILD=1 STUB_JIRA_ISSUE_TYPE=Story STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: Story ticket is transitioned on --jira-transition" -- --jira-transition; then
    assert_jira_log_has "comment" "Story case makes the jira comment call"
    assert_jira_log_has "transition" "Story case makes the jira transition call"
fi

if STUB_JIRA_BUILD=1 STUB_JIRA_COMMENT_FAIL=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" \
    run_case "handover/ACME-374-jira-transition" 0 "jira: opted-in failed comment skips the transition" -- --jira-transition; then
    assert_jira_log_lacks "transition" "failed-comment case makes no jira transition call"
    assert_err_has "not auto-transitioning" "failed-comment case reports the skip on stderr"
fi

tt_count() {
    local got; got=$(grep -c -E -- "$3" "$LAST_TT_LOG")
    if [ "$got" = "$2" ]; then pass; else fail "$1 (want $2 got $got of '$3' in: $(cat "$LAST_TT_LOG"))"; fi
}
if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" TT_SPENT=1 TT_ROOT="$TT_BASE/ttroot" \
    run_case "handover/x-slug-tt" 0 "main spent: the vetted head and title reads succeed"; then
    assert_log_has "--match-head-commit abc123" "main spent: the merge is bound to the vetted head"
    tt_count "main spent: the vetted head read logs tok=read" 1 '^tok=read argv=pr view 42 --json headRefOid --jq'
    tt_count "main spent: the title read logs tok=read" 1 '^tok=read argv=pr view 42 --json title'
    tt_count "main spent: the merge goes through the forge seam on main" 1 '^tok=main argv=pr merge 42 '
    tt_count "main spent: no merge rides the read token" 0 '^tok=read argv=pr merge'
    assert_err_lacks "cannot read the head SHA" "main spent: no unbound-merge refusal"
fi
if STUB_JIRA_BUILD=1 STUB_PR_TITLE="feat(jira): [ACME-374] reconciler" TT_ROOT="$TT_BASE/emptyroot" \
    run_case "handover/x-slug-tt" 0 "control, no read token: the merge succeeds"; then
    tt_count "control: the vetted head read logs tok=main" 1 '^tok=main argv=pr view 42 --json headRefOid --jq'
    tt_count "control: the title read logs tok=main" 1 '^tok=main argv=pr view 42 --json title'
    tt_count "control: no call logs tok=read" 0 '^tok=read '
fi

PM_T1=1111111111111111111111111111111111111111
PM_T2=2222222222222222222222222222222222222222
PM_H40=0123456789abcdef0123456789abcdef01234567
PMA="$TT_BASE/pm-anchor"; PMGL="$HANDOVER_DIR/.locks/interaction/gate.log"
PM_REAL_GIT=$(command -v git)
pm_build() {
    rm -rf "$PMA"; mkdir -p "$PMA/scripts/handover/chief-kit" "$PMA/scripts/cr" "$PMA/bin"
    cp -R "$SCRIPT_DIR/../lib" "$PMA/scripts/lib"
    cp "${PM_SCRIPT_SRC:-$SCRIPT_DIR/pr-merge.sh}" "$PMA/scripts/handover/pr-merge.sh"
    cp -R "$SCRIPT_DIR/../cr/." "$PMA/scripts/cr/"
    cp "$SCRIPT_DIR/critics.json" "$SCRIPT_DIR/blast-scope.cjs" "$SCRIPT_DIR/critic-pair.cjs" "$PMA/scripts/handover/"
    : > "$PMA/scripts/handover/chief-kit/go.sh"
    cat > "$PMA/scripts/lib/interaction-gate.sh" <<GATE
INTERACTION_GATE=enforce
_IGD="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")/../.." && pwd)"
INTERACTION_AUDIT="" INTERACTION_REASON="" INTERACTION_NEXT=""
_ig_nth() { local i=1 w last=""; for w in \$1; do last=\$w; [ "\$i" -ne "\$2" ] || { printf '%s' "\$w"; return; }; i=\$((i + 1)); done; printf '%s' "\$last"; }
interaction_gate() {
    local n mode slp
    echo "\$1 \$2 \$3 \$4" >> "\$_IGD/ig.calls"
    n=\$(grep -c . "\$_IGD/ig.calls")
    mode=\$(_ig_nth "\${IG_MODES:-pass}" "\$n"); slp=\$(_ig_nth "\${IG_SLEEPS:-0}" "\$n")
    [ "\$slp" = 0 ] || sleep "\$slp"
    if [ "\${IG_BREAK:-0}" = "\$n" ]; then sed -i.bak 's/^INTERACTION_GATE=.*/INTERACTION_GATE=bogus/' "\$_IGD/scripts/lib/interaction-gate.sh" && rm -f "\$_IGD/scripts/lib/interaction-gate.sh.bak"; fi
    case "\$mode" in
        pass) INTERACTION_AUDIT="INTERACTION ok class=DISJOINT live=$PM_T1 proof=-"; INTERACTION_REASON=""; return 0 ;;
        garbage) echo junk; return 0 ;;
        *) INTERACTION_REASON=\$mode
           if [ "\$INTERACTION_GATE" = enforce ]; then INTERACTION_AUDIT="INTERACTION refused reason=\$mode"; return 30; fi
           INTERACTION_AUDIT="INTERACTION shadow reason=\$mode"; return 0 ;;
    esac
}
GATE
    cat > "$PMA/bin/git" <<SHIM
#!/usr/bin/env bash
case " \$* " in
    *" remote.origin.url "*) [ -z "\${PM_SLOW_ORIGIN:-}" ] || sleep "\$PM_SLOW_ORIGIN" ;;
    *" ls-remote "*refs/heads/main*)
        d="$PMA"
        echo "ls-remote" >> "\$d/ls.log"
        n=\$(grep -c . "\$d/ls.log")
        t=\$(sed -n "\${n}p" "\$d/tips"); [ -n "\$t" ] || t=\$(tail -n 1 "\$d/tips")
        [ "\$t" != FAIL ] || exit 1
        printf '%s\trefs/heads/main\n' "\$t"; exit 0 ;;
esac
exec "$PM_REAL_GIT" "\$@"
SHIM
    chmod +x "$PMA/bin/git"
    git init -q "$PMA"; git -C "$PMA" remote add origin https://github.com/test/test.git
    git -C "$PMA" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}
pm_phase() { sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$1/" "$PMA/scripts/lib/interaction-gate.sh"; rm -f "$PMA/scripts/lib/interaction-gate.sh.bak"; }
pm_run() {
    : > "$PMA/ig.calls"; : > "$PMA/ls.log"; rm -rf "$HANDOVER_DIR/.locks"
    # shellcheck disable=SC2086
    printf '%s\n' ${PM_TIPS:-$PM_T1} > "$PMA/tips"
    PR_MERGE_ALT="$PMA/scripts/handover/pr-merge.sh" PM_EXTRA_PATH="$PMA/bin" STUB_HEAD="$PM_H40" run_case "handover/x-slug" "$@"
}
pgl_f() { awk -F'\t' -v c="$1" -v f="$2" '$5 == c { v = $f } END { print v }' "$PMGL" 2>/dev/null; }
pgl_checks() { if [ -f "$PMGL" ]; then cut -f5 "$PMGL" | tr '\n' ' ' | sed 's/ $//'; fi; }
pm_eq() { if [ "$2" = "$3" ]; then pass; else fail "$1 (got '$2', want '$3')"; fi; }
merge_calls() { grep -c '^pr merge ' "$LAST_GH_LOG" 2>/dev/null || true; }
recv_reads() { grep '^pr view' "$LAST_GH_LOG" | grep -c -- '--repo' || true; }
pm_build

pm_phase enforce
IG_MODES=fail pm_run 10 "PM1: enforce refusal exits 10"
assert_log_lacks "pr merge" "PM1: no merge call"
assert_alerts 0 "PM1: no merge-failure alert"
assert_err_has "interaction gate" "PM1: interaction message"
pm_eq "PM1: gate log checks" "$(pgl_checks)" "call outcome"
pm_eq "PM1: outcome" "$(pgl_f outcome 10)/$(pgl_f outcome 11)/$(pgl_f outcome 18)" "not-merged/interaction-refused/-"
pm_eq "PM1: no confirmation read" "$(recv_reads)" 0

pm_phase shadow
IG_MODES=fail pm_run 0 "PM2: shadow merges"
assert_err_has "INTERACTION shadow reason=fail" "PM2: shadow note"
pm_eq "PM2: gate log checks" "$(pgl_checks)" "call outcome"
pm_eq "PM2: outcome merged" "$(pgl_f outcome 10)" merged

pm_phase enforce
mv "$PMA/scripts/lib/interaction-call.sh" "$PMA/scripts/lib/interaction-call.sh.off"
pm_run 10 "PM3: library missing on a harness anchor exits 10"
assert_log_lacks "pr merge" "PM3: no merge call"
mv "$PMA/scripts/handover/chief-kit/go.sh" "$PMA/scripts/handover/chief-kit/go.sh.off"
pm_run 0 "PM3: library missing on a non-harness anchor is unchanged"
assert_log_has "pr merge 42 --squash" "PM3: non-harness anchor merges"
mv "$PMA/scripts/handover/chief-kit/go.sh.off" "$PMA/scripts/handover/chief-kit/go.sh"
mv "$PMA/scripts/lib/interaction-call.sh.off" "$PMA/scripts/lib/interaction-call.sh"

git -C "$PMA" remote set-url origin https://github.com/other/anchor.git
STUB_MERGE_VIEW_FAIL=1 pm_run 0 "PM4: unreadable base on another repo merges under enforce"
pm_eq "PM4: skip line only" "$(pgl_checks)/$(pgl_f call 10)" "call/skip"
pm_eq "PM4: no confirmation read" "$(recv_reads)" 0
git -C "$PMA" remote set-url origin https://github.com/test/test.git

INTERACTION_CALL_TIMEOUT=2 IG_SLEEPS=10 pm_run 10 "PM5: enforce slow helper exits 10"
assert_log_lacks "pr merge" "PM5: no merge call"
assert_err_has "blocked-retry:gate-timeout" "PM5: timeout reason"
pm_phase shadow
INTERACTION_CALL_TIMEOUT=2 IG_SLEEPS=10 pm_run 0 "PM5: shadow slow helper merges"
pm_phase enforce

IG_MODES=garbage pm_run 10 "PM6: abnormal helper output exits 10"
assert_log_lacks "pr merge" "PM6: no merge call"
git -C "$PMA" remote remove origin
pm_run 10 "PM6: unreadable anchor origin exits 10"
assert_log_lacks "pr merge" "PM6: unreadable origin: no merge call"
git -C "$PMA" remote add origin https://github.com/test/test.git

pm_phase shadow
IG_MODES=garbage pm_run 0 "PM6: shadow: abnormal helper output still merges"
assert_log_has "pr merge 42 --squash" "PM6: shadow: abnormal output merge call"
git -C "$PMA" remote remove origin
pm_run 0 "PM6: shadow: unreadable anchor origin still merges"
assert_log_has "pr merge 42 --squash" "PM6: shadow: unreadable origin merge call"
git -C "$PMA" remote add origin https://github.com/test/test.git
STUB_MERGE_VIEW_FAIL=1 pm_run 0 "PM6: shadow: unreadable base still merges"
assert_log_has "pr merge 42 --squash" "PM6: shadow: unreadable base merge call"
PM_SLOW_ORIGIN=10 pm_run 0 "PM6: shadow: a preflight git read over its limit still merges"
assert_err_has "INTERACTION shadow reason=blocked-retry:target-unknown" "PM6: shadow: slow preflight audit"
assert_log_has "pr merge 42 --squash" "PM6: shadow: slow preflight merge call"
pm_phase enforce
PM_SLOW_ORIGIN=10 pm_run 10 "PM6: enforce: a preflight git read over its limit refuses"
assert_err_has "blocked-retry:target-unknown" "PM6: enforce: slow preflight reason"
assert_log_lacks "pr merge" "PM6: enforce: slow preflight: no merge call"
pm_phase enforce

GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="GraphQL: Protected branch update failed" STUB_RS_SEQ=OPEN PM_TIPS="$PM_T2" IG_MODES="pass fail" \
    pm_run 10 "PM8: moved tip then retry-late refusal exits 10"
pm_eq "PM8: exactly one merge call" "$(merge_calls)" 1
assert_log_lacks "--admin" "PM8: no admin call"
pm_eq "PM8: retry-late-tip moved" "$(pgl_f retry-late-tip 10)" moved
pm_eq "PM8: retry-late refused" "$(pgl_f retry-late 10)" refuse
pm_eq "PM8: outcome unconfirmed open" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "unconfirmed/open"
assert_alerts 0 "PM8: no merge-failure alert"

GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="GraphQL: Protected branch update failed" pm_run 0 "PM9: unchanged tip lets the admin attempt run"
pm_eq "PM9: two merge calls" "$(merge_calls)" 2
pm_eq "PM9: both bound to the head" "$(grep '^pr merge' "$LAST_GH_LOG" | grep -c -- "--match-head-commit $PM_H40")" 2
pm_eq "PM9: gate lines" "$(pgl_checks)" "call retry-late-tip outcome"
pm_eq "PM9: outcome merged" "$(pgl_f outcome 10)" merged

STUB_BASE=release GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 pm_run 0 "PM10: non-default base: the admin attempt is as on base"
pm_eq "PM10: no helper call" "$(grep -c . "$PMA/ig.calls")" 0
pm_eq "PM10: no ls-remote" "$(grep -c . "$PMA/ls.log")" 0
pm_eq "PM10: one gate-log line, a skip" "$(pgl_checks)/$(pgl_f call 10)" "call/skip"
pm_eq "PM10: no receipt read" "$(recv_reads)" 0
assert_log_has "--admin" "PM10: the admin attempt ran"

pm_phase shadow
GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="GraphQL: Protected branch update failed" IG_MODES="fail pass" pm_run 0 "PM11: shadow would-refuse then a fresh retry-late call"
pm_eq "PM11: gate lines" "$(pgl_checks)" "call retry-late outcome"
pm_eq "PM11: no tip check" "$(grep -c . "$PMA/ls.log")" 0
pm_phase enforce
GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="GraphQL: Protected branch update failed" STUB_RS_SEQ=OPEN IG_BREAK=1 pm_run 10 "PM11: enforce unknown phase at attempt 2 exits 10"
pm_eq "PM11: one merge call" "$(merge_calls)" 1
pm_eq "PM11: an outcome line from attempt 1's command" "$(pgl_f outcome 10)" unconfirmed
pm_phase enforce

pm_refused() {
    pm_eq "$1: exactly one merge call" "$(merge_calls)" 1
    assert_log_lacks "--admin" "$1: no admin call"
    assert_alerts 0 "$1: no merge-failure alert"
    pm_eq "$1: the refusal line" "$(grep -c -Fx -- "$2" "$LAST_ERR")" 1
    assert_err_lacks "merge-on-green" "$1: no proof is asked for"
    assert_err_lacks "prove the interaction" "$1: no interaction proof is asked for"
    assert_err_lacks "interaction gate refused" "$1: no gate-refusal message"
    pm_eq "$1: no retry line in the gate log" "$(pgl_checks | grep -c 'retry')" 0
}
pm_moved() { echo "PR #42: the base changed from $1 to $2 after the interaction gate looked; the admin retry did not run. Look at the pull request, then run the merge again if it is still open."; }
PM_UNREAD="PR #42: the base could not be read; the admin retry did not run. Look at the pull request, then run the merge again if it is still open."
for ph in shadow enforce; do
    pm_phase "$ph"
    STUB_BASE=release STUB_BASE_RETRY=main GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN \
        pm_run 10 "PM13: $ph release->main: exit 10"
    pm_refused "PM13: $ph release->main" "$(pm_moved release main)"
    STUB_BASE=main STUB_BASE_RETRY=release GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN \
        pm_run 10 "PM13: $ph main->release after a pass: exit 10"
    pm_refused "PM13: $ph main->release" "$(pm_moved main release)"
done
pm_phase enforce
STUB_BASE=main STUB_BASE_RETRY=release GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="HTTP 502" \
    pm_run 10 "PM13: PR MERGED after attempt 1's HTTP 502: exit 10"
pm_refused "PM13: MERGED after HTTP 502" "$(pm_moved main release)"
pm_eq "PM13: one permitting line and the outcome" "$(pgl_checks)" "call outcome"
pm_eq "PM13: one verdict" "$(pgl_f outcome 18 | grep -c '^uncertain@[0-9]*$')" 1
pm14() {
    STUB_BASE="$2" STUB_BASE_RETRY="$3" GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN \
        pm_run 10 "PM14: $1: exit 10"
    pm_refused "PM14: $1" "$PM_UNREAD"
}
pm_phase shadow
pm14 "shadow unreadable at both attempts" FAIL FAIL
pm14 "shadow readable then unreadable" main FAIL
pm14 "shadow unreadable then the default branch" FAIL main
pm_phase enforce
pm14 "enforce readable then unreadable" main FAIL
STUB_BASE=main STUB_BASE_RETRY=FAIL GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="HTTP 502" STUB_RS_SEQ=MERGED \
    pm_run 10 "PM17: merged despite HTTP 502, then the base read fails: exit 10"
assert_log_lacks "--admin" "PM17: no admin call"
pm_eq "PM17: nothing claims the pull request is not merged" "$(cat "$LAST_OUT" "$LAST_ERR" | grep -c 'not merged')" 0
before_admin() { awk '/^pr merge .*--admin/ { print prev; exit } { prev = $0 }' "$LAST_GH_LOG"; }
base_reads() { grep -c -- '--json baseRefName --jq' "$LAST_GH_LOG" || true; }
for b in release main; do
    STUB_BASE="$b" GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN pm_run 0 "PM15: unchanged base $b: the admin attempt runs"
    pm_eq "PM15: unchanged base $b: one admin merge call" "$(grep -c '^pr merge .*--admin' "$LAST_GH_LOG")" 1
    pm_eq "PM15: unchanged base $b: the base read is the last gh call before --admin" "$(before_admin | grep -c -- '--json baseRefName --jq')" 1
done
mv "$PMA/scripts/handover/chief-kit/go.sh" "$PMA/scripts/handover/chief-kit/go.sh.off"
STUB_BASE=release STUB_BASE_RETRY=main GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN \
    pm_run 0 "PM16: non-harness anchor: the admin attempt runs although the base changed"
assert_log_has "--admin" "PM16: non-harness anchor: admin merge call"
pm_eq "PM16: non-harness anchor: no added base read" "$(base_reads)" 1
mv "$PMA/scripts/handover/chief-kit/go.sh.off" "$PMA/scripts/handover/chief-kit/go.sh"
git -C "$PMA" remote set-url origin https://github.com/other/anchor.git
STUB_BASE=release STUB_BASE_RETRY=main GH_ADMIN_MERGE_OK=1 STUB_PLAIN_FAIL=1 STUB_RS_SEQ=OPEN \
    pm_run 0 "PM16: another repository: the admin attempt runs although the base changed"
assert_log_has "--admin" "PM16: another repository: admin merge call"
pm_eq "PM16: another repository: no added base read" "$(base_reads)" 1
git -C "$PMA" remote set-url origin https://github.com/test/test.git

STUB_COSMETIC=1 pm_run 0 "PM12: cosmetic success with the PR MERGED"
pm_eq "PM12: cosmetic outcome merged" "$(pgl_f outcome 10)" merged
STUB_RS_SEQ=OPEN pm_run 0 "PM12: rc 0 with the PR still OPEN is unchanged"
pm_eq "PM12: rc 0 OPEN unconfirmed open" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "unconfirmed/open"
STUB_PLAIN_OUT="HTTP 502" pm_run 4 "PM12: rc 4 with the PR MERGED (applied despite the error)"
pm_eq "PM12: rc 4 MERGED outcome merged" "$(pgl_f outcome 10)" merged
assert_alerts 1 "PM12: rc 4 alert unchanged"
STUB_PLAIN_OUT="HTTP 502" STUB_RS_SEQ=OPEN pm_run 4 "PM12: rc 4 HTTP 502 and OPEN"
pm_eq "PM12: rc 4 uncertain OPEN" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "unconfirmed/open"
STUB_PLAIN_OUT="approving review is required" STUB_RS_SEQ=OPEN pm_run 4 "PM12: rc 4 rejected and OPEN"
pm_eq "PM12: rc 4 rejected OPEN" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "not-merged/refused"
GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="HTTP 502" STUB_ADMIN_OUT="approving review is required" STUB_RS_SEQ=OPEN pm_run 4 "PM12: mixed attempts, PR OPEN"
assert_err_has "approving review is required" "PM12: stderr shows the admin rejection"
assert_err_lacks "HTTP 502" "PM12: stderr lacks attempt 1's text"
pm_eq "PM12: mixed outcome unconfirmed open" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "unconfirmed/open"
case "$(pgl_f outcome 18)" in uncertain@[0-9]*,rejected@[0-9]*) pass ;; *) fail "PM12: mixed verdicts '$(pgl_f outcome 18)'" ;; esac
assert_alerts 1 "PM12: mixed attempts alert unchanged"
GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="Required status check" STUB_ADMIN_OUT="approving review is required" STUB_RS_SEQ=OPEN pm_run 4 "PM12: both rejected"
pm_eq "PM12: both rejected outcome" "$(pgl_f outcome 10)/$(pgl_f outcome 11)" "not-merged/refused"
GH_ADMIN_MERGE_OK=1 STUB_PLAIN_OUT="HTTP 502" STUB_ADMIN_OUT="approving review is required" STUB_RS_SEQ=OPEN,MERGED pm_run 4 "PM12: mixed attempts, then MERGED"
pm_eq "PM12: mixed then merged" "$(pgl_f outcome 10)" merged

PM7="$TT_BASE/pm7"; PM7_SEED="$PM7/seed"; PM7_ORIGIN="$PM7/origin.git"; PM7_A="$PM7/anchor"
rg_pm7() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE "$PM_REAL_GIT" -C "$PM7_SEED" "$@"; }
pm7_build() {
    local f
    rm -rf "$PM7"; mkdir -p "$PM7_SEED/scripts/ci" "$PM7_SEED/scripts/hooks" "$PM7_SEED/scripts/handover/chief-kit" "$PM7_SEED/scripts/lint"
    cp -R "$SCRIPT_DIR/../lib" "$PM7_SEED/scripts/lib"; cp -R "$SCRIPT_DIR/../cr" "$PM7_SEED/scripts/cr"; cp "${PM_SCRIPT_SRC:-$SCRIPT_DIR/pr-merge.sh}" "$PM7_SEED/scripts/handover/pr-merge.sh"
    cp "$SCRIPT_DIR/critics.json" "$SCRIPT_DIR/blast-scope.cjs" "$SCRIPT_DIR/critic-pair.cjs" "$PM7_SEED/scripts/handover/"
    for f in ci/home-canary.sh ci/live-witness.sh ci/run-shell-tests.sh handover/suite-coverage.sh handover/chief-kit/current-base-interaction.sh; do
        mkdir -p "$PM7_SEED/scripts/$(dirname "$f")"; cp "$SCRIPT_DIR/../$f" "$PM7_SEED/scripts/$f"
    done
    : > "$PM7_SEED/scripts/handover/chief-kit/go.sh"
    printf 'scripts/lint/test-scan.sh\t^scripts/cfg/.*\\.json$\n' > "$PM7_SEED/scripts/ci/tree-invariant-suites.txt"
    printf '# suite\treason\n' > "$PM7_SEED/scripts/ci/interaction-x3-exclusions.txt"
    printf '# suite\tseconds\n' > "$PM7_SEED/scripts/ci/suite-durations.tsv"
    printf '# suite\ttier\treason\n' > "$PM7_SEED/scripts/ci/suite-tiers.tsv"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nMAX=3\nROW a1\nROW a2\nn=$(grep -c "^ROW " "$0")\n[ "$n" -le "$MAX" ]\n' > "$PM7_SEED/scripts/hooks/test-inv.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$PM7_SEED/scripts/lint/test-scan.sh"
    sed -i.bak 's/^INTERACTION_GATE=.*/INTERACTION_GATE=enforce/' "$PM7_SEED/scripts/lib/interaction-gate.sh"; rm -f "$PM7_SEED/scripts/lib/interaction-gate.sh.bak"
    "$PM_REAL_GIT" init -q -b main "$PM7_SEED"; rg_pm7 add -A; rg_pm7 -c user.name=t -c user.email=t@e commit -q -m base
    "$PM_REAL_GIT" init -q --bare -b main "$PM7_ORIGIN"; rg_pm7 remote add origin "$PM7_ORIGIN"; rg_pm7 push -q origin main
    "$PM_REAL_GIT" clone -q "$PM7_ORIGIN" "$PM7_A"
    "$PM_REAL_GIT" -C "$PM7_A" remote set-url origin https://github.com/TEST/TEST.git
    "$PM_REAL_GIT" config --global "url.$PM7_ORIGIN.insteadOf" https://github.com/TEST/TEST.git
    rg_pm7 checkout -q -B pr42
    printf 'ROW h\n' >> "$PM7_SEED/scripts/hooks/test-inv.sh"; rg_pm7 add -A; rg_pm7 -c user.name=t -c user.email=t@e commit -q -m "pr 42"
    PM7_H=$(rg_pm7 rev-parse HEAD); rg_pm7 push -q -f origin HEAD:refs/pull/42/head
    rg_pm7 checkout -q main
    printf 'ROW b\n' >> "$PM7_SEED/scripts/hooks/test-inv.sh"; rg_pm7 add -A; rg_pm7 -c user.name=t -c user.email=t@e commit -q -m "main moves"; rg_pm7 push -q origin HEAD:main
    "$PM_REAL_GIT" -C "$PM7_A" fetch -q origin; "$PM_REAL_GIT" -C "$PM7_A" merge -q --ff-only origin/main 2>/dev/null
}
export GIT_CONFIG_GLOBAL="$TT_BASE/gitconfig"; : > "$GIT_CONFIG_GLOBAL"
if pm7_build >/dev/null 2>&1; then
    rm -rf "$HANDOVER_DIR/.locks"
    PM7_SNAP="$("$PM_REAL_GIT" -C "$PM7_A" for-each-ref | cksum)$("$PM_REAL_GIT" -C "$PM7_A" count-objects -v | cksum)"
    PR_MERGE_ALT="$PM7_A/scripts/handover/pr-merge.sh" STUB_HEAD="$PM7_H" run_case "handover/x-slug" 10 "PM7: real helper refuses under enforce"
    assert_log_lacks "pr merge" "PM7: no merge call"
    PM7_EVAL="$(pgl_f call 4)"; PM7_SID="$(pgl_f call 18 | cut -d/ -f1)"
    pm_eq "PM7: status log has a via=pr-merge line for this eval and sid" "$(awk -F'\t' -v e="$PM7_EVAL" -v s="$PM7_SID" '$16 == "pr-merge" && $17 == e && $18 == s' "$HANDOVER_DIR/.locks/interaction/status.log" 2>/dev/null | grep -c .)" 1
    pm_eq "PM7: anchor refs and objects unchanged" "$("$PM_REAL_GIT" -C "$PM7_A" for-each-ref | cksum)$("$PM_REAL_GIT" -C "$PM7_A" count-objects -v | cksum)" "$PM7_SNAP"
else
    fail "PM7: the real-helper fixture could not be built"
fi

if [ "${HIMMEL_1977_SELF:-0}" != "1" ]; then
    _armed_log="$(mktemp)"
    if CR_MERGE_GATE_OK=1 CI_MERGE_GATE_OK=1 CR_PROFILE=none GH_ADMIN_MERGE_OK=1 \
        HIMMEL_1977_SELF=1 bash "$SCRIPT_DIR/test-pr-merge.sh" >"$_armed_log" 2>&1; then
        pass
    else
        fail "hermetic-to-bypass-env (startup scrub missing?)"
        sed 's/^/  armed: /' "$_armed_log" >&2
    fi
    rm -f "$_armed_log"
fi

echo "  pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "PASS"
exit 0
