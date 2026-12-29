#!/usr/bin/env bash
# evidence: the guard status command guardrail-block.mjs status --json prints its JSON when the script is reached through a symlinked path, as under macOS where the temp directory is behind /var -> /private/var, instead of printing nothing and exiting 0.
# not-shown: the full wizard probe run on a real Mac, where the same symlinked temp path made the guardrail status probe read degraded with unparseable output.
# mutate: scripts/hooks/guardrail-block.mjs::const invoked = process.argv[1] && realOrSelf(process.argv[1]) === realOrSelf(fileURLToPath(import.meta.url));
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v node >/dev/null 2>&1 || fail "node is missing"
command -v jq >/dev/null 2>&1 || fail "jq is missing"
[ -f scripts/hooks/guardrail-block.mjs ] || fail "scripts/hooks/guardrail-block.mjs is missing"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
T=$(tmpdir) || fail "mktemp failed"
trap 'rm -rf "$T"' EXIT
ln -s "$PWD" "$T/link" || fail "symlink not created"

run() { CLAUDE_USER_SETTINGS="$T/no-such-settings.json" node "$1/scripts/hooks/guardrail-block.mjs" status --json 2>"$T/err"; }

direct=$(run "$PWD")
linked=$(run "$T/link")
echo "direct path: $(printf '%s' "$direct" | head -c 80)"
echo "symlinked path: $(printf '%s' "${linked:-(nothing)}" | head -c 80)"
printf '%s' "$direct" | jq -e '.hooks | type == "array"' >/dev/null || fail "the direct path printed no status JSON"
printf '%s' "$linked" | jq -e '.hooks | type == "array"' >/dev/null || fail "the symlinked path printed no status JSON"

echo 'EVIDENCE-CLAIM holds'
