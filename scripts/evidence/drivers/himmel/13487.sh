#!/usr/bin/env bash
# evidence: the plugin clean-up switches off a plugin the install record says himmel installed, and leaves plugins the user installed, also one installed again after himmel installed it, one in a config folder the record line was not written for, plugins that were there before himmel, and every plugin when there is no record.
# verify: fix
# mutate: scripts/machine-setup/reconcile-enabled-plugins.sh::with_entries(select(.key as $k | $own.owned
# not-shown: a real Claude Code plugin install and update (https://code.claude.com/docs/en/plugins), which recorded lines written by hand stand in for, the doctor and project-list reports, project-scope settings, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
RC="$PWD/scripts/machine-setup/reconcile-enabled-plugins.sh"
[ -f "$RC" ] || { echo "setup: no reconcile script"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13487.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u/.claude" "$w/cache" "$w/record" || exit 2
printf '%s\n' '{"enabledPlugins":{"keep@demo":true,"old@demo":false}}' > "$w/template.json"
node -e 'require("fs").writeFileSync(process.argv[1], JSON.stringify({schemaVersion:1,harness:"claude",targets:{user:{items:{"claude-plugins-pluginSet":{enabled:true}}}}}) + "\n")' "$w/cache/state.json" || exit 2

(
    export HOME="$w/u" HIMMEL_PROVENANCE_DIR="$w/record" HIMMEL_PROVENANCE_NOW=2000-01-01T00:00:00Z
    . "$PWD/scripts/lib/provenance.sh" || exit 1
    prov_begin --writer install-plugins.sh --target "$w" -- || exit 1
    for row in old@demo=false before@demo=true; do
        prov_record register plugin "$w/u/.claude/settings.json" --unit "${row%=*}" --scope user --class code --row plugins \
            --field 'cli_scope="user"' --field "preexisted=${row#*=}" --writer install-plugins.sh || exit 1
    done
    prov_end ok
) > /dev/null || { echo "setup: cannot write the install record"; exit 2; }

mkdir -p "$w/u/.claude/plugins" || exit 2
claude_installed() {
    printf '{"version":2,"plugins":{"old@demo":[{"scope":"user","installedAt":"%s"}]}}\n' "$1" > "$w/u/.claude/plugins/installed_plugins.json"
}
claude_installed 2000-01-01T00:00:00.000Z

run() {
    printf '%s\n' '{"enabledPlugins":{"old@demo":true,"before@demo":true,"mine@other":true,"mineoff@other":false}}' > "$w/u/.claude/settings.json"
    HOME="$w/u" CLAUDE_CONFIG_DIR="$w/u/.claude" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_PROVENANCE_DIR="$1" \
        bash "$RC" --template "$w/template.json" > "$w/out" 2>&1
    rc=$?
    grep -E 'nothing is changed|^      [-+=] ' "$w/out" | sed "s|$w|SCRATCH|g"
    after="$(jq -cS .enabledPlugins "$w/u/.claude/settings.json" | tr -d '\r')"
    echo "   exit $rc, settings after: $after"
}

echo "1. old@demo is recorded as installed by himmel and is not wanted; the others are the user's"
run "$w/record"
[ "$rc $after" = '0 {"before@demo":true,"mine@other":true,"mineoff@other":false,"old@demo":false}' ] \
    || fail "with a record, the plugins are not as expected"

echo "2. old@demo was removed and installed again after himmel installed it"
claude_installed 2999-01-01T00:00:00.000Z
run "$w/record"
[ "$rc $after" = '0 {"before@demo":true,"mine@other":true,"mineoff@other":false,"old@demo":true}' ] \
    || fail "a plugin installed again by the user was changed"
claude_installed 2000-01-01T00:00:00.000Z

echo "3. the record line for old@demo was written for another config folder"
mkdir -p "$w/b/plugins" || exit 2
cp "$w/u/.claude/plugins/installed_plugins.json" "$w/b/plugins/installed_plugins.json" || exit 2
printf '%s\n' '{"enabledPlugins":{"old@demo":true}}' > "$w/b/settings.json"
HOME="$w/u" CLAUDE_CONFIG_DIR="$w/b" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_PROVENANCE_DIR="$w/record" \
    bash "$RC" --template "$w/template.json" > "$w/out" 2>&1
rc=$?
grep -E 'nothing is changed|^      [-+=] ' "$w/out" | sed "s|$w|SCRATCH|g"
after="$(jq -cS .enabledPlugins "$w/b/settings.json" | tr -d '\r')"
echo "   exit $rc, settings after: $after"
[ "$rc $after" = '0 {"old@demo":true}' ] || fail "a plugin of another config folder was changed"

echo "4. no install record"
run "$w/norecord"
[ "$rc $after" = '0 {"before@demo":true,"mine@other":true,"mineoff@other":false,"old@demo":true}' ] \
    || fail "without a record, the settings changed"

echo "EVIDENCE-CLAIM holds"
