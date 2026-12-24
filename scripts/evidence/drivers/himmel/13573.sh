#!/usr/bin/env bash
# evidence: usage-compute.sh counts the calls of a thread that was continued in a second session file once: the original's three calls and the one new call give 4 calls at their price in the phase-cost rows and 4 turns in the ticket record, and the new call has the phase of the last copied tool call (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/usage/phase-call-state.mjs::if (isCopied(r)) { leaveOut(message); continue; }
# not-shown: the rows a store already holds, which scripts/usage/correct-copies.mjs corrects and its own suite covers; live transcripts, the Cost page and macOS; both session files are made up (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
d="$(mktemp -d "${TMPDIR:?}/ev-13573.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
p="$d/projects/slug"
mkdir -p "$p" "$d/home"
: > "$d/ledger.jsonl"

title() { printf '{"type":"custom-title","customTitle":"EVA-1-N%s-x"}\n' "$1"; }
call() {
    printf '{"type":"assistant","timestamp":"2026-11-04T10:00:0%s.000Z","requestId":"req_%s","message":{"id":"msg_%s","model":"claude-opus-5-5","content":[%s],"usage":{"input_tokens":1000000,"output_tokens":0}}%s}\n' "$1" "$1" "$1" "$2" "$3"
}
thread() {
    call 1 '{"type":"text","text":"x"}' "$1"
    call 2 '{"type":"text","text":"x"}' "$1"
    call 3 '{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"git commit -m x"}}' "$1"
}
collect() {
    HOME="$d/home" TZ=UTC bash scripts/usage/usage-compute.sh --projects "$d/projects" --ledger "$d/ledger.jsonl" --store "$d/store" > /dev/null 2> "$d/err" \
        || { tail -n 3 "$d/err"; fail "usage-compute.sh did not finish"; } # read-sink-ok: the stderr of the fixture run
}

{ title 1; thread ''; } > "$p/original.jsonl"
collect
{ title 2; thread ',"forkedFrom":{"sessionId":"original","messageUuid":"x"}'; call 4 '{"type":"text","text":"x"}' ''; } > "$p/continued.jsonl"
collect

rows="$(bash scripts/usage/usage-read.sh --store "$d/store" --phase-cost | jq -c 'select(.calls != 0)')"
calls="$(printf '%s\n' "$rows" | jq -s 'map(.calls) | add')"
price="$(printf '%s\n' "$rows" | jq -s '(map(.usd) | add) / (map(select(.session == "original").usd) | add) * 3 | round')"
turns="$(bash scripts/usage/usage-read.sh --store "$d/store" --ticket EVA-1 | jq '.totals.leg.turns')"
phase="$(printf '%s\n' "$rows" | jq -rs '[.[] | select(.session == "continued") | "\(.phase) \(.calls)"] | join(", ")')"
echo "4 calls were made, 3 of them stand in both files"
echo "phase-cost rows: $calls calls, priced as $price calls; ticket record: $turns turns; continued file: $phase"
[ "$calls/$price" = 4/4 ] || fail "the phase-cost rows hold $calls calls at the price of $price"
[ "$turns" = 4 ] || fail "the ticket record holds $turns turns"
[ "$phase" = "ship 1" ] || fail "the continued file's rows are: $phase"
echo "EVIDENCE-CLAIM holds"
exit 0
