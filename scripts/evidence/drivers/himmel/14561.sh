#!/usr/bin/env bash
# evidence: An update never uninstalls a plugin whose manifest it cannot read, keeps a retry record it cannot read, and restores a deleted plugin folder without an uninstall (https://github.com/yotamleo-org/Himmel).
# verify: fix
# feature: install
# mutate: scripts/himmel-update.sh::NF && !($1 in set)' "$f"
# not-shown: the real plugin command (https://docs.claude.com/en/docs/claude-code/plugins)
set -u
cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
TMP="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE='' HERMES_HOME="$TMP/hermes"
proof_cfg="$TMP/state"
export CLAUDE_CONFIG_DIR="$proof_cfg" HIMMELCTL_CACHE_DIR="$TMP/cache"
export HIMMEL_UPDATE_LOG_DIR="$TMP/logs" CODEX_BIN="$TMP/none" CLAUDE_BIN="$TMP/none"
export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude" STUB_LOG="$TMP/calls.log"
unset CLAUDE_USER_SETTINGS "${!HIMMEL_UPDATE_CH@}" "${!HIMMEL_UPDATE_V@}"
plug="$proof_cfg/plugins"
mkdir -p "$plug" "$HIMMELCTL_CACHE_DIR" || fail "no fixture dirs"

export SCRIPT="$repo/scripts/himmel-update.sh"
. scripts/lib/himmel-update-fixtures.sh || fail "no fixtures at this ref"
make_repo_channel
co="$CHECKOUT_DIR"
mkdir -p "$co/marketplace/.claude-plugin" || fail "no manifest dir"

sha_a="$(printf '%040d' 0 | tr 0 a)"
sha_b="$(printf '%040d' 0 | tr 0 b)"
items='[]'
reg='{}'
for n in bad fine gone; do
    items="$(jq --arg n "$n" --arg s "$sha_b" '. + [{name:$n,source:{source:"url",url:"https://example.invalid/x.git",sha:$s}}]' <<<"$items")"
    reg="$(jq --arg k "$n@himmel" --arg s "$sha_a" --arg p "$TMP/inst/$n" '.[$k] = [{scope:"user",version:"1.0.0",gitCommitSha:$s,installPath:$p}]' <<<"$reg")"
done
jq -n --argjson p "$items" '{name:"himmel",plugins:$p}' > "$co/marketplace/.claude-plugin/marketplace.json"
jq -n --argjson p "$reg" '{version:2,plugins:$p}' > "$plug/installed_plugins.json"
printf '{"enabledPlugins":{"bad@himmel":true,"fine@himmel":true,"gone@himmel":true}}\n' > "$proof_cfg/settings.json"
m=.claude-plugin
mkdir -p "$TMP/inst/bad/$m" "$TMP/inst/fine/$m" || fail "no install dirs"
printf '{"name":"bad",\n' > "$TMP/inst/bad/$m/plugin.json"
printf '{"name":"fine"}\n' > "$TMP/inst/fine/$m/plugin.json"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "$*" >> "$STUB_LOG"\n' > "$HIMMEL_UPDATE_CLAUDE_BIN"
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN" || fail "no stub"

bash "$co/scripts/himmel-update.sh" >/dev/null 2>&1
grep -E '^plugin (uninstall|install) ' "$STUB_LOG" | LC_ALL=C sort
bad=""
grep -q '^plugin uninstall --keep-data bad@himmel' "$STUB_LOG" && bad="$bad unreadable-manifest-uninstalled"
grep -q '^plugin uninstall --keep-data fine@himmel' "$STUB_LOG" || bad="$bad control-not-reinstalled"
grep -q '^plugin uninstall --keep-data gone@himmel' "$STUB_LOG" && bad="$bad missing-folder-uninstalled"
grep -q '^plugin install gone@himmel' "$STUB_LOG" || bad="$bad missing-folder-not-installed"
rec="$(find "$HOME" -name 'external-refresh*.tsv' | head -1)"
[ -n "$rec" ] || fail "the update wrote no retry record"
printf 'other@x\t-\t1\tok\n' >> "$rec"
chmod 000 "$rec" || fail "no unreadable record"
[ ! -r "$rec" ] || fail "this user can read a mode 000 file"
bash "$co/scripts/himmel-update.sh" --refresh-external >/dev/null 2>&1
chmod 600 "$rec" || fail "the record is gone"
grep -q '^other@x' "$rec" || bad="$bad record-replaced"
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
