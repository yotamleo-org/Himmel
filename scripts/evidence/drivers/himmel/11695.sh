#!/usr/bin/env bash
# evidence: with a routing table whose spare mark is cleared and a usage reading of spare Fable allowance, the first two design asks of six hours move to Fable and the third stays on Opus (the cap); the shipped table, its marks pending, still answers Opus.
# not-shown: the bank probe (a fixture stand-in for bun answers that the Fable bank is funded, as the sandbox has no bun) and a real station usage cache
# not-shown: the dispatch check, the launcher and the closing proof (later slices), clearing the three marks (a ruling), and the hard-call and trust-path rows
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for t in jq node sha256sum; do command -v "$t" >/dev/null 2>&1 || fail "$t is not on PATH"; done

w="$(mktemp -d "${TMPDIR:?}/ev-spare.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || fail "fixture folders"

now=$(date +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
printf '{"oauthAccount":{"accountUuid":"fixture-account-0001"}}\n' >"$w/account.json"
acct=$(printf '%s' "fixture-account-0001" | sha256sum | cut -c1-16)
printf '{"account":"%s","primaries_refreshed_at":%s,"five_hour":{"utilization":10,"resets_at":"%s"},"seven_day":{"utilization":20,"resets_at":"%s"},"model_scoped":[{"display_name":"Fable","utilization":10,"resets_at":"%s"}]}\n' \
    "$acct" "$now" "$(iso $((now + 10000)))" "$(iso $((now + 86400)))" "$(iso $((now + 86400)))" >"$w/cache.json"
: >"$w/usage-ledger.jsonl"
for h in 9 8 7 6 5 4 3 2 1; do
    printf '{"ts":"%s","account":"%s","seven_day":"19","fable_used":"9","age":"5"}\n' "$(iso $((now - h * 3600)))" "$acct" >>"$w/usage-ledger.jsonl"
done
printf '#!/bin/sh\nprintf "fable funded measured fixture used=20 free=80\\n"\n' >"$w/bin/bun"
chmod +x "$w/bin/bun"
jq 'del(.rows[] | select(.id == "W5") | .pending.when_spare)' scripts/lanes/routing-table.json >"$w/cleared-table.json" || fail "cleared table fixture"

export HOME="$w/home" CLAUDE_ACCOUNT_CONFIG="$w/account.json" CADENCE_USAGE_CACHE="$w/cache.json" CLAUDE_USAGE_CACHE="$w/cache.json" CADENCE_USAGE_LEDGER="$w/usage-ledger.jsonl" CADENCE_USAGE_SKIP_REFRESH="1"
export PATH="$w/bin:$PATH"

echo "the usage reading, from the real preflight on the fixture cache"
reading="$(bash scripts/lib/usage-preflight.sh --fable-spare 2>&1 | head -n 1)"
printf '> %s\n' "$(printf '%s' "$reading" | sed -E 's/^(bank-preflight: fable_spare=[a-z]+).*/\1/')"

ask() {
    HIMMEL_ROUTE_TABLE="$3" HIMMEL_ROUTE_LEDGER="$2" node scripts/lanes/route.mjs ask --kind design --ticket "$1" --leg proof 2>&1 |
        jq -r '"\(.rule) \(.class) \(.model) lane=\(.lane)"'
}
fable="W5 top claude-fable-5-2 lane=fable"
opus="W5 deep claude-opus-5-5 lane=opus"
bad=""

echo "cleared-mark table, three design asks inside six hours (cap 2)"
for n in 1 2 3; do
    got="$(ask "HIMMEL-$n" "$w/cleared.jsonl" "$w/cleared-table.json")"
    echo "> ask $n: $got"
    if [ "$n" -lt 3 ]; then want="$fable"; else want="$opus"; fi
    [ "$got" = "$want" ] || bad="$bad [ask-$n-wrong]"
done

echo "shipped table, marks pending"
got="$(ask "HIMMEL-$((n + 1))" "$w/shipped.jsonl" scripts/lanes/routing-table.json)"
echo "> ask: $got"
[ "$got" = "$opus" ] || bad="$bad [shipped-table-moved]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
