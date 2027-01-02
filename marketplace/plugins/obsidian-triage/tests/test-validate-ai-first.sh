#!/usr/bin/env bash
# obsidian-triage carries the ported validate-ai-first PostToolUse hook, so a
# bridge vault write is still checked once obsidian-second-brain is gone.
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
HOOK="$PLUGIN_DIR/hooks/validate-ai-first.sh"
HOOKS_JSON="$PLUGIN_DIR/hooks/hooks.json"

pass=0
fail=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo "  PASS  $desc"; pass=$((pass+1))
  else
    echo "  FAIL  $desc"; fail=$((fail+1))
  fi
}

check "hook script is present and executable" test -x "$HOOK"
check "hooks.json registers it as a PostToolUse hook" \
  jq -e '.hooks.PostToolUse[]?.hooks[]? | select(.command | contains("validate-ai-first.sh"))' "$HOOKS_JSON"
check "hooks.json matcher covers Write and Edit" \
  jq -e '.hooks.PostToolUse[]? | select(.matcher | test("Write")) | select(.matcher | test("Edit"))' "$HOOKS_JSON"
check "hook keeps its MIT licence header" grep -q "MIT License" "$HOOK"
check "hook credits obsidian-second-brain" grep -q "eugeniughelbur/obsidian-second-brain" "$HOOK"
check "lib/hook-jq.sh holds the same code as scripts/hooks/lib/hook-jq.sh" \
  cmp -s <(grep -v '^#' "$PLUGIN_DIR/../../../scripts/hooks/lib/hook-jq.sh") <(grep -v '^#' "$PLUGIN_DIR/hooks/lib/hook-jq.sh")

tmp="$(mktemp -d "${TMPDIR:-/tmp}/validate-ai-first.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/vault/20-Areas" "$tmp/home"
printf '# no frontmatter\n' > "$tmp/vault/20-Areas/bad.md"
printf -- '---\ndate: 2026-11-01\ntype: note\ntags: [a]\nai-first: true\n---\n\n## For future agent\n\nbody\n' > "$tmp/vault/20-Areas/good.md"
printf '# outside\n' > "$tmp/outside.md"

run() {
  printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$1" \
    | HOME="$tmp/home" OBSIDIAN_VAULT_PATH="$tmp/vault" AI_FIRST_SKIP_CHECKS='' OBSIDIAN_ENV_FILE="$tmp/none.env" bash "$HOOK" 2>/dev/null
}

out="$(run "$tmp/vault/20-Areas/bad.md")"
check "a vault write without frontmatter is flagged" \
  jq -e '.decision == "block" and (.reason | contains("no frontmatter"))' <<<"$out"

printf '%s\n' 'def HOSTILE_JQ_CANARY: ;' > "$tmp/home/.jq"
out="$(run "$tmp/vault/20-Areas/bad.md")"
check "a broken jq library in the home folder does not silence the flag" \
  jq -e '.decision == "block" and (.reason | contains("no frontmatter"))' <<<"$out"
rm -f "$tmp/home/.jq"

out="$(run "$tmp/vault/20-Areas/good.md")"
check "a conforming vault note passes silently" test -z "$out"

part='Ab3dE6gH9kLmN2pQ5rS8tUvW1xYz4aBc7D0e'
{ cat "$tmp/vault/20-Areas/good.md"; printf 'value KEY_ghs%s_%s\n' '' "$(printf 'a_b.c-%.0s' $(seq 1 20))"; } > "$tmp/vault/20-Areas/long.md"
{ cat "$tmp/vault/20-Areas/good.md"; printf 'value ghs%s_%s\n' '' "$part"; } > "$tmp/vault/20-Areas/short.md"
{ cat "$tmp/vault/20-Areas/good.md"; printf 'the ghs_ prefix, see ghs_installation_notes\n'; } > "$tmp/vault/20-Areas/words.md"
out="$(run "$tmp/vault/20-Areas/long.md")"
check "a note with a long GitHub app token is flagged" jq -e '.reason | contains("GitHub app token")' <<<"$out"
out="$(run "$tmp/vault/20-Areas/short.md")"
check "a note with a short GitHub app token is flagged" jq -e '.reason | contains("GitHub app token")' <<<"$out"
out="$(run "$tmp/vault/20-Areas/words.md")"
check "a note that only names the ghs_ prefix passes silently" test -z "$out"

mkdir -p "$tmp/vault/logs" "$tmp/vault/wiki/logs"
printf '# no frontmatter\n' | tee "$tmp/vault/logs/day.md" > "$tmp/vault/wiki/logs/dev.md"
check "a daily log in the vault's own logs folder is ignored" test -z "$(run "$tmp/vault/logs/day.md")"
check "a dev log in a deeper logs folder is still flagged" test -n "$(run "$tmp/vault/wiki/logs/dev.md")"

out="$(run "$tmp/outside.md")"
check "a file outside the vault is ignored" test -z "$out"

echo "validate-ai-first: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
