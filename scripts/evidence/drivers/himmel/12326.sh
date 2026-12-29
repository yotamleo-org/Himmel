#!/usr/bin/env bash
# evidence: Unreleased in the changelog holds the release note lines of the changes merged since the last tag, and no commit subject.
# verify: fix
# mutate: scripts/lib/release_note.py::found[kind].append(f"- {text}")
# not-shown: the pull request check, which runs inside GitHub Actions (https://docs.github.com/en/actions)
set -u

GEN="$PWD/scripts/gen-changelog.sh"
[ -f "$GEN" ] || { echo "setup: $GEN is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "setup: python3 is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12326.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

commit() { git -C "$w" -c user.email=t -c user.name=t commit -q --allow-empty "$@" || { echo "setup: commit failed"; exit 2; }; }

git -C "$w" init -q || { echo "setup: git init failed"; exit 2; }
commit -m "chore: start"
git -C "$w" tag v0.1.0 || { echo "setup: tag failed"; exit 2; }
commit -m "feat: raw commit subject" -m $'## Release note\n- new: You can see the board.'
commit -m "fix: another raw subject"
(cd "$w" && bash "$GEN" >/dev/null 2>&1) || { echo "setup: gen-changelog.sh failed"; exit 2; }
[ -s "$w/CHANGELOG.md" ] || { echo "setup: no changelog was written"; exit 2; }

echo "== changelog after two merged changes, one with a release note =="
sed -n '/^## \[Unreleased\]/,/^## \[v/p' "$w/CHANGELOG.md"
echo

bad=""
grep -qxF -- '- You can see the board.' "$w/CHANGELOG.md" || bad="$bad note-missing"
if grep -qi 'raw' "$w/CHANGELOG.md"; then bad="$bad commit-subject"; fi
grep -qxF -- '1 merged change without a release note is not listed here.' "$w/CHANGELOG.md" || bad="$bad not-counted"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
