#!/usr/bin/env bash
# evidence: a review step parses only the made-up CR record's lines for its own head, and writes what it wrote from the whole record
# not-shown: the other steps and the broken, unreadable and cutover cases, which run in scripts/cr/test-ledger-lines.sh; the real record is never opened
# mutate: scripts/cr/ledger-append.sh::    if(["avail","usage","dependabot-go"].includes(e.KIND)) return {values:[e.HEAD_]};
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE CR_LEDGER NODE_OPTIONS
. scripts/lib/prim.sh || exit 2
src=$PWD/scripts
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" LL_COUNT="$w/parsed"
mkdir -p "$HOME"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
head=$(printf '%040d' 1)
far=$(printf '%040d' 2)
ledger="$w/ledger.jsonl"
{
    for ((i = 0; i < 2000; i++)); do
        printf '{"mark":"LLROW","kind":"avail","branch":"other/b","head":"%s","model":"codex","status":"ok"}\n' "$far"
    done
    printf '{"mark":"LLROW","kind":"avail","branch":"topic","head":"%s","model":"codex","status":"ok"}\n' "$head"
} > "$ledger"
cat > "$w/count.js" <<'EOF'
const fs = require("fs"), real = JSON.parse;
let n = 0;
JSON.parse = function (text, reviver) { if (typeof text === "string" && text.includes("LLROW")) n++; return real.call(this, text, reviver); };
process.on("exit", () => { if (n) fs.writeFileSync(process.env.LL_COUNT + "." + process.pid, n + "\n"); });
EOF
append() { CR_LEDGER="$ledger" NODE_OPTIONS="--require $w/count.js" bash "$src/cr/ledger-append.sh" avail --branch topic --head "$head" --status ok --model "$1" > "$w/out" 2>&1; }

append codex
grep -q 'already exists' "$w/out" || fail "a repeated avail row was not reported as a repeat"
[ "$(wc -l < "$ledger" | tr -d ' ')" = 2001 ] || fail "a repeated avail row was written"
parsed=$(awk '{ s += $1 } END { print s + 0 }' "$LL_COUNT".*)
[ "$parsed" -gt 0 ] && [ "$parsed" -lt 20 ] || fail "the step parsed $parsed of 2001 lines"
echo "A repeat was refused after parsing $parsed of 2001 lines"

append kimi
[ "$(wc -l < "$ledger" | tr -d ' ')" = 2002 ] || fail "a new avail row was not written"
echo "A new row was appended"
echo "EVIDENCE-CLAIM holds"
