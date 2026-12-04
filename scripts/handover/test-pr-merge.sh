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
        title_match=$(printf ' %s ' "$@" | grep -E -- '--json[[:space:]]+title')
        if [ -n "$title_match" ]; then
            printf '%s' "${STUB_PR_TITLE:-}"
            exit 0
        fi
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
            echo "main $(git rev-parse HEAD)"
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
                echo "abc123"
            elif [ "${STUB_META_FAIL:-0}" = "1" ]; then
                echo "gh: could not resolve to a PullRequest" >&2
                exit 1
            elif [ "${STUB_META_JUNK:-0}" = "1" ]; then
                echo "degraded-non-json"
            else
                echo '{"number":42,"headRefOid":"abc123","url":"https://github.com/o/r/pull/42"}'
            fi
            exit 0
        fi
        ;;
    "pr merge")
        is_admin=0
        for a in "$@"; do [ "$a" = "--admin" ] && is_admin=1; done
        if [ "$is_admin" -eq 0 ]; then
            # plain attempt
            [ "${STUB_COSMETIC:-0}" = "1" ]   && { echo "$COSMETIC_MSG" >&2; exit 1; }
            [ "${STUB_PLAIN_FAIL:-0}" = "1" ] && { echo "GraphQL: Protected branch update failed (mergePullRequest)" >&2; exit 1; }
        else
            # admin fallback attempt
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

    local run_path="$tmp/bin:$PATH" tt_log="$tmp/tt.log"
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
