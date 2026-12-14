#!/usr/bin/env bash
# Promise: the pre-commit gate rejects stale staged docs even with an unstaged repair, and skips unrelated generators.
# selector: names check-tooling-catalog-drift.sh gen-profiles-catalog.sh gen-team-page.sh check-dev-graph.sh
set -Euo pipefail
trap 'exit 1' ERR

root=$(cd "$(dirname "$0")/../.." && pwd)
hook="$root/scripts/hooks/check-tooling-catalog-drift.sh"
# shellcheck source=../lib/prim.sh
. "$root/scripts/lib/prim.sh"
tmp=$(tmpdir)
trap 'rm -rf "$tmp"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git -C "$root" archive HEAD -- scripts/docs scripts/lib/prim.sh scripts/lib/is-main.mjs scripts/lanes/plugin-profiles.{mjs,json} \
    scripts/lanes/routing-table.json scripts/t3/antigravity-profiles.json docs/setup/profiles \
    docs/commands-catalog.md .claude/commands scripts/lib/gen-commands-catalog.mjs \
    docs/profiles-catalog.md .claude/agents 'marketplace/plugins/*/agents/*.md' | tar -xf - -C "$tmp"
cd "$tmp" || exit 1
git init -q
git add -A
git -c user.email=test@example.com -c user.name=test commit -qm base

reject() {
    if out=$(bash "$hook" 2>&1) || ! grep -Fq "$1" <<< "$out"; then
        echo "FAIL: expected refusal naming $1, got: $out" >&2
        exit 1
    fi
    echo "ok - refused drift and named $1"
}

commands=docs/commands-catalog.md
printf '\n' >> "$commands"
git add "$commands"
bash "$hook"
echo 'ok - current staged commands catalog passes'
echo stale > "$commands"
git add "$commands"
reject 'node scripts/lib/gen-commands-catalog.mjs write'
git -c user.email=test@example.com -c user.name=test commit -qm 'fixture with stale commands' -- "$commands"
printf '\n' >> scripts/lib/is-main.mjs
git add scripts/lib/is-main.mjs
reject 'node scripts/lib/gen-commands-catalog.mjs write'
git reset -q -- scripts/lib/is-main.mjs

page=docs/profiles-catalog.md
gen=scripts/docs/gen-profiles-catalog.sh
echo stale >> "$page"
git add "$page"
git show "HEAD:$page" > "$page"
reject "bash $gen"
git add "$page"

printf '\n' >> "$gen"
git add "$gen"
bash "$hook"
echo 'ok - regenerated page matches its staged generator'
git reset -q -- "$gen"
git rm -q .claude/agents/judge.md
reject "bash $gen"
git reset -q -- .claude/agents/judge.md

echo broken > "$page"
echo unrelated > unrelated
git add unrelated
bash "$hook"
echo 'ok - unrelated staged file skips stale working tree'

mkdir -p docs/guide/dev-graph
graph=docs/guide/dev-graph/graph.json
cat > "$graph" <<'JSON'
{"version":1,"lanes":[{"id":"one"}],"nodes":[
  {"id":"start","lane":"one","pos":{"wide":{},"narrow":{}},
   "sources":[{"file":"source.sh","anchor":"original"}]}
],"edges":[],"walkthroughs":[],"coverage":{}}
JSON
echo '# selector: names source.sh' > scripts/docs/test-dev-graph.sh
echo original > source.sh
git add "$graph" source.sh scripts/docs/test-dev-graph.sh
bash "$hook"
git -c user.email=test@example.com -c user.name=test commit -qm graph
echo moved > source.sh
git add source.sh
reject 'bash scripts/docs/check-dev-graph.sh'
grep -Fq 'source.sh: anchor occurs 0 times' <<< "$out"

git reset -q -- source.sh
mkdir -p scripts/example/nested
touch scripts/example/nested/last
echo 'See scripts/example' > docs/tooling-catalog.md
printf '%s\n' 'test -d scripts/example' > scripts/docs/gen-tooling-catalog.sh
git add scripts/example docs/tooling-catalog.md scripts/docs/gen-tooling-catalog.sh
bash "$hook"
git -c user.email=test@example.com -c user.name=test commit -qm directory
git rm -q scripts/example/nested/last
reject 'bash scripts/docs/gen-tooling-catalog.sh'
