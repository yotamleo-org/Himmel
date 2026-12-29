#!/usr/bin/env bash
# evidence: himmel-ops ships an add-model skill under a new plugin version, the skill index /skill-find searches lists it, and every repo path it names exists
# mutate: marketplace/plugins/himmel-ops/.claude-plugin/plugin.json::"version": "
# not-shown: the qmd query over the built index (it needs a qmd collection) and a worker onboarding a real model with the skill
# billed-exempt: repo files and the local index builder only
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
plugin=marketplace/plugins/himmel-ops
skill="$plugin/skills/add-model/SKILL.md"
[ -f "$skill" ] || fail "no add-model skill at this ref"
command -v node >/dev/null 2>&1 || { echo "setup: node is required" >&2; exit 2; }

version=$(node -p 'require("./marketplace/plugins/himmel-ops/.claude-plugin/plugin.json").version || ""') || fail "plugin.json does not load"
node -e 'const v = /^(\d+)\.(\d+)\.(\d+)$/.exec(process.argv[1]); process.exit(v && (v[1] - 0 || v[2] - 4 || v[3] - 287) >= 0 ? 0 : 1)' "$version" \
    || fail "himmel-ops version is '$version', not 0.4.287 or later"
echo "1. himmel-ops $version"

sandbox=$(mktemp -d "${TMPDIR:-.}/add-model-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT
GIT_DIR="$sandbox/git" GIT_WORK_TREE="$PWD" git init -q || { echo "setup: git is required" >&2; exit 2; }
HOME="$sandbox" GIT_DIR="$sandbox/git" GIT_WORK_TREE="$PWD" bash scripts/skill-index/build-skill-index.sh --out "$sandbox/index" >/dev/null || fail "the index did not build"
grep -h '^invocation:' "$sandbox/index/"*add-model.md || fail "the skill index does not list add-model"
grep -q '^name: himmel-ops:add-model$' "$sandbox/index/"*add-model.md || fail "the index entry is not himmel-ops:add-model"
echo "2. the index lists himmel-ops:add-model"

n=0
while IFS= read -r p; do
    [ -e "$p" ] || fail "the skill names a missing path: $p"
    n=$((n + 1))
done < <(grep -oE '(scripts|docs)/[A-Za-z0-9_./-]+[A-Za-z0-9_/]' "$skill" | sort -u)
[ "$n" -gt 0 ] || fail "the skill names no repo path"
echo "3. all $n repo paths the skill names exist"

echo "EVIDENCE-CLAIM holds"
