#!/usr/bin/env bash
# evidence: When HEAD moves under scripts/config-ui past what the UI bundle was built from, the Config UI page offers a rebuild, and it offers none while they match.
# not-shown: a click in a browser, the real rebuild and service restart behind the button, the automatic update setting and the pull of new commits
# mutate: scripts/config-ui/freshness.ts::if (cui !== null && existsSync(join(web, "dist"))
# verify: feature
# tools: bun
set -uo pipefail

[ -f scripts/config-ui/freshness.ts ] || { echo "EVIDENCE-CLAIM fails: the page has no freshness reading"; exit 1; }
w="$(mktemp -d "${TMPDIR:?}/ev-12514.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: isolated evidence sandbox
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

root="$w/repo"
mkdir -p "$root/scripts/config-ui/agui-web/dist" "$w/h/.himmel/state" || { echo "setup: no fixture"; exit 2; }
echo '{}' > "$root/scripts/config-ui/agui-web/package.json"
echo 1 > "$root/scripts/config-ui/a.ts"
if ! { git init -q "$root" && git -C "$root" add -A && git -C "$root" commit -qm one; }; then echo "setup: no fixture repository"; exit 2; fi

cat > "$w/page.ts" <<'TS'
const [repo, root, home] = process.argv.slice(2);
const { readFreshness } = await import(`${repo}/scripts/config-ui/freshness.ts`);
const { renderHealth } = await import(`${repo}/scripts/config-ui/public/health.js`);
const page = renderHealth(null, { freshness: readFreshness(root, { HOME: home }) });
console.log(page.includes('data-act="rebuild-stale"') ? "offered" : "none");
TS

bad=""
want() {
    local got
    got=$(bun "$w/page.ts" "$PWD" "$root" "$w/h") || { echo "setup: the page did not render"; exit 2; }
    echo "   $1: rebuild $got (want $2)"
    [ "$got" = "$2" ] || bad="$bad [$1]"
}
stamp() { git -C "$root" rev-parse HEAD:scripts/config-ui > "$w/h/.himmel/state/config-ui-built-tree"; }

echo "1. built from HEAD"
stamp
want "match" none
echo "2. HEAD moved under scripts/config-ui"
echo 2 > "$root/scripts/config-ui/a.ts"
git -C "$root" commit -qam two || { echo "setup: no second commit"; exit 2; }
want "moved" offered
echo "3. rebuilt"
stamp
want "rebuilt" none

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong page for$bad"
exit 1
