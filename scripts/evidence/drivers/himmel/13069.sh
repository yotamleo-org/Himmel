#!/usr/bin/env bash
# evidence: with GH_BUDGET_FLOOR set, the tick's quota field lists a GraphQL bucket exactly when the scan gate pauses on it, and a low read token beside a healthy main does not count as quota back.
# verify: fix
# mutate: scripts/lib/gh-quota.sh::ghq_low() {::+3
# not-shown: a real GitHub rate limit (gh is a stub and quota.tsv is written here), a whole tick or waiter run (both are Linux-only, so their quota sections run alone), and the waits in check-ci, the thread recorder and the eval scripts (their own suites cover them) (https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13069.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/root" "$w/q" || fail "no scratch directory"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm himmel_github_token_vm2 GHQ_SCAN_FLOOR GH_BUDGET_FLOOR GH_BUDGET_PREFLIGHT
export HIMMEL_QUOTA_DIR="$w/q" GH_READ_ENV_ROOT="$w/root" GHQ_GH_CMD=false

seed() {
    local now r tok rem
    now="$(date +%s)"
    for r in "$@"; do
        tok="${r%%:*}"; rem="${r#*:}"
        printf '%s\tgraphql\t%s\t5000\t%s\t%s\tok\n' "$tok" "$rem" "$((now + 1800))" "$now"
    done > "$w/q/quota.tsv"
}

tick_and_gate() {
    seed "main:$2"
    GH_BUDGET_FLOOR="$1" bash -c '
        . "$1/scripts/lib/gh-quota.sh"
        ghq_scan_gate main graphql evidence >/dev/null; printf "gate=%s" "$?"
        HERE="$1/scripts/handover/chief-kit" tick_deadline=999999 quota_items=unread
        eval "$(sed -n "/^quota_items=\"\"\$/,/^from_docs=\"\"\$/p" "$HERE/tick.sh")"
        printf " tick=%s" "${quota_items%%:*}"
    ' _ "$repo"
}

back() {
    seed "$@"
    bash -c '
        . "$1/scripts/lib/gh-quota.sh"
        eval "$(sed -n "/^quota_field() {/,/^}/p; /^quota_back() {/,/^}/p" "$1/scripts/handover/chief-kit/chief-wait.sh")"
        if quota_back "$(printf "buckets=graphql\nroutes=main,read\n")" 1000; then printf back; else printf out; fi
    ' _ "$repo"
}

bad=""
row() {
    echo "$1: $2 (want $3)"
    [ "$2" = "$3" ] || bad="$bad [$1]"
}
row "floor 1000, 700 left" "$(tick_and_gate 1000 700)" "gate=75 tick=main.graphql"
row "floor 1000, 1000 left" "$(tick_and_gate 1000 1000)" "gate=0 tick="
row "floor 300, 400 left" "$(tick_and_gate 300 400)" "gate=0 tick="
row "floor 300, 299 left" "$(tick_and_gate 300 299)" "gate=75 tick=main.graphql"
row "read 300, main 4000" "$(back read:300 main:4000)" "out"
row "read 4000, main 300" "$(back read:4000 main:300)" "back"

[ -z "$bad" ] || fail "wrong answer at$bad"
echo "EVIDENCE-CLAIM holds"
