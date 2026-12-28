#!/usr/bin/env bash
# evidence: the drift registry lists no retired Obsidian desktop plugin, the fork scan builds its table from this checkout without one, the Codex installer leaves a user's claude-obsidian marketplace alone and says nothing about it, the tree leak scan exempts no gone path while the history scan keeps the exemption its old commits need, and the clipper ticket text dispatches by clip type without a retired plugin.
# verify: fix
# mutate: scripts/luna/file-clipper-tickets.sh::Dispatch by clip type
set -u
# not-shown: a live Codex install, drift fetch or fork scan run (installer and scan suites: https://github.com/yotamleo-org/Himmel/tree/main/scripts)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/upstreams.json ] || fail "run this driver from the repository root"
command -v jq >/dev/null 2>&1 || { echo "setup error: jq missing"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12522.XXXXXX")" || { echo "setup error: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
bad=''

echo "1. drift registry"
retired="$(jq -r '[.entries[].name | select(. == "claude-obsidian" or . == "luna-calendar" or . == "luna-dataview" or . == "luna-obsidian-banners" or . == "luna-obsidian-local-rest-api" or . == "luna-qmd-as-md-obsidian")] | length' scripts/upstreams.json)"
kept="$(jq -r '[.entries[].name | select(. == "qmd" or . == "graphify")] | length' scripts/upstreams.json)"
echo "   retired entries listed: $retired (want 0); qmd and graphify present: $kept (want 2)"
[ "$retired" = 0 ] || bad="$bad registry still lists $retired retired entries;"
[ "$kept" = 2 ] || bad="$bad registry lost a kept entry;"

echo "2. fork scan table"
fn="$(sed -n '/^    fork_table() {/,/^    }/p' scripts/security/snyk-scan.sh)"
table="$(bash -c 'repo=$1; err() { echo "$*" >&2; }; eval "$2"; fork_table' _ "$PWD" "$fn" 2>&1 | cut -d'|' -f1 | tr '\n' ' ')"
echo "   table: '$table' (want 'qmd graphify claude-hud ')"
[ "$table" = 'qmd graphify claude-hud ' ] || bad="$bad fork table is '$table';"

echo "3. Codex installer"
mkdir -p "$w/u" "$w/codex"
cat > "$w/codex-cli" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$w/calls.log"
[ "\$*" = '--version' ] && echo 'codex-cli 0.173.0'
[ "\$*" = 'plugin marketplace list' ] && printf 'himmel\nclaude-obsidian-marketplace\n'
if [ "\$1 \$2 \$3" = 'mcp add qmd' ]; then
    printf '[mcp_servers.qmd]\\nurl = "%s"\\n' "\$5" >> "\$CODEX_HOME/config.toml"
fi
exit 0
STUB
chmod +x "$w/codex-cli"
: > "$w/calls.log"
out="$(HOME="$w/u" CODEX_HOME="$w/codex" CODEX_BIN="$w/codex-cli" XDG_CONFIG_HOME="$w/u/.config" bash scripts/codex/install-himmel-codex.sh 2>&1)"; rc=$?
calls="$(grep -c 'claude-obsidian' "$w/calls.log")"
said="$(printf '%s\n' "$out" | grep -c 'claude-obsidian')"
echo "   installer rc: $rc (want 0); codex calls naming it: $calls (want 0); output lines naming it: $said (want 0)"
[ "$rc" = 0 ] && [ -s "$w/calls.log" ] || bad="$bad installer did not run;"
[ "$calls" = 0 ] || bad="$bad installer changes the user's claude-obsidian marketplace;"
[ "$said" = 0 ] || bad="$bad installer talks about claude-obsidian;"

echo "4. leak scan exemptions"
[ -d templates/luna-second-brain ] || fail "no vault template at this ref"
files=''
if [ -e templates/luna-second-brain/.obsidian/plugins ]; then
    files="$(find templates/luna-second-brain/.obsidian/plugins -type f)" || fail "cannot read the plugin folder"
fi
[ -r .leak-classes-ignore ] && [ -r .gitleaks.toml ] || fail "cannot read a leak scan config"
gone="$(printf '%s' "$files" | grep -c .)"
listed="$(grep -c 'obsidian' .leak-classes-ignore)"
history="$(grep -cF "'''^templates/luna-second-brain/\.obsidian/plugins/'''" .gitleaks.toml)"
echo "   files under the plugin folder: $gone (want 0); tree exemption lines naming it: $listed (want 0); history exemption: $history (want 1)"
[ "$gone" = 0 ] || bad="$bad the exempted folder still has files;"
[ "$listed" = 0 ] || bad="$bad the tree scan still exempts the gone folder;"
[ "$history" = 1 ] || bad="$bad the history scan lost the exemption for the old commits;"

echo "5. clipper ticket text"
text="$(sed -n "/^read -r -d '' D3 <<'EOF'/,/^EOF\$/p" scripts/luna/file-clipper-tickets.sh)"
by_type="$(printf '%s\n' "$text" | grep -c 'Dispatch by clip type')"
old="$(printf '%s\n' "$text" | grep -c 'claude-obsidian')"
echo "   dispatch by clip type: $by_type (want 1); lines naming the retired plugin: $old (want 0)"
[ "$by_type" = 1 ] || bad="$bad the ticket text does not dispatch by clip type;"
[ "$old" = 0 ] || bad="$bad the ticket text still names the retired plugin;"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:${bad%;}"
exit 1
