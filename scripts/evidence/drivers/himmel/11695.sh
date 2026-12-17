#!/usr/bin/env bash
# evidence: with a routing table whose spare mark is cleared and a usage reading of spare Fable allowance, the T3 launch preflight passes a design brief on Fable while the six-hour cap has room, refuses it once two other spare launches are in the route ledger, and writes no ledger row either time.
# not-shown: the bank probe (a fixture stand-in for bun answers that the Fable bank is funded, as the sandbox has no bun), a real station usage cache, and the real usage preflight (the reading is a fixture line)
# not-shown: the dispatch check, the worker launcher's route check and the closing proof (later slices), and clearing the three marks (a ruling)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for t in git jq node; do command -v "$t" >/dev/null 2>&1 || fail "$t is not on PATH"; done

w="$(mktemp -d "${TMPDIR:?}/ev-spare.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || fail "fixture folders"
export HOME="$w/home"
git init -q "$w/repo" || fail "fixture repo"

# shellcheck disable=SC2016  # $m expands in the stub, not here
printf '#!/bin/sh\nfor m in haiku sonnet opus fable; do echo "$m funded measured fixture used=20 free=80"; done\n' >"$w/bin/bun"
chmod +x "$w/bin/bun"
export PATH="$w/bin:$PATH"
jq 'del(.rows[] | select(.id == "W5") | .pending.when_spare)' scripts/lanes/routing-table.json >"$w/table.json" || fail "cleared table fixture"
echo 'bank-preflight: fable_spare=yes left=40.0 reset_in=72h window=fable account=aaaaaaaaaaaaaaaa window_binding=fable' >"$w/reading"
printf 'ROUTE: design\n\n# ABC-1 a ticket\n' >"$w/brief.md"
echo "exit 0" >"$w/lint.sh"

export HIMMEL_ROUTE_TABLE="$w/table.json" ROUTE_SPARE_READING_FILE="$w/reading" HIMMEL_ROUTE_LEDGER="$w/ledger.jsonl" HIMMEL_CLAUDE_LANE=""
export LAUNCH_PREFLIGHT_LINT="$w/lint.sh"
yes_bin="$(command -v true)" no_bin=/bin/false one=1
export LAUNCH_PREFLIGHT_GH="$yes_bin"
export LAUNCH_PREFLIGHT_JIRA_DONE="$no_bin"
export LAUNCH_PREFLIGHT_NO_FETCH="$one"

check() {
    local rc=0 out ledger="$w/ledger.jsonl" snap="$w/ledger.before" was=missing
    if [ -e "$ledger" ]; then
        was=present
        cp -p "$ledger" "$snap" || fail "ledger snapshot"
    fi
    out="$(bash scripts/t3/launch-preflight.sh check "$w/brief.md" --repo "$w/repo" --model fable --effort high 2>&1)" || rc=$?
    if [ "$was" = missing ]; then
        [ ! -e "$ledger" ] || bad="$bad [preflight-created-the-ledger]"
    else
        cmp -s "$snap" "$ledger" && [ ! "$ledger" -nt "$snap" ] && [ ! "$snap" -nt "$ledger" ] || bad="$bad [preflight-wrote-the-ledger]"
    fi
    got="$rc"
    case "$out" in *"PREFLIGHT ROUTE"*) got="$rc ROUTE" ;; esac
}

bad=""
check
echo "> cap free: preflight exit $got"
[ "$got" = 0 ] || bad="$bad [spare-brief-refused]"

for n in 1 2; do
    node scripts/lanes/route.mjs ask --kind design --ticket "ABC-1$n" --leg proof >/dev/null 2>&1 || fail "fixture spare ask $n"
done
echo "> spare rows recorded by two other asks: $(grep -c '"spare"' "$w/ledger.jsonl")"
check
echo "> cap full: preflight exit $got"
[ "$got" = "1 ROUTE" ] || bad="$bad [cap-not-applied]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
