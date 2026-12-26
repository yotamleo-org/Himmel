#!/usr/bin/env bash
# test-build-mcp-profiles.sh — the generated MCP profiles must not
# carry secret env values; they live in 0600 files the launcher shim reads.
# Platforms tested: linux
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/build-mcp-profiles.XXXXXX")" || exit 1; trap 'rm -rf "$T"' EXIT
FAKE="fake-key-$$-not-real"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
lacks() { grep -q -- "$@"; [ $? -eq 1 ]; }

mkdir -p "$T/home" "$T/out"
cat >"$T/home/.claude.json" <<EOF
{"mcpServers":{"onepassword":{"type":"stdio","command":"node","args":["-e","process.stdout.write(process.env.OP_SERVICE_ACCOUNT_TOKEN+'|'+process.env.OP_HOST)"],"env":{"OP_SERVICE_ACCOUNT_TOKEN":"$FAKE","OP_HOST":"127.0.0.1"}}}}
EOF
unset HIMMEL_MCP_SECRETS_DIR
export HOME="$T/home" USERPROFILE="$T/home" HIMMEL_MCP_PROFILES_OUT="$T/out"

node "$HERE/build-mcp-profiles.mjs" >"$T/gen.log" 2>&1
P="$T/out/local.secrets.json"

if [ -f "$P" ] && lacks "$FAKE" "$P" "$T/gen.log"; then ok "profile and log carry no secret value"; else bad "secret value leaked into profile or log"; fi
S="$T/home/.config/himmel/mcp-secrets/onepassword/OP_SERVICE_ACCOUNT_TOKEN"
mode="$(stat -c %a "$S" 2>/dev/null || stat -f %Lp "$S")" # gnu-ok: BSD stat -f fallback
if [ -f "$S" ] && [ "$mode" = "600" ] && [ "$(cat "$S")" = "$FAKE" ]; then ok "secret stored 0600 under ~/.config"; else bad "secret file missing or not 0600"; fi
if [ -f "$P" ] && grep -q '"OP_HOST": "127.0.0.1"' "$P"; then ok "non-secret env stays in the profile"; else bad "non-secret env dropped"; fi

out="$(node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["onepassword"];
const {spawnSync}=require("child_process");
const r=spawnSync(p.command,p.args,{env:{...process.env,...(p.env||{})},encoding:"utf8"});
process.stdout.write(r.stdout||"")' "$P")"
if [ "$out" = "$FAKE|127.0.0.1" ]; then ok "launcher injects the secret into the server env"; else bad "launcher did not inject secret (got '${out:0:20}')"; fi

chmod 644 "$S"
out="$(node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["onepassword"];
const {spawnSync}=require("child_process");
const r=spawnSync(p.command,p.args,{env:{...process.env,...(p.env||{})},encoding:"utf8"});
process.stdout.write(String(r.status))' "$P")"
if [ "$out" = "1" ]; then ok "launcher refuses a 0644 secret file"; else bad "launcher accepted a 0644 secret file (status $out)"; fi

cat >"$T/home/.claude.json" <<EOF
{"mcpServers":{"onepassword":{"type":"stdio","command":"node","args":["-e","0"],"env":{"OP_HOST":"127.0.0.1"}}}}
EOF
node "$HERE/build-mcp-profiles.mjs" >"$T/gen2.log" 2>&1
if [ ! -e "$S" ]; then ok "stale secret file removed when the last secret is dropped"; else bad "stale secret file survived"; fi

OP='"onepassword":{"type":"stdio","command":"node","args":["-e","0"],"env":{}}'
cat >"$T/home/.claude.json" <<EOF
{"mcpServers":{$OP}}
EOF
OD="$T/home/.config/himmel/mcp-on-demand.json"
mkdir -p "$(dirname "$OD")"
cat >"$OD" <<EOF
{"mcpServers":{"graphify":{"type":"stdio","command":"/opt/uv/bin/graphify-mcp","args":[],"env":{}}}}
EOF
node "$HERE/build-mcp-profiles.mjs" >"$T/gen3.log" 2>&1; rc3=$?
G="$T/out/local.graph.json"
if [ "$rc3" -eq 0 ] && [ -f "$G" ] && grep -q '"graphify"' "$G" && grep -q 'graphify-mcp' "$G"; then ok "graph profile resolves graphify from the on-demand registry"; else bad "generator rc=$rc3 or graph profile missing or graphify unresolved ($(tr '\n' ' ' <"$T/gen3.log"))"; fi
if lacks '"graphify"' "$T/home/.claude.json"; then ok "on-demand server stays out of ~/.claude.json"; else bad "on-demand server leaked into ~/.claude.json"; fi

rm -f "$T/home/.claude.json" "$G"
cat >"$OD" <<EOF
{"mcpServers":{"graphify":{"type":"stdio","command":"/opt/uv/bin/graphify-mcp","args":[],"env":{}},$OP}}
EOF
node "$HERE/build-mcp-profiles.mjs" >"$T/gen4.log" 2>&1; rc4=$?
if [ "$rc4" -eq 0 ] && [ -f "$G" ]; then ok "registry resolves without a ~/.claude.json"; else bad "generator rc=$rc4 needs ~/.claude.json even with a registry ($(tr '\n' ' ' <"$T/gen4.log"))"; fi

own() {
    local f
    for f in "$OD" "$T/home/.claude.json" "$T/out/local.vault.json" "$T/home/.config/himmel/mcp-secrets/obsidian-vault/OBSIDIAN_API_KEY"; do
        cksum "$f"; ls -l "$f"
    done
}
runs() {
    node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["obsidian-vault"];
const r=require("child_process").spawnSync(p.command,p.args,{env:{...process.env,...(p.env||{})},encoding:"utf8"});
process.stdout.write(r.stdout||"")' "$T/out/local.vault.json"
}
SPEC='"obsidian-vault":{"type":"stdio","command":"node","args":["-e","process.stdout.write(process.env.OBSIDIAN_API_KEY)"],"env":{"OBSIDIAN_API_KEY":"'"$FAKE"'"}}'
printf '{"mcpServers":{"graphify":{"type":"stdio","command":"/opt/uv/bin/graphify-mcp","args":[],"env":{}},%s,%s}}\n' "$SPEC" "$OP" >"$OD"
printf '{"mcpServers":{%s}}\n' "$SPEC" >"$T/home/.claude.json"
mkdir -p "$T/home/.config/himmel/mcp-secrets/obsidian-vault"
printf '%s' "$FAKE" >"$T/home/.config/himmel/mcp-secrets/obsidian-vault/OBSIDIAN_API_KEY"
chmod 600 "$T/home/.config/himmel/mcp-secrets/obsidian-vault/OBSIDIAN_API_KEY"
printf '{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["%s","obsidian-vault","node","-e","process.stdout.write(process.env.OBSIDIAN_API_KEY)"],"note":"mine"}}}\n' "$HERE/secret-launch.mjs" >"$T/out/local.vault.json"
before="$(own)"
node "$HERE/build-mcp-profiles.mjs" >"$T/gen5.log" 2>&1; rc5=$?
if [ "$rc5" -eq 0 ] && [ "$(own)" = "$before" ]; then ok "a user's own server entry, saved profile and secret stay byte-identical"; else bad "generator rc=$rc5 or it changed the user's own entry, profile or secret"; fi
if lacks '[Oo]bsidian' "$T/gen5.log" && lacks 'local[.]vault' "$T/gen5.log"; then ok "the generator prints nothing about the user's own server"; else bad "generator output names the user's own server: $(grep -iE 'obsidian|local.vault' "$T/gen5.log" | tr '\n' ' ')"; fi
if [ "$(runs)" = "$FAKE" ]; then ok "the user's saved profile still starts the server with its secret"; else bad "the user's saved profile no longer starts the server"; fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
