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
{"mcpServers":{"onepassword":{"type":"stdio","command":"node","args":["-e","process.stdout.write(process.env.OP_SERVICE_ACCOUNT_TOKEN+'|'+process.env.OP_HOST)"],"env":{"OP_SERVICE_ACCOUNT_TOKEN":"$FAKE","OP_HOST":"127.0.0.1"}}}}
EOF
unset HIMMEL_MCP_SECRETS_DIR
unset HIMMEL_MCP_ONDEMAND_FILE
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

USERKEY="user-key-$$-not-real"
OURKEY="our-key-$$-not-real"
fresh() {
  export HOME="$T/$1/home" USERPROFILE="$T/$1/home" HIMMEL_MCP_PROFILES_OUT="$T/$1/out"
  R="$HOME/.config/himmel/mcp-secrets"; D="$R/onepassword"; L="$T/$1/gen.log"
  mkdir -p "$HOME" "$HIMMEL_MCP_PROFILES_OUT"
}
ours() {
  printf '{"mcpServers":{"onepassword":{"type":"stdio","command":"node","args":["-e","0"],"env":{%s}},"graphify":{"type":"stdio","command":"node","args":["-e","0"]}}}\n' "$1" >"$HOME/.claude.json"
}
userkey() { mkdir -p "$D"; printf '%s' "$USERKEY" >"$D/$1"; chmod 600 "$D/$1"; }
userrun() { node "$HERE/secret-launch.mjs" onepassword node -e "process.stdout.write(process.env.$1||'')" 2>/dev/null; }
gen() { node "$HERE/build-mcp-profiles.mjs" >"$L" 2>&1; }
snap() {
  node -e '
const fs=require("fs"),path=require("path");
const walk=(d)=>fs.readdirSync(d).sort().flatMap((n)=>{const f=path.join(d,n),s=fs.statSync(f);
const at=f.startsWith(process.argv[1])?[s.ino,s.mtimeMs]:[];
return s.isDirectory()?walk(f):[[f,s.mode,...at,fs.readFileSync(f,"utf8")].join(" ")]});
process.stdout.write(process.argv.slice(1).flatMap(walk).join("\n"))' "$R" "$HIMMEL_MCP_PROFILES_OUT"
}

fresh second
ours '"SECOND_TOKEN":"second-fixture"'
second_home="$HOME"
second_out="$HIMMEL_MCP_PROFILES_OUT"
fresh overlap
ours '"FIRST_TOKEN":"first-fixture"'
userkey USER_OWN_TOKEN
cat >"$T/overlap.cjs" <<'EOF'
const fs = require("node:fs"), rename = fs.renameSync;
const { spawnSync } = require("node:child_process");
fs.renameSync = (src, dest) => {
  if (String(dest).endsWith(".generator-written.json")) {
    fs.renameSync = rename;
    const { SECOND_HOME, SECOND_OUT, SHARED_ROOT, RESULT } = process.env;
    const child = spawnSync(process.execPath, [process.argv[1]], {
      env: { ...process.env, NODE_OPTIONS: "", HOME: SECOND_HOME, USERPROFILE: SECOND_HOME,
        HIMMEL_MCP_PROFILES_OUT: SECOND_OUT, HIMMEL_MCP_SECRETS_DIR: SHARED_ROOT },
      timeout: 10000, encoding: "utf8",
    });
    fs.writeFileSync(RESULT, child.status + " " + child.stderr);
  }
  rename(src, dest);
};
EOF
SECOND_HOME="$second_home" SECOND_OUT="$second_out" SHARED_ROOT="$R" RESULT="$T/result" NODE_OPTIONS="--require \"$T/overlap.cjs\"" gen
rc=$?
if [ "$rc" -eq 0 ] && grep -q '^1 .*another.*running' "$T/result" && [ -z "$(ls -A "$second_out")" ]; then
  ok "a second generator stops with a clear message before writing profiles"
else bad "the second generator did not stop cleanly"; fi
if [ "$(cat "$D/FIRST_TOKEN")" = first-fixture ] && [ ! -e "$D/SECOND_TOKEN" ] &&
  [ "$(cat "$D/USER_OWN_TOKEN")" = "$USERKEY" ] &&
  node -e 'process.exit(String(Object.entries(require(process.argv[1])).map(([k, v]) => [k, Object.keys(v)])) === "onepassword,FIRST_TOKEN" ? 0 : 1)' "$R/.generator-written.json"; then
  ok "every generated file is listed and the hand-made file is unchanged"
else bad "overlap left an unlisted file or changed the hand-made file"; fi

fresh interrupted
ours '"FIRST_TOKEN":"first-fixture"'
cat >"$T/interrupted.cjs" <<'EOF'
const fs = require("node:fs"), write = fs.writeFileSync;
fs.writeFileSync = (f, ...args) => {
  if (String(f).endsWith("FIRST_TOKEN")) process.kill(process.pid, "SIGKILL");
  return write(f, ...args);
};
EOF
NODE_OPTIONS="--require \"$T/interrupted.cjs\"" gen; killed=$?
if [ "$killed" -eq 137 ] && gen && [ "$(cat "$D/FIRST_TOKEN")" = first-fixture ]; then
  ok "a killed generator does not block the next run"
else bad "a killed generator left generation blocked (status $killed)"; fi

fresh other
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
userkey USER_OWN_TOKEN
gen
if [ "$(cat "$D/USER_OWN_TOKEN" 2>/dev/null)" = "$USERKEY" ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$OURKEY" ]; then ok "user key under another variable survives beside ours"; else bad "user key under another variable was removed"; fi
if [ "$(userrun USER_OWN_TOKEN)" = "$USERKEY" ]; then ok "user profile on a shared server still finds its key"; else bad "user profile on a shared server lost its key"; fi

fresh same
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
userkey OP_SERVICE_ACCOUNT_TOKEN
gen; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "user key under the same variable stays"; else bad "user key under the same variable was replaced (rc=$rc)"; fi
if [ "$(grep -c 'onepassword.*OP_SERVICE_ACCOUNT_TOKEN' "$L")" = "1" ] && lacks "$USERKEY" "$L" && lacks "$OURKEY" "$L"; then ok "one line names the server and variable, no value"; else bad "kept key not reported in one value-free line"; fi
ours '"OP_HOST":"127.0.0.1"'
gen
if [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "user key stays when our entry drops the variable"; else bad "user key removed when our entry dropped the variable"; fi

fresh stale
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\",\"OLD_TOKEN\":\"$OURKEY\""
gen
W="$R/.generator-written.json"
wmode="$(stat -c %a "$W" 2>/dev/null || stat -f %Lp "$W" 2>/dev/null)" # gnu-ok: BSD stat -f fallback
if [ "$wmode" = "600" ] && grep -q OLD_TOKEN "$W" && lacks "$OURKEY" "$W"; then ok "written list is 0600 and holds no value"; else bad "written list missing, not 0600 or holds a value (mode '$wmode')"; fi
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$USERKEY\""
gen
if [ ! -e "$D/OLD_TOKEN" ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "generator-written file is removed when unneeded and updated when changed"; else bad "generator-written files not removed or updated"; fi
before="$(snap)"
gen; rc=$?
if [ "$rc" -eq 0 ] && [ -n "$before" ] && [ "$(snap)" = "$before" ]; then ok "a second run changes nothing"; else bad "a second run failed or changed files (rc=$rc)"; fi

fresh remote
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
gen
printf '{"mcpServers":{"onepassword":{"type":"http","url":"http://127.0.0.1:9/mcp"},"graphify":{"type":"stdio","command":"node"}}}\n' >"$HOME/.claude.json"
gen; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$D/OP_SERVICE_ACCOUNT_TOKEN" ]; then ok "our key file is removed when the server turns remote"; else bad "our key file stays after the server turned remote (rc=$rc)"; fi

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
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
cat >"$T/raced.cjs" <<'EOF'
const fs = require("fs"), look = fs.lstatSync, write = fs.writeFileSync;
fs.lstatSync = (f, ...a) => { const r = look(f, ...a); if (!r && String(f).endsWith("OP_SERVICE_ACCOUNT_TOKEN")) write(f, process.env.RACED_KEY); return r; };
EOF
RACED_KEY="$USERKEY" NODE_OPTIONS="--require \"$T/raced.cjs\"" gen; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "a key file made while the generator runs is not replaced"; else bad "a key file made while the generator ran was replaced"; fi

fresh replaced
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
gen
cat >"$T/replaced.cjs" <<'EOF'
const fs = require("fs"), rm = fs.rmSync, write = fs.writeFileSync;
fs.rmSync = (f, ...a) => { rm(f, ...a); if (String(f).endsWith("OP_SERVICE_ACCOUNT_TOKEN")) write(f, process.env.RACED_KEY, { mode: 0o600 }); };
EOF
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"changed-$OURKEY\""
RACED_KEY="$USERKEY" NODE_OPTIONS="--require \"$T/replaced.cjs\"" gen; rc=$?
gen; rc2=$?
if [ "$rc$rc2" = 00 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "a user's file put where ours was being rewritten stays theirs"; else bad "a user's replacement was overwritten on the next run (rc=$rc,$rc2)"; fi

fresh swapped
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
gen
printf '%s' "$USERKEY" >"$T/swapped/shared"; chmod 600 "$T/swapped/shared"
cat >"$T/swapped.cjs" <<'EOF'
const fs = require("fs"), look = fs.lstatSync;
let swapped = false;
fs.lstatSync = (f, ...a) => {
  const r = look(f, ...a);
  if (!swapped && String(f).endsWith("OP_SERVICE_ACCOUNT_TOKEN")) { swapped = true; fs.rmSync(f); fs.symlinkSync(process.env.SHARED_KEY, f); }
  return r;
};
EOF
SHARED_KEY="$T/swapped/shared" NODE_OPTIONS="--require \"$T/swapped.cjs\"" gen; rc=$?
if [ "$rc" -eq 0 ] && [ -L "$D/OP_SERVICE_ACCOUNT_TOKEN" ]; then ok "a link swapped in during the run is kept"; else bad "a link swapped in during the run was replaced (rc=$rc)"; fi

fresh linked
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
gen
S="$T/linked/shared"
printf '%s' "$OURKEY" >"$S"; chmod 644 "$S"
ln -sf "$S" "$D/OP_SERVICE_ACCOUNT_TOKEN"
gen; rc=$?
smode="$(stat -c %a "$S" 2>/dev/null || stat -f %Lp "$S" 2>/dev/null)" # gnu-ok: BSD stat -f fallback
if [ "$rc" -eq 0 ] && [ "$smode" = "644" ]; then ok "a link put in place of our key file leaves its target's mode alone"; else bad "the target of a linked key file was changed (rc=$rc mode $smode)"; fi
ours '"OP_HOST":"127.0.0.1"'
gen; rc=$?
if [ "$rc" -eq 0 ] && [ -L "$D/OP_SERVICE_ACCOUNT_TOKEN" ]; then ok "the link stays when our entry drops the variable"; else bad "the user's link was removed (rc=$rc)"; fi

fresh loose
userkey OP_SERVICE_ACCOUNT_TOKEN
chmod 644 "$D/OP_SERVICE_ACCOUNT_TOKEN"
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$USERKEY\""
gen; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'OP_SERVICE_ACCOUNT_TOKEN.*chmod 600' "$L" && lacks "$USERKEY" "$L"; then ok "a kept key file that others can read is reported"; else bad "a kept key file the launcher refuses is not reported (rc=$rc)"; fi

userkey OP_SERVICE_ACCOUNT_TOKEN
chmod 644 "$D/OP_SERVICE_ACCOUNT_TOKEN"
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
gen; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'OP_SERVICE_ACCOUNT_TOKEN.*chmod 600' "$L"; then ok "an open mode is reported for a kept key with another value too"; else bad "a kept key with another value and an open mode is not reported (rc=$rc)"; fi

quiet() { lacks "$USERKEY" "$L" && lacks "$OURKEY" "$L" && ! grep -qE '[0-9a-f]{64}' "$L"; }
named() { [ "$(grep -c 'kept.*onepassword.*OP_SERVICE_ACCOUNT_TOKEN' "$L")" = "1" ]; }
for edit in changed dropped; do
  fresh "hand$edit"
  ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
  gen
  userkey OP_SERVICE_ACCOUNT_TOKEN
  if [ "$edit" = changed ]; then ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"changed-$OURKEY\""; else ours '"OP_HOST":"127.0.0.1"'; fi
  gen; rc=$?
  if [ "$rc" -eq 0 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "your own value in a listed file survives a $edit entry"; else bad "your own value in a listed file is lost on a $edit entry (rc=$rc)"; fi
  if named && quiet; then ok "one line names the listed file of a $edit entry, no value"; else bad "the kept listed file of a $edit entry is not named in one value-free line"; fi
done

oldlist() {
  fresh "$1"
  ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
  gen
  printf '{"onepassword":["OP_SERVICE_ACCOUNT_TOKEN"]}' >"$R/.generator-written.json"
}
oldlist oldours
gen; rc=$?
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"changed-$OURKEY\""
gen; rc2=$?
if [ "$rc$rc2" = 00 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "changed-$OURKEY" ] && grep -qE '"OP_SERVICE_ACCOUNT_TOKEN": "[0-9a-f]{64}"' "$R/.generator-written.json"; then ok "a names-only list takes over a file that equals the entry"; else bad "a names-only list is not taken over (rc=$rc,$rc2)"; fi
oldlist oldtheirs
userkey OP_SERVICE_ACCOUNT_TOKEN
gen; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ] && named && quiet; then ok "a names-only list keeps and names a file that differs from the entry"; else bad "a names-only list lets your own value be replaced (rc=$rc)"; fi

fresh cut
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
cat >"$T/cut.cjs" <<'EOF'
const fs = require("fs"), write = fs.writeFileSync;
fs.writeFileSync = (f, ...a) => { write(f, ...a); if (String(f).endsWith("OP_SERVICE_ACCOUNT_TOKEN")) process.exit(9); };
EOF
NODE_OPTIONS="--require \"$T/cut.cjs\"" gen
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$USERKEY\""
gen
if [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$OURKEY" ]; then ok "a key written by a run cut off before listing it is kept"; else bad "a key written by a run cut off before listing it is overwritten"; fi

fresh cutbefore
ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
cat >"$T/cutbefore.cjs" <<'EOF'
const fs = require("fs"), write = fs.writeFileSync;
fs.writeFileSync = (f, ...a) => { if (String(f).endsWith("OP_SERVICE_ACCOUNT_TOKEN")) process.exit(9); write(f, ...a); };
EOF
NODE_OPTIONS="--require \"$T/cutbefore.cjs\"" gen
mkdir -p "$D" && printf '%s' "$USERKEY" >"$D/OP_SERVICE_ACCOUNT_TOKEN"
gen
if [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$USERKEY" ]; then ok "a hand-made key file after a run cut off before the write is kept"; else bad "a hand-made key file after a run cut off before the write is overwritten"; fi

n=0
for damaged in '{' 'null' '[]' '5' '{"onepassword":"OP_SERVICE_ACCOUNT_TOKEN"}' '{"onepassword":["../OTHER_TOKEN"]}' '{"onepassword":[["OLD_TOKEN"]]}' '{"onepassword":{"OP_SERVICE_ACCOUNT_TOKEN":"x"}}' '{"onepassword":{"../OTHER_TOKEN":"0000000000000000000000000000000000000000000000000000000000000000"}}'; do
  n=$((n+1)); fresh "damaged$n"
  ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$OURKEY\""
  gen
  printf '%s' "$damaged" >"$R/.generator-written.json"
  ours "\"OP_SERVICE_ACCOUNT_TOKEN\":\"$USERKEY\""
  gen; rc=$?
  if [ "$rc" -ne 0 ] && grep -q '^build-mcp-profiles: cannot read .*generator-written' "$L" && [ "$(cat "$D/OP_SERVICE_ACCOUNT_TOKEN" 2>/dev/null)" = "$OURKEY" ] && [ "$(cat "$R/.generator-written.json")" = "$damaged" ]; then ok "a list holding $damaged stops the run and leaves the key"; else bad "a list holding $damaged did not stop the run cleanly (rc=$rc)"; fi
done

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
