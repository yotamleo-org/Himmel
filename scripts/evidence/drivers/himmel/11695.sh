#!/usr/bin/env bash
# evidence: with a routing table whose spare mark is cleared and a usage reading of spare Fable allowance, the first two design asks of six hours move to Fable and the third stays on Opus (the cap); the shipped table, its marks pending, still answers Opus; and a session whose calls span a login switch in the verdict ledger gets one phase-cost row per login, which the cost page's Fable-by-login builder exists to read.
# not-shown: the bank probe (a fixture stand-in for bun answers that the Fable bank is funded, as the sandbox has no bun) and a real station usage cache
# not-shown: the dispatch check, the launcher and the closing proof (later slices), clearing the three marks (a ruling), the hard-call and trust-path rows, the Cost page running (bun is absent in the sandbox, so the Fable-by-login builder is checked in the source and its figures by cost.test.ts), and the telemetry store's rollup of split rows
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

echo "a session that spans a login switch, phase-cost rows from the real collector"
login_a=$(printf '%s' "fixture-login-a" | sha256sum | cut -c1-16)
login_b=$(printf '%s' "fixture-login-b" | sha256sum | cut -c1-16)
mkdir -p "$w/projects/slug" || fail "fixture projects folder"
sid="44444444-4444-4444-8444-444444444444"
{
    printf '{"type":"custom-title","customTitle":"ACME-9990-N1-switch","sessionId":"%s"}\n' "$sid"
    for at in 10:00:00 10:00:02 10:00:06; do
        jq -nc --arg s "$sid" --arg ts "2026-11-04T$at.000Z" --arg id "m$at" \
            '{type:"assistant",sessionId:$s,timestamp:$ts,requestId:("req_"+$id),message:{id:$id,model:"claude-opus-5-5",content:[{type:"text",text:"x"}],usage:{input_tokens:10,output_tokens:1,cache_read_input_tokens:100,cache_creation_input_tokens:0,cache_creation:{ephemeral_5m_input_tokens:0,ephemeral_1h_input_tokens:0}}}}'
    done
} >"$w/projects/slug/$sid.jsonl"
printf '{"ts":"2026-11-04T09:00:00Z","account":"%s","seven_day":"20"}\n{"ts":"2026-11-04T10:00:04Z","account":"%s","seven_day":"1"}\n' "$login_a" "$login_b" >"$w/verdict.jsonl"
: >"$w/cr.jsonl"
split="$(TZ=UTC CADENCE_USAGE_LEDGER="$w/verdict.jsonl" bash scripts/usage/usage-compute.sh --projects "$w/projects" --ledger "$w/cr.jsonl" --print 2>/dev/null |
    jq -r --arg a "$login_a" --arg b "$login_b" 'select(.kind == "phase-cost") | "\(if .account == $a then "login-A" elif .account == $b then "login-B" elif .account then "unknown" else "no-account-field" end)=\(.calls)"' | sort | tr '\n' ' ')"
echo "> phase-cost rows: ${split:-none}"
[ "$split" = "login-A=2 login-B=1 " ] || bad="$bad [no-row-per-login]"
if grep -q 'export function buildFableByLogin' scripts/config-ui/cost.ts; then echo "> cost page source: buildFableByLogin present"; else echo "> cost page source: no buildFableByLogin"; bad="$bad [no-fable-by-login-builder]"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
