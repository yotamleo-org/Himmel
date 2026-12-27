#!/usr/bin/env bash
# evidence: a session goes on after one of its helper files was deleted, and the finished day keeps its calls and its cost (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/usage/window-pass.mjs::keys.push(...keysOfDeletedFiles(
# not-shown: the live usage store of a station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
for t in node jq; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-13596.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" TZ=UTC
s=aaaaaaaa-5555-4555-8555-00000000000a
p="$w/projects/slug"
mkdir -p "$HOME" "$p/$s/subagents"
: > "$w/ledger.jsonl"
call() {
    printf '{"type":"assistant","sessionId":"%s","timestamp":"%s","requestId":"r%s","message":{"id":"%s","model":"claude-opus-5-5","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":1000000,"output_tokens":100000,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}\n' "$s" "$1" "$2" "$2"
}
collect() {
    bash "$repo/scripts/usage/usage-compute.sh" --projects "$w/projects" --ledger "$w/ledger.jsonl" --store "$w/store" --budget-seconds 0 > "$w/log" 2>&1 || { cat "$w/log"; echo "setup: the collector failed"; exit 2; }
    bash "$repo/scripts/usage/usage-read.sh" --store "$w/store" --phase-cost | jq -rs 'group_by(.day)[] | "\(.[0].day): \(map(.calls) | add) calls, $\(map(.usd // 0) | add | . * 100 | round / 100)"'
}
call 2026-11-04T10:00:00Z a1 > "$p/$s.jsonl"
call 2026-11-04T10:01:00Z b1 > "$p/$s/subagents/agent-one.jsonl"
echo "== 4 November: the session and its helper"
before="$(collect)"
echo "$before"
rm "$p/$s/subagents/agent-one.jsonl"
call 2026-11-05T10:00:00Z a2 >> "$p/$s.jsonl"
echo "== the helper's file is deleted, the session goes on on 5 November"
after="$(collect)"
echo "$after"
case "$before" in "2026-11-04: 2 calls, \$"[1-9]*) ;; *) echo "setup: the first day doesn't have its two calls and their cost"; exit 2 ;; esac
[ "$(head -n 1 <<< "$after")" = "$before" ] || fail "the finished day changed"
case "$after" in *"
2026-11-05: 1 calls, "*) ;; *) fail "the new day doesn't have its one call" ;; esac
echo "EVIDENCE-CLAIM holds"
