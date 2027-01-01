#!/usr/bin/env bash
# Live smoke test for the himmel bitbucket CLI (spec §8).
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
live-smoke.sh — manual live write-path smoke test for the himmel Bitbucket CLI.

WARNING: Creates, commits to, merges a PR in, and DELETES a live Bitbucket
repository (<BITBUCKET_SMOKE_WS>/forge-smoke) against api.bitbucket.org. Not
run in CI; run manually only against a throwaway test workspace.

Usage:
  BITBUCKET_SMOKE_WS=<workspace> bash scripts/bitbucket/tests/live-smoke.sh

Environment:
  BITBUCKET_SMOKE_WS    Target Bitbucket test workspace. If unset, prints SKIP
                        and exits 0 without touching Bitbucket.
  BITBUCKET_EMAIL       Bitbucket account email (env, or repo-root .env if empty; required).
  BITBUCKET_API_TOKEN   Bitbucket API token (env, or repo-root .env only when
                        BITBUCKET_EMAIL is empty; required).

Behaviour:
  Tries to delete a leftover <ws>/forge-smoke repo, creates a private throwaway repo,
  seeds main + feat/smoke commits, runs CLI `repo view`, `pr create`, `pr merge
  --squash --delete-branch`, and `pr list --state MERGED`, and attempts to
  delete the repo in an EXIT trap (delete errors are ignored, so the repo can
  stay even when exit is 0).

Exit codes:
  0         all smoke checks passed, or skipped (BITBUCKET_SMOKE_WS unset)
  non-zero  missing credentials or one or more smoke checks failed
EOF
        exit 0 ;;
esac

WS="${BITBUCKET_SMOKE_WS:-}"
SLUG="forge-smoke"
API="https://api.bitbucket.org/2.0"

if [ -z "$WS" ]; then
    echo "SKIP: set BITBUCKET_SMOKE_WS=<workspace> to run the live smoke." >&2
    exit 0
fi

ROOT="$(cd "$(dirname "$(git rev-parse --git-common-dir)")" && pwd)"
if [ -z "${BITBUCKET_EMAIL:-}" ] && [ -f "$ROOT/.env" ]; then
    set -a
    # shellcheck disable=SC1091  # .env is runtime/gitignored, not analyzable
    . "$ROOT/.env"
    set +a
fi
: "${BITBUCKET_EMAIL:?set BITBUCKET_EMAIL}" "${BITBUCKET_API_TOKEN:?set BITBUCKET_API_TOKEN}"

AUTH="$BITBUCKET_EMAIL:$BITBUCKET_API_TOKEN"
CLI="node $(git rev-parse --show-toplevel)/scripts/bitbucket/dist/index.js"
export BITBUCKET_WORKSPACE="$WS" BITBUCKET_REPO_SLUG="$SLUG"

PASS=0; FAIL=0
ok()  { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }

# shellcheck disable=SC2329,SC2317  # invoked via the EXIT trap
teardown() {
    echo "teardown: deleting $WS/$SLUG"
    curl -s -o /dev/null -w "  delete repo → %{http_code}\n" -X DELETE -u "$AUTH" "$API/repositories/$WS/$SLUG" || true
}
trap teardown EXIT

echo "smoke: creating throwaway repo $WS/$SLUG"
curl -s -o /dev/null -X DELETE -u "$AUTH" "$API/repositories/$WS/$SLUG" || true
for _ in $(seq 1 15); do
    gone=$(curl -s -o /dev/null -w "%{http_code}" -u "$AUTH" "$API/repositories/$WS/$SLUG")
    [ "$gone" = "404" ] && break
    sleep 2
done
code=$(curl -s -o /dev/null -w "%{http_code}" -X POST -u "$AUTH" \
    -H "Content-Type: application/json" \
    -d '{"scm":"git","is_private":true}' "$API/repositories/$WS/$SLUG")
case "$code" in 200|201) ok "repo create ($code)";; *) bad "repo create" "HTTP $code"; exit 1;; esac

echo "smoke: seeding main + feat/smoke commits via the src API"
curl -s -o /dev/null -u "$AUTH" -F "README.md=smoke base" -F "message=init" -F "branch=main" \
    "$API/repositories/$WS/$SLUG/src"
MAIN_HASH=$(curl -s -u "$AUTH" "$API/repositories/$WS/$SLUG/refs/branches/main" \
    | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{process.stdout.write((JSON.parse(s).target||{}).hash||"")})')
curl -s -o /dev/null -u "$AUTH" -F "feature.txt=smoke feature" -F "message=feat" \
    -F "branch=feat/smoke" -F "parents=$MAIN_HASH" "$API/repositories/$WS/$SLUG/src"
ok "seeded commits (main=$MAIN_HASH)"

echo "smoke: CLI repo view"
if $CLI repo view; then ok "repo view"; else bad "repo view"; fi

echo "smoke: CLI pr create feat/smoke → main"
PR_JSON=$($CLI pr create --title "smoke PR" --body "live smoke" --source feat/smoke --destination main)
echo "$PR_JSON"
PR_ID=$(printf '%s' "$PR_JSON" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{process.stdout.write(String(JSON.parse(s).id))})')
if [ -n "$PR_ID" ]; then ok "pr create (id=$PR_ID)"; else bad "pr create"; exit 1; fi

echo "smoke: CLI pr merge $PR_ID"
MERGE_JSON=$($CLI pr merge "$PR_ID" --squash --delete-branch); echo "$MERGE_JSON"
if printf '%s' "$MERGE_JSON" | grep -q MERGED; then ok "pr merge → MERGED"; else bad "pr merge" "$MERGE_JSON"; fi

echo "smoke: CLI pr list --state MERGED"
LIST_JSON=$($CLI pr list --state MERGED)
if grep -q "\"id\": $PR_ID" <<<"$LIST_JSON"; then
    ok "pr list merged contains #$PR_ID"
else
    bad "pr list merged" "$LIST_JSON"
fi

echo
echo "smoke summary: $PASS passed, $FAIL failed"
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
