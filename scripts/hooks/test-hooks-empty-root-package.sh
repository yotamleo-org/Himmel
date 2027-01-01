#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "FAIL fixture: node not found"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL fixture: jq not found"; exit 1; }

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

SCRATCH=$(mktemp -d "${TMPDIR:-$HOME}/hooks-empty-pkg.XXXXXX") || { echo "FAIL fixture: mktemp"; exit 1; }
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/scripts"
cp -R "$HERE" "$SCRATCH/scripts/hooks"
PLUGINS="$(cd "$HERE/../../marketplace/plugins" && pwd)"
mkdir -p "$SCRATCH/marketplace/plugins/himmel-ops"
cp -R "$PLUGINS/himmel-ops/hooks" "$SCRATCH/marketplace/plugins/himmel-ops/hooks"
printf '#!/usr/bin/env bash\nexit 2\n' > "$SCRATCH/marketplace/plugins/himmel-ops/hooks/refuse.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$SCRATCH/marketplace/plugins/himmel-ops/hooks/allow.sh"
git -C "$SCRATCH" init -q 2>/dev/null || true

run_row() {
    local cmd="$1" input
    input=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$cmd" | jq -Rs .)")
    printf '%s' "$input" | (cd "$SCRATCH" && CLAUDE_PROJECT_DIR="$SCRATCH" node "$SCRATCH/scripts/hooks/run-hook-with-bash.js" "$SCRATCH/scripts/hooks/block-git-stash.sh") >/dev/null 2>&1
    echo "$?"
}

check() {
    local label="$1" want="$2" cmd="$3" got
    got=$(run_row "$cmd")
    if [ "$got" = "$want" ]; then pass "$label (rc=$got)"; else fail "$label - wanted rc=$want, got rc=$got"; fi
}

plugin_check() {
    local label="$1" want="$2" got ops="$SCRATCH/marketplace/plugins/himmel-ops/hooks"
    printf '{"tool_name":"Bash","tool_input":{"command":"true"}}' | (cd "$SCRATCH" && CLAUDE_PROJECT_DIR="$SCRATCH" node "$ops/run-hook-with-bash.js" "$ops/$3.sh") >/dev/null 2>&1
    got=$?
    if [ "$got" = "$want" ]; then pass "$label (rc=$got)"; else fail "$label - wanted rc=$want, got rc=$got"; fi
}

check "no root file: git stash denied" 2 'git stash'
check "no root file: git status allowed" 0 'git status'

plugin_check "no root file: a himmel-ops hook refuses" 2 refuse
plugin_check "no root file: a himmel-ops hook allows" 0 allow

: > "$SCRATCH/package.json"
check "empty root package.json: git stash denied" 2 'git stash'
check "empty root package.json: git status allowed" 0 'git status'
plugin_check "empty root package.json: a himmel-ops hook refuses" 2 refuse
plugin_check "empty root package.json: a himmel-ops hook allows" 0 allow

while IFS= read -r js; do
    dir="${js%/*}"
    while [ "$dir" != "$PLUGINS" ] && [ ! -s "$dir/package.json" ]; do dir="${dir%/*}"; done
    if [ "$dir" != "$PLUGINS" ]; then pass "own package file above ${js#"$PLUGINS/"}"; else fail "no own package file above ${js#"$PLUGINS/"}"; fi
done < <(find "$PLUGINS" -path '*/node_modules' -prune -o -path '*/hooks/*' -name '*.js' -print | LC_ALL=C sort)

if [ "$FAILED" -gt 0 ]; then echo "$FAILED row(s) failed"; exit 1; fi
echo "all rows passed"
