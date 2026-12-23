#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2015,SC2016
. "$(dirname "$0")/_migrate-scopes-fixture.sh"

seed_station
write_conf
make_project "$work/proj"
register_repo "$work/gone"

run_ctl migrate-scopes --dry-run
[ "$rc" -eq 0 ] || fail "a: --dry-run exited $rc: $out"
for want in "env HIMMEL_REPO" "env LUNA_VAULT_PATH" "env HANDOVER_DIR" "env CLAUDE_HUD_ALLOW_EXTRA_CMD" \
  "hook auto-approve-safe-bash" "hook block-edit-on-main" "hook block-read-secrets" "hook inject-initiative" \
  "hook end-session-wiki" "plugin himmel-ops@himmel" "plugin qmd@himmel" "marketplace himmel" \
  "statusLine statusLine" "mcp graphify"; do
  grep -qF -- "$want ->" <<< "$out" || fail "a: --dry-run does not list '$want': $out"
done
grep -qF "$work/gone" <<< "$out" && fail "a: a registry entry whose folder is gone is still a candidate: $out"
grep -q '^  passes$' <<< "$out" || fail "a: the listed sandbox does not read back: $out"
ok "a: --dry-run lists U1-U4, U6-U8, U10, U11 and U13, and drops a gone folder"

jq -e '.targets.user.items | has("station-env-keys") | not' "$state_file" >/dev/null || fail "b: fixture already records station-env-keys"
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "b: --remove exited $rc: $out"
left=$(rows) || fail "b: cannot list the user file"
[ "$(jq length <<< "$left")" = 0 ] || fail "b: residue left: $left"
jq -e '.theme == "dark" and .enabledPlugins["other@market"] == true' "$user_file" >/dev/null || fail "b: an operator entry was lost"
jq -e '(.env // {}) | (has("HIMMEL_REPO") or has("LUNA_VAULT_PATH") or has("HANDOVER_DIR")) | not' "$user_file" >/dev/null \
  || fail "b: a station key is still in the user env"
six_off b
ok "b: --remove clears the residue, U1-U3 included without a recorded station-env-keys entry"
run_ctl migrate-scopes --dry-run
grep -q '^  passes$' <<< "$out" || fail "b: the replacements do not read back after --remove: $out"
ok "b: the listed sandbox's replacements read back after --remove"

cwd="$work/cwd"
make_repo "$cwd"
mkdir -p "$cwd/.claude"
printf '{"permissions":{}}\n' > "$cwd/.claude/settings.json"
printf '{"mcpServers":{}}\n' > "$cwd/.mcp.json"
before_user=$(sha "$user_file")
before_shared=$(sha "$cwd/.claude/settings.json")
before_mcp=$(sha "$cwd/.mcp.json")

still_off() {
  local label="$1" red
  six_off "$label"
  [ "$(sha "$user_file")" = "$before_user" ] || fail "$label: the user file changed: $(cat "$user_file")"
  [ "$(sha "$cwd/.claude/settings.json")" = "$before_shared" ] || fail "$label: the current folder's shared file changed"
  [ "$(sha "$cwd/.mcp.json")" = "$before_mcp" ] || fail "$label: .mcp.json changed"
  [ ! -e "$cwd/.claude/settings.local.json" ] || fail "$label: a local file appeared in the current folder"
  report=$(cd "$cwd" && ctl status --json 2>/dev/null)
  jq -e '[.. | objects | select(has("id") and has("severity"))] | length > 0' <<< "$report" >/dev/null \
    || fail "$label: status --json reported no items: $report"
  red=$(jq -r --arg six "$six" '($six | split(" ")) as $s
    | [.. | objects | select(has("id") and has("severity")) | select((.id as $i | $s | index($i)) and .severity == "red") | .id] | join(" ")' <<< "$report") \
    || fail "$label: cannot read the status report"
  [ -z "$red" ] || fail "$label: red: $red"
  ok "$label"
}

run_in_cwd() {
  local label="$1"
  shift
  out=$(cd "$cwd" && ctl "$@" 2>&1) || fail "$label: himmelctl $* failed: $out"
}

run_in_cwd c ensure --yes
still_off "c: bare ensure leaves the six off"
run_in_cwd d ensure --items pre-commit-hooks --yes
still_off "d: ensure --items leaves the six off"
run_in_cwd e ensure --profile core --yes
still_off "e: ensure --profile leaves the six off"
run_in_cwd f scope set project --yes
six_off "f: scope set project"
jq -e --arg k "$cwd" '.targets[$k].items["wiring-pretooluse"].overrides.migratedOff | type == "string"' "$state_file" >/dev/null \
  || fail "f: the new target does not carry migratedOff: $(jq -c . "$state_file")"
still_off "f: scope set project keeps the record and wires none of the six"
run_in_cwd g scope set user --yes
still_off "g: scope set user keeps the six off"

got=$(node -e '
  const s = require(process.argv[1]);
  const manifest = { items: [{ id: "x", profiles: ["core"], scopes: ["user"] }] };
  const state = { targets: { user: { items: { x: { enabled: false, overrides: { consent: true } } } } } };
  console.log(s.reconcileTarget(state, manifest, {}, { profile: "core", scope: "user" }).items.x.enabled);
' "$anchor/scripts/himmelctl/lib/state.js") || fail "h: node failed"
[ "$got" = true ] || fail "h: a consent override that is not migratedOff no longer follows ensure --profile: $got"
ok "h: another consent override still follows ensure --profile"

got=$(node -e '
  const s = require(process.argv[1]);
  const from = { items: { x: { enabled: false, overrides: { migratedOff: "t", consent: "user" } } } };
  const state = { targets: { p: { items: { x: { enabled: true, overrides: { consent: "project", mine: 1 } } } } } };
  s.carryMigratedOff(state, from, "p");
  console.log(JSON.stringify(state.targets.p.items.x));
' "$anchor/scripts/himmelctl/lib/state.js") || fail "j: node failed"
[ "$got" = '{"enabled":false,"overrides":{"migratedOff":"t","consent":"project","mine":1}}' ] || fail "j: the project's own overrides were replaced: $got"
ok "j: scope set keeps an existing target's own overrides when it carries the marker"

ran="$work/statusline-unwire.ran"
printf '#!/usr/bin/env bash\n: > "%s"\n' "$ran" > "$anchor/scripts/lib/unwire-statusline.sh" || fail "i: cannot stub the statusline unwire"

reset_station
write_conf
run_ctl migrate-scopes --remove --yes
[ -e "$ran" ] || fail "i: control: a himmel statusLine did not reach the statusline unwire: rc=$rc $out"
rm -f "$ran"

reset_station
jq -n '{ theme: "dark", statusLine: { type: "command", command: "mine.sh" } }' > "$user_file" || fail "i: cannot write the fixture"
printf '{}\n' > "$claude_json"
before_user=$(sha "$user_file")
run_ctl migrate-scopes --remove --yes
[ "$rc" -eq 0 ] || fail "i: --remove exited $rc: $out"
[ ! -e "$ran" ] || fail "i: a statusLine unwire ran: $out"
[ "$(sha "$user_file")" = "$before_user" ] || fail "i: the hand-set statusLine changed: $(cat "$user_file")"
ok "i: a recorded wiring-statusline with no himmel statusLine leaves a hand-set one byte-identical"

echo "PASS: test-migrate-scopes-residue.sh"
