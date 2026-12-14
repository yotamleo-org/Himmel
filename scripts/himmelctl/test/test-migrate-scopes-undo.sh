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

echo "PASS: test-migrate-scopes-undo.sh"
