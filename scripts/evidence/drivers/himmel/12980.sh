#!/usr/bin/env bash
# evidence: the GraphQL scan gate (gh-quota.sh) and the budget wait (gh-graphql-budget.sh) pause under one floor, 200, and the core scan gate pauses under 500.
# verify: fix
# mutate: scripts/lib/gh-quota.sh:89
# not-shown: a real GitHub rate limit (gh is a stub), the env overrides of the floor, and the floors callers outside these libraries still write themselves, 300 in check-ci and 200 in chief-wait (https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/lib"
w="$(mktemp -d "${TMPDIR:?}/ev-12980.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/root" || fail "no scratch directory"
: > "$w/root/.env"
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Limit: 5000\r\nX-Ratelimit-Remaining: %s\r\nX-Ratelimit-Reset: %s\r\n\r\n{}\n' "$STUB_REM" "$(($(date +%s) + 1800))"
STUB
chmod +x "$w/bin/gh" || fail "cannot chmod the gh stub"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm himmel_github_token_vm2 CREDENTIALS_DIRECTORY GHQ_SCAN_FLOOR GH_BUDGET_FLOOR GH_BUDGET_PREFLIGHT GHQ_GH_CMD

answer() {
    rm -rf "$w/q"
    PATH="$w/bin:$PATH" STUB_REM="$2" HIMMEL_QUOTA_DIR="$w/q" GH_READ_ENV_ROOT="$w/root" HIMMEL_SECRETS_KEYRING=off \
        bash -c '
            . "$1/gh-graphql-budget.sh"; . "$1/gh-quota.sh"
            ghq_scan_gate main "$2" evidence >/dev/null; printf "scan=%s" "$?"
            [ "$2" = core ] && exit 0
            ghb_wait_for_budget 0 true >/dev/null 2>&1; printf " waited=%s" "$GHB_WAITED"
        ' _ "$lib" "$1"
}

bad=""
row() {
    local got
    got="$(answer "$1" "$2")"
    echo "$1 remaining $2: $got (want $3)"
    [ "$got" = "$3" ] || bad="$bad $1-$2"
}
row graphql 199 "scan=75 waited=1"
row graphql 200 "scan=0 waited=0"
row graphql 201 "scan=0 waited=0"
row core 499 "scan=75"
row core 500 "scan=0"
row core 501 "scan=0"

[ -z "$bad" ] || fail "wrong answer at$bad"
echo "EVIDENCE-CLAIM holds"
