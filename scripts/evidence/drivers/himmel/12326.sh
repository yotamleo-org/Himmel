#!/usr/bin/env bash
# evidence: unscoped chore commits are counted under Under the hood as an area of their own and never printed raw, while plain feat, fix and untyped subjects keep their own lines.
# verify: fix
# mutate: scripts/gen-changelog.sh::else if (match(subj, /^(chore|refactor|docs|test|ci|build|perf|style)[:(]/))
# not-shown: the changelog of the real release range, and the wording of lines that come from commit titles (https://git-scm.com/docs/git-log)
set -u

GEN="$PWD/scripts/gen-changelog.sh"
[ -f "$GEN" ] || { echo "setup: $GEN is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12326.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

git -C "$w" init -q || { echo "setup: git init failed"; exit 2; }
for s in "feat: shiny thing" "fix: shiny repair" "chore: scaffold" "chore: tidy the shelf" "plain subject" "fix: tick.sh stops early"; do
    git -C "$w" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m "$s" || { echo "setup: commit failed"; exit 2; }
done
(cd "$w" && bash "$GEN" >/dev/null 2>&1) || { echo "setup: gen-changelog.sh failed"; exit 2; }
[ -s "$w/CHANGELOG.md" ] || { echo "setup: no changelog was written"; exit 2; }

echo "== changelog of six unscoped commits, two of them chore =="
sed -n '/^### /,$p' "$w/CHANGELOG.md"
echo

if grep -qiE 'chore|scaffold|tidy the shelf' "$w/CHANGELOG.md"; then bad="$bad raw-chore"; fi
if grep -qx '### Changed' "$w/CHANGELOG.md"; then bad="$bad changed-heading"; fi
grep -qxF -- '- Everything else: 3 changes across 2 areas' "$w/CHANGELOG.md" || bad="$bad not-counted"
for l in '- shiny thing' '- shiny repair' '- plain subject'; do
    grep -qxF -- "$l" "$w/CHANGELOG.md" || bad="$bad lost-line"
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
