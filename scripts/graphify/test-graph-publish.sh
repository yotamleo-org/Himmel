#!/usr/bin/env bash
# Smoke test for scripts/graphify/graph-publish.sh.
#
# Strategy (mirrors scripts/handover/test-pr-open.sh): git operations run for
# real against a LOCAL bare "origin" repo (never real GitHub) — this exercises
# the actual checkout/commit/push plumbing. `gh` is never invoked against real
# GitHub: GH_CMD points at a fake script that records args and returns canned
# JSON, and FORGE=github pins the forge seam without needing a github.com
# origin URL. --dry-run tests additionally assert NO git-mutating or gh calls
# happen at all.
#
# Covers:
#   1. --dry-run on a real diff announces the intended publish; makes no
#      checkout/commit/push/gh calls.
#   2. Refuses (rc=5) when the local graph already matches the shipped one —
#      dry-run and non-dry-run alike.
#   3. Refuses (rc=3) when graphify-out/graph.json is tracked but missing
#      from disk.
#   4. A repo that never tracked graphify-out/graph.json runs graph-cadence.sh (the
#      graph publishes to the graph-data branch): --dry-run prints the command and
#      runs nothing, a real run returns the cadence's rc.
#   5. Refuses (rc=6) when the working tree has uncommitted changes outside
#      graphify-out/{graph.json,GRAPH_REPORT.md}.
#   6. Happy path: pushes a real commit to the local bare origin (content
#      verified), routes to `gh pr create`, commit body carries the
#      `Security reviewed: ad-hoc` attestation, and the operator's original
#      branch is restored afterward.
#   7. Refresh path: an already-open PR (per FAKE_GH_PR_LIST) routes to
#      `gh pr edit` instead of `gh pr create`.
#   8. Unknown flag exits 1 (usage error).
#   9. A pr-create failure after a successful push exits 9 (distinct partial-
#      success rc, NOT 0): the branch IS on the bare
#      origin even though the command as a whole did not succeed.
#  10. Refuses (rc=10) when graphify-out/manifest.json (refresh-graph-map.sh's
#      transaction-complete marker) is missing.
#  11. Refuses (rc=11) when GRAPH_REPORT.md is missing though graph.json +
#      manifest.json are present: the
#      report is required, never optional (there is no have_report=no path).
#  12. --base passthrough: publishing against a non-default base branch
#      actually diffs/branches off THAT ref, not main.
#  13. A repo dirname with spaces sanitizes into a valid branch-name slug
#      instead of failing checkout with a confusing rc=8.
#  14. Interleaved publisher: a concurrent publish landing on the SAME target
#      branch between the recorded remote OID and our push is DETECTED and
#      REJECTED (rc=8), never silently overwritten.
KP=HIMMEL
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUBLISH="$SCRIPT_DIR/graph-publish.sh"

unset GRAPH_PUBLISH_TICKET

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317  # invoked via trap; body reachable through it
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- <<<"$haystack" "$needle"; then
        pass "$name"
    else
        fail "$name" "needle '$needle' missing from haystack"
    fi
}

assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- <<<"$haystack" "$needle"; then
        fail "$name" "needle '$needle' unexpectedly present"
    else
        pass "$name"
    fi
}

assert_eq() {
    local name="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        pass "$name"
    else
        fail "$name" "expected='$expected' actual='$actual'"
    fi
}

TMP_ROOT=$(mktemp -d)
if command -v cygpath >/dev/null 2>&1; then
    TMP_ROOT=$(cygpath -m "$TMP_ROOT")
fi
echo "test: TMP_ROOT=$TMP_ROOT"

FAKE_GH="$TMP_ROOT/gh-fake.sh"
cat >"$FAKE_GH" <<'FAKEGH'
#!/usr/bin/env bash
echo "gh $*" >> "$FAKE_GH_LOG"
case "$1" in
    pr)
        case "$2" in
            list)
                printf '%s\n' "${FAKE_GH_PR_LIST:-}"
                exit 0
                ;;
            create)
                if [ "${FAKE_GH_FAIL:-}" = "create" ]; then
                    echo "fake gh: pr create failure" >&2
                    exit 1
                fi
                echo "https://github.com/test/test/pull/42"
                exit 0
                ;;
            edit)
                if [ "${FAKE_GH_FAIL:-}" = "edit" ]; then
                    echo "fake gh: pr edit failure" >&2
                    exit 1
                fi
                exit 0
                ;;
        esac
        ;;
esac
exit 0
FAKEGH
chmod +x "$FAKE_GH"
export FAKE_GH_LOG="$TMP_ROOT/gh.log"
: > "$FAKE_GH_LOG"

seed_repo() {
    local repo="$1" bare="$2" with_report="${3:-yes}"
    git init -q --bare "$bare" >/dev/null 2>&1
    git init -q --initial-branch=main "$repo" 2>/dev/null || git init -q "$repo"
    (
        cd "$repo"
        git config user.email t@test.com
        git config user.name test
        git symbolic-ref HEAD refs/heads/main 2>/dev/null || true
        mkdir -p graphify-out
        printf 'graphify-out/*\n!graphify-out/graph.json\n!graphify-out/GRAPH_REPORT.md\n' > .gitignore
        echo '{"nodes":[],"v":1}' > graphify-out/graph.json
        if [ "$with_report" = "yes" ]; then
            echo '# GRAPH_REPORT v1' > graphify-out/GRAPH_REPORT.md
        fi
        echo "readme" > README.md
        git -c user.email=t@test.com -c user.name=test add -A
        git -c user.email=t@test.com -c user.name=test commit -q -m "chore: seed"
        git branch -m main 2>/dev/null || true
        git remote add origin "$bare"
        git push -q origin main
        echo '{}' > graphify-out/manifest.json
    )
}

echo "TEST: --dry-run on a real diff announces intent and makes no mutating calls"
REPO="$TMP_ROOT/t1-repo"; BARE="$TMP_ROOT/t1-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json )
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "dry-run rc=0" "0" "$rc"
assert_contains  "dry-run announces publish intent" "would publish" "$out"
branch_after=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)
assert_eq        "dry-run leaves branch unchanged" "main" "$branch_after"
assert_eq        "dry-run makes no gh calls" "" "$(cat "$FAKE_GH_LOG")"
remote_sha=$(git -C "$REPO" rev-parse --verify --quiet "origin/main:graphify-out/graph.json" || echo MISSING)
work_sha=$(git -C "$REPO" hash-object graphify-out/graph.json)
if [ "$remote_sha" != "$work_sha" ]; then pass "dry-run did not push the change"; else fail "dry-run did not push the change" "remote already matches work tree"; fi

echo "TEST: --dry-run refuses (rc=5) when local graph already matches shipped"
REPO="$TMP_ROOT/t2-repo"; BARE="$TMP_ROOT/t2-origin.git"
seed_repo "$REPO" "$BARE"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "nothing-to-publish rc=5" "5" "$rc"
assert_contains  "nothing-to-publish message" "nothing to publish" "$out"

echo "TEST: refuses (rc=3) when graphify-out/graph.json is missing from disk"
REPO="$TMP_ROOT/t3-repo"; BARE="$TMP_ROOT/t3-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && rm -f graphify-out/graph.json )
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "missing-graph rc=3" "3" "$rc"
assert_contains  "missing-graph message" "no local" "$out"

echo "TEST: a repo that never tracked graphify-out/graph.json runs graph-cadence.sh (graph-data publish) instead of refusing"
REPO="$TMP_ROOT/t4-repo"; BARE="$TMP_ROOT/t4-origin.git"
git init -q --bare "$BARE" >/dev/null 2>&1
git init -q --initial-branch=main "$REPO" 2>/dev/null || git init -q "$REPO"
(
    cd "$REPO"
    git symbolic-ref HEAD refs/heads/main 2>/dev/null || true
    echo "readme" > README.md
    git -c user.email=t@test.com -c user.name=test add README.md
    git -c user.email=t@test.com -c user.name=test commit -q -m "chore: seed, no graph"
    git branch -m main 2>/dev/null || true
    git remote add origin "$BARE"
    git push -q origin main
)
FAKE_CADENCE="$TMP_ROOT/t4-cadence-fake.sh"; CADENCE_LOG="$TMP_ROOT/t4-cadence.log"
cat > "$FAKE_CADENCE" <<FAKECAD
#!/usr/bin/env bash
echo "cadence-call: \$*" >> "$CADENCE_LOG"
exit "\${FAKE_CADENCE_RC:-0}"
FAKECAD
chmod +x "$FAKE_CADENCE"
: > "$CADENCE_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" GRAPH_PUBLISH_CADENCE="$FAKE_CADENCE" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "untracked-graph --dry-run rc=0" "0" "$rc"
assert_contains  "untracked-graph message says the graph publishes to graph-data" "publishes to the graph-data branch" "$out"
assert_contains  "untracked-graph --dry-run prints the command it would run" "bash $FAKE_CADENCE" "$out"
assert_eq        "untracked-graph --dry-run runs nothing" "" "$(cat "$CADENCE_LOG")" # read-sink-ok: test-local scratch log under the suite temp dir
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" GRAPH_PUBLISH_CADENCE="$FAKE_CADENCE" bash "$PUBLISH" 2>&1) || rc=$?
assert_eq        "untracked-graph rc=0 (the cadence's rc)" "0" "$rc"
assert_eq        "untracked-graph runs graph-cadence once with no arguments" "cadence-call: " "$(cat "$CADENCE_LOG")" # read-sink-ok: test-local scratch log under the suite temp dir
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" GRAPH_PUBLISH_CADENCE="$FAKE_CADENCE" FAKE_CADENCE_RC=3 bash "$PUBLISH" 2>&1) || rc=$?
assert_eq        "untracked-graph returns the cadence's non-zero rc" "3" "$rc"

echo "TEST: refuses (rc=10) when graphify-out/manifest.json (transaction marker) is missing"
REPO="$TMP_ROOT/t4b-repo"; BARE="$TMP_ROOT/t4b-origin.git"
seed_repo "$REPO" "$BARE"
(
    cd "$REPO"
    rm -f graphify-out/manifest.json
    echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json
)
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "missing-manifest rc=10" "10" "$rc"
assert_contains  "missing-manifest message" "transaction marker is absent" "$out"

echo "TEST: refuses (rc=6) on uncommitted changes outside graphify-out/*"
REPO="$TMP_ROOT/t5-repo"; BARE="$TMP_ROOT/t5-origin.git"
seed_repo "$REPO" "$BARE"
(
    cd "$REPO"
    echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json
    echo "unrelated edit" >> README.md
)
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "dirty-elsewhere rc=6" "6" "$rc"
assert_contains  "dirty-elsewhere message" "outside graphify-out" "$out"
assert_contains  "dirty-elsewhere names README.md" "README.md" "$out"

echo "TEST: happy path pushes a real commit and routes to gh pr create"
REPO="$TMP_ROOT/t6-repo"; BARE="$TMP_ROOT/t6-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json )
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" FAKE_GH_PR_LIST="" bash "$PUBLISH" --no-fetch 2>&1) || rc=$?
assert_eq        "happy-path rc=0" "0" "$rc"
log=$(cat "$FAKE_GH_LOG")
assert_contains  "log has 'pr create'" "pr create" "$log"
branch_after=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)
assert_eq        "operator branch restored to main" "main" "$branch_after"
pushed_content=$(git -C "$BARE" show "refs/heads/chore/graph-publish-t6-repo:graphify-out/graph.json")
assert_contains  "bare origin received the new content" '"id":1' "$pushed_content"
commit_body=$(git -C "$BARE" log -1 --format='%B' refs/heads/chore/graph-publish-t6-repo)
assert_contains  "commit carries Security reviewed trailer" "Security reviewed: ad-hoc" "$commit_body"
assert_contains  "GP1 commit carries the Generated-by trailer" "Generated-by: scripts/graphify/graph-publish.sh" "$commit_body"
assert_contains  "commit subject is conventional" "chore(graphify): [${KP}-2095] publish refreshed t6-repo graph" "$commit_body"
assert_contains  "commit subject carries a ticket ID" "${KP}-2095" "$commit_body"
assert_contains  "gh pr create log carries the ticket ID (in the --title arg)" "${KP}-2095" "$log"
assert_contains  "PR body declares the machine-generated review class" "not CodeRabbit-reviewable" "$log"
assert_contains  "PR body says the class is read from the diff shape" "from that diff shape" "$log"
assert_not_contains "graph-publish never emits a CodeRabbit trigger phrase" "@coderabbitai" "$log"
assert_not_contains "graph-publish posts no comment on open" "pr comment" "$log"

echo "TEST: refresh path routes to gh pr edit when a PR is already open"
REPO="$TMP_ROOT/t7-repo"; BARE="$TMP_ROOT/t7-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json )
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" FAKE_GH_PR_LIST="42" bash "$PUBLISH" --no-fetch 2>&1) || rc=$?
assert_eq        "refresh-path rc=0" "0" "$rc"
log=$(cat "$FAKE_GH_LOG")
assert_contains  "log has 'pr edit 42'" "pr edit 42" "$log"
assert_not_contains "log has no 'pr create'" "pr create" "$log"

echo "TEST: pr-create failure after a successful push exits 9 (branch still pushed)"
REPO="$TMP_ROOT/t9-repo"; BARE="$TMP_ROOT/t9-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json )
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" FAKE_GH_PR_LIST="" FAKE_GH_FAIL="create" bash "$PUBLISH" --no-fetch 2>&1) || rc=$?
assert_eq        "pr-create-failure rc=9" "9" "$rc"
assert_contains  "pr-create-failure message names the branch as still pushed" "still pushed" "$out"
pushed_content=$(git -C "$BARE" show "refs/heads/chore/graph-publish-t9-repo:graphify-out/graph.json" 2>/dev/null || echo MISSING)
assert_contains  "branch landed on bare origin despite PR failure" '"id":1' "$pushed_content"

echo "TEST: refuses (rc=11) when GRAPH_REPORT.md is missing though graph.json+manifest.json are present"
REPO="$TMP_ROOT/t10-repo"; BARE="$TMP_ROOT/t10-origin.git"
seed_repo "$REPO" "$BARE" no
(
    cd "$REPO"
    echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json
)
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch 2>&1) || rc=$?
assert_eq        "missing-report rc=11" "11" "$rc"
assert_contains  "missing-report message" "GRAPH_REPORT.md is missing" "$out"

echo "TEST: --base passthrough diffs/branches off the given ref, not main"
REPO="$TMP_ROOT/t11-repo"; BARE="$TMP_ROOT/t11-origin.git"
seed_repo "$REPO" "$BARE"
(
    cd "$REPO"
    git branch develop
    git push -q origin develop
    git checkout -q develop
    echo '{"nodes":[{"id":"local-uncommitted"}],"v":2}' > graphify-out/graph.json
)
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --dry-run --no-fetch --base develop 2>&1) || rc=$?
git -C "$REPO" checkout -q main
assert_eq        "base-passthrough rc=0 (something to publish against develop)" "0" "$rc"
assert_contains  "base-passthrough dry-run names develop" "against origin/develop" "$out"

echo "TEST: corpus dirname with spaces sanitizes into a valid branch-name slug"
REPO="$TMP_ROOT/t12 space repo"; BARE="$TMP_ROOT/t12-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":1}],"v":2}' > graphify-out/graph.json )
: > "$FAKE_GH_LOG"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" FAKE_GH_PR_LIST="" bash "$PUBLISH" --no-fetch 2>&1) || rc=$?
assert_eq        "spaced-corpus rc=0 (no confusing checkout failure)" "0" "$rc"
branch_after=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)
assert_eq        "spaced-corpus: operator branch restored to main" "main" "$branch_after"
sanitized_branch=$(git -C "$BARE" branch --list 'chore/graph-publish-*' --format='%(refname:short)')
case "$sanitized_branch" in
    *" "*) fail "spaced-corpus branch name has no spaces" "got: $sanitized_branch" ;;
    chore/graph-publish-*) pass "spaced-corpus branch name has no spaces" ;;
    *) fail "spaced-corpus branch name has no spaces" "unexpected branch: $sanitized_branch" ;;
esac

echo "TEST: an interleaved concurrent publisher is detected and rejected (rc=8), not overwritten"
REPO="$TMP_ROOT/t13-repo"; BARE="$TMP_ROOT/t13-origin.git"
seed_repo "$REPO" "$BARE"
( cd "$REPO" && echo '{"nodes":[{"id":"ours"}],"v":2}' > graphify-out/graph.json )
RACE_CLONE="$TMP_ROOT/t13-race-clone"
RACE_BRANCH="chore/graph-publish-t13-repo"
RACE_HOOK_FILE="$TMP_ROOT/t13-race-hook.sh"
cat > "$RACE_HOOK_FILE" <<RACE_EOF
#!/usr/bin/env bash
set -e
rm -rf '$RACE_CLONE'
git clone -q -b main '$BARE' '$RACE_CLONE'
cd '$RACE_CLONE'
git -c user.email=race@test.com -c user.name=race checkout -q -b '$RACE_BRANCH'
echo '{"nodes":[{"id":"concurrent-publisher"}]}' > graphify-out/graph.json
git -c user.email=race@test.com -c user.name=race commit -q -am 'chore: concurrent publisher landed first'
git push -q origin '$RACE_BRANCH'
RACE_EOF
chmod +x "$RACE_HOOK_FILE"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" GRAPH_PUBLISH_TEST_RACE_HOOK="$RACE_HOOK_FILE" bash "$PUBLISH" --no-fetch 2>&1) || rc=$?
assert_eq        "interleaved-publisher rc=8 (rejected, not overwritten)" "8" "$rc"
assert_contains  "interleaved-publisher message names the collision" "moved on origin" "$out"
remote_content=$(git -C "$BARE" show "refs/heads/${RACE_BRANCH}:graphify-out/graph.json")
assert_contains  "concurrent publisher's commit survives on origin" "concurrent-publisher" "$remote_content"
if grep -qF '"ours"' <<<"$remote_content"; then
    fail "our stale commit did NOT overwrite the concurrent publisher's" "found 'ours' in remote content"
else
    pass "our stale commit did NOT overwrite the concurrent publisher's"
fi

echo "TEST: unknown flag exits 1"
REPO="$TMP_ROOT/t8-repo"; BARE="$TMP_ROOT/t8-origin.git"
seed_repo "$REPO" "$BARE"
rc=0
out=$(cd "$REPO" && FORGE=github GH_CMD="$FAKE_GH" bash "$PUBLISH" --bogus-flag 2>&1) || rc=$?
assert_eq        "usage-error rc=1" "1" "$rc"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then
    exit 1
fi
exit 0
