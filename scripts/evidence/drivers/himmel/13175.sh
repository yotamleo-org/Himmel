#!/usr/bin/env bash
# evidence: when another program saves a Claude settings file while install-plugins.sh is patching it, that save is kept and the installer's patch lands on top of it, at all four places the installer rewrites a settings file.
# verify: fix
# mutate: scripts/machine-setup/install-plugins.sh::cmp -s "$file" "$SETTINGS_SNAP" ||
# not-shown: the real claude CLI (https://code.claude.com/docs/en/settings), which a local fake replaces, and a save landing between the installer's last compare and its rename, which no portable rename can detect
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
installer="$PWD/scripts/machine-setup/install-plugins.sh"
[ -f "$installer" ] || { echo "setup: no installer"; exit 2; }
REAL_JQ="$(command -v jq)" || { echo "setup: no jq"; exit 2; }
export REAL_JQ
w="$(mktemp -d "${TMPDIR:?}/ev-13175.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || exit 2

cat > "$w/bin/claude" <<'FAKE'
#!/usr/bin/env bash
case "$*" in
  *"--scope user"*) f="$CLAUDE_CONFIG_DIR"/settings.json ;;
  *"--scope local"*) f="$PWD/.claude/settings.local.json" ;;
  *) f="$PWD/.claude/settings.json" ;;
esac
edit() { "$REAL_JQ" "$@" "$f" > "$f.cli" && mv "$f.cli" "$f"; }
case "$*" in
  "plugin list") printf '  %s\n' on@m1 od@m1 ;;
  "plugin marketplace add"*) edit '.extraKnownMarketplaces.m1 = {source: {source: "github", repo: "a/m1"}}' ;;
  "plugin install"*"--scope user") edit --arg k "$3" '.enabledPlugins[$k] = true' ;;
esac
exit 0
FAKE
cat > "$w/bin/jq" <<'FAKE'
#!/usr/bin/env bash
"$REAL_JQ" "$@"
rc=$?
case "$*" in
  *"$RACE_MATCH"*)
    if [ ! -e "$RACE_FILE.saved" ]; then
      "$REAL_JQ" '.theme = "saved-by-other"' "$RACE_FILE" > "$RACE_FILE.saved" && cp "$RACE_FILE.saved" "$RACE_FILE.t" && mv "$RACE_FILE.t" "$RACE_FILE"
    fi ;;
esac
exit "$rc"
FAKE
chmod +x "$w/bin/claude" "$w/bin/jq" || exit 2
cat > "$w/template.json" <<'JSON'
{
  "enabledPlugins": { "on@m1": true, "od@m1": false },
  "onDemandPlugins": { "od@m1": { "neededBy": "a test" } },
  "extraKnownMarketplaces": { "m1": { "source": { "source": "github", "repo": "a/m1" }, "autoUpdate": true } }
}
JSON

bad=""
race() {
    local name="$1" rel="$2" match="$3" landed="$4" c="$w/$1" rc saved patched
    shift 4
    mkdir -p "$c/user" "$c/proj/.claude" || exit 2
    for f in user/settings.json proj/.claude/settings.json proj/.claude/settings.local.json; do
        echo '{"theme":"before"}' > "$c/$f"
    done
    (cd "$c/proj" && env -i HOME="$c" CLAUDE_CONFIG_DIR="$c/user" TMPDIR="$w" PATH="$w/bin:$PATH" HIMMEL_PROVENANCE_DIR="$c/prov" \
        REAL_JQ="$REAL_JQ" RACE_MATCH="$match" RACE_FILE="$c/$rel" bash "$installer" "$@" --template "$w/template.json") > "$c/out" 2>&1
    rc=$?
    [ -e "$c/$rel.saved" ] || { echo "setup: the other program never saved during the $name patch"; exit 2; }
    saved="$("$REAL_JQ" -r .theme "$c/$rel")"
    patched="$("$REAL_JQ" -r "$landed" "$c/$rel")"
    echo "$name: installer exit $rc, theme after the run: $saved, patch landed: $patched"
    [ "$rc $saved $patched" = "0 saved-by-other true" ] || bad="$bad $name"
}

echo "Another program saves theme=saved-by-other after the installer computed each patch:"
race marketplace-auto-update proj/.claude/settings.local.json ".extraKnownMarketplaces[\$n].autoUpdate" \
    '.extraKnownMarketplaces.m1.autoUpdate == true' --scope local
race user-scope-strip user/settings.json "reduce \$specs[]" 'has("enabledPlugins") | not' --scope project --strip-user-enable
race on-demand-disable proj/.claude/settings.json "\$nonoverride | map" '.enabledPlugins["od@m1"] == false' --scope project
race force-enable proj/.claude/settings.json "\$trueSpecs | map" '.enabledPlugins["on@m1"] == true' --scope project

[ -z "$bad" ] || fail "the other save was lost at:$bad"
echo "EVIDENCE-CLAIM holds"
