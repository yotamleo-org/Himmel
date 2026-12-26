#!/usr/bin/env bash
# evidence: the fleet scorecard prints the parent's own cost from its transcript, and the worker brief states the background time limits of today
# verify: fix
# mutate: scripts/lanes/bench/scorecard/fleet-scorecard.sh::*parent_costs(a.parent), "",
# not-shown: a real parent transcript, and the limits of another harness (https://docs.github.com/en/actions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

fx="scripts/lanes/bench/scorecard/fixtures/fleet-scorecard"
w="$(mktemp -d "${TMPDIR:?}/ev-14100.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
printf '%s\n' '{"type":"assistant","message":{"id":"m1","model":"claude-opus-5","content":[],"usage":{"input_tokens":100000,"output_tokens":100}}}' >"$w/parent.jsonl"

doc="$(compgen -G "$fx/ACME-9003-*.md")" || fail "no fixture document"
out="$(bash scripts/lanes/bench/scorecard/fleet-scorecard.sh --doc "$doc" --parent "$w/parent.jsonl" --tz UTC 2>&1)" || fail "the scorecard failed"
line="$(grep '^- parent cost-eq ' <<<"$out")"
shown="${line:-no parent line}"
echo "${shown//$w/W}"
grep -q -E ': [0-9]+\.[0-9]k$' <<<"$line" || fail "no parent cost"

block="$(bun -e 'import { composeWaiterBlock } from "./scripts/telegram/brief-blocks"; console.log(composeWaiterBlock())')" || fail "the brief block did not load"
grep -q '30 minutes by default' <<<"$block" || fail "no default limit in the brief"
grep -q 'at most 2 hours' <<<"$block" || fail "no longest limit in the brief"
echo "EVIDENCE-CLAIM holds"
