#!/usr/bin/env bash
# evidence: a plan named through a link and .. gets its own workspace, and VENDORED.md and the lint list record the repair
# verify: fix
# mutate: scripts/lint/shell-lint-baseline.tsv::with one recorded deviation (VENDORED.md)
# not-shown: that this check fails when a repair line itself is blanked, because the recorder mutates no .md and no file without an ending; the other four findings, which this change does not repair; the same script in the source project (https://github.com/obra/superpowers)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$PWD}" || { echo "setup: no checkout"; exit 2; }
plugin="$PWD/marketplace/plugins/lean-skills"
sk=skills
sdd="$sk/subagent-driven-development"
scripts="$plugin/$sdd/scripts"
[ -f "$scripts/task-brief" ] && [ -f "$plugin/VENDORED.md" ] || { echo "setup: a skill file is absent"; exit 2; }

w=$(mktemp -d "${TMPDIR:?}/ev-13129.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
r="$w/repo"
git init -q "$r" || { echo "setup: no scratch repository"; exit 2; }
mkdir -p "$r/docs" "$r/archive/v2"
printf '# Docs\n\n### Task 1: docs\n\nDOCS-TEXT\n' >"$r/docs/plan.md"
printf '# Archive\n\n### Task 1: archive\n\nARCHIVE-TEXT\n' >"$r/archive/plan.md"
ln -s ../archive/v2 "$r/docs/current"
git -C "$r" -c user.name=fixture -c user.email=fixture add -A
git -C "$r" -c user.name=fixture -c user.email=fixture commit -qm fixture || { echo "setup: no commit"; exit 2; }

echo "1. two plans, one of them named through a link and .."
bash "$scripts/task-brief" -C "$r" docs/plan.md 1 >/dev/null || fail "no brief for docs/plan.md"
bash "$scripts/task-brief" -C "$r" docs/current/../plan.md 1 >/dev/null || fail "no brief for docs/current/../plan.md"
for marker in "$r"/.superpowers/sdd/*/plan-path; do
  echo "   $(basename "$(dirname "$marker")"): plan $(cat "$marker"), brief $(tail -n 1 "$(dirname "$marker")/task-1-brief.md")"
done
grep -q DOCS-TEXT "$r/.superpowers/sdd/plan/task-1-brief.md" || fail "the brief of docs/plan.md was overwritten with another plan's"
grep -qs ARCHIVE-TEXT "$r"/.superpowers/sdd/*/task-1-brief.md || fail "the plan named through the link got no brief of its own"

echo "2. VENDORED.md and the skills agree"
rows=0
while IFS= read -r row; do
  marker=${row##* marker=}
  files=${row#deviation=}; files=${files%% *}
  for file in ${files//,/ }; do
    rows=$((rows + 1))
    grep -qF -- "$marker" "$plugin/$file" || fail "$file lacks '$marker'"
  done
done < <(grep '^deviation=' "$plugin/VENDORED.md")
echo "   $rows recorded changes found in their files"
grep -q "^deviation=$sdd/scripts/sdd-workspace " "$plugin/VENDORED.md" || fail "VENDORED.md has no row for sdd-workspace"
grep -q '/scripts/sdd-workspace.*with one recorded deviation' scripts/lint/shell-lint-baseline.tsv || fail "the lint list still calls sdd-workspace an unchanged copy"

echo "EVIDENCE-CLAIM holds"
