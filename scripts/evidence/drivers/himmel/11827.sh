#!/usr/bin/env bash
# evidence: himmel-ops ships its skill change under the raised plugin version, and the tooling catalog and the marketplace entry point to it
# verify: fix
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version"
# not-shown: the skill wording, which no check runs, and an installed client picking up the new version (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v node >/dev/null 2>&1 || { echo "setup: node is required" >&2; exit 2; }

version=$(node -e '
    const {version} = require("./marketplace/plugins/himmel-ops/.claude-plugin/plugin.json");
    const v = typeof version === "string" && /^(\d+)\.(\d+)\.(\d+)$/.exec(version);
    if (!v || (v[1] - 0 || v[2] - 4 || v[3] - 333) < 0) process.exit(1);
    console.log(version);
') || fail "himmel-ops needs a valid manifest version of 0.4.333 or later"
echo "1. himmel-ops $version"

row=$(grep "^| \`himmel-ops\` |" docs/tooling-catalog.md) || fail "missing himmel-ops catalog row"
grep -qF 'marketplace/plugins/himmel-ops/' <<< "$row" || fail "the tooling catalog does not list marketplace/plugins/himmel-ops/"
echo "2. the tooling catalog lists marketplace/plugins/himmel-ops/"

node -e 'const p = require("./marketplace/.claude-plugin/marketplace.json").plugins.filter(x => x.name === "himmel-ops"); process.exit(p.length === 1 && p[0].source === "./plugins/himmel-ops" && (p[0].version === undefined || p[0].version === process.argv[1]) ? 0 : 1)' "$version" \
    || fail "the marketplace entry does not point at this plugin, or pins another version"
echo "3. the marketplace entry points at this plugin and pins no other version"

for key in stale-model dead-flag stale-lane; do
    grep -qF "\`$key\`" marketplace/plugins/himmel-ops/skills/memory-compound/SKILL.md || fail "SKILL.md does not list $key"
done
echo "4. SKILL.md lists stale-model, dead-flag, and stale-lane"

echo "EVIDENCE-CLAIM holds"
