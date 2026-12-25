#!/usr/bin/env bash
# evidence: staging a new install profile refuses a stale profiles catalog until the regenerated page is staged.
# not-shown: hosted CI timing, shard scheduling and the other generated pages.
# mutate: scripts/hooks/check-tooling-catalog-drift.sh::"docs/profiles-catalog.md", "docs/setup/profiles/*.install-profile.json",
set -Euo pipefail
trap 'exit 2' ERR

repo="${EVIDENCE_REPO:-$PWD}"
hook="$repo/scripts/hooks/check-tooling-catalog-drift.sh"
gen=scripts/docs/gen-profiles-catalog.sh
page=docs/profiles-catalog.md
# shellcheck source=scripts/lib/prim.sh
. "$repo/scripts/lib/prim.sh"
work=$(tmpdir)
trap 'rm -rf "$work"' EXIT
cd "$work" || exit 2
mkdir -p scripts/{codex,docs,lib,lanes,t3} docs/setup .claude
cp "$repo/$gen" "$repo/scripts/docs/gen-tooling-catalog.sh" scripts/docs/
cp "$repo/scripts/lib/is-main.mjs" scripts/lib/
cp "$repo/scripts/lanes/"{plugin-profiles.json,plugin-profiles.mjs,routing-table.json} scripts/lanes/
cp "$repo/scripts/t3/antigravity-profiles.json" scripts/t3/
cp "$repo/scripts/codex/codex-profiles.json" scripts/codex/
cp -R "$repo/.claude/agents" .claude/
for agents in "$repo"/marketplace/plugins/*/agents; do
    [ -d "$agents" ] || continue
    dest=${agents#"$repo/"}
    mkdir -p "$dest"
    cp -R "$agents/." "$dest/"
done
cp -R "$repo/docs/setup/profiles" docs/setup/
cp "$repo/$page" "$page"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
git init -q
git add -A
git -c commit.gpgsign=false -c user.email=ev -c user.name=ev -c core.hooksPath=/dev/null commit -qm base

profile=docs/setup/profiles/example.install-profile.json
printf '{"pluginSet":"example"}\n' > "$profile"
git add "$profile"
echo "Staged $profile without its catalog"
bash "$gen" >/dev/null
echo "Regenerated $page on disk only"
if out=$(bash "$hook" 2>&1); then
    echo "EVIDENCE-CLAIM fails: pre-commit accepted the stale index"
    exit 1
fi
printf '%s\n' "$out"
grep -Fq "$page is stale" <<< "$out" && grep -Fq "bash $gen" <<< "$out" || exit 2
git add "$page"
echo "Staged the regenerated catalog"
bash "$hook" || exit 2
echo "EVIDENCE-CLAIM holds"
