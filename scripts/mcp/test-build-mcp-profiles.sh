#!/usr/bin/env bash
# test-build-mcp-profiles.sh — the generated MCP profiles must not
# carry secret env values; they live in 0600 files the launcher shim reads.
# Platforms tested: linux, macos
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
{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["-e","process.stdout.write(process.env.OBSIDIAN_API_KEY+'|'+process.env.OBSIDIAN_HOST)"],"env":{"OBSIDIAN_API_KEY":"$FAKE","OBSIDIAN_HOST":"127.0.0.1"}}}}
EOF
unset HIMMEL_MCP_SECRETS_DIR
export HOME="$T/home" USERPROFILE="$T/home" HIMMEL_MCP_PROFILES_OUT="$T/out"

node "$HERE/build-mcp-profiles.mjs" >"$T/gen.log" 2>&1
P="$T/out/local.vault.json"

if [ -f "$P" ] && lacks "$FAKE" "$P" "$T/gen.log"; then ok "profile and log carry no secret value"; else bad "secret value leaked into profile or log"; fi
S="$T/home/.config/himmel/mcp-secrets/obsidian-vault/OBSIDIAN_API_KEY"
mode="$(stat -c %a "$S" 2>/dev/null || stat -f %Lp "$S")" # gnu-ok: BSD stat -f fallback
if [ -f "$S" ] && [ "$mode" = "600" ] && [ "$(cat "$S")" = "$FAKE" ]; then ok "secret stored 0600 under ~/.config"; else bad "secret file missing or not 0600"; fi
if [ -f "$P" ] && grep -q '"OBSIDIAN_HOST": "127.0.0.1"' "$P"; then ok "non-secret env stays in the profile"; else bad "non-secret env dropped"; fi

out="$(node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["obsidian-vault"];
const {spawnSync}=require("child_process");
const r=spawnSync(p.command,p.args,{env:{...process.env,...(p.env||{})},encoding:"utf8"});
process.stdout.write(r.stdout||"")' "$P")"
if [ "$out" = "$FAKE|127.0.0.1" ]; then ok "launcher injects the secret into the server env"; else bad "launcher did not inject secret (got '${out:0:20}')"; fi

chmod 644 "$S"
out="$(node -e '
const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).mcpServers["obsidian-vault"];
const {spawnSync}=require("child_process");
const r=spawnSync(p.command,p.args,{env:{...process.env,...(p.env||{})},encoding:"utf8"});
process.stdout.write(String(r.status))' "$P")"
if [ "$out" = "1" ]; then ok "launcher refuses a 0644 secret file"; else bad "launcher accepted a 0644 secret file (status $out)"; fi

cat >"$T/home/.claude.json" <<EOF
{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["-e","0"],"env":{"OBSIDIAN_HOST":"127.0.0.1"}}}}
EOF
node "$HERE/build-mcp-profiles.mjs" >"$T/gen2.log" 2>&1
if [ ! -e "$S" ]; then ok "stale secret file removed when the last secret is dropped"; else bad "stale secret file survived"; fi

VAULT='"obsidian-vault":{"type":"stdio","command":"node","args":["-e","0"],"env":{"OBSIDIAN_HOST":"127.0.0.1"}}'
OP='"onepassword":{"type":"stdio","command":"node","args":["-e","0"],"env":{}}'
cat >"$T/home/.claude.json" <<EOF
{"mcpServers":{$VAULT,$OP}}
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
{"mcpServers":{"graphify":{"type":"stdio","command":"/opt/uv/bin/graphify-mcp","args":[],"env":{}},$VAULT,$OP}}
EOF
node "$HERE/build-mcp-profiles.mjs" >"$T/gen4.log" 2>&1; rc4=$?
if [ "$rc4" -eq 0 ] && [ -f "$G" ]; then ok "registry resolves without a ~/.claude.json"; else bad "generator rc=$rc4 needs ~/.claude.json even with a registry ($(tr '\n' ' ' <"$T/gen4.log"))"; fi

USERKEY="user-key-$$-not-real"
OURKEY="our-key-$$-not-real"
fresh() {
  export HOME="$T/$1/home" USERPROFILE="$T/$1/home" HIMMEL_MCP_PROFILES_OUT="$T/$1/out"
  R="$HOME/.config/himmel/mcp-secrets"; D="$R/obsidian-vault"; L="$T/$1/gen.log"
  mkdir -p "$HOME" "$HIMMEL_MCP_PROFILES_OUT"
}
ours() {
  printf '{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["-e","0"],"env":{%s}},%s,"graphify":{"type":"stdio","command":"node","args":["-e","0"]}}}\n' "$1" "$OP" >"$HOME/.claude.json"
}
userkey() { mkdir -p "$D"; printf '%s' "$USERKEY" >"$D/$1"; chmod 600 "$D/$1"; }
userrun() { node "$HERE/secret-launch.mjs" obsidian-vault node -e "process.stdout.write(process.env.$1||'')" 2>/dev/null; }
gen() { node "$HERE/build-mcp-profiles.mjs" >"$L" 2>&1; }
snap() {
  node -e '
const fs=require("fs"),path=require("path");
const walk=(d)=>fs.readdirSync(d).sort().flatMap((n)=>{const f=path.join(d,n),s=fs.statSync(f);
const at=f.startsWith(process.argv[1])?[s.ino,s.mtimeMs]:[];
return s.isDirectory()?walk(f):[[f,s.mode,...at,fs.readFileSync(f,"utf8")].join(" ")]});
process.stdout.write(process.argv.slice(1).flatMap(walk).join("\n"))' "$R" "$HIMMEL_MCP_PROFILES_OUT"
}

fresh other
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
userkey USER_OWN_TOKEN
gen
if [ "$(cat "$D/USER_OWN_TOKEN" 2>/dev/null)" = "$USERKEY" ] && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$OURKEY" ]; then ok "user key under another variable survives beside ours"; else bad "user key under another variable was removed"; fi
if [ "$(userrun USER_OWN_TOKEN)" = "$USERKEY" ]; then ok "user profile on a shared server still finds its key"; else bad "user profile on a shared server lost its key"; fi

fresh same
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
userkey OBSIDIAN_API_KEY
gen; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "user key under the same variable stays"; else bad "user key under the same variable was replaced (rc=$rc)"; fi
if [ "$(grep -c 'obsidian-vault.*OBSIDIAN_API_KEY' "$L")" = "1" ] && lacks "$USERKEY" "$L" && lacks "$OURKEY" "$L"; then ok "one line names the server and variable, no value"; else bad "kept key not reported in one value-free line"; fi
ours '"OBSIDIAN_HOST":"127.0.0.1"'
gen
if [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "user key stays when our entry drops the variable"; else bad "user key removed when our entry dropped the variable"; fi

fresh stale
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\",\"OLD_TOKEN\":\"$OURKEY\""
gen
W="$R/.generator-written.json"
wmode="$(stat -c %a "$W" 2>/dev/null || stat -f %Lp "$W" 2>/dev/null)" # gnu-ok: BSD stat -f fallback
if [ "$wmode" = "600" ] && grep -q OLD_TOKEN "$W" && lacks "$OURKEY" "$W"; then ok "written list is 0600 and holds names only"; else bad "written list missing, not 0600 or holds a value (mode '$wmode')"; fi
ours "\"OBSIDIAN_API_KEY\":\"$USERKEY\""
gen
if [ ! -e "$D/OLD_TOKEN" ] && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "generator-written file is removed when unneeded and updated when changed"; else bad "generator-written files not removed or updated"; fi
before="$(snap)"
gen; rc=$?
if [ "$rc" -eq 0 ] && [ -n "$before" ] && [ "$(snap)" = "$before" ]; then ok "a second run changes nothing"; else bad "a second run failed or changed files (rc=$rc)"; fi

fresh remote
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
gen
printf '{"mcpServers":{"obsidian-vault":{"type":"http","url":"http://127.0.0.1:9/mcp"},%s,"graphify":{"type":"stdio","command":"node"}}}\n' "$OP" >"$HOME/.claude.json"
gen; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$D/OBSIDIAN_API_KEY" ]; then ok "our key file is removed when the server turns remote"; else bad "our key file stays after the server turned remote (rc=$rc)"; fi

fresh unlisted
userkey KEPT_TOKEN
ours "\"OLD_TOKEN\":\"$OURKEY\",\"KEPT_TOKEN\":\"$OURKEY\""
gen
ours "\"KEPT_TOKEN\":\"$OURKEY\""
gen; rc=$?
gone=no; [ -e "$D/OLD_TOKEN" ] || gone=yes
userkey OLD_TOKEN
gen; rc2=$?
if [ "$rc$rc2$gone" = 00yes ] && [ "$(cat "$D/OLD_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "a removed name leaves the list when the remaining key is the user's"; else bad "a removed name stayed on the list and the user's new key was deleted"; fi

fresh raced
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
cat >"$T/raced.cjs" <<'EOF'
const fs = require("fs"), look = fs.lstatSync, write = fs.writeFileSync;
fs.lstatSync = (f, ...a) => { const r = look(f, ...a); if (!r && String(f).endsWith("OBSIDIAN_API_KEY")) write(f, process.env.RACED_KEY); return r; };
EOF
RACED_KEY="$USERKEY" NODE_OPTIONS="--require \"$T/raced.cjs\"" gen; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "a key file made while the generator runs is not replaced"; else bad "a key file made while the generator ran was replaced"; fi

fresh replaced
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
gen
cat >"$T/replaced.cjs" <<'EOF'
const fs = require("fs"), rm = fs.rmSync, write = fs.writeFileSync;
fs.rmSync = (f, ...a) => { rm(f, ...a); if (String(f).endsWith("OBSIDIAN_API_KEY")) write(f, process.env.RACED_KEY, { mode: 0o600 }); };
EOF
ours "\"OBSIDIAN_API_KEY\":\"changed-$OURKEY\""
RACED_KEY="$USERKEY" NODE_OPTIONS="--require \"$T/replaced.cjs\"" gen; rc=$?
gen; rc2=$?
if [ "$rc$rc2" = 00 ] && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "a user's file put where ours was being rewritten stays theirs"; else bad "a user's replacement was overwritten on the next run (rc=$rc,$rc2)"; fi

fresh swapped
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
gen
printf '%s' "$USERKEY" >"$T/swapped/shared"; chmod 600 "$T/swapped/shared"
cat >"$T/swapped.cjs" <<'EOF'
const fs = require("fs"), look = fs.lstatSync;
let swapped = false;
fs.lstatSync = (f, ...a) => {
  const r = look(f, ...a);
  if (!swapped && String(f).endsWith("OBSIDIAN_API_KEY")) { swapped = true; fs.rmSync(f); fs.symlinkSync(process.env.SHARED_KEY, f); }
  return r;
};
EOF
SHARED_KEY="$T/swapped/shared" NODE_OPTIONS="--require \"$T/swapped.cjs\"" gen; rc=$?
if [ "$rc" -eq 0 ] && [ -L "$D/OBSIDIAN_API_KEY" ]; then ok "a link swapped in during the run is kept"; else bad "a link swapped in during the run was replaced (rc=$rc)"; fi

fresh linked
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
gen
S="$T/linked/shared"
printf '%s' "$OURKEY" >"$S"; chmod 644 "$S"
ln -sf "$S" "$D/OBSIDIAN_API_KEY"
gen; rc=$?
smode="$(stat -c %a "$S" 2>/dev/null || stat -f %Lp "$S" 2>/dev/null)" # gnu-ok: BSD stat -f fallback
if [ "$rc" -eq 0 ] && [ "$smode" = "644" ]; then ok "a link put in place of our key file leaves its target's mode alone"; else bad "the target of a linked key file was changed (rc=$rc mode $smode)"; fi
ours '"OBSIDIAN_HOST":"127.0.0.1"'
gen; rc=$?
if [ "$rc" -eq 0 ] && [ -L "$D/OBSIDIAN_API_KEY" ]; then ok "the link stays when our entry drops the variable"; else bad "the user's link was removed (rc=$rc)"; fi

fresh loose
userkey OBSIDIAN_API_KEY
chmod 644 "$D/OBSIDIAN_API_KEY"
ours "\"OBSIDIAN_API_KEY\":\"$USERKEY\""
gen; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'OBSIDIAN_API_KEY.*chmod 600' "$L" && lacks "$USERKEY" "$L"; then ok "a kept key file that others can read is reported"; else bad "a kept key file the launcher refuses is not reported (rc=$rc)"; fi

userkey OBSIDIAN_API_KEY
chmod 644 "$D/OBSIDIAN_API_KEY"
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
gen; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'OBSIDIAN_API_KEY.*chmod 600' "$L"; then ok "an open mode is reported for a kept key with another value too"; else bad "a kept key with another value and an open mode is not reported (rc=$rc)"; fi

fresh cut
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
cat >"$T/cut.cjs" <<'EOF'
const fs = require("fs"), write = fs.writeFileSync;
fs.writeFileSync = (f, ...a) => { write(f, ...a); if (String(f).endsWith("OBSIDIAN_API_KEY")) process.exit(9); };
EOF
NODE_OPTIONS="--require \"$T/cut.cjs\"" gen
ours "\"OBSIDIAN_API_KEY\":\"$USERKEY\""
gen
if [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$OURKEY" ]; then ok "a key written by a run cut off before listing it is kept"; else bad "a key written by a run cut off before listing it is overwritten"; fi

fresh cutbefore
ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
cat >"$T/cutbefore.cjs" <<'EOF'
const fs = require("fs"), write = fs.writeFileSync;
fs.writeFileSync = (f, ...a) => { if (String(f).endsWith("OBSIDIAN_API_KEY")) process.exit(9); write(f, ...a); };
EOF
NODE_OPTIONS="--require \"$T/cutbefore.cjs\"" gen
mkdir -p "$D" && printf '%s' "$USERKEY" >"$D/OBSIDIAN_API_KEY"
gen
if [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$USERKEY" ]; then ok "a hand-made key file after a run cut off before the write is kept"; else bad "a hand-made key file after a run cut off before the write is overwritten"; fi

n=0
for damaged in '{' 'null' '[]' '5' '{"obsidian-vault":"OBSIDIAN_API_KEY"}' '{"obsidian-vault":["../OTHER_TOKEN"]}' '{"obsidian-vault":[["OLD_TOKEN"]]}'; do
  n=$((n+1)); fresh "damaged$n"
  ours "\"OBSIDIAN_API_KEY\":\"$OURKEY\""
  gen
  printf '%s' "$damaged" >"$R/.generator-written.json"
  ours "\"OBSIDIAN_API_KEY\":\"$USERKEY\""
  gen; rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^build-mcp-profiles: cannot read .*generator-written' "$L" && [ "$(cat "$D/OBSIDIAN_API_KEY" 2>/dev/null)" = "$OURKEY" ] && [ "$(cat "$R/.generator-written.json")" = "$damaged" ]; then ok "a list holding $damaged stops the run and leaves the key"; else bad "a list holding $damaged did not stop the run cleanly (rc=$rc)"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
