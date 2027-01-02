#!/usr/bin/env bash
# feature: install
# evidence: with a stub in place of Codex, a changed hook file at an unchanged plugin number is in Codex's copy after one run of the installer.
# verify: fix
# not-shown: a real Codex
# mutate: scripts/codex/install-himmel-codex.sh::*" $2 "*) ! copy_matches "$1" "$2" ;;
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/codex/install-himmel-codex.sh" ] || fail "no installer at this ref"

w="$(mktemp -d "${TMPDIR:?}/equal-number.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" CODEX_HOME="$w/codex-home" HIMMEL_CODEX_FLOOR_DIR="$w/nofloor"
repo="$w/repo"
mkdir -p "$HOME" "$repo/scripts/codex" "$repo/marketplace/.claude-plugin" \
    "$repo/marketplace/plugins/handover/.claude-plugin" "$repo/marketplace/plugins/handover/hooks"
cp -R "$src/scripts/lib" "$repo/scripts/lib"
cp "$src/scripts/codex/install-himmel-codex.sh" "$src/scripts/codex/himmel-plugin-set.conf" "$repo/scripts/codex/"
printf '%s\n' '{"name":"himmel","plugins":[{"name":"handover","source":"./plugins/handover"}]}' >"$repo/marketplace/.claude-plugin/marketplace.json"
printf '%s\n' '{"name":"handover","version":"1.0.0"}' >"$repo/marketplace/plugins/handover/.claude-plugin/plugin.json"
echo "old hook" >"$repo/marketplace/plugins/handover/hooks/guard.sh"
mkdir -p "$CODEX_HOME"
cd "$CODEX_HOME" || fail "no Codex home"
copy="plugins/cache/himmel/handover/1.0.0"
mkdir -p "$copy"
cp -R "$repo/marketplace/plugins/handover/." "$copy/"
echo "new hook" >"$repo/marketplace/plugins/handover/hooks/guard.sh"

cat >"$w/codex" <<'SH'
#!/usr/bin/env bash
case "$1 ${2:-} ${3:-}" in
    "--version  ") echo "codex-cli 0.180.0" ;;
    "plugin marketplace list") echo "himmel /stub" ;;
    "plugin list "*) echo "handover@himmel installed, enabled" ;;
    "plugin add handover@himmel") cp -R "$STUB_SRC/." "$STUB_COPY/" ;;
    "mcp get qmd") exit 1 ;;
    "mcp add qmd") printf '[mcp_servers.qmd]\nurl = "%s"\n' "$5" >>"$CODEX_HOME/config.toml" ;;
esac
exit 0
SH
chmod +x "$w/codex"
export CODEX_BIN="$w/codex" STUB_COPY="$PWD/$copy"
export STUB_SRC="$repo/marketplace/plugins/handover"

echo "1. the plugin's number is 1.0.0 in the checkout and in Codex's copy, the hook file differs"
said="$(bash "$repo/scripts/codex/install-himmel-codex.sh" --plugins=handover 2>&1)" || { printf '%s\n' "$said" | tail -n 3; fail "the installer ended in an error"; }
printf '%s\n' "$said" | grep -F "handover@himmel"
echo "2. the hook file in Codex's copy:"
cat "$copy/hooks/guard.sh"
[ "$(cat "$copy/hooks/guard.sh")" = "new hook" ] || fail "Codex's copy still holds the old hook"

echo "EVIDENCE-CLAIM holds"
