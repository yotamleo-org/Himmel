#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2015,SC2016
. "$(dirname "$0")/_migrate-scopes-fixture.sh"

seed_station
write_conf
make_project "$work/proj"
cp "$user_file" "$work/user.pre"
target_pre=$(jq -c .targets.user "$state_file")
graphify_pre=$(jq -c .mcpServers.graphify "$claude_json")

run_ctl migrate-scopes --undo
[ "$rc" -ne 0 ] && grep -q 'nothing to undo' <<< "$out" || fail "a: --undo with no record: rc=$rc $out"
ok "a: --undo with no recorded pre-state says so"

run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "b: --remove failed: $out"
cmp -s "$user_file" "$work/user.pre" && fail "b: --remove changed nothing"
grep -qF "\"$user_file\"" "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" || fail "b: the user file pre-state is not in the provenance ledger"
jq -e '.mcpServers | has("graphify") | not' "$claude_json" >/dev/null || fail "b: graphify still registered"
jq '.numStartups = 7' "$claude_json" > "$work/t" && mv "$work/t" "$claude_json"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] && grep -q 'nothing to remove' <<< "$out" || fail "b: a second --remove: rc=$rc $out"
ok "b: --remove records the pre-state, and a second run changes nothing"

run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "c: --undo failed: $out"
cmp -s "$user_file" "$work/user.pre" || fail "c: the user file is not byte-identical"
[ "$(jq -c .targets.user "$state_file")" = "$target_pre" ] || fail "c: targets.user is not restored: $(jq -c .targets.user "$state_file")"
[ "$(jq -c .mcpServers.graphify "$claude_json")" = "$graphify_pre" ] || fail "c: the graphify entry is not restored"
[ "$(jq .numStartups "$claude_json")" = 7 ] || fail "c: a later .claude.json change was lost"
ok "c: --undo restores the user file, the record and the graphify entry"

run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "d: --remove failed: $out"
jq '.theme = "light"' "$user_file" > "$work/t" && mv "$work/t" "$user_file"
changed=$(sha "$user_file")
run_ctl migrate-scopes --undo
[ "$rc" -ne 0 ] && grep -q 'changed since --remove' <<< "$out" || fail "d: --undo overwrote a later edit: rc=$rc $out"
[ "$(sha "$user_file")" = "$changed" ] || fail "d: the user file was written"
six_off d
ok "d: --undo refuses rather than drop an edit made after --remove"

jq --arg a "$anchor" '.env.HIMMEL_REPO = $a' "$user_file" > "$work/t" && mv "$work/t" "$user_file"
cp "$user_file" "$work/user.edited"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "e: --remove after a later edit failed: $out"
run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "e: --undo failed: $out"
cmp -s "$user_file" "$work/user.edited" || fail "e: an edit made between two removes was lost: $(cat "$user_file")"
ok "e: a remove after a later edit takes a new pre-state, so --undo keeps the edit"

reset_station
write_conf
rm -f "$HOME/.claude/himmel/"migrate-scopes-undo.json*
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "f: --remove failed: $out"
jq '.targets.user.lastEnsured = "later"' "$state_file" > "$work/t" && mv "$work/t" "$state_file"
run_ctl migrate-scopes --undo
[ "$rc" -ne 0 ] && grep -q 'changed since --remove' <<< "$out" || fail "f: --undo dropped a later record change: rc=$rc $out"
[ "$(jq -r .targets.user.lastEnsured "$state_file")" = later ] || fail "f: the record was written"
ok "f: --undo refuses rather than drop a record change made after --remove"

reset_station
write_conf
cp "$work/bin/claude" "$work/claude.ok"
printf '#!/usr/bin/env bash\nexit 1\n' > "$work/bin/claude"
run_ctl migrate-scopes --remove --yes
[ "$rc" -ne 0 ] || fail "g: --remove passed with a failing unwire: $out"
cp "$work/claude.ok" "$work/bin/claude"
jq '.theme = "light"' "$user_file" > "$work/t" && mv "$work/t" "$user_file"
changed=$(sha "$user_file")
run_ctl migrate-scopes --undo
[ "$rc" -ne 0 ] && grep -q 'changed since --remove' <<< "$out" || fail "g: --undo dropped an edit made after a failed --remove: rc=$rc $out"
[ "$(sha "$user_file")" = "$changed" ] || fail "g: the user file was written"
ok "g: after a failed --remove, --undo still refuses rather than drop a later edit"

reset_station
write_conf
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "h: --remove failed: $out"
jq '.mcpServers.graphify = { type: "stdio", command: "graphify-new" }' "$claude_json" > "$work/t" && mv "$work/t" "$claude_json"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "h: the second --remove failed: $out"
run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "h: --undo failed: $out"
[ "$(jq -r .mcpServers.graphify.command "$claude_json")" = graphify-new ] || fail "h: --undo lost the newer graphify registration: $(cat "$claude_json")"
ok "h: a graphify registration made between two removes is the one --undo restores"

reset_station
write_conf
cp "$work/claude.ok" "$work/bin/claude"
sed -i.bak "s|^  exit\$|  jq '.targets.user.lastEnsured = \"during\"' \"$state_file\" > \"\$f.s\" \&\& mv \"\$f.s\" \"$state_file\"; exit|" "$work/bin/claude" \
  || fail "i: cannot edit the fake claude"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "i: --remove failed: $out"
cp "$work/claude.ok" "$work/bin/claude"
run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "i: --undo failed: $out"
[ "$(jq -r .targets.user.lastEnsured "$state_file")" = during ] || fail "i: --undo erased a record change made while --remove ran: $(jq -c .targets.user "$state_file")"
ok "i: --undo keeps a record change made while --remove ran"

reset_station
write_conf
cp "$work/claude.ok" "$work/bin/claude"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "j: --remove failed: $out"
jq '.mcpServers.graphify = { type: "stdio", command: "graphify-new" }' "$claude_json" > "$work/t" && mv "$work/t" "$claude_json"
sed -i.bak "s|^  exit\$|  jq '.targets.user.lastEnsured = \"during\"' \"$state_file\" > \"\$f.s\" \&\& mv \"\$f.s\" \"$state_file\"; exit|" "$work/bin/claude" \
  || fail "j: cannot edit the fake claude"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "j: the second --remove failed: $out"
cp "$work/claude.ok" "$work/bin/claude"
run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "j: --undo failed: $out"
jq -e '.targets.user | .lastEnsured == "during" and .items["graphify-mcp"].enabled == true and (.items["graphify-mcp"].overrides | has("migratedOff") | not)' "$state_file" >/dev/null \
  || fail "j: --undo left the items marked off: $(jq -c .targets.user "$state_file")"
ok "j: a record change during a second --remove keeps the first pre-state of the marked items"

cat > "$work/plant.js" <<'JS'
const fs = require('fs');
const write = fs.writeFileSync;
const seen = new Set();
fs.writeFileSync = function (file, ...rest) {
  const m = /^(.*)\.(migrate|unwire)\.[^/\\]*$/.exec(String(file));
  if (m && !seen.has(m[1])) {
    seen.add(m[1]);
    try { fs.symlinkSync(process.env.PLANT_VICTIM, `${m[1]}.${m[2]}.${process.pid}`); } catch {}
  }
  return write.call(this, file, ...rest);
};
JS

reset_station
write_conf
rm -f "$HOME/.claude/himmel/"migrate-scopes-undo.json*
printf 'keep' > "$work/victim-migrate"
PLANT_VICTIM="$work/victim-migrate" NODE_OPTIONS="--require $work/plant.js" run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "k: --remove failed: $out"
[ "$(cat "$work/victim-migrate")" = keep ] || fail "k: the settings file was not written in one step"
[ ! -L "$user_file" ] || fail "k: the user file became a link"
ok "k: migrate-scopes writes settings in one step"

chmod 640 "$user_file"
printf 'keep' > "$work/victim-undo"
rm -f "$user_file".migrate.*
PLANT_VICTIM="$work/victim-undo" NODE_OPTIONS="--require $work/plant.js" run_ctl migrate-scopes --undo
[ "$rc" -eq 0 ] || fail "m: --undo failed: $out"
[ "$(cat "$work/victim-undo")" = keep ] || fail "m: the settings file was not written in one step"
[ ! -L "$user_file" ] && cmp -s "$user_file" "$work/user.pre" || fail "m: --undo did not restore the user file"
[ "$(stat -c %a "$user_file" 2>/dev/null || stat -f %Lp "$user_file")" = 640 ] || fail "m: --undo lost the file's mode"
ok "m: --undo restores the settings in one step"

printf '{"enabledPlugins":{"x@himmel":true},"model":"m"}\n' > "$HOME/.claude/settings.json"
printf 'keep' > "$work/victim-strip"
PLANT_VICTIM="$work/victim-strip" NODE_OPTIONS="--require $work/plant.js" node -e '
const { spawnSync } = require("child_process");
const { unwireCommand } = require(process.argv[1]);
const c = unwireCommand({ unwire: { type: "settings-strip", file: "~/.claude/settings.json", keys: ["/enabledPlugins/x@himmel"] } },
  { scope: "user", env: process.env, repoRoot: process.argv[2] });
process.exit(spawnSync(c.cmd, c.args, { stdio: "inherit" }).status);
' "$repo_root/scripts/himmelctl/lib/install-engine.js" "$repo_root" || fail "l: the strip failed"
[ "$(cat "$work/victim-strip")" = keep ] || fail "l: the settings file was not written in one step"
[ ! -L "$HOME/.claude/settings.json" ] && [ "$(jq -c . "$HOME/.claude/settings.json")" = '{"model":"m"}' ] || fail "l: the strip did not take effect"
ok "l: the uninstall strip writes settings in one step"

echo "PASS: test-migrate-scopes-undo.sh"
