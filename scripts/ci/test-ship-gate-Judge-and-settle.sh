#!/usr/bin/env bash
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
cd "$root" || exit 1
. "$root/scripts/lib/fixture-tempdir.sh" || exit 1
tmp=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$tmp"' EXIT
export PATH="$tmp:$PATH" HOME="$tmp" HIMMEL_QUOTA_DIR="$tmp/quota" GH_BUDGET_PREFLIGHT=0
unset CR_APP CR_PROFILE CODERABBIT AUTHOR PAGED DECISION CHECK_CI_MAX_WAIT CHECK_CI_SETTLE CHECK_CI_CODERABBIT_ADVISORY

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    'pr view') printf 'https://github.com/example/test/pull/42\t%s\t%s\tmain\n' "${DECISION:-APPROVED}" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;
    'api graphql')
        author='{"__typename":"Bot","databaseId":136622811}'
        case " $* " in
            *' c=next '*) author='{"__typename":"User","login":"coderabbitai"}' ;;
            *) author=${AUTHOR:-$author} ;;
        esac
        case "$*" in *'comments(first:1)'*'... on Bot{databaseId}'*) ;; *) author=null ;; esac
        next=false cursor=null
        if [[ ${PAGED:-0} = 1 && " $* " != *' c=next '* ]]; then next=true cursor='"next"'; fi
        printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[{"isResolved":false,"comments":{"nodes":[{"author":%s}]}}],"pageInfo":{"hasNextPage":%s,"endCursor":%s}}}}}}\n' "$author" "$next" "$cursor" | jq -r "${!#}"
        ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$tmp/gh" || exit 1
mkdir "$tmp/project" && fixture_enter_git_init_dir "$tmp/project" && git init -q || exit 1
fails=0
expect() {
    local want=$1 label=$2 msg=$3 rc=0
    shift 3
    bash "$root/scripts/check-ci.sh" 42 --threads-only "$@" >"$tmp/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ] && grep -Fq "$msg" "$tmp/out"; then
        printf 'ok %s\n' "$label"
    else
        printf 'FAIL %s (got %s, expected %s and "%s")\n' "$label" "$rc" "$want" "$msg"
        head -3 "$tmp/out"
        fails=$((fails + 1))
    fi
}

expect 3 'strict default, five-second budget' '1 unresolved review thread' --max-wait 5
expect 64 'settle exceeds four-second budget' 'below --settle (5s)' --max-wait 4
expect 64 'explicit longer settle' 'below --settle (30s)' --settle 30 --max-wait 5
expect 0 'bot thread via flag' '1 advisory CodeRabbit' --coderabbit-advisory
CHECK_CI_CODERABBIT_ADVISORY=1 expect 0 'bot thread via environment' '1 advisory CodeRabbit'
PAGED=1 expect 3 'human on second page' '1 unresolved review thread' --coderabbit-advisory
AUTHOR='{"__typename":"Bot","databaseId":999}' expect 3 'unrelated bot' '1 unresolved review thread' --coderabbit-advisory
AUTHOR=null expect 3 'unknown author' '1 unresolved review thread' --coderabbit-advisory
DECISION=CHANGES_REQUESTED expect 3 'requested changes' 'a review requests changes' --coderabbit-advisory

cd "$root" || exit 1
patterns=$(grep -Ev '^(#|$)' "$root/scripts/ci/ci-trust-paths.txt") || exit 1
entries=$(git grep -h 'scripts/ci/' -- '.github/workflows/*.yml' '.github/workflows/*.yaml' |
    sed '/^[[:space:]]*#/d' | grep -oE 'scripts/ci/[[:alnum:]_./-]*[[:alnum:]_-]' | sort -u) || exit 1
while IFS= read -r path; do
    [ -f "$path" ] || { echo "FAIL missing workflow entry $path"; exit 1; }
    if ! grep -Eq "$patterns" <<<"$path"; then echo "FAIL workflow entry outside trust list $path"; fails=$((fails + 1)); fi
done <<<"$entries"
for path in CLAUDE.md AGENTS.md CODEOWNERS scripts/ci/ci-trust-paths.txt scripts/trust/wire-trust-hooks.mjs scripts/jira/src/release/engine-core.ts \
    scripts/lib/llm-backend.sh scripts/lib/worktree-inuse.sh scripts/lib/unchecked-mktemp.sh scripts/lib/afk-sudo-request scripts/lib/test-run-guard scripts/lib/fixtures/anything.txt scripts/harnesses/harness.schema.json; do
    if ! grep -Eq "$patterns" <<<"$path"; then echo "FAIL missing trust path $path"; fails=$((fails + 1)); fi
done
for path in scripts/lib/test-cadence-format.sh scripts/ci/README.md scripts/eval/lib/test-wilson.sh scripts/hooks/test-auto-arm-on-cap.sh scripts/guardrails/test-egress-matrix.mjs \
    scripts/lib/api-roles.test.mjs scripts/api-lane/judge-call.test.mjs; do
    if grep -Eq "$patterns" <<<"$path"; then echo "FAIL ordinary path matched $path"; fails=$((fails + 1)); fi
done
exit "$((fails != 0))"
