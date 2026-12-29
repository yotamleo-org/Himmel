#!/usr/bin/env bash
# changelog-pr.sh against a local origin and a stand-in gh.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/.."
# shellcheck disable=SC1091
. "$SRC/lib/fixture-tempdir.sh"
D="$(fixture_mktemp_dir)" || exit 2
trap 'rm -rf -- "$D"' EXIT
fails=0

ok() { printf '  PASS  %s\n' "$1"; }
no() { printf '  FAIL  %s\n' "$1"; sed -n '1,30s/^/        /p' "$D/out"; fails=$((fails + 1)); }

O="$D/origin.git"
R="$D/clone"
git init -q --bare -b main "$O" || exit 2
git clone -q "$O" "$R" 2>/dev/null || exit 2
git -C "$R" config user.email t@t
git -C "$R" config user.name t
git -C "$R" checkout -q -B main
mkdir -p "$R/scripts/release" "$R/scripts/lib" "$D/bin"
cp "$SRC/gen-changelog.sh" "$R/scripts/"
cp "$SRC/release/changelog-pr.sh" "$SRC/release/gen-release-notes.sh" "$R/scripts/release/"
cp "$SRC/lib/release_note.py" "$SRC/lib/pr_user_summary.py" "$SRC/lib/commit-class.sh" "$SRC/lib/prim.sh" "$R/scripts/lib/"
git -C "$R" add scripts && git -C "$R" commit -q -m "chore: start" && git -C "$R" tag v0.1.0 || exit 2
(cd "$R" && bash scripts/gen-changelog.sh) || exit 2
git -C "$R" add CHANGELOG.md && git -C "$R" commit -q -m "chore: changelog" || exit 2
git -C "$R" push -q origin main v0.1.0 || exit 2
mkdir -p "$R/.git/hooks"
printf '#!/usr/bin/env bash\nexec bash "%s/hooks/check-cr-before-push.sh" "$@"\n' "$SRC" > "$R/.git/hooks/pre-push"
chmod +x "$R/.git/hooks/pre-push"
git -C "$R" config core.hooksPath "$R/.git/hooks"

cat > "$D/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view") echo "${GH_REPO_STATE:-false ADMIN}" ;;
    "pr list") cat "$GH_LOG" 2>/dev/null | sed -n '1s/.*/https:\/\/example.invalid\/1/p' ;;
    "pr create") echo created >> "$GH_LOG"; echo https://example.invalid/1 ;;
esac
EOF
chmod +x "$D/bin/gh"
export GH_LOG="$D/gh.log" PATH="$D/bin:$PATH"

run() { bash "$R/scripts/release/changelog-pr.sh" > "$D/out" 2>&1; }

if GH_REPO_STATE="true ADMIN" run && [ ! -s "$D/out" ]; then ok "a fork opens nothing"; else no "a fork opens nothing"; fi
if run && [ ! -s "$D/out" ] && [ ! -f "$GH_LOG" ]; then ok "nothing new opens nothing"; else no "nothing new opens nothing"; fi

git -C "$R" commit -q --allow-empty -m "feat: subject (#2)" -m $'## Release note\n- new: A new thing you can do.'
git -C "$R" push -q origin main || exit 2
if run && git -C "$O" show chore/changelog-unreleased:CHANGELOG.md > "$D/pushed" &&
    grep -qx -- '- A new thing you can do.' "$D/pushed" &&
    [ "$(wc -l < "$GH_LOG")" -eq 1 ]; then ok "a new line opens one pull request"; else no "a new line opens one pull request"; fi
if [ -f "$R/.git/cr-pending/chore/changelog-unreleased" ]; then ok "the push went through the push hook"; else no "the push went through the push hook"; fi
head_before="$(git -C "$O" rev-parse chore/changelog-unreleased)"
if run && [ "$(git -C "$O" rev-parse chore/changelog-unreleased)" = "$head_before" ] &&
    [ "$(wc -l < "$GH_LOG")" -eq 1 ]; then ok "a second run changes nothing"; else no "a second run changes nothing"; fi

git -C "$O" update-ref -d refs/heads/chore/changelog-unreleased || exit 2
git -C "$R" commit -q --allow-empty -m "feat: later (#3)" -m $'## Release note\n- new: A later thing you can do.'
git -C "$R" push -q origin main || exit 2
if run && git -C "$O" show chore/changelog-unreleased:CHANGELOG.md > "$D/pushed" &&
    grep -qx -- '- A later thing you can do.' "$D/pushed"; then ok "a deleted branch is made again"; else no "a deleted branch is made again"; fi

if git -C "$R" rev-parse -q --verify refs/heads/chore/changelog-unreleased >/dev/null; then
    no "no local branch is left behind"
else
    ok "no local branch is left behind"
fi

[ "$fails" -eq 0 ] || exit 1
