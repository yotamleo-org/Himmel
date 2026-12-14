#!/usr/bin/env bash
# evidence: A probe for a cleared CR marker or scratch file is classed error/Bash:expected-absent, while a missing script or bad repo path stays error/Bash:no-such-file and both together give the old count.
# not-shown: the 7-day Tool health recount against the frozen pre-fix week, which needs real sessions after deploy, and whether workers follow the new marker line in the /pr-check step 5 text
# tools: bun
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-8973.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

sid=4785c1a5-0000-4000-8000-000000008973
journal="$w/$sid.jsonl"
n=0

call() {
    n=$((n + 1))
    jq -cn --arg s "$sid" --arg i "toolu_$n" --arg c "$1" --arg o "$2" '
        {sessionId: $s, timestamp: "2026-10-07T12:00:00.000Z", isSidechain: false} as $base
        | ($base + {type: "assistant", uuid: ("a-" + $i), message: {model: "claude-opus-5-5", id: ("msg_" + $i), role: "assistant",
            content: [{type: "tool_use", id: $i, name: "Bash", input: {command: $c}}]}}),
          ($base + {type: "user", uuid: ("u-" + $i), message: {role: "user",
            content: [{type: "tool_result", tool_use_id: $i, content: $o, is_error: true}]}})' >> "$journal" || fail "journal row not written"
    echo "  \$ $1"
}

marker=.git/cr-pending/feat/x
echo "== probes for files that may be absent"
call "ls $marker" "Exit code 2
ls: cannot access '$marker': No such file or directory"
call "stat /data/himmel_tmp/DEMO-1/out.log" "Exit code 1
stat: cannot statx '/data/himmel_tmp/DEMO-1/out.log': No such file or directory"
echo "== real missing paths"
call "bash scripts/lanes/nope.sh" "Exit code 127
bash: scripts/lanes/nope.sh: No such file or directory"
call "ls scripts/nope/" "Exit code 2
ls: cannot access 'scripts/nope/': No such file or directory"

bun scripts/eval/worker-digest/worker-digest.ts --transcript "$journal" > "$w/digest.json" 2> "$w/err" || fail "digest failed: $(head -c 300 "$w/err")"

count() { jq --arg k "$1" '[.failures[] | select(.class == $k) | .count] | add // 0' "$w/digest.json"; }
real="$(count error/Bash:no-such-file)"
absent="$(count error/Bash:expected-absent)"
echo "== digest"
echo "  error/Bash:no-such-file    $real"
echo "  error/Bash:expected-absent $absent"
echo "  old definition (both)      $((real + absent))"

[ "$real" = 2 ] || fail "expected 2 real missing paths in no-such-file, found $real"
[ "$absent" = 2 ] || fail "expected 2 probes in expected-absent, found $absent"
echo "EVIDENCE-CLAIM holds"
