#!/usr/bin/env bash
# test-adopt-user-luna.sh — user/luna scope, HANDOVER_DIR, hook re-wire and qmd dry-run scenarios.
# Promise: adopt.sh wires the user scope, luna vault, handover dir and hook re-wire without clobbering what the adopter already has.

# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
unset HIMMEL_CONFIG_DIR

user_rules() {
home="$work/user-home"; mkdir -p "$home/.gemini"
HOME="$home" bash "$adopt" --profile core --scope user --target "$work/ignored" >/dev/null
us="$home/.claude/settings.json"
[ -f "$us" ] || fail "core/user did not write ~/.claude/settings.json"
[ "$(jq '.hooks.PreToolUse | length' "$us")" = "3" ] || fail "core/user expected 3 PreToolUse hooks"
us_cmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$us")
# shellcheck disable=SC2016  # literal $CLAUDE_PROJECT_DIR globs below, not expansions
case "$us_cmd" in
  *'$CLAUDE_PROJECT_DIR'*) fail "user-scope must not use \$CLAUDE_PROJECT_DIR ($us_cmd)" ;;
  */scripts/hooks/*) : ;;
  *) fail "user-scope hook command unexpected: $us_cmd" ;;
esac
[ ! -d "$work/ignored/scripts" ] || fail "core/user must NOT copy scripts into a repo"
echo "ok: core/user wires ~/.claude to himmel abs path, copies no scripts"

for rules in "$home/.claude/CLAUDE.md" "$home/.codex/AGENTS.md" "$home/.gemini/GEMINI.md"; do
  [ ! -e "$rules" ] || fail "default user-scope adopt wrote $rules"
done
if HOME="$home" bash "$adopt" --profile core --scope user --with-user-rules --repair-matchers --target "$work/ignored" >/dev/null 2>&1; then
  fail "repair-only adoption accepted --with-user-rules"
fi
HOME="$home" bash "$adopt" --profile core --scope user --with-user-rules --target "$work/ignored" >/dev/null
MARKER="HIMMEL:working-principles"
[ -f "$home/.claude/CLAUDE.md" ] || fail "control: --scope user did not write ~/.claude/CLAUDE.md"
grep -q -- "<!-- BEGIN $MARKER -->" "$home/.claude/CLAUDE.md" \
  || fail "control: ~/.claude/CLAUDE.md missing the working-principles marker"
[ -f "$home/.codex/AGENTS.md" ] || fail "control: --scope user did not write ~/.codex/AGENTS.md"
grep -q -- "<!-- BEGIN $MARKER -->" "$home/.codex/AGENTS.md" \
  || fail "control: ~/.codex/AGENTS.md missing the working-principles marker"
cmp -s "$home/.claude/CLAUDE.md" "$home/.codex/AGENTS.md" || fail "Codex working principles differ"
cmp -s "$home/.claude/CLAUDE.md" "$home/.gemini/GEMINI.md" || fail "Gemini working principles differ"
echo "ok: personal instructions are opt-in and share four generic principles"
}

luna_projects() {
vault="$work/vault"
HOME="$base_home" bash "$adopt" --profile luna --target "$vault" >/dev/null
[ -f "$vault/README.md" ] || fail "luna profile did not scaffold the vault (README.md missing)"
shared_station_keys() { jq -c '[(.env // {}) | keys[] | select(. == "HIMMEL_REPO" or . == "LUNA_VAULT_PATH" or . == "HANDOVER_DIR")]' "$1/.claude/settings.json" 2>/dev/null || echo '[]'; }
local_key() { jq -r --arg k "$2" '.env[$k] // "ABSENT"' "$1/.claude/settings.local.json" 2>/dev/null || echo ABSENT; }
[ "$(shared_station_keys "$vault")" = "[]" ] || fail "luna/project wrote a station key into the shared settings.json ($(shared_station_keys "$vault"))"
[ "$(local_key "$vault" LUNA_VAULT_PATH)" = "ABSENT" ] || fail "luna/project copied a LUNA_VAULT_PATH himmel.conf does not set"
jq -e '[.hooks.SessionEnd[]?.hooks[].command | select(test("end-session-wiki"))] | length == 1' "$vault/.claude/settings.local.json" >/dev/null 2>&1 \
  || fail "luna/project did not wire the SessionEnd hook into the local file"
echo "ok: luna/project scaffolds the vault, wires the SessionEnd hook locally and writes no station key into the shared file"

for hist_profile in core luna; do
  hist_home="$work/history-home-$hist_profile"; mkdir -p "$hist_home"
  hist_file="$hist_home/.claude/settings.json"
  [ "$hist_profile" = luna ] || mkdir -p "$work/history-$hist_profile"
  out=$(HOME="$hist_home" bash "$adopt" --profile "$hist_profile" --scope project --target "$work/history-$hist_profile" --dry-run 2>&1) || fail "$hist_profile dry run failed: $out"
  grepq "$out" -F "DRY: would set cleanupPeriodDays to 180 in $hist_file" || fail "$hist_profile dry run does not show the history period: $out"
  [ ! -e "$hist_file" ] || fail "$hist_profile dry run wrote the user settings"
  HOME="$hist_home" bash "$adopt" --profile "$hist_profile" --scope project --target "$work/history-$hist_profile" >/dev/null || fail "$hist_profile install failed"
  [ "$(jq .cleanupPeriodDays "$hist_file")" = 180 ] || fail "$hist_profile project install did not set the history period"
done
echo "ok: a project install sets the session history period in the user settings, a dry run only shows it"

preserve_vault="$work/preserve-vault"
preserve_target="$work/preserve-target"; mkdir -p "$preserve_target/.claude"
printf '%s' '{"env":{"HANDOVER_DIR":"/some/operator/chosen/handovers"}}' > "$preserve_target/.claude/settings.json"
HOME="$base_home" bash "$adopt" --profile luna --target "$preserve_target" --luna-target "$preserve_vault" >/dev/null 2>&1
[ "$(shared_station_keys "$preserve_target")" = "[]" ] || fail "preserve: the shared env.HANDOVER_DIR was not stripped"
[ "$(local_key "$preserve_target" HANDOVER_DIR)" = "/some/operator/chosen/handovers" ] \
  || fail "preserve: the operator's HANDOVER_DIR did not reach the local file ([$(local_key "$preserve_target" HANDOVER_DIR)])"
echo "ok: a re-adopt moves an existing shared env.HANDOVER_DIR to the local file (reproduces, not resets)"

preserve_vault2="$work/preserve-vault2"
preserve_target2="$work/preserve-target2"; mkdir -p "$preserve_target2"
printf 'HANDOVER_DIR=/some/dotenv/handovers\n' > "$preserve_target2/.env"
HOME="$base_home" bash "$adopt" --profile luna --target "$preserve_target2" --luna-target "$preserve_vault2" >/dev/null 2>&1
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$preserve_target2/.claude/settings.json" 2>/dev/null || echo ABSENT)
[ "$hd" = "ABSENT" ] || fail "project .env preserve: the project .env HANDOVER_DIR was shadowed by a settings.json write ([$hd])"
[ "$(local_key "$preserve_target2" HANDOVER_DIR)" = "ABSENT" ] || fail "project .env preserve: the project .env HANDOVER_DIR was shadowed by a local settings write"
echo "ok: preserves an existing project .env HANDOVER_DIR (no settings env shadows it)"

inline_setdir="$(dirname "$adopt")/handover/set-handover-dir.sh"
inline_target2="$work/inline-target2"; mkdir -p "$inline_target2"
inline_vault2="$work/inline-vault2"
printf 'USER_SLUG=x\nHANDOVER_DIR=/stale/vault/handovers\n' > "$inline_target2/.env"
bash "$inline_setdir" --inline --env-file "$inline_target2/.env" >/dev/null 2>&1 || fail "inline choice: set-handover-dir.sh --inline failed"
bash "$inline_setdir" --inline --env-file "$inline_target2/.env" >/dev/null 2>&1 || fail "inline choice: the second --inline failed"
HOME="$base_home" bash "$adopt" --profile luna --target "$inline_target2" --luna-target "$inline_vault2" >/dev/null 2>&1 || fail "inline choice: the first adopt failed"
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$inline_target2/.claude/settings.json" 2>/dev/null || echo ABSENT)
[ "$hd" = "ABSENT" ] || fail "inline choice: re-adopt pinned a root over the inline choice ([$hd])"
[ "$(grep -c '^HANDOVER_DIR=' "$inline_target2/.env")" = "1" ] || fail "inline choice: .env does not hold exactly one HANDOVER_DIR line"
[ "$(grep '^HANDOVER_DIR=' "$inline_target2/.env")" = "HANDOVER_DIR=" ] || fail "inline choice: the stale .env path was not replaced by the empty record"
HOME="$base_home" bash "$adopt" --profile luna --target "$inline_target2" --luna-target "$inline_vault2" >/dev/null 2>&1 || fail "inline choice: the second adopt failed"
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$inline_target2/.claude/settings.json" 2>/dev/null || echo ABSENT)
[ "$hd" = "ABSENT" ] || fail "inline choice: the second re-adopt pinned a root ([$hd])"
echo "ok: an inline choice (empty .env HANDOVER_DIR=) survives re-adopt and a repeated choice adds no line"

confhome="$work/confhome"; mkdir -p "$confhome/.himmel"
printf 'HANDOVER_DIR=/some/conf/handovers\n' > "$confhome/.himmel/himmel.conf"
preserve_vault3="$work/preserve-vault3"
preserve_target3="$work/preserve-target3"; mkdir -p "$preserve_target3"
HOME="$confhome" bash "$adopt" --profile luna --target "$preserve_target3" --luna-target "$preserve_vault3" >/dev/null 2>&1
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$preserve_target3/.claude/settings.json" 2>/dev/null || echo ABSENT)
[ "$hd" = "ABSENT" ] || fail "preserve: himmel.conf-configured HANDOVER_DIR was written into the shared settings.json ([$hd])"
[ "$(local_key "$preserve_target3" HANDOVER_DIR)" = "/some/conf/handovers" ] \
  || fail "preserve: the himmel.conf HANDOVER_DIR did not reach the local file ([$(local_key "$preserve_target3" HANDOVER_DIR)])"
echo "ok: a himmel.conf HANDOVER_DIR is copied into the local file, not the shared one"

emptyhome="$work/emptyhome"; mkdir -p "$emptyhome/.himmel"
printf 'HANDOVER_DIR=\n' > "$emptyhome/.himmel/himmel.conf"
empty_vault="$work/empty-vault"
empty_target="$work/empty-target"; mkdir -p "$empty_target"
HOME="$emptyhome" bash "$adopt" --profile luna --target "$empty_target" --luna-target "$empty_vault" >/dev/null 2>&1
[ "$(local_key "$empty_target" HANDOVER_DIR)" = "ABSENT" ] || fail "empty: an empty HANDOVER_DIR= in himmel.conf was copied as a value"
echo "ok: an empty himmel.conf HANDOVER_DIR= does not count as configured"

qhome="$work/qhome"; mkdir -p "$qhome/.himmel"
printf 'HANDOVER_DIR=""\n' > "$qhome/.himmel/himmel.conf"
q_vault="$work/q-vault"
q_target="$work/q-target"; mkdir -p "$q_target"
HOME="$qhome" bash "$adopt" --profile luna --target "$q_target" --luna-target "$q_vault" >/dev/null 2>&1
[ "$(shared_station_keys "$q_target")" = "[]" ] || fail "quoted-empty: a station key reached the shared settings.json"
echo "ok: a quoted-empty himmel.conf HANDOVER_DIR writes no shared station key"

relhome="$work/relhome"; mkdir -p "$relhome"
relbase="$work/relbase"; mkdir -p "$relbase"
( cd "$relbase" && HOME="$relhome" bash "$adopt" --profile luna --scope user --luna-target "rel-vault" >/dev/null )
relsettings="$relhome/.claude/settings.json"
hd=$(jq -r '.env.HANDOVER_DIR' "$relsettings" 2>/dev/null)
expected_rel="$(norm "$relbase/rel-vault/handovers")"
[ "$hd" = "$expected_rel" ] || fail "canonicalize: relative --luna-target persisted a wrong/non-canonical HANDOVER_DIR ([$hd] != [$expected_rel])"
case "$hd" in /*|[A-Za-z]:/*) : ;; *) fail "canonicalize: HANDOVER_DIR is not absolute: $hd" ;; esac
echo "ok: canonicalizes a relative --luna-target to an absolute HANDOVER_DIR"

inline_vault="$work/inline-vault"
inline_target="$work/inline-target"; mkdir -p "$inline_target"
HOME="$base_home" bash "$adopt" --profile luna --target "$inline_target" --luna-target "$inline_vault" --handover-mode inline >/dev/null
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$inline_target/.claude/settings.json" 2>/dev/null || echo ABSENT)
[ "$hd" = "ABSENT" ] || fail "handover.mode=inline still wired env.HANDOVER_DIR ([$hd])"
[ -d "$inline_vault/handovers" ] && fail "handover.mode=inline must not create <vault>/handovers"
echo "ok: handover.mode=inline leaves settings.json without env.HANDOVER_DIR"

external_vault="$work/external-vault"
external_home="$work/external-home"; mkdir -p "$external_home"
HOME="$external_home" bash "$adopt" --profile luna --scope user --luna-target "$external_vault" --handover-mode external >/dev/null
hd=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$external_home/.claude/settings.json" 2>/dev/null)
[ "$hd" = "$(norm "$external_vault/handovers")" ] || fail "control: --handover-mode external did not persist HANDOVER_DIR ([$hd])"
echo "ok: control: --handover-mode external still wires HANDOVER_DIR"

allrepo="$work/allrepo"; allvault="$work/allvault"; mkdir -p "$allrepo"
HOME="$base_home" bash "$adopt" --profile all --scope project --target "$allrepo" --luna-target "$allvault" >/dev/null
[ -f "$allrepo/scripts/worktree.sh" ] || fail "all: core did not land in --target"
[ -f "$allvault/README.md" ] || fail "all: vault did not land in --luna-target"
[ ! -f "$allrepo/README.md" ] || fail "all: vault scaffold leaked into the core --target"
[ "$(shared_station_keys "$allrepo")" = "[]" ] || fail "all/project wrote a station key into the shared settings.json ($(shared_station_keys "$allrepo"))"
jq -e '[.hooks.SessionEnd[]?.hooks[].command | select(test("end-session-wiki"))] | length == 1' "$allrepo/.claude/settings.local.json" >/dev/null 2>&1 \
  || fail "all/project did not wire the SessionEnd hook into the local file"
echo "ok: all routes core→--target, vault→--luna-target (no leak); no station key in the shared file, SessionEnd hook local"

}

user_readoption() {
sed 's/Use judgement on trivial tasks./My personal default./' "$home/.gemini/GEMINI.md" > "$work/personal-gemini"
cp "$work/personal-gemini" "$home/.gemini/GEMINI.md"
HOME="$home" bash "$adopt" --profile core --scope user --target "$work/ignored" >/dev/null
cmp -s "$work/personal-gemini" "$home/.gemini/GEMINI.md" || fail "ordinary re-adoption refreshed personal instructions"

[ "$(jq '.hooks.PreToolUse | length' "$us")" = "3" ] || fail "core/user not idempotent on re-run"
echo "ok: core/user idempotent on re-run"

fh="$work/f1a-home"; mkdir -p "$fh"; fv="$work/f1a-vault"
HOME="$fh" bash "$adopt" --profile all --scope user --target "$work/ign-a" --luna-target "$fv" >/dev/null
got=$(jq -r '.env.LUNA_VAULT_PATH' "$fh/.claude/settings.json")
[ "$got" = "$(norm "$fv")" ] || fail "F1-SC1(a) all/user: LUNA_VAULT_PATH=[$got] != [$(norm "$fv")]"
echo "ok: F1-SC1(a) all/user --luna-target persists LUNA_VAULT_PATH"
got=$(jq -r '.env.HANDOVER_DIR' "$fh/.claude/settings.json")
[ "$got" = "$(norm "$fv/handovers")" ] || fail "all/user: HANDOVER_DIR=[$got] != [$(norm "$fv/handovers")]"
echo "ok: all/user --luna-target persists HANDOVER_DIR"

fh2="$work/f1b-home"; mkdir -p "$fh2"; fv2="$work/f1b-vault"
HOME="$fh2" bash "$adopt" --profile luna --scope user --target "$fv2" >/dev/null
got=$(jq -r '.env.LUNA_VAULT_PATH' "$fh2/.claude/settings.json")
[ "$got" = "$(norm "$fv2")" ] || fail "F1-SC1(b) luna/user --target: LUNA_VAULT_PATH=[$got] != [$(norm "$fv2")]"
echo "ok: F1-SC1(b) luna/user --target persists LUNA_VAULT_PATH"

fh3="$work/f1c-home"; mkdir -p "$fh3"; fv3="$work/f1c-vault"
HOME="$fh3" bash "$adopt" --profile luna --scope user --luna-target "$fv3" >/dev/null
got=$(jq -r '.env.LUNA_VAULT_PATH' "$fh3/.claude/settings.json")
[ "$got" = "$(norm "$fv3")" ] || fail "luna --luna-target honored: LUNA_VAULT_PATH=[$got] != [$(norm "$fv3")]"
[ -f "$fv3/README.md" ] || fail "luna --luna-target did not scaffold to --luna-target"
echo "ok: --profile luna honors --luna-target (no longer a silent no-op)"

fh4="$work/f1d-home"; mkdir -p "$fh4"; fv4="$work/f1d-vault"; mkdir -p "$fv4"
HOME="$fh4" bash "$adopt" --profile luna --scope user --luna-target "$fv4" >/dev/null
got=$(jq -r '.env.LUNA_VAULT_PATH' "$fh4/.claude/settings.json")
[ "$got" = "$(norm "$fv4")" ] || fail "dest-preexists: LUNA_VAULT_PATH not written ([$got] != [$(norm "$fv4")])"
echo "ok: re-run over existing scaffold still wires LUNA_VAULT_PATH (unconditional)"

h9="$work/h9"; mkdir -p "$h9/.claude"
printf '%s' '{"hooks":{"PreToolUse":[
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash C:\\Users\\me\\Himmel/scripts/hooks/auto-approve-safe-bash.sh"}]},
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash \"C:/x/scripts/hooks/rtk-hook-guard.sh\""}]}
]}}' > "$h9/.claude/settings.json"
HOME="$h9" bash "$adopt" --profile core --scope user --target "$work/ign9" >/dev/null
s9="$h9/.claude/settings.json"
aa=$(jq -r '.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))' "$s9")
[ -n "$aa" ] || fail "hookpath: auto-approve hook missing after re-wire"
[ "$(printf '%s\n' "$aa" | wc -l)" -eq 1 ] || fail "hookpath: expected exactly ONE auto-approve entry (got: $aa)"
# shellcheck disable=SC1003  # '\' is a literal-backslash glob pattern, not a quote escape
case "$aa" in *'\'*) fail "hookpath: auto-approve command still contains a backslash: $aa" ;; esac
case "$aa" in 'if [ -f "'*'/scripts/hooks/auto-approve-safe-bash.sh" ]; then bash "'*'/scripts/hooks/auto-approve-safe-bash.sh"; else echo "himmel: hook script missing ('*'/scripts/hooks/auto-approve-safe-bash.sh) -- re-run the install (himmelctl install) or unwire it (himmelctl uninstall)" >&2; exit 0; fi') : ;; *) fail "hookpath: auto-approve not forward-slash+quoted: $aa" ;; esac
jq -e '.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))' "$s9" >/dev/null || fail "hookpath: rtk-hook-guard not preserved"
echo "ok: hooks forward-slash+quoted; broken entry replaced; rtk kept"

h9b="$work/h9b"; mkdir -p "$h9b/.claude"
printf '%s' '{"hooks":{"PreToolUse":[
  {"matcher":"Bash","hooks":[
    {"type":"command","command":"bash C:\\old\\Himmel/scripts/hooks/auto-approve-safe-bash.sh"},
    {"type":"command","command":"bash \"C:/x/scripts/hooks/rtk-hook-guard.sh\""}
  ]}
]}}' > "$h9b/.claude/settings.json"
HOME="$h9b" bash "$adopt" --profile core --scope user --target "$work/ign9b" >/dev/null
s9b="$h9b/.claude/settings.json"
jq -e '.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))' "$s9b" >/dev/null \
  || fail "hookpath(nested): co-located rtk-hook-guard dropped with the himmel stanza"
[ "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("auto-approve-safe-bash"))] | length' "$s9b")" = "1" ] \
  || fail "hookpath(nested): expected exactly one auto-approve after re-wire"
echo "ok: co-located non-himmel hook survives re-wire (hook-object granularity)"
}

(
  user_rules
  user_readoption
) > "$work/user.log" 2>&1 &
user_pid=$!
(
  export HIMMEL_PROVENANCE_DIR="$work/luna-prov"
  export CLAUDE_CONFIG_DIR="$work/luna-claude-config"
  luna_projects
) > "$work/luna.log" 2>&1 &
luna_pid=$!
failed=0
wait "$user_pid" || failed=1
wait "$luna_pid" || failed=1
cat "$work/user.log" "$work/luna.log"
[ "$failed" -eq 0 ] || exit 1

qbin="$work/qbin"; mkdir -p "$qbin"
cat > "$qbin/bun" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$qbin/bun"
qhome="$work/qhome"; mkdir -p "$qhome"
set +e
out=$(PATH="$qbin:$work/bin:$qmd_free_path" HOME="$qhome" bash "$adopt" \
      --profile all --scope user --target "$work/ign-q" --luna-target "$work/qvault" --with-graphify --with-qmd --with-jira --dry-run 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "dry-run adopt exited rc=$rc (expected 0)"
grepq "$out" 'DRY:.*fix-qmd-stub'    || fail "dry-run missing fix-qmd-stub DRY line"
grepq "$out" 'DRY: qmd_install'      || fail "dry-run missing qmd_install DRY line"
grepq "$out" 'DRY: qmd pull'         || fail "dry-run missing qmd pull DRY line"
grepq "$out" 'DRY: qmd_register_collection .* himmel$' || fail "dry-run missing himmel register DRY line"
grepq "$out" 'DRY: qmd_register_collection .* luna$'   || fail "dry-run missing luna register DRY line"
grepq "$out" 'DRY: mkdir -p .*/qvault/handovers$' || fail "dry-run missing HANDOVER_DIR mkdir DRY line"
grepq "$out" 'DRY: wire env.HANDOVER_DIR' || fail "dry-run missing HANDOVER_DIR wire DRY line"
grepq "$out" 'Wiring graphify (opt-in' || fail "dry-run --with-graphify missing the graphify wiring banner"
grepq "$out" 'DRY: graphify_install'   || fail "dry-run --with-graphify missing graphify_install DRY line"
grepq "$out" 'DRY: register graphify MCP on demand' || fail "dry-run --with-graphify missing the graphify MCP registration DRY line"
grepq "$out" 'DRY:.*(cd scripts/jira && bun install && bun run build)' || fail "dry-run missing build_jira_cli DRY line"
echo "ok: dry-run emits all qmd step DRY lines (core G1/G3/G4 + luna G5) + build_jira_cli + graphify opt-in DRY"

fbin="$work/fbin"; mkdir -p "$fbin"
cat > "$fbin/bun" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$fbin/bun"
cat > "$fbin/git" <<'STUB'
#!/usr/bin/env bash
[ "$1" = "clone" ] && exit 1
exit 0
STUB
chmod +x "$fbin/git"
cat > "$fbin/uv" <<STUB
#!/usr/bin/env bash
echo "UV \$*" >> "$work/uv-calls-11"
exit 0
STUB
chmod +x "$fbin/uv"
: > "$work/uv-calls-11"
fhome="$work/fhome"; mkdir -p "$fhome"
set +e
out=$(PATH="$fbin:$work/bin:$qmd_free_path" HOME="$fhome" bash "$adopt" \
      --profile core --scope user --target "$work/ign-f" --with-qmd 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "adopt must exit 0 when qmd install fails (WARN-not-fail), got rc=$rc"
grepq "$out" 'Installing qmd fork' || fail "qmd_install not invoked (call order)"
grepq "$out" -E 'WARNING.*qmd install failed' || fail "missing qmd install WARNING (WARN-not-fail)"
echo "ok: qmd install failure WARNs and adopt continues (WARN-not-fail, rc=0)"
if grepq "$out" 'Wiring graphify'; then
  fail "default core adopt (no --with-graphify) ran the graphify wiring (opt-in regression)"
fi
if grep -q 'tool install' "$work/uv-calls-11"; then
  fail "default core adopt (no --with-graphify) invoked uv tool install (opt-in regression)"
fi
echo "ok: graphify stays un-wired on a default core adopt (opt-in only, zero uv installs)"
