#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$HERE/seed-claude-config.sh"
ROOT="$(cd "$HERE/../.." && pwd)"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

WS="$(mktemp -d -t graphify-seed-scope.XXXXXX)" || exit 1
trap 'rm -rf "$WS"' EXIT

TEST_HOME="$WS/home"
mkdir -p "$TEST_HOME/.claude/plugins"
printf 'subscription-auth-v1\n' > "$TEST_HOME/.claude/.credentials.json"
printf '{}\n' > "$TEST_HOME/.claude/plugins/installed_plugins.json"
printf '{}\n' > "$TEST_HOME/.claude/plugins/known_marketplaces.json"
cat > "$TEST_HOME/.claude/settings.json" <<JSON
{
  "env": {"ARMAUTOMERGE": "1", "KEEP_ME": "yes"},
  "permissions": {
    "allow": [
      "Bash(rtk *)",
      "Bash(kill:*)",
      "Bash(gh api graphql:*)",
      "Bash(qmd *)",
      "Bash(bash scripts/handover/merge-on-green.sh:*)",
      "Bash(bash $ROOT/scripts/lib/qmd-bounded.sh query:*)"
    ],
    "deny": ["Bash(rm -rf /)"]
  }
}
JSON

HOME="$TEST_HOME" GRAPHIFY_CLAUDE_CONFIG_DIR="$TEST_HOME/.claude-graphify" bash "$HELPER" > "$WS/seed.log" 2>&1 \
  || { fail "seed failed: $(cat "$WS/seed.log")"; exit 1; }
SEEDED="$TEST_HOME/.claude-graphify/settings.json"

allow_count="$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(((j.permissions||{}).allow||[]).length)' "$SEEDED")"
if [ "$allow_count" = 0 ]; then pass "the hook-free profile carries no allow rule"; else fail "the hook-free profile kept $allow_count allow rule(s)"; fi

if node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(("ARMAUTOMERGE" in (j.env||{}))?1:0)' "$SEEDED"; then
  pass "the auto-merge switch is not copied"
else
  fail "env.ARMAUTOMERGE reached the graphify profile"
fi

if node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(j.env&&j.env.KEEP_ME==="yes"&&j.permissions.deny[0]==="Bash(rm -rf /)"?0:1)' "$SEEDED"; then
  pass "an unrelated env key and the deny list survive"
else
  fail "the seed dropped an unrelated env key or the deny list"
fi

[ "$FAILS" -eq 0 ] || { echo "FAILED: $FAILS"; exit 1; }
echo "all passed"
