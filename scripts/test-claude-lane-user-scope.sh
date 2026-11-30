#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS + 1)); }

WS="$(mktemp -d -t lane-user-scope.XXXXXX)" || exit 1
trap 'rm -rf "$WS"' EXIT

cat > "$WS/user-settings.json" <<JSON
{
  "model": "operator-default",
  "env": {"ARMAUTOMERGE": "1", "KEEP_ME": "yes"},
  "permissions": {
    "allow": [
      "Bash(rtk *)",
      "Bash(kill:*)",
      "Bash(gh api graphql:*)",
      "Bash(qmd *)",
      "Bash(bash scripts/handover/merge-on-green.sh:*)",
      "Bash(bash $ROOT/scripts/lib/qmd-bounded.sh query:*)"
    ]
  }
}
JSON

for lane in claude-codex claude-openrouter claude-deepseek; do
  end_re="^' \"\\\$1\" \"\\\$2\""
  body="$(sed -n "/^sanitize_settings()/,/$end_re/p" "$HERE/$lane"; echo '}')"
  if [ -z "$body" ]; then fail "$lane: sanitize_settings not found"; continue; fi
  out="$WS/$lane.json"
  export HERE REPO_ROOT="$ROOT"
  if ! ( eval "$body"; sanitize_settings "$WS/user-settings.json" "$out" ) > "$WS/$lane.log" 2>&1; then
    fail "$lane: sanitize_settings failed: $(cat "$WS/$lane.log")"; continue
  fi
  allow="$(node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));console.log(((j.permissions||{}).allow||[]).join("|"))' "$out")"
  if [ "$allow" = "Bash(bash $ROOT/scripts/lib/qmd-bounded.sh query:*)" ]; then
    pass "$lane: only the approved allow rule reaches the profile"
  else
    fail "$lane: the profile allow list is '$allow'"
  fi
  if node -e 'const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.exit(!("ARMAUTOMERGE" in (j.env||{}))&&j.env.KEEP_ME==="yes"&&!("model" in j)?0:1)' "$out"; then
    pass "$lane: the auto-merge switch is dropped and the other env and model handling stay"
  else
    fail "$lane: env.ARMAUTOMERGE reached the profile or another key changed"
  fi
done

[ "$FAILS" -eq 0 ] || { echo "FAILED: $FAILS"; exit 1; }
echo "all passed"
