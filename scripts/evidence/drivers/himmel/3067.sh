#!/usr/bin/env bash
# evidence: a statusline from another himmel copy or the old bar reads as drifted, a user's own as present (https://nodejs.org/api/fs.html)
# verify: fix
# mutate: scripts/himmelctl/lib/probes.js::else if (isOtherHimmelStatusLine(resolved, ctx))
# not-shown: the re-wire that ensure runs afterwards; only the probe is asked, in a made-up tree (https://nodejs.org/api/fs.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-3067.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
hud="marketplace/plugins/claude-hud/dist"
mkdir -p "$w/now/$hud" "$w/old/$hud" "$w/old/scripts/statusline/bin" "$w/cfg" "$w/home" || fail "fixture folders"
for f in "$w/now/$hud/index.js" "$w/old/$hud/index.js" "$w/old/scripts/statusline/bin/statusline.sh" "$w/mine.js"; do
    printf '\n' > "$f"
done
printf '{"display":{"customLineCommand":"true"}}' > "$w/cfg/claude-hud.json"

bad=""
while read -r name script want; do
    mkdir -p "$w/t-$name/.claude"
    printf '{"statusLine":{"command":"bash \\"%s\\""}}' "$w/$script" > "$w/t-$name/.claude/settings.json"
    got="$(env -i PATH="$PATH" HOME="$w/home" USERPROFILE="$w/home" TMPDIR="$w" CLAUDE_CONFIG_DIR="$w/cfg" node -e '
const [repo, w, name] = process.argv.slice(1);
const { runProbe } = require(repo + "/scripts/himmelctl/lib/probes.js");
const manifest = require(repo + "/scripts/install/manifest.json");
const item = manifest.items.find((i) => i.id === "wiring-statusline");
console.log(runProbe(item, { repoRoot: w + "/now", targetPath: w + "/t-" + name, scope: "project", env: process.env }).actual);
' "$repo" "$w" "$name")"
    echo "$name: $got (want $want)"
    [ "$got" = "$want" ] || bad="$bad [$name read $got]"
done <<CASES
current now/$hud/index.js present
other-copy old/$hud/index.js degraded
old-bar old/scripts/statusline/bin/statusline.sh degraded
users-own mine.js present
CASES
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
