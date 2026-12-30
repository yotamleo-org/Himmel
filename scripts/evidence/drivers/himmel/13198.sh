#!/usr/bin/env bash
# evidence: A brief whose Writes line separates its paths with commas still gets the trust-path route when one of them is a trust path, and a comma-separated line with no trust path does not.
# verify: fix
# mutate: scripts/lanes/route.mjs::.replace(/[,;`]/g, ' ')
# not-shown: the live lane quotas and ledger of a real station launch, which verify does not need to pick the route row (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13198.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset CLAUDE_CONFIG_DIR CLAUDE_ACCOUNT_CONFIG
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_ROUTE_LEDGER="$w/ledger.jsonl" CLAUDE_USAGE_CACHE="$w/usage.json" CODEX_USAGE_CACHE="$w/codex.json"
mkdir -p "$HOME"

printf '%s\n' '{"range":["XS","S"],"g1":"no","sigma":0.45,"mean_seq":1.5,"dod":{"passed":true,"failed":[]}}' > "$w/record.json"
route() {
    printf '> **Effort-record:** %s\n> **Writes:** %s\n' "$w/record.json" "$1" > "$w/brief.md"
    out="$(node scripts/lanes/route.mjs verify --brief "$w/brief.md" --kind build --model sonnet --effort high --lane sonnet 2>&1)"
    rule="$(printf '%s' "$out" | grep -o '"rule": *"[^"]*"' | head -n 1 | cut -d'"' -f4)"
}

route 'scripts/lib/bash-ast.sh, docs/x.md'
echo "A trust file followed by a comma gets route ${rule:-none}"
[ "$rule" = W4 ] || fail "the comma hid the trust path"
route 'scripts/lanes/a.mjs, docs/x.md,'
echo "A comma list with no trust file gets route ${rule:-none}"
[ -n "$rule" ] && [ "$rule" != W4 ] || fail "a list with no trust path was read as trust"
echo "EVIDENCE-CLAIM holds"
