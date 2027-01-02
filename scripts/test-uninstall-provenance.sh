#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-uninstall-provenance.sh -- the RED3-RED19 cases (ledger-driven excision basics, settings, trust keys).
set -u
part=a
if [ "${1:-}" = --part ]; then
  case "${2:-}" in
    a|b) part="$2" ;;
    *) echo "test-uninstall-provenance.sh: --part takes a or b" >&2; exit 1 ;;
  esac
  shift 2
fi
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"

# shellcheck source=lib/tests/testlib-uninstall-provenance.sh
# shellcheck disable=SC1091
. "$here/lib/tests/testlib-uninstall-provenance.sh"

if [ "$part" = a ]; then
echo "==== RED3: plugin ownership via ledger register rows ===="
new_case red3
( prov_begin --writer install-plugins.sh -- seed-red3 >/dev/null
  prov_record register plugin - --unit himmel-ops@himmel --scope machine --class code \
    --writer install-plugins.sh --row plugins --field 'cli_scope="user"' --field preexisted=false >/dev/null
  prov_record register plugin - --unit context7@claude-plugins-official --scope machine --class code \
    --writer install-plugins.sh --row plugins --field 'cli_scope="user"' --field preexisted=true >/dev/null
  prov_record register marketplace - --unit himmel --scope machine --class code \
    --writer install-plugins.sh --row marketplaces --field 'cli_scope="user"' --field preexisted=false >/dev/null
  prov_record register marketplace - --unit claude-plugins-official --scope machine --class code \
    --writer install-plugins.sh --row marketplaces --field 'cli_scope="user"' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
printf '[{"id":"himmel-ops@himmel","scope":"user"},{"id":"context7@claude-plugins-official","scope":"user"}]\n' > "$CASE_PLUGINS_JSON"
printf '[{"name":"himmel"},{"name":"claude-plugins-official"}]\n' > "$CASE_MARKETPLACES_JSON"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-hooks --skip-settings >/dev/null
context7_kept=$(jq -r '[.[] | select(.id=="context7@claude-plugins-official")] | length>0' "$CASE_PLUGINS_JSON")
himmelops_removed=$(jq -r '[.[] | select(.id=="himmel-ops@himmel")] | length==0' "$CASE_PLUGINS_JSON")
check "RED3 uninstall: ledger-preexisted plugin kept, himmel-installed plugin removed" \
  "$context7_kept $himmelops_removed" "true true"

echo "==== RED3b: user plugin with project enablement ===="
for mode3b in shared local; do
  new_case "red3b-$mode3b"
  project3b="$CASE_DIR/cwd"
  mkdir -p "$project3b/.claude"
  shared3b="$project3b/.claude/settings.json"
  local3b="$project3b/.claude/settings.local.json"
  args3b=(--scope local)
  if [ "$mode3b" = shared ]; then args3b=(--scope project --strip-user-enable); fi
  ( prov_begin --writer install-plugins.sh --target "$project3b" -- "${args3b[@]}" >/dev/null
    prov_record register marketplace "$local3b" --unit himmel --scope project --class code \
      --writer install-plugins.sh --row marketplaces --field 'cli_scope="local"' --field preexisted=false >/dev/null
    if [ "$mode3b" = local ]; then
      prov_end ok >/dev/null
      prov_begin --writer install-plugins.sh --target "$project3b" -- --scope project >/dev/null
    fi
    prov_record create json-key "$shared3b" --unit /enabledPlugins --pre-absent --post-json '{}' \
      --scope project --class code --row project-settings --writer install-plugins.sh >/dev/null
    prov_end ok >/dev/null )
  printf '{"enabledPlugins":{"extra@himmel":true}}\n' > "$shared3b"
  printf '[{"id":"extra@himmel","scope":"user"}]\n' > "$CASE_PLUGINS_JSON"
  printf '[{"name":"himmel"}]\n' > "$CASE_MARKETPLACES_JSON"
  out3b=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-hooks)
  rc3b=$?
  if [ "$mode3b" = shared ]; then
    check "RED3b shared: uninstall finishes" "$rc3b" 0
    check "RED3b shared: plugin removal uses user scope" "$(grep -Fc 'claude plugin uninstall extra@himmel --scope user' <<< "$out3b")" 1
    check "RED3b shared: marketplace removal uses local scope" "$(grep -Fc 'claude plugin marketplace remove himmel --scope local' <<< "$out3b")" 1
  else
    check "RED3b local: unrelated shared settings still halt uninstall" "$rc3b" 2
  fi
  check "RED3b $mode3b: project enablement survives" "$(jq -r '.enabledPlugins["extra@himmel"]' "$shared3b")" true
done

echo "==== RED3c: a project plugin recorded for another project ===="
for where in other here again; do
  new_case "red3c-$where"
  here3c=$(cd "$CASE_DIR/cwd" && pwd -P)
  recorded3c=$here3c
  [ "$where" != other ] || recorded3c="$CASE_DIR/project-a"
  mkdir -p "$recorded3c"
  seeds3c=false
  [ "$where" != again ] || seeds3c="true false"
  ( prov_begin --writer install-plugins.sh -- seed-red3c >/dev/null
    for pre3c in $seeds3c; do
      prov_record register plugin - --unit himmel-ops@himmel --scope project --class code \
        --writer install-plugins.sh --row plugins --field 'cli_scope="project"' --field preexisted="$pre3c" \
        --field "project_path=\"$recorded3c\"" >/dev/null
    done
    prov_end ok >/dev/null )
  jq -n --arg p "$here3c" '[{id:"himmel-ops@himmel",scope:"project",projectPath:$p}]' > "$CASE_PLUGINS_JSON"
  out3c=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-hooks --skip-settings); rc3c=$?
  left3c=$(jq 'length' "$CASE_PLUGINS_JSON")
  want3c=1
  [ "$where" = other ] || want3c=0
  check "RED3c $where:uninstall finishes" "$rc3c" "0"
  check "RED3c $where: plugins left in this project" "$left3c" "$want3c"
  printf '%s\n' "$out3c" | grep -F 'himmel-ops@himmel' | sed 's/^/    | /'
done

echo "==== RED4: adopter-scripts file restore with backup+mode ===="
new_case red4
mkdir -p "$CASE_DIR/cwd/scripts"
DEST4="$CASE_DIR/cwd/scripts/foo.sh"
printf '#!/bin/sh\necho original-user-script\n' > "$DEST4"
chmod 700 "$DEST4"
ORIG4_BYTES=$(cat "$DEST4")
ORIG4_MODE=$(_prov_mode "$DEST4")
SNAP4=$(mktemp "$SUITE_TMP/SNAP4.XXXXXX") || exit 1
cp -p "$DEST4" "$SNAP4"
printf '#!/bin/sh\necho himmel-installed-script\n' > "$DEST4"
chmod 755 "$DEST4"
( prov_begin --writer adopt.sh -- seed-red4 >/dev/null
  prov_record replace file "$DEST4" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP4" --backup --post-file "$DEST4" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP4"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks --skip-settings >/dev/null
AFTER4_BYTES=$(cat "$DEST4")
AFTER4_MODE=$(_prov_mode "$DEST4")
check "RED4 uninstall: adopter-scripts file restored from ledger backup (bytes+mode)" \
  "$AFTER4_BYTES|$AFTER4_MODE" "$ORIG4_BYTES|$ORIG4_MODE"

echo "==== RED5: user-modified file protected (kept, not restored/removed) ===="
new_case red5
mkdir -p "$CASE_DIR/cwd/scripts"
DEST5="$CASE_DIR/cwd/scripts/bar.sh"
printf '#!/bin/sh\necho original-user-script\n' > "$DEST5"
SNAP5=$(mktemp "$SUITE_TMP/SNAP5.XXXXXX") || exit 1
cp -p "$DEST5" "$SNAP5"
printf '#!/bin/sh\necho himmel-installed-script\n' > "$DEST5"
( prov_begin --writer adopt.sh -- seed-red5 >/dev/null
  prov_record replace file "$DEST5" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP5" --backup --post-file "$DEST5" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP5"
printf '#!/bin/sh\necho operator-edited-after-install\n' > "$DEST5"
USER_MODIFIED5_BYTES=$(cat "$DEST5")
out5=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks --skip-settings)
AFTER5_BYTES=$(cat "$DEST5")
kept_line5=$(printf '%s\n' "$out5" | grep -c -E 'kept.*bar\.sh.*user-modified')
check "RED5 uninstall: user-modified adopter-script kept as-is + reported user-modified" \
  "$AFTER5_BYTES|$kept_line5" "$USER_MODIFIED5_BYTES|1"

echo "==== RED6: missing ledger -- six overwrite-prone rows protected (hud-config's own path), plugins skipped; a legacy swept-path leftover is kept while the statusLine stays wired ===="
new_case red6
mkdir -p "$HOME/.claude/plugins/claude-hud"
cat > "$CASE_SETTINGS" <<JSON
{
  "statusLine": {"type":"command","command":"bash \"$repo_root/marketplace/plugins/claude-hud/dist/index.js\""},
  "env": {"HANDOVER_DIR": "/opt/red6-handover"}
}
JSON
printf '{"display":{"customLineCommand":"bash \\"/fake/scripts/statusline/hud-custom-lines.sh\\""}}\n' \
  > "$HOME/.claude/claude-hud.json"
printf '{"display":{"customLineCommand":"bash \\"/fake/scripts/statusline/hud-custom-lines.sh\\""}}\n' \
  > "$HOME/.claude/plugins/claude-hud/config.json"
printf '[{"id":"himmel-ops@himmel","scope":"user"}]\n' > "$CASE_PLUGINS_JSON"
printf '[{"name":"himmel"}]\n' > "$CASE_MARKETPLACES_JSON"
LEDGER_PATH6=$(prov_ledger_path)
out6=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-hooks)
warn6=$(printf '%s\n' "$out6" | grep -c -F "provenance: no ledger at $LEDGER_PATH6; pre-existing units cannot be told from himmel's — the six overwrite-prone rows are kept")
statusline_kept6=$(jq -r 'has("statusLine")' "$CASE_SETTINGS")
handover_kept6=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$CASE_SETTINGS")
hud_kept6=$([ -f "$HOME/.claude/claude-hud.json" ] && echo yes || echo no)
hud_legacy_kept6=$([ -f "$HOME/.claude/plugins/claude-hud/config.json" ] && echo yes || echo no)
plugin_kept6=$(jq -r '[.[] | select(.id=="himmel-ops@himmel")] | length>0' "$CASE_PLUGINS_JSON")
check "RED6 uninstall: no ledger -> warning printed + statusLine/HANDOVER_DIR/hud-config(new path)/plugins protected, legacy swept-path leftover kept while statusLine is wired" \
  "$warn6|$statusline_kept6|$handover_kept6|$hud_kept6|$hud_legacy_kept6|$plugin_kept6" "1|true|/opt/red6-handover|yes|yes|true"

echo "==== RED7: foreign ledger (recorded home != current home) -- same warning + statusLine protected ===="
new_case red7
# shellcheck disable=SC2030  # the foreign HOME is deliberately subshell-local
( HOME="$CASE_DIR/foreign-home"
  prov_begin --writer test-uninstall-provenance.sh -- seed-red7 >/dev/null
  prov_end ok >/dev/null )
cat > "$CASE_SETTINGS" <<JSON
{
  "statusLine": {"type":"command","command":"bash \"$repo_root/marketplace/plugins/claude-hud/dist/index.js\""}
}
JSON
LEDGER_PATH7=$(prov_ledger_path)
out7=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks)
warn7=$(printf '%s\n' "$out7" | grep -c -F "provenance: no ledger at $LEDGER_PATH7; pre-existing units cannot be told from himmel's — the six overwrite-prone rows are kept")
statusline_kept7=$(jq -r 'has("statusLine")' "$CASE_SETTINGS")
check "RED7 uninstall: foreign-home ledger -> same no-ledger warning + statusLine protected" \
  "$warn7|$statusline_kept7" "1|true"

echo "==== RED8: --dry-run --purge-state provenance cleanup DRY lines are the LAST two ===="
new_case red8
( prov_begin --writer test-uninstall-provenance.sh -- seed-red8 >/dev/null
  prov_end ok >/dev/null )
BACKUPS_DIR8="$(prov_dir)/provenance-backups"
LEDGER_PATH8="$(prov_ledger_path)"
out8=$(run_uninstall --dry-run --purge-state --skip-tasks --skip-plugins --skip-hooks)
last_dry8=$(printf '%s\n' "$out8" | grep '^DRY:' | tail -n 2)
expected8=$'DRY: rm -rf -- '"$BACKUPS_DIR8"$'\n''DRY: rm -f -- '"$LEDGER_PATH8"
check "RED8 uninstall --dry-run --purge-state: provenance cleanup is the LAST two DRY lines" \
  "$last_dry8" "$expected8"

echo "==== RED9 (codex-1): --dry-run never prunes provenance-backups/ ===="
new_case red9
mkdir -p "$CASE_DIR/cwd/scripts"
DEST9="$CASE_DIR/cwd/scripts/red9.sh"
printf '#!/bin/sh\necho orig9\n' > "$DEST9"
SNAP9=$(mktemp "$SUITE_TMP/SNAP9.XXXXXX") || exit 1; cp -p "$DEST9" "$SNAP9"
printf '#!/bin/sh\necho himmel9\n' > "$DEST9"
( prov_begin --writer adopt.sh -- seed-red9 >/dev/null
  prov_record replace file "$DEST9" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP9" --backup --post-file "$DEST9" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP9"
BACKUP9=$(find "$(prov_dir)/provenance-backups" -type f | head -n1)
run_uninstall --dry-run --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
rc9=$?
check "RED9 codex-1: dry-run uninstall exits 0" "$rc9" "0"
check "RED9 codex-1: dry-run does not prune the backup file" \
  "$([ -n "$BACKUP9" ] && [ -f "$BACKUP9" ] && echo yes || echo no)" "yes"

echo "==== RED10 (codex-2): adopter-scripts filtered to the current project root ===="
new_case red10
mkdir -p "$CASE_DIR/cwd/scripts" "$CASE_DIR/sibling/scripts"
DEST10A="$CASE_DIR/cwd/scripts/in-project.sh"
DEST10B="$CASE_DIR/sibling/scripts/other-project.sh"
printf '#!/bin/sh\necho a-original\n' > "$DEST10A"
printf '#!/bin/sh\necho b-original\n' > "$DEST10B"
SNAP10A=$(mktemp "$SUITE_TMP/SNAP10A.XXXXXX") || exit 1; cp -p "$DEST10A" "$SNAP10A"
SNAP10B=$(mktemp "$SUITE_TMP/SNAP10B.XXXXXX") || exit 1; cp -p "$DEST10B" "$SNAP10B"
printf '#!/bin/sh\necho a-himmel\n' > "$DEST10A"
printf '#!/bin/sh\necho b-himmel\n' > "$DEST10B"
B10B_INSTALLED=$(cat "$DEST10B")
( prov_begin --writer adopt.sh -- seed-red10 >/dev/null
  prov_record replace file "$DEST10A" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP10A" --backup --post-file "$DEST10A" >/dev/null
  prov_record replace file "$DEST10B" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP10B" --backup --post-file "$DEST10B" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP10A" "$SNAP10B"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
AFTER10B=$(cat "$DEST10B")
check "RED10 codex-2: sibling-project adopter-scripts file untouched" "$AFTER10B" "$B10B_INSTALLED"

echo "==== RED11 (codex-8): file_created=false ledger row passes --file-created no ===="
new_case red11
# shellcheck disable=SC2031
RULE11="$HOME/.claude/CLAUDE.md"
printf '<!-- BEGIN HIMMEL:working-principles -->\n## Working principles\n- think first\n<!-- END HIMMEL:working-principles -->\n' > "$RULE11"
BLOCK11=$(bash "$lib/unwire-user-claude-md.sh" --extract "$RULE11")
check "RED11 control: the recorded block text is the real extracted block (the row can match the live block)" \
  "$(printf '%s' "$BLOCK11" | grep -c 'BEGIN HIMMEL:working-principles')" "1"
( prov_begin --writer test-uninstall-provenance.sh -- seed-red11 >/dev/null
  prov_record create block "$RULE11" --scope user --class code \
    --writer test-uninstall-provenance.sh --field file_created=false --pre-absent --post-text "$BLOCK11" >/dev/null
  prov_end ok >/dev/null )
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED11 codex-8: file_created=false keeps the rule file (not deleted)" \
  "$([ -f "$RULE11" ] && echo yes || echo no)" "yes"
check "RED11 codex-8: the ledger row was acted on (the himmel block is stripped, not skipped as user-modified)" \
  "$(grep -c 'HIMMEL:working-principles' "$RULE11" 2>/dev/null)" "0"

echo "==== RED12 (codex-9): a failed unit in the adopter-scripts loop halts iteration ===="
new_case red12
mkdir -p "$CASE_DIR/cwd/scripts"
DEST12A="$CASE_DIR/cwd/scripts/aaa-fails.sh"
DEST12B="$CASE_DIR/cwd/scripts/zzz-second.sh"
printf '#!/bin/sh\necho a-original\n' > "$DEST12A"
printf '#!/bin/sh\necho b-original\n' > "$DEST12B"
SNAP12A=$(mktemp "$SUITE_TMP/SNAP12A.XXXXXX") || exit 1; cp -p "$DEST12A" "$SNAP12A"
SNAP12B=$(mktemp "$SUITE_TMP/SNAP12B.XXXXXX") || exit 1; cp -p "$DEST12B" "$SNAP12B"
printf '#!/bin/sh\necho a-himmel\n' > "$DEST12A"
printf '#!/bin/sh\necho b-himmel\n' > "$DEST12B"
B12B_INSTALLED=$(cat "$DEST12B")
( prov_begin --writer adopt.sh -- seed-red12 >/dev/null
  prov_record replace file "$DEST12A" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP12A" --backup --post-file "$DEST12A" >/dev/null
  prov_record replace file "$DEST12B" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP12B" --backup --post-file "$DEST12B" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP12A" "$SNAP12B"
BK12A=$(grep -rl "a-original" "$(prov_dir)/provenance-backups" 2>/dev/null | head -n1)
[ -n "$BK12A" ] || { echo "FAIL - RED12 setup: backup for DEST12A not found"; fails=$((fails+1)); }
printf '#!/bin/sh\necho corrupted-backup\n' > "$BK12A"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
AFTER12B=$(cat "$DEST12B")
check "RED12 codex-9: second adopter-scripts unit untouched after the first failed" \
  "$AFTER12B" "$B12B_INSTALLED"

echo "==== RED13 (codex-4): ledger loaded but silent on statusLine/HANDOVER_DIR/hud -- kept like no-ledger, not stripped; a legacy swept-path leftover is kept while the statusLine stays wired ===="
new_case red13
# shellcheck disable=SC2031
HUD13="$HOME/.claude/claude-hud.json"
mkdir -p "$(dirname "$HUD13")"
# shellcheck disable=SC2031
HUD13_LEGACY="$HOME/.claude/plugins/claude-hud/config.json"
mkdir -p "$(dirname "$HUD13_LEGACY")"
cat > "$CASE_SETTINGS" <<JSON
{
  "statusLine": {"type":"command","command":"bash \"$repo_root/marketplace/plugins/claude-hud/dist/index.js\""},
  "env": {"HANDOVER_DIR": "/opt/red13-handover"}
}
JSON
printf '{"display":{"customLineCommand":"bash \\"/fake/scripts/statusline/hud-custom-lines.sh\\""}}\n' \
  > "$HUD13"
printf '{"display":{"customLineCommand":"bash \\"/fake/scripts/statusline/hud-custom-lines.sh\\""}}\n' \
  > "$HUD13_LEGACY"
( prov_begin --writer install-plugins.sh -- seed-red13 >/dev/null
  prov_record register plugin - --unit unrelated-plugin@some-marketplace --scope machine --class code \
    --writer install-plugins.sh --row plugins --field 'cli_scope="user"' --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
out13=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks)
statusline_kept13=$(jq -r 'has("statusLine")' "$CASE_SETTINGS")
handover_kept13=$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$CASE_SETTINGS")
hud_kept13=$([ -f "$HUD13" ] && echo yes || echo no)
hud_legacy_kept13=$([ -f "$HUD13_LEGACY" ] && echo yes || echo no)
notinledger13=$(printf '%s\n' "$out13" | grep -c 'kept (not in ledger)')
check "RED13 codex-4: loaded-but-silent ledger keeps statusLine/HANDOVER_DIR/hud-config(new path) like the no-ledger branch, legacy swept-path leftover kept while statusLine is wired" \
  "$statusline_kept13|$handover_kept13|$hud_kept13|$hud_legacy_kept13|$notinledger13" "true|/opt/red13-handover|yes|yes|4"

echo "==== RED14 (codex-5): a halted per-unit settings loop must not fall through to the legacy helper for a unit it never reached ===="
new_case red14
cat > "$CASE_SETTINGS" <<JSON
{
  "env": {"HANDOVER_DIR": "/opt/red14-handover", "LUNA_VAULT_PATH": "/opt/red14-preexisting-vault"}
}
JSON
( prov_begin --writer adopt.sh -- seed-red14 >/dev/null
  prov_record replace json-key "$CASE_SETTINGS" --unit /env/HANDOVER_DIR --scope user --class code \
    --writer adopt.sh --row env --pre-json '"/opt/red14-pre-handover"' --backup --post-json '"/opt/red14-handover"' >/dev/null
  prov_record replace json-key "$CASE_SETTINGS" --unit /env/LUNA_VAULT_PATH --scope user --class code \
    --writer adopt.sh --row env --pre-json '"/opt/red14-preexisting-vault"' --backup --post-json '"/opt/red14-himmel-vault"' >/dev/null
  prov_end ok >/dev/null )
BACKUP14=$(grep -rl 'red14-pre-handover' "$(prov_dir)/provenance-backups" 2>/dev/null | head -n1)
[ -n "$BACKUP14" ] || { echo "FAIL - RED14 setup: backup for HANDOVER_DIR not found"; fails=$((fails+1)); }
printf '%s' '"tampered"' > "$BACKUP14"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
vault_after14=$(jq -r '.env.LUNA_VAULT_PATH // "ABSENT"' "$CASE_SETTINGS")
check "RED14 codex-5: LUNA_VAULT_PATH unit never reached after the halt is left untouched, not legacy-stripped" \
  "$vault_after14" "/opt/red14-preexisting-vault"

echo "==== RED15 (codex-6, S2a): --purge-state --keep-backups RETAINS ledger + backups, never orphans them ===="
new_case red15
mkdir -p "$CASE_DIR/cwd/scripts"
DEST15="$CASE_DIR/cwd/scripts/red15.sh"
printf '#!/bin/sh\necho original-user-script\n' > "$DEST15"
SNAP15=$(mktemp "$SUITE_TMP/SNAP15.XXXXXX") || exit 1; cp -p "$DEST15" "$SNAP15"
printf '#!/bin/sh\necho himmel-installed-script\n' > "$DEST15"
( prov_begin --writer adopt.sh -- seed-red15 >/dev/null
  prov_record replace file "$DEST15" --scope project --class code --row adopter-scripts \
    --writer adopt.sh --pre-file "$SNAP15" --backup --post-file "$DEST15" >/dev/null
  prov_end ok >/dev/null )
rm -f "$SNAP15"
printf '#!/bin/sh\necho operator-edited-after-install\n' > "$DEST15"
BACKUP15=$(find "$(prov_dir)/provenance-backups" -type f | head -n1)
[ -n "$BACKUP15" ] || { echo "FAIL - RED15 setup: backup for DEST15 not found"; fails=$((fails+1)); }
LEDGER_PATH15="$(prov_ledger_path)"
run_uninstall --yes --purge-state --keep-backups --skip-tasks --skip-plugins --skip-hooks >/dev/null
ledger_gone15=$([ -f "$LEDGER_PATH15" ] && echo present || echo gone)
backup_gone15=$([ -f "$BACKUP15" ] && echo present || echo gone)
RETAINED15=$(find "$(prov_dir)" -maxdepth 1 -type d -name 'retained-*' | head -n1)
retained_ledger15=$([ -n "$RETAINED15" ] && [ -f "$RETAINED15/provenance.jsonl" ] && echo yes || echo no)
retained_backup15=$([ -n "$RETAINED15" ] && find "$RETAINED15/provenance-backups" -type f 2>/dev/null | grep -q . && echo yes || echo no)
check "RED15 codex-6 (S2a): --purge-state --keep-backups retain-moves ledger+backups, no orphan at the old paths" \
  "$ledger_gone15|$backup_gone15|$retained_ledger15|$retained_backup15" "gone|gone|yes|yes"

for _k43 in retain delete; do
  new_case "red43-$_k43"
  mkdir -p "$(prov_dir)/provenance-backups"
  printf 'the user index\n' > "$CASE_DIR/real.sqlite"
  _index43="$(prov_dir)/provenance-backups/index.sqlite"
  ln -s "$CASE_DIR/real.sqlite" "$_index43"
  ( prov_begin --writer adopt.sh -- "seed-red43" >/dev/null; prov_end ok >/dev/null )
  _keep43=(); [ "$_k43" != retain ] || _keep43=(--keep-backups)
  out43=$(INDEX_PATH="$_index43" run_uninstall --yes --purge-state ${_keep43[@]+"${_keep43[@]}"} --skip-tasks --skip-plugins --skip-hooks); rc43=$?
  check "RED43 index reached through the provenance backups ($_k43): exit status" "$rc43" "0"
  check "RED43 index reached through the provenance backups ($_k43): still there" \
    "$([ -L "$_index43" ] && echo there || echo gone)" "there"
  check "RED43 index reached through the provenance backups ($_k43): named as kept" \
    "$(printf '%s\n' "$out43" | grep -c -F "kept: $(prov_dir)/provenance-backups (INDEX_PATH leads into it")" "1"
done

for _k43 in retain delete; do
  new_case "red43-ledger-$_k43"
  ( prov_begin --writer adopt.sh -- "seed-red43" >/dev/null; prov_end ok >/dev/null )
  _index43="$(prov_ledger_path)"
  _keep43=(); [ "$_k43" != retain ] || _keep43=(--keep-backups)
  INDEX_PATH="$_index43" run_uninstall --yes --purge-state ${_keep43[@]+"${_keep43[@]}"} --skip-tasks --skip-plugins --skip-hooks >/dev/null
  check "RED43 index at the ledger ($_k43): stays in place" "$([ -f "$_index43" ] && echo there || echo gone)" "there"
done

for _k43 in control index; do
  new_case "red43-prune-$_k43"
  mkdir -p "$CASE_DIR/cwd/scripts"
  _d43="$CASE_DIR/cwd/scripts/red43.sh"
  printf '#!/bin/sh\necho original\n' > "$_d43"
  _s43=$(mktemp "$SUITE_TMP/SNAP43.XXXXXX") || exit 1; cp -p "$_d43" "$_s43"
  printf '#!/bin/sh\necho installed\n' > "$_d43"
  ( prov_begin --writer adopt.sh -- seed-red43 >/dev/null
    prov_record replace file "$_d43" --scope project --class code --row adopter-scripts \
      --writer adopt.sh --pre-file "$_s43" --backup --post-file "$_d43" >/dev/null
    prov_end ok >/dev/null )
  rm -f "$_s43"
  _b43=$(find "$(prov_dir)/provenance-backups" -type f | head -n1)
  _i43="$CASE_DIR/other.db"; _want43=gone
  [ "$_k43" != index ] || { _i43="$_b43"; _want43=there; }
  INDEX_PATH="$_i43" run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null
  check "RED43 backup prune ($_k43): the backup" "$([ -f "$_b43" ] && echo there || echo gone)" "$_want43"
done
unset _k43 _keep43 _index43 _d43 _s43 _b43 _i43 _want43 out43 rc43

echo "==== RED16 (R2-codex8): DRY preview never announces removing a unit the ledger pass already kept ===="
new_case red16
printf '{"env":{"HIMMEL_REPO":"/opt/red16-operator-value"}}\n' > "$CASE_SETTINGS"
( prov_begin --writer install.sh -- seed-red16 >/dev/null
  prov_record replace json-key "$CASE_SETTINGS" --unit /env/HIMMEL_REPO --scope machine --class code \
    --writer install.sh --row env --pre-absent --post-json '"/opt/red16-himmel-value"' >/dev/null
  prov_end ok >/dev/null )
out16=$(run_uninstall --dry-run --yes --skip-tasks --skip-plugins --skip-hooks)
kept_line16=$(printf '%s\n' "$out16" | grep -c 'DRY: would keep /env/HIMMEL_REPO (user-modified)')
removed_line16=$(printf '%s\n' "$out16" | grep -c 'would remove env\.HIMMEL_REPO=')
check "RED16 R2-codex8: masked env.HIMMEL_REPO kept once and never also previewed as removed" \
  "$kept_line16|$removed_line16" "1|0"

echo "==== RED17: a himmel-created empty hooks object is dropped; a pre-existing one survives ===="
new_case red17
bash "$lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17: a himmel-created hooks object is gone after uninstall" \
  "$(jq -c '.hooks // "ABSENT"' "$CASE_SETTINGS")" '"ABSENT"'
new_case red17c
printf '{"hooks":{}}\n' > "$CASE_SETTINGS"
bash "$lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17 control: a pre-existing empty hooks object survives uninstall" \
  "$(jq -c '.hooks // "ABSENT"' "$CASE_SETTINGS")" '{}'
new_case red17n
printf '{"hooks":null}\n' > "$CASE_SETTINGS"
bash "$lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
check "RED17 precondition: the wire populated the hooks container" \
  "$(jq -r '.hooks | type' "$CASE_SETTINGS")" 'object'
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17: an explicit hooks null is restored to null after uninstall" \
  "$(jq -c 'if has("hooks") then .hooks else "ABSENT" end' "$CASE_SETTINGS")" 'null'
new_case red17e
printf '{"env":null}\n' > "$CASE_SETTINGS"
bash "$lib/wire-himmel-repo.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
check "RED17 precondition: the wire populated the env container" \
  "$(jq -r '.env.HIMMEL_REPO // "ABSENT"' "$CASE_SETTINGS")" 'C:/fake/himmel'
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17: an explicit env null is restored to null after uninstall" \
  "$(jq -c 'if has("env") then .env else "ABSENT" end' "$CASE_SETTINGS")" 'null'
env23_ledger() {
  local led="$HIMMEL_PROVENANCE_DIR/provenance.jsonl"
  jq -c "$1" "$led" > "$led.new" && mv "$led.new" "$led"
}
env23_backup() { jq -r 'select(.unit=="/env" and .pre.backup != null) | .pre.backup' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" | head -n1; }
env23_case() {
  new_case "$1"
  printf '{"env":null}\n' > "$CASE_SETTINGS"
  bash "$lib/wire-himmel-repo.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
}
env23_state() { jq -c 'if has("env") then .env else "ABSENT" end' "$CASE_SETTINGS"; }
env23_uninstall() {
  mkdir -p "$CASE_DIR/.claude/himmel" && : > "$CASE_DIR/.claude/himmel/install-profile.json"
  out23=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks 2>&1); rc23=$?
}
env23_named_and_went_on() {
  check "RED17 $1: the summary names the block that was not put back" \
    "$rc23|$(grep -cF -- "- [6/8] ledger: /env in $CASE_SETTINGS was not put back as it was before himmel: the saved copy is" <<< "$out23")" '2|1'
  check "RED17 $1: and the later steps still ran" \
    "$([ -e "$CASE_DIR/.claude/himmel" ] && echo kept || echo removed)|$(grep -c 'Halted at' <<< "$out23")" 'removed|0'
}
env23_case red17m
rm -f "$(env23_backup)"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17: with a missing /env backup the recorded sum still restores null" "$(env23_state)" 'null'
env23_case red17b
printf '{bad' > "$(env23_backup)"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17: with a corrupt /env backup the recorded sum still restores null" "$(env23_state)" 'null'
env23_case red17s
env23_ledger 'if .unit=="/env" and .pre.backup != null then .pre.sha = "0000000000000000000000000000000000000000000000000000000000000000" else . end'
env23_uninstall
env23_named_and_went_on "sha mismatch"
check "RED17 sha mismatch: its saved copy is kept" "$([ -f "$(env23_backup)" ] && echo kept || echo gone)" kept
check "RED17 sha mismatch: the closing report asks you to look at it" \
  "$(grep -c "$CASE_SETTINGS  json-key  /env  could not be put back" <<< "$out23")" 1
out23=$(run_uninstall --yes --skip-tasks --skip-plugins --skip-hooks --purge-state 2>&1)
check "RED17 sha mismatch: a purge keeps the saved copy and the record too" \
  "$([ -f "$(env23_backup)" ] && echo kept || echo gone)|$(grep -c 'these backups are still held' <<< "$out23")" 'kept|1'
check "RED17: a /env backup that fails its recorded sha leaves the empty env container untouched" "$(env23_state)" '"ABSENT"'
new_case red17t
printf '{"hooks":null}\n' > "$CASE_SETTINGS"
bash "$lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
env23_ledger 'if .unit=="/hooks" and .pre.backup != null then .pre.sha = "0000000000000000000000000000000000000000000000000000000000000000" else . end'
saved23=$(jq -r 'select(.unit=="/hooks" and .pre.backup != null) | .pre.backup' "$HIMMEL_PROVENANCE_DIR/provenance.jsonl" | head -n1)
env23_uninstall
check "RED17 hooks: the empty block is left and its saved copy is kept" \
  "$(jq -c .hooks "$CASE_SETTINGS")|$([ -f "$saved23" ] && echo kept || echo gone)" '{}|kept'
out23=$(run_uninstall --yes --skip-settings --skip-tasks --skip-plugins --skip-hooks --purge-state 2>&1)
check "RED17 hooks: a later purge that skips the settings keeps the saved copy" \
  "$([ -f "$saved23" ] && echo kept || echo gone)|$(grep -c 'these backups are still held' <<< "$out23")" 'kept|1'
env23_case red17l
env23_ledger 'if .unit=="/env" and .pre.backup != null then del(.pre.sha) else . end'
env23_uninstall
check "RED17 control: a legacy /env row with no recorded sha still restores null" "$(env23_state)" 'null'
check "RED17 control: and its summary is clean" "$rc23|$(grep -c '^Uninstall complete' <<< "$out23")" '0|1'
env23_case red17d
env23_ledger 'if .unit=="/env" and .pre.backup != null then del(.pre.sha) else . end'
printf '{bad' > "$(env23_backup)"
env23_uninstall
env23_named_and_went_on "old record, damaged copy"
env23_case red17h
mkdir -p "$SUITE_TMP/nohash"
for tool in sha256sum shasum; do printf '#!/bin/sh\nexit 127\n' > "$SUITE_TMP/nohash/$tool"; chmod +x "$SUITE_TMP/nohash/$tool"; done
before23=$(cat "$CASE_SETTINGS")
PATH="$SUITE_TMP/nohash:$PATH" env23_uninstall
check "RED17 no checksum program: the summary says so" \
  "$rc23|$(grep -c '^  - .*the checksum program of this computer does not work' <<< "$out23")" '2|1'
check "RED17 no checksum program: the settings stay as they were" "$(cat "$CASE_SETTINGS")" "$before23"
new_case red17a
printf '{}\n' > "$CASE_SETTINGS"
bash "$lib/wire-himmel-repo.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17 control: an absent env stays absent after uninstall" \
  "$(jq -c 'if has("env") then .env else "ABSENT" end' "$CASE_SETTINGS")" '"ABSENT"'
new_case red17o
printf '{"env":{"OPERATOR_KEY":"keep"}}\n' > "$CASE_SETTINGS"
bash "$lib/wire-himmel-repo.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "RED17 control: a non-empty pre-existing env object is restored as it was" \
  "$(jq -c '.env' "$CASE_SETTINGS")" '{"OPERATOR_KEY":"keep"}'
fi

if [ "$part" = b ]; then
echo "==== RED18: a protected /statusLineX or /env/HIMMEL_REPOX never masks /statusLine or /env/HIMMEL_REPO ===="
new_case red18
SL18="bash \"$repo_root/marketplace/plugins/claude-hud/dist/index.js\""
jq -n --arg c "$SL18" '{statusLine: {type: "command", command: $c}, statusLineX: "u",
  env: {HIMMEL_REPO: "C:/fake/himmel", HIMMEL_REPOX: "x"}}' > "$CASE_SETTINGS"
( prov_begin --writer install.sh -- seed-red18 >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit /statusLine --scope user --class code --row user-settings \
    --writer wire-statusline.sh --pre-json "$(jq -c .statusLine "$CASE_SETTINGS")" \
    --post-json "$(jq -c .statusLine "$CASE_SETTINGS")" >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit /statusLineX --scope user --class code --row user-settings \
    --writer install.sh --pre-json '"u"' --post-json '"u"' --field preexisted=true >/dev/null
  prov_record noop json-key "$CASE_SETTINGS" --unit /env/HIMMEL_REPOX --scope user --class code --row user-settings \
    --writer install.sh --pre-json '"x"' --post-json '"x"' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
out18=$(run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks)
check "RED18: /statusLine and env.HIMMEL_REPO removed; /statusLineX and env.HIMMEL_REPOX kept" \
  "$(jq -c '[has("statusLine"), (.env | has("HIMMEL_REPO")), .statusLineX, .env.HIMMEL_REPOX]' "$CASE_SETTINGS")" \
  '[false,false,"u","x"]'
check "RED18: both protected units reported kept" \
  "$(printf '%s\n' "$out18" | grep -c -E 'kept /(statusLineX|env/HIMMEL_REPOX) \(noop-preexisted\)')" "2"

echo "==== RED19 (S6 slice2): workspace-trust json-key ledger excision ===="
new_case red19a
# shellcheck disable=SC2031
CFG19A="$HOME/.claude.json"
jq -n '{projects: {"/proj": {hasTrustDialogAccepted: true}}}' > "$CFG19A"
cp "$CFG19A" "$SUITE_TMP/red19a-before.json"
( prov_begin --writer himmelctl-bin.js -- seed-red19a >/dev/null
  prov_record create json-key "$CFG19A" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json 'true' --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19a: uninstall exit status" "$?" "0"
check "RED19a: install-created trust key is removed" \
  "$(jq -c '.projects."/proj" | has("hasTrustDialogAccepted")' "$CFG19A")" "false"
check "RED19a: rest of the project object is byte-identical" \
  "$(jq -c '.projects."/proj" | del(.hasTrustDialogAccepted)' "$CFG19A")" \
  "$(jq -c '.projects."/proj" | del(.hasTrustDialogAccepted)' "$SUITE_TMP/red19a-before.json")"

new_case red19b
# shellcheck disable=SC2031
CFG19B="$HOME/.claude.json"
jq -n '{projects: {"/proj": {hasTrustDialogAccepted: true, otherKey: "x"}}}' > "$CFG19B"
cp "$CFG19B" "$SUITE_TMP/red19b-before.json"
( prov_begin --writer himmelctl-bin.js -- seed-red19b >/dev/null
  prov_record noop json-key "$CFG19B" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-json 'true' --post-json 'true' --field preexisted=true >/dev/null
  prov_end ok >/dev/null )
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19b: uninstall exit status" "$?" "0"
check "RED19b: pre-existing trust key survives byte-identical" \
  "$(jq -c . "$CFG19B")" "$(jq -c . "$SUITE_TMP/red19b-before.json")"

new_case red19c
# shellcheck disable=SC2031
CFG19C="$HOME/.claude.json"
jq -n '{projects: {"/proj": {hasTrustDialogAccepted: false}}}' > "$CFG19C"
( prov_begin --writer himmelctl-bin.js -- seed-red19c >/dev/null
  prov_record create json-key "$CFG19C" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json 'true' --field preexisted=false >/dev/null
  prov_end ok >/dev/null )
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19c: uninstall exit status" "$?" "0"
check "RED19c: a trust key the user has since revoked is kept (false)" \
  "$(jq -c '.projects."/proj".hasTrustDialogAccepted' "$CFG19C")" "false"

new_case red19e
# shellcheck disable=SC2031
CFG19E="$HOME/.claude.json"
jq -n '{projects: {"/other": {x: 1}, "/proj": {hasTrustDialogAccepted: true, allowedTools: [], mcpServers: {}, projectOnboardingSeenCount: 0}}}' > "$CFG19E"
( prov_begin --writer himmelctl-bin.js -- seed-red19e >/dev/null
  prov_record create json-key "$CFG19E" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json 'true' --field preexisted=false --field parent_created=true >/dev/null
  prov_end ok >/dev/null )
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19e: uninstall exit status" "$?" "0"
check "RED19e: the project entry himmel created is removed with Claude's empty defaults" \
  "$(jq -c '.projects | has("/proj")' "$CFG19E")" "false"
check "RED19e: another project's entry is untouched" "$(jq -c '.projects."/other"' "$CFG19E")" '{"x":1}'

new_case red19f
# shellcheck disable=SC2031
CFG19F="$HOME/.claude.json"
jq -n '{projects: {"/proj": {allowedTools: [], mcpServers: {}}}}' > "$CFG19F"
( prov_begin --writer himmelctl-bin.js -- seed-red19f >/dev/null
  prov_record create json-key "$CFG19F" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json 'true' --field preexisted=false --field parent_created=false >/dev/null
  prov_end ok >/dev/null )
jq '.projects."/proj".hasTrustDialogAccepted = true' "$CFG19F" > "$CFG19F.t" && mv "$CFG19F.t" "$CFG19F"
check "RED19f: precondition, the trust key is set" "$(jq -c '.projects."/proj".hasTrustDialogAccepted' "$CFG19F")" "true"
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19f: uninstall exit status" "$?" "0"
check "RED19f: a project entry that existed before install is kept, minus the trust key" \
  "$(jq -c '.projects."/proj"' "$CFG19F")" '{"allowedTools":[],"mcpServers":{}}'

new_case red19g
# shellcheck disable=SC2031
CFG19G="$HOME/.claude.json"
jq -n '{projects: {"/proj": {hasTrustDialogAccepted: true, allowedTools: [], mine0: 0, mineF: false, mineS: "", mineA: [], mineO: {}}}}' > "$CFG19G"
( prov_begin --writer himmelctl-bin.js -- seed-red19g >/dev/null
  prov_record create json-key "$CFG19G" --unit '/projects/~1proj/hasTrustDialogAccepted' --scope user --class code \
    --writer himmelctl-bin.js --row workspace-trust --pre-absent --post-json 'true' --field preexisted=false --field parent_created=true >/dev/null
  prov_end ok >/dev/null )
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19g: uninstall exit status" "$?" "0"
check "RED19g: unknown keys at empty values survive, minus the trust key" \
  "$(jq -c '.projects."/proj"' "$CFG19G")" '{"allowedTools":[],"mine0":0,"mineF":false,"mineS":"","mineA":[],"mineO":{}}'

new_case red19d
# shellcheck disable=SC2031
CFG19D="$HOME/.claude.json"
jq -n '{projects: {"/proj": {hasTrustDialogAccepted: true}}}' > "$CFG19D"
cp "$CFG19D" "$SUITE_TMP/red19d-before.json"
run_uninstall_fx --yes --skip-tasks --skip-plugins --skip-hooks >/dev/null; check "RED19d: uninstall exit status" "$?" "0"
check "RED19d: with no ledger, the trust key is kept exactly as today" \
  "$(jq -c . "$CFG19D")" "$(jq -c . "$SUITE_TMP/red19d-before.json")"

echo "==== sessionend: uninstall removes the session end hook a vault wire added ===="
new_case sefresh
bash "$lib/wire-luna-vault.sh" "$CASE_SETTINGS" "C:/fake/vault" >/dev/null
check "sessionend_fresh_luna_clean precondition: the wire added a SessionEnd entry" \
  "$(jq '[.hooks.SessionEnd[]?.hooks[]?] | length' "$CASE_SETTINGS")" "1"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "sessionend_fresh_luna_clean: no SessionEnd key and the himmel-created hooks object is dropped" \
  "$(jq -c '[(.hooks // "ABSENT"), (.env.LUNA_VAULT_PATH // "ABSENT")]' "$CASE_SETTINGS")" '["ABSENT","ABSENT"]'

new_case semask
bash "$lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
bash "$lib/wire-pretooluse-hooks.sh" --sessionend "$CASE_SETTINGS" "C:/fake/himmel" >/dev/null
jq '.hooks.PreToolUse[0].hooks[0].timeout = 77' "$CASE_SETTINGS" > "$CASE_SETTINGS.new" && mv "$CASE_SETTINGS.new" "$CASE_SETTINGS"
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "sessionend_removed_under_mask: SessionEnd entry removed, the user-modified PreToolUse element kept" \
  "$(jq -c '[(.hooks.SessionEnd // "ABSENT"), .hooks.PreToolUse[0].hooks[0].timeout]' "$CASE_SETTINGS")" '["ABSENT",77]'

new_case sedry
bash "$lib/wire-luna-vault.sh" "$CASE_SETTINGS" "C:/fake/vault" >/dev/null
cp "$CASE_SETTINGS" "$SUITE_TMP/sedry-before.json"
out_sedry=$(run_uninstall --dry-run --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks)
check "sessionend_dry_run_previews: the DRY row is printed" \
  "$(printf '%s\n' "$out_sedry" | grep -c "^DRY: remove himmel SessionEnd hook from $CASE_SETTINGS\$")" "1"
check "sessionend_dry_run_previews: the settings file is untouched" \
  "$(jq -cS . "$CASE_SETTINGS")" "$(jq -cS . "$SUITE_TMP/sedry-before.json")"

new_case senull
printf '{"hooks":null}\n' > "$CASE_SETTINGS"
bash "$lib/wire-luna-vault.sh" "$CASE_SETTINGS" "C:/fake/vault" >/dev/null
run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks >/dev/null
check "sessionend_hooks_null: an explicit hooks null is restored to null after uninstall" \
  "$(jq -c 'if has("hooks") then .hooks else "ABSENT" end' "$CASE_SETTINGS")" 'null'

seed_local_wiring() {
  CASE_LOCAL="$CASE_DIR/cwd/.claude/settings.local.json"
  mkdir -p "$CASE_DIR/cwd/.claude"
  bash "$lib/wire-statusline.sh" "$CASE_LOCAL" "$repo_root" >/dev/null
  ( prov_begin --writer adopt.sh -- seed-local >/dev/null
    prov_record create file "$CASE_LOCAL" --scope project --class code --row project-settings \
      --writer adopt.sh --pre-absent --post-file "$CASE_LOCAL" >/dev/null
    prov_end ok >/dev/null )
}
run_local_uninstall() { run_uninstall --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks; }

new_case localgone
seed_local_wiring
run_local_uninstall >/dev/null
check "local_created_removed_without_shared: no shared file, the created local file is unwired and removed" \
  "$([ -e "$CASE_DIR/cwd/.claude/settings.json" ] && echo shared || echo no-shared) $([ -e "$CASE_LOCAL" ] && echo left || echo gone)" "no-shared gone"

new_case localuser
seed_local_wiring
jq '.permissions = {allow:["Bash(ls:*)"]}' "$CASE_LOCAL" > "$CASE_LOCAL.new" && mv "$CASE_LOCAL.new" "$CASE_LOCAL"
run_local_uninstall >/dev/null
check "local_user_content_survives: the user's own keys stay, himmel's go" \
  "$(jq -c . "$CASE_LOCAL" 2>/dev/null || echo GONE)" '{"permissions":{"allow":["Bash(ls:*)"]}}'

echo "==== what the last lines say about a hook that stays ===="
_args13381=(--yes --skip-tasks --skip-plugins --skip-hooks)
_has13381() { printf '%s\n' "$1" | grep -c -F -- "$2"; }
_seed13381() {
  new_case "$1"
  printf '{}\n' > "$CASE_SETTINGS"
  bash "$repo_root/scripts/lib/wire-pretooluse-hooks.sh" "$CASE_SETTINGS" "$repo_root" >/dev/null
}
_edit13381() {
  jq "$@" "$CASE_SETTINGS" > "$CASE_SETTINGS.new" && mv "$CASE_SETTINGS.new" "$CASE_SETTINGS"
}

_seed13381 edited13381
_edit13381 '(.hooks.PreToolUse[].hooks[] | select(.command | test("block-read-secrets")) | .command) += " # mine"'
out13381=$(run_uninstall "${_args13381[@]}"); rc13381=$?
check "13381 edited hook: exit status" "$rc13381" "0"
check "13381 edited hook: the hook stays" "$(jq '[.hooks.PreToolUse[].hooks[] | select(.command | endswith(" # mine"))] | length' "$CASE_SETTINGS")" "1"
check "13381 edited hook: no verified line for the file" "$(_has13381 "$out13381" "verified: no himmel wiring left in $CASE_SETTINGS")" "0"
check "13381 edited hook: named with the reason" \
  "$(printf '%s\n' "$out13381" | grep -F 'kept (changed since install or already present)' | grep -c -F 'block-read-secrets.sh')" "1"

_seed13381 own13381
_edit13381 '.hooks.PreToolUse += [{matcher:"Bash",hooks:[{type:"command",command:"bash /opt/my-hooks/block-read-secrets.sh"}]}]'
_own13381="$(jq -c '.hooks.PreToolUse[-1]' "$CASE_SETTINGS")"
out13381=$(run_uninstall "${_args13381[@]}"); rc13381=$?
check "13381 own hook: exit status" "$rc13381" "0"
check "13381 own hook: kept as it was" "$(jq -c '.hooks.PreToolUse[-1]' "$CASE_SETTINGS")" "$_own13381"
check "13381 own hook: the verified line is printed" "$(_has13381 "$out13381" "verified: no himmel wiring left in $CASE_SETTINGS")" "1"
_seed13381 clean13381
_project13381="$CASE_DIR/cwd/.claude/settings.json"
mkdir -p "$CASE_DIR/cwd/.claude"
bash "$repo_root/scripts/lib/wire-pretooluse-hooks.sh" "$_project13381" "$repo_root" >/dev/null
out13381=$(run_uninstall "${_args13381[@]}")
for _file13381 in "$CASE_SETTINGS" "$_project13381"; do
  check "13381 clean: verified $_file13381" "$(_has13381 "$out13381" "verified: no himmel wiring left in $_file13381")" "1"
done

new_case session13381
bash "$repo_root/scripts/lib/wire-pretooluse-hooks.sh" --sessionstart "$CASE_SETTINGS" "$repo_root" inject-initiative.sh >/dev/null
_edit13381 '.hooks.SessionStart[0].hooks[0].command += " # mine"'
out13381=$(run_uninstall "${_args13381[@]}"); rc13381=$?
check "13381 edited session hook: exit status" "$rc13381" "0"
check "13381 edited session hook: named as kept" "$(_has13381 "$out13381" "kept (changed since install or already present): hook SessionStart:")" "1"

_seed13381 other13381
_edit13381 '(.hooks.PreToolUse[].hooks[] | select(.command | test("block-read-secrets")) | .command) += " # mine"
  | .hooks.Stop = [{hooks:[{type:"command",command:"bash /x/scripts/hooks/block-read-secrets.sh"}]}]'
out13381=$(run_uninstall "${_args13381[@]}")
check "13381 mixed events: protected command kept" "$(_has13381 "$out13381" "kept (changed since install or already present): hook PreToolUse:")" "1"
check "13381 mixed events: unrelated event still wired" "$(_has13381 "$out13381" "STILL WIRED: hook Stop:")" "1"
unset _project13381 _file13381 out13381 rc13381 _own13381 _args13381

new_case locallink
seed_local_wiring
mv "$CASE_LOCAL" "$CASE_DIR/link-target.json"
ln -s "$CASE_DIR/link-target.json" "$CASE_LOCAL"
cp "$CASE_DIR/link-target.json" "$CASE_DIR/link-target.before"
out_link=$(run_local_uninstall); rc_link=$?
check "local_symlink_refused: reported, non-zero, link and target untouched" \
  "$([ "$rc_link" -ne 0 ] && echo nonzero) $(printf '%s\n' "$out_link" | grep -c "refusing non-regular or symlinked target $CASE_LOCAL") $([ -L "$CASE_LOCAL" ] && cmp -s "$CASE_DIR/link-target.json" "$CASE_DIR/link-target.before" && echo intact)" "nonzero 1 intact"

new_case localnoid
seed_local_wiring
mkdir "$CASE_DIR/cwd/.git"
cp "$CASE_LOCAL" "$CASE_DIR/noid.before"
run_local_uninstall >/dev/null; rc_noid=$?
check "local_unresolved_identity_refused: no shared file and an unresolved checkout leaves the local file as found" \
  "$([ "$rc_noid" -ne 0 ] && echo nonzero) $(cmp -s "$CASE_LOCAL" "$CASE_DIR/noid.before" && echo intact)" "nonzero intact"

echo "==== a git hook, payload or launcher the user edited is kept ===="
_seed13999() {
  new_case "$1"
  H13999="$CASE_DIR/cwd/.git/hooks"
  P13999="$H13999/himmel-payload"
  L13999="$CASE_DIR/.local/bin"
  git init -q "$CASE_DIR/cwd"
  mkdir -p "$H13999" "$L13999"
  printf 'original hook\n' > "$H13999/pre-commit"
  bash "$repo_root/scripts/adopt.sh" --profile core --scope project --target "$CASE_DIR/cwd" --only-hooks || exit 1
  local f
  for f in "$L13999/himmelctl" "$L13999/himmel"; do
    printf '#!/usr/bin/env sh\n# generated by himmelctl\nexit 0\n' > "$f"
    prov_record create shim "$f" --pre-absent --post-file "$f" --scope user --class code --writer himmelctl >/dev/null || exit 1
  done
}
_gone13999() { [ -e "$1" ] || [ -L "$1" ] && echo there || echo gone; }
_in13999() { grep -c -x 'my own line' "$1" 2>/dev/null || true; }
_args13999=(--yes --skip-tasks --skip-plugins --skip-settings)

_seed13999 edited13999
for _f in "$H13999/pre-commit" "$P13999/packs/run.sh" "$L13999/himmelctl"; do printf 'my own line\n' >> "$_f"; done
out13999=$(run_uninstall "${_args13999[@]}"); rc13999=$?
check "13999 edited: exit status" "$rc13999" "0"
for _a in "$H13999/pre-commit.himmel-edited" "$P13999.himmel-edited" "$L13999/himmelctl.himmel-edited"; do
  _c="$_a"; [ ! -d "$_a" ] || _c="$_a/packs/run.sh"
  check "13999 edited: the line is still on disk in $_a" "$(_in13999 "$_c")" "1"
  check "13999 edited: $_a is named under NEEDS YOU" \
    "$(printf '%s\n' "$out13999" | sed -n '/NEEDS YOU/,$p' | grep -c -F "    $_a  ")" "1"
done
check "13999 original hook restored" "$(cat "$H13999/pre-commit")" "original hook"
for _f in "$P13999" "$L13999/himmelctl" "$H13999/commit-msg" "$L13999/himmel"; do
  check "13999 edited run: $_f is gone" "$(_gone13999 "$_f")" "gone"
done

_seed13999 clean13999
out13999=$(run_uninstall "${_args13999[@]}"); rc13999=$?
check "13999 untouched: exit status" "$rc13999" "0"
check "13999 original hook restored" "$(cat "$H13999/pre-commit")" "original hook"
for _f in "$P13999" "$L13999/himmelctl"; do
  check "13999 untouched: $_f is removed" "$(_gone13999 "$_f")" "gone"
done
check "13999 untouched: gate removed" "$(_gone13999 "$H13999/commit-msg")" "gone"
check "13999 untouched: nothing is kept as edited" "$(printf '%s\n' "$out13999" | grep -c 'himmel-edited')" "0"
unset out13999 rc13999 _f _a _c _args13999
fi

uninstall_prov_finish
