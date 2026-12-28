#!/usr/bin/env bash
# evidence: a plugin the update installs is written into the install record as himmel's, so uninstall removes it; one the user had already declared stays theirs
# verify: fix
# mutate: scripts/himmel-update.sh::_record_installed_plugins "$settings" "$mp_name"
set -u
# not-shown: a real Claude Code and a real uninstall (https://github.com/yotamleo-org/Himmel); the program that installs here is made up

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

command -v jq >/dev/null 2>&1 || setup "jq is absent"
src="$PWD/scripts"
w="$(mktemp -d "${TMPDIR:?}/ev-14389.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

co="$w/checkout"
h="$w/home"
mkdir -p "$co/scripts/lib" "$co/scripts/guardrails" "$co/scripts/lanes" "$co/scripts/himmelctl/lib" \
    "$co/marketplace/.claude-plugin" "$h/.claude/plugins" || setup "no scratch layout"
cp "$src/himmel-update.sh" "$co/scripts/" || setup "the updater cannot be copied"
cp "$src/himmelctl/lib/state.js" "$src/himmelctl/lib/helpers.js" "$co/scripts/himmelctl/lib/" || setup "a helper cannot be copied"
cp "$src/guardrails/lib.sh" "$co/scripts/guardrails/" || setup "a helper cannot be copied"
for f in cadence-format.sh resolve-hermes-py.sh load-dotenv.sh resolve-bun.sh claude-version.sh update-channel.sh \
    plugin-cache-drift.sh provenance.sh provenance-identity.sh canon-path.sh; do
    cp "$src/lib/$f" "$co/scripts/lib/" || setup "$f cannot be copied"
done
printf '%s\n' '{"name":"himmel","plugins":[{"name":"p-one","source":"./plugins/p-one"},{"name":"p-two","source":"./plugins/p-two"}]}' \
    > "$co/marketplace/.claude-plugin/marketplace.json"
printf '%s\n' '{"floor":[],"base":["p-one@himmel","p-two@himmel"],"profiles":{}}' > "$co/scripts/lanes/plugin-profiles.json"
git init --bare --quiet "$w/upstream.git" || setup "no upstream"
git init --quiet "$co" || setup "no checkout"
git -C "$co" add -A || setup "nothing to add"
git -C "$co" -c user.email=t@t -c user.name=t commit --quiet --no-verify -m scaffold || setup "the commit failed"
git -C "$co" remote add origin "$w/upstream.git"
branch="$(git -C "$co" rev-parse --abbrev-ref HEAD)"
git -C "$co" push --quiet -u origin "$branch" >/dev/null 2>&1 || setup "the push to the made-up upstream failed"

cat > "$w/claude" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
[ "${1:-}" = plugin ] || exit 0
[ "${2:-}" = install ] || exit 0
s="$HOME/.claude/settings.json"
r="$HOME/.claude/plugins/installed_plugins.json"
jq --arg k "$3" '.plugins[$k] = [{scope:"user",installPath:"/x/1.0.0",version:"1.0.0"}]' "$r" > "$r.new" && mv "$r.new" "$r" || exit 1
jq --arg k "$3" '.enabledPlugins[$k] = true' "$s" > "$s.new" && mv "$s.new" "$s"
EOF
chmod +x "$w/claude"
printf '%s\n' '{"enabledPlugins":{"p-two@himmel":true}}' > "$h/.claude/settings.json"
printf '%s\n' '{"version":2,"plugins":{}}' > "$h/.claude/plugins/installed_plugins.json"
printf '%s\n' '{"himmel":{"source":{"source":"directory","path":"/x/marketplace"}}}' > "$h/.claude/plugins/known_marketplaces.json"
# shellcheck disable=SC2016
HOME="$h" bash -c '. "$1/provenance.sh" && prov_record register marketplace "$HOME/.claude/settings.json" --unit himmel --scope user --class code --row marketplaces --field preexisted=false --writer test' _ "$src/lib" \
    || setup "no install record could be started"

out="$(USERPROFILE='' HOME="$h" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_UPDATE_CLAUDE_BIN="$w/claude" HERMES_HOME="$w/no-hermes" \
    CLAUDE_CONFIG_DIR="$h/.claude" CLAUDE_USER_SETTINGS="$h/.claude/settings.json" bash "$co/scripts/himmel-update.sh" 2>&1)" || true
jq -e '.plugins["p-one@himmel"]' "$h/.claude/plugins/installed_plugins.json" >/dev/null || setup "the update installed nothing: $out"

# shellcheck disable=SC2016
verdicts="$(HOME="$h" bash -c '. "$1/provenance.sh" && . "$1/provenance-identity.sh" && . "$1/provenance-read.sh" || exit 1
    prov_read_load >/dev/null
    prov_read_units --kind plugin | while IFS= read -r u; do printf "%s=%s\n" "$(printf "%s" "$u" | jq -r .unit)" "$(prov_read_verdict "$u")"; done
    prov_read_cleanup' _ "$src/lib")" || setup "the record cannot be read"
echo "after the update the record says, for uninstall:"
printf '%s\n' "${verdicts:-(no plugin at all)}"
printf '%s\n' "$verdicts" | grep -qx 'p-one@himmel=remove ours' || fail "the plugin the update installed is not recorded as himmel's"
printf '%s\n' "$verdicts" | grep -qx 'p-two@himmel=keep preexisted' || fail "the plugin the user had declared is not kept as theirs"
echo "EVIDENCE-CLAIM holds"
exit 0
