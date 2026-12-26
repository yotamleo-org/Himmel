#!/usr/bin/env bash
# evidence: himmel no longer lists the obsidian-vault tool server as its own, still refuses what it refused, and leaves a user's own entry and saved profile alone.
# verify: fix
# mutate: templates/luna-second-brain/_profiles/salus/.claude/hooks/block-cloud-egress.sh::(cloud MCP disabled in the medical-PHI session
# not-shown: a real Claude Code session and a real server, which a small node program stands in for; macOS (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
umask 077

bad=0
fail() { echo "wrong: $1"; bad=1; }
hook="$PWD/templates/luna-second-brain/_profiles/salus/.claude/hooks/block-cloud-egress.sh"
[ -f "$hook" ] && [ -f scripts/hooks/mcp-policy.sh ] && [ -f scripts/mcp/build-mcp-profiles.mjs ] || { echo "setup: a script is absent"; exit 2; }
w=$(mktemp -d "${TMPDIR:?}/ev-12521.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT

rc_of() { printf '{"session_id":"s","tool_name":"%s","tool_input":{}}' "$1" | MCP_POLICY_AUDIT_LOG="$w/audit" bash "$2" >/dev/null 2>&1; echo $?; }
salus=$(rc_of mcp__obsidian-vault__obsidian_simple_search "$hook")
echo "salus vault, search through the server: exit $salus"
[ "$salus" = 2 ] || fail "the salus hook lets the server through"
del=$(rc_of mcp__obsidian-vault__obsidian_delete_file scripts/hooks/mcp-policy.sh)
echo "policy hook, delete through the server: exit $del"
[ "$del" = 2 ] || fail "the policy hook lets a delete through"

named=$(grep -c 'obsidian-vault' .claude/settings.json .claude/mcp-profiles/profiles.json | paste -sd' ' -)
echo "lines that name it: $named"
[ "$named" = '.claude/settings.json:0 .claude/mcp-profiles/profiles.json:0' ] || fail "himmel's own settings name the server"

h="$w/home"; conf="$h/.config/himmel"; reg="$conf/mcp-on-demand.json"; name=OBSIDIAN_API_KEY; key="$conf/mcp-secrets/obsidian-vault/$name"; prof="$w/out/local.vault.json"
mkdir -p "$(dirname "$key")" "$w/out" || { echo "setup: no fixture dirs"; exit 2; }
s='{"type":"stdio","command":"node","args":["-e","0"],"env":{}}'
printf '{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["-e","0"],"env":{"OBSIDIAN_API_KEY":"planted"}},"graphify":%s,"onepassword":%s}}\n' "$s" "$s" >"$reg"
printf planted >"$key"; chmod 600 "$key"
printf '{"mcpServers":{"obsidian-vault":{"command":"node","args":["%s","obsidian-vault","node","-e","process.stdout.write(process.env.%s)"]}}}\n' "$PWD/scripts/mcp/secret-launch.mjs" "$name" >"$prof"
sums() { cat "$reg" "$key" "$prof" | cksum; }
before=$(sums)
HOME="$h" USERPROFILE="$h" HIMMEL_MCP_PROFILES_OUT="$w/out" node scripts/mcp/build-mcp-profiles.mjs >"$w/log" 2>&1; gen=$?
echo "profile generator: exit $gen"
[ "$gen" = 0 ] || fail "the generator did not finish"
[ "$(sums)" = "$before" ] || fail "the generator changed the user's entry, key or saved profile"
grep -qiE 'obsidian|local\.vault' "$w/log" && fail "the generator prints something about the server"
got=$(HOME="$h" USERPROFILE="$h" node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["obsidian-vault"];
process.stdout.write(require("child_process").spawnSync(p.command,p.args,{encoding:"utf8"}).stdout||"")' "$prof")
[ "$got" = planted ] || fail "the user's saved profile no longer starts the server"
[ "$bad" = 0 ] || { echo "EVIDENCE-CLAIM fails: at least one check above is wrong"; exit 1; }
echo "saved profile: unchanged, starts the server with its key"
echo "EVIDENCE-CLAIM holds"
