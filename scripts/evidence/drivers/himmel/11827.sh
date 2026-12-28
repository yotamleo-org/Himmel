#!/usr/bin/env bash
# evidence: himmel-ops ships its skill change under the raised plugin version, and the tooling catalog and the marketplace entry agree with it
# verify: fix
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version"
# not-shown: the skill wording, which no check runs, and an installed client picking up the new version (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v node >/dev/null 2>&1 || { echo "setup: node is required" >&2; exit 2; }

version=$(node -p 'require("./marketplace/plugins/himmel-ops/.claude-plugin/plugin.json").version || ""') || fail "plugin.json does not load"
node -e 'const v = /^(\d+)\.(\d+)\.(\d+)$/.exec(process.argv[1]); process.exit(v && (v[1] - 0 || v[2] - 4 || v[3] - 316) >= 0 ? 0 : 1)' "$version" \
    || fail "himmel-ops version is '$version', not 0.4.316 or later"
echo "1. himmel-ops $version"

# shellcheck disable=SC2016  # the backticks are literal catalog text
grep '^| `himmel-ops` |' docs/tooling-catalog.md | grep -qF "version \`$version\`" || fail "the tooling catalog does not list $version"
echo "2. the tooling catalog lists $version"

node -e 'const p = require("./marketplace/.claude-plugin/marketplace.json").plugins.filter(x => x.name === "himmel-ops"); process.exit(p.length === 1 && p[0].source === "./plugins/himmel-ops" && (p[0].version === undefined || p[0].version === process.argv[1]) ? 0 : 1)' "$version" \
    || fail "the marketplace entry does not point at this plugin, or pins another version"
echo "3. the marketplace entry points at this plugin and pins no other version"

echo "EVIDENCE-CLAIM holds"
