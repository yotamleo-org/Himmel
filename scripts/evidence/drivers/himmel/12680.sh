#!/usr/bin/env bash
# evidence: the lane resolver lists the Codex design and creative T3 threads with their T3 instances and names GPT-6.3 Astra as the model, the way it lists the Antigravity ones.
# not-shown: the codex_design and codex_creative T3 instances themselves (they come from another PR) and a live T3 thread launch
# not-shown: which model the router picks per task kind, which routing-table.json decides and this PR leaves unchanged
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12680.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin"
printf '#!/bin/sh\n' > "$w/bin/codex"
chmod +x "$w/bin/codex"
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"
export PATH="$w/bin:$PATH"

echo "1. the lane list with the codex CLI on PATH"
out="$(node "$src/scripts/lanes/resolve.mjs" 2>&1)" || fail "the resolver did not run"
echo "$out" | grep -E '^- (Codex|Antigravity) T3 (designer|creative) thread' | sed -E 's/ —.*(\[t3 instance: [a-z_]+\])$/ \1/'

for inst in codex_design codex_creative; do
    echo "2. the lane row of $inst, checked"
    line="$(echo "$out" | grep -F "[t3 instance: $inst]")" || fail "no lane row for t3 instance $inst"
    grep -q 'GPT-6.3 Astra' <<<"$line" || fail "the $inst row does not name GPT-6.3 Astra"
    echo "   listed, model: GPT-6.3 Astra"
done
echo "EVIDENCE-CLAIM holds"
