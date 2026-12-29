#!/usr/bin/env bash
# Release note block: the pull request check and the [Unreleased] section of the changelog.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PY="$HERE/release_note.py"
GEN="$HERE/../gen-changelog.sh"
AUD="$HERE/../release/audience.json"
# shellcheck disable=SC1091
. "$HERE/fixture-tempdir.sh"
D="$(fixture_mktemp_dir)" || exit 2
trap 'rm -rf -- "$D"' EXIT
fails=0

ok() { printf '  PASS  %s\n' "$1"; }
no() { printf '  FAIL  %s\n' "$1"; sed -n '1,30s/^/        /p' "$D/out"; fails=$((fails + 1)); }

gate() {
    local name="$1" wanted="$2" file="$3" body="$4" rc=0
    printf '%s\n' "$body" > "$D/body"
    printf '%s\n' "$file" > "$D/files"
    python3 -I "$PY" check "$D/body" "$D/files" "$AUD" > "$D/out" 2>&1 || rc=$?
    if [ "$rc" -eq "$wanted" ]; then ok "$name"; else no "$name"; fi
}

gate "a user-visible file with no block is refused" 1 README.md "## User summary"
gate "a block with a plain line passes" 0 README.md $'## Release note\n- new: You can see the board.'
gate "none, internal with a reason passes" 0 README.md $'## Release note\nnone, internal: only a typo moved'
gate "none, internal without a reason is refused" 1 README.md $'## Release note\nnone, internal'
gate "an internal file needs no block" 0 scripts/ci/x.sh "## User summary"
gate "a test beside adopter code needs no block" 0 scripts/himmel/test-x.sh "## User summary"
for word in "the new hook" "a guard stops it" "run x.sh now" "add --force" "as in #44" "the chief waits"; do
    gate "not plain: $word" 1 README.md "## Release note
- changed: $word"
done
gate "a line with our own word is refused" 1 README.md $'## Release note\n- changed: A new gate here.'
if grep -qF "'gate' is not plain words, in the line: - changed: A new gate here." "$D/out"; then
    ok "the refusal names the word and the line"
else
    no "the refusal names the word and the line"
fi

gate "an unknown kind is refused beside a good line" 1 README.md $'## Release note\n- new: You can see the board.\n- fixed: It no longer stops.'

gate "a product name ending in .js is plain" 0 README.md $'## Release note\n- changed: It now needs Node.js to install.'
gate "a script name is still refused" 1 README.md $'## Release note\n- changed: Start install.js first.'
gate "a kind with no words is refused beside a good line" 1 README.md $'## Release note\n- new: You can see the board.\n- changed:'
gate "an unknown kind without a space is refused" 1 README.md $'## Release note\n- new: You can see the board.\n- fixed:it no longer stops.'

R="$D/repo"
git init -q "$R" || exit 2
git -C "$R" config user.email t@t
git -C "$R" config user.name t
git -C "$R" commit -q --allow-empty -m "chore: start" && git -C "$R" tag v0.1.0
git -C "$R" commit -q --allow-empty -m "feat: older subject (#1)" -m $'## Release note\n- new: Older thing you can do.'
git -C "$R" commit -q --allow-empty -m "fix: silent subject (#2)"
git -C "$R" commit -q --allow-empty -m "fix: newer subject (#3)" -m $'## Release note\n- changed: Newer thing that wraps\nonto a second line.\n- new: Newest thing you can do.\n\n## Details\n- new: not in the block'
git -C "$R" commit -q --allow-empty -m "chore(release): list the new release notes under Unreleased (#4)" -m $'## Release note\nnone, internal: this only refreshes the changelog file'
main="$(git -C "$R" branch --show-current)"
git -C "$R" checkout -q -b side && git -C "$R" commit -q --allow-empty -m "wip"
git -C "$R" checkout -q "$main"
git -C "$R" merge -q --no-ff side -m "Merge pull request 5" -m $'## Release note\n- known: A merged thing is slow.' || exit 2
(cd "$R" && bash "$GEN") > "$D/out" 2>&1
sed -n '/^## \[Unreleased\]/,/^## \[v/p' "$R/CHANGELOG.md" | sed '$d' > "$D/got"
cat > "$D/want" <<'EOF'
## [Unreleased]

### What you can now do

- Newest thing you can do.
- Older thing you can do.

### What changed that you will notice

- Newer thing that wraps onto a second line.

### Known issues

- A merged thing is slow.

2 merged changes without a release note are not listed here.

EOF
cp "$D/got" "$D/out"
if diff -q "$D/want" "$D/got" >/dev/null; then
    ok "[Unreleased] comes from the release notes"
else
    no "[Unreleased] comes from the release notes"
fi

git -C "$R" checkout -q -b work
git -C "$R" checkout -q "$main"
git -C "$R" commit -q --allow-empty -m "feat: later subject (#6)" -m $'## Release note\n- new: Arrived from the main branch.'
git -C "$R" checkout -q work
git -C "$R" merge -q --no-ff "$main" -m "chore: join main" || exit 2
(cd "$R" && bash "$GEN") > "$D/out" 2>&1
if grep -qxF -- '- Arrived from the main branch.' "$R/CHANGELOG.md"; then
    ok "a branch that took main in keeps its notes"
else
    no "a branch that took main in keeps its notes"
fi

[ "$fails" -eq 0 ] || exit 1
