#!/usr/bin/env bash
# evidence: Unreleased in the changelog holds the release note lines of the changes merged since the last tag and no commit subject, and the opener puts them on a branch of its own.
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

if [ ! -f "$PWD/scripts/release/changelog-pr.sh" ]; then
    bad="$bad no-opener"
else
    o="$w/origin.git" r="$w/clone"
    git init -q --bare -b main "$o" || { echo "setup: origin init failed"; exit 2; }
    git clone -q "$o" "$r" 2>/dev/null || { echo "setup: clone failed"; exit 2; }
    mkdir -p "$r/scripts/release" "$r/scripts/lib" "$w/bin"
    fixture() {
        cp "$PWD/scripts/gen-changelog.sh" "$r/scripts/" &&
        cp "$PWD/scripts/release/changelog-pr.sh" "$PWD/scripts/release/gen-release-notes.sh" "$r/scripts/release/" &&
        cp "$PWD/scripts/lib/release_note.py" "$PWD/scripts/lib/pr_user_summary.py" "$PWD/scripts/lib/commit-class.sh" "$PWD/scripts/lib/prim.sh" "$r/scripts/lib/" &&
        git -C "$r" config user.email t &&
        git -C "$r" config user.name t &&
        git -C "$r" checkout -q -B main &&
        git -C "$r" add scripts &&
        git -C "$r" commit -q -m "chore: start" &&
        git -C "$r" tag v0.1.0 &&
        (cd "$r" && bash scripts/gen-changelog.sh) &&
        git -C "$r" add CHANGELOG.md &&
        git -C "$r" commit -q -m "chore: changelog" &&
        git -C "$r" commit -q --allow-empty -m "feat: subject" -m $'## Release note\n- new: You can open the board.' &&
        git -C "$r" push -q origin main v0.1.0
    }
    fixture || { echo "setup: fixture failed"; exit 2; }
    # shellcheck disable=SC2016
    printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in "repo view") echo "false ADMIN" ;; "pr create") echo opened ;; esac' > "$w/bin/gh"
    chmod +x "$w/bin/gh"
    echo "== the opener against a local origin and a stand-in gh =="
    PATH="$w/bin:$PATH" bash "$r/scripts/release/changelog-pr.sh"
    git -C "$o" show chore/changelog-unreleased:CHANGELOG.md > "$w/pushed" 2>/dev/null || bad="$bad no-branch"
    grep -qxF -- '- You can open the board.' "$w/pushed" || bad="$bad branch-without-note"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
