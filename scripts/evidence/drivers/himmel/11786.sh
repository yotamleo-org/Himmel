#!/usr/bin/env bash
# evidence: the plugin migrate keeps a project-scope record whose path runs through a symlink that leads to no searchable directory, and still drops the record of a project that is really gone
# verify: fix
# mutate: scripts/machine-setup/migrate-plugin-to-himmel.sh::[ -L "$a" ] && break
# not-shown: a real installed_plugins.json and the real claude CLI (https://docs.anthropic.com/en/docs/claude-code/plugins); the registry and the CLI here are fixtures
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
script="$PWD/scripts/machine-setup/migrate-plugin-to-himmel.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-11786.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" "$w/real" || fail "fixture folders"
{ printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude" && chmod +x "$w/bin/claude"; } || fail "fixture claude stub"
ln -s "$w/no-target" "$w/dangling" || fail "fixture links"
{ : > "$w/program" && chmod +x "$w/program"; } || fail "fixture program"
ln -s "$w/program" "$w/filelink" || fail "fixture links"
ln -s "$w/real" "$w/open" || fail "fixture links"

registry="$w/installed_plugins.json"
records() {
    jq -n --arg path "$1" '{version:2, plugins:{"demo@old":[{scope:"project", projectPath:$path}]}}' > "$registry" || fail "fixture registry"
    PATH="$w/bin:$PATH" HOME="$w/home" HIMMEL_INSTALLED_PLUGINS_JSON="$registry" \
        bash "$script" --apply demo@old >/dev/null 2>&1 || fail "the migrate exited nonzero for $2"
    jq '[.plugins["demo@old"][]?] | length' "$registry"
}

kept() {
    n="$(records "$1" "$2")" || fail "$2: no result"
    echo "$2: $n record(s) left"
    [ "$n" = 1 ] || fail "the record was dropped: $2"
}
kept "$w/dangling/proj" "project below a dangling symlink"
kept "$w/dangling" "project path that is a dangling symlink"
kept "$w/dangling/" "project path that is a dangling symlink, with a trailing slash"
kept "$w/filelink/proj" "project below a symlink to a file"

for path in "$w/never-made/proj" "$w/open/proj"; do
    n="$(records "$path" "a gone project")" || fail "gone project: no result"
    echo "gone project (${path#"$w"/}): $n record(s) left"
    [ "$n" = 0 ] || fail "the record of a gone project was kept: ${path#"$w"/}"
done
echo "EVIDENCE-CLAIM holds"
exit 0
