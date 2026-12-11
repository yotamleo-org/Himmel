#!/usr/bin/env bash
# evidence: himmelctl projects remove strips himmel wiring from an adopted repo and its worktree, keeps the user's own settings, refuses a symlinked settings file, and list mode lists rows without writing.
# not-shown: the CLAUDECODE refusal of the operator-only verb, which the test suites cover
# not-shown: a real claude binary (a stub answers `plugin list`), a repo with a git remote, and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-10667.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home/.claude" "$w/bin"
export HOME="$w/home" CLAUDE_CONFIG_DIR="$w/home/.claude" HIMMELCTL_CACHE_DIR="$w/cache"
export HIMMEL_LUNA_CONFIG_PATH="$w/cache/luna-config.json" HIMMEL_PROVENANCE_DIR="$w/prov"
export HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0 GIT_CONFIG_GLOBAL="$w/home/.gitconfig"
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main
printf '{"theme":"dark"}\n' > "$HOME/.claude/settings.json"
printf '%s\n' '#!/usr/bin/env bash' "if [ \"\$1\" = plugin ] && [ \"\$2\" = list ]; then jq -r '.enabledPlugins | keys[]' '$src/docs/setup/settings-template.json'; fi" 'exit 0' > "$w/bin/claude"
chmod +x "$w/bin/claude"
export PATH="$w/bin:$PATH"

cli="$src/scripts/himmelctl/bin.js"
short() { sed -e "s#$w#<w>#g" -e "s#$src#<repo>#g"; }

adopt() {
    mkdir -p "$1"
    git -C "$1" init -q && git -C "$1" commit -q --allow-empty -m init || return 1
    ( cd "$1" && bash "$src/scripts/adopt.sh" --profile all --scope project --target "$1" ) > "$w/adopt.log" 2>&1 \
        || { tail -n 5 "$w/adopt.log" | short; return 1; }
    git -C "$1" add -A && git -C "$1" -c core.hooksPath=/dev/null commit -q -m adopted
}
shared_hooks() { jq '[.hooks.PreToolUse[]?.hooks[].command] | length' "$1/.claude/settings.json"; }
local_keys() { jq -c '{env: (.env // {} | keys), statusLine: (.statusLine != null), hooks: (.hooks // {} | keys), allow: .permissions.allow}' "$1/.claude/settings.local.json"; }
listed() { node "$cli" projects --json 2>&1 | jq -c '.projects[] | {path: (.path | sub(".*/"; "")), items}'; }
run_remove() { ( cd "$1" && node "$cli" projects remove "$1" ) > "$w/run.log" 2>&1; rc=$?; short < "$w/run.log" | head -n 20; echo "   exit $rc"; }

bad=""

echo "== 1. projects remove on an adopted repo with one worktree"
sb="$w/sandbox"
adopt "$sb" || fail "setup: adopt.sh failed"
wt="$w/sandbox-wt"
git -C "$sb" worktree add -q -b wt "$wt" || fail "setup: worktree"
bash "$src/scripts/lib/seed-worktree-local.sh" "$sb" "$wt" > /dev/null || fail "setup: seed worktree"
for d in "$sb" "$wt"; do
    jq '.permissions.allow = ["Bash(ls:*)"]' "$d/.claude/settings.local.json" > "$w/l.json" && cp "$w/l.json" "$d/.claude/settings.local.json"
done
cp "$HOME/.claude/settings.json" "$w/user.before"
echo "-- before"
echo "   shared PreToolUse commands: $(shared_hooks "$sb")"
echo "   repo local: $(local_keys "$sb")"
echo "   worktree local: $(local_keys "$wt")"
listed
echo "-- himmelctl projects remove <w>/sandbox"
run_remove "$sb"
echo "-- after"
echo "   shared PreToolUse commands: $(shared_hooks "$sb")"
echo "   repo local: $(local_keys "$sb")"
echo "   worktree local: $(local_keys "$wt")"
listed
if cmp -s "$w/user.before" "$HOME/.claude/settings.json"; then echo "   user settings file: unchanged"; else echo "   user settings file: CHANGED"; bad="$bad user-file-changed"; fi
[ "$rc" -eq 0 ] || bad="$bad remove-exit-$rc"
[ "$(shared_hooks "$sb")" = 0 ] || bad="$bad shared-hooks-left"
for d in "$sb" "$wt"; do
    jq -e '(.statusLine == null) and (.hooks // {} | length == 0) and (.permissions.allow == ["Bash(ls:*)"])' "$d/.claude/settings.local.json" > /dev/null || bad="$bad local-not-stripped"
done

echo
echo "== 2. projects remove when a settings path is a symlink"
for case_name in file dir; do
    s="$w/link-$case_name"
    adopt "$s" || fail "setup: adopt.sh failed"
    if [ "$case_name" = file ]; then
        target="$w/outside-file.json"
        mv "$s/.claude/settings.json" "$target" && ln -s "$target" "$s/.claude/settings.json"
        echo "-- .claude/settings.json is a symlink to a file outside the repo"
    else
        mv "$s/.claude" "$w/outside-dir" && ln -s "$w/outside-dir" "$s/.claude"
        target="$w/outside-dir/settings.json"
        echo "-- .claude is a symlink to a directory outside the repo"
    fi
    cp "$target" "$w/target.before"
    run_remove "$s"
    if cmp -s "$w/target.before" "$target"; then echo "   file outside the repo: unchanged"; else echo "   file outside the repo: CHANGED"; bad="$bad wrote-through-symlink-$case_name"; fi
    { [ "$rc" -ne 0 ] && grep -qi 'symlink' "$w/run.log"; } || bad="$bad no-symlink-refusal-$case_name"
done

echo
echo "== 3. list mode on a user settings file"
cp "$src/scripts/himmelctl/test/fixtures/adopt-shared-file-clean/main-adopt-all.settings.json" "$w/user.json"
cp "$w/user.json" "$w/user.json.before"
node -e '
const { runUnwire } = require(process.argv[1]);
const rows = runUnwire({ repoRoot: process.argv[2], userFile: process.argv[3] }, { list: true });
console.log(rows.length + " rows; first 4:");
for (const r of rows.slice(0, 4)) console.log(JSON.stringify(r));
' "$src/scripts/himmelctl/lib/install-engine.js" "$src" "$w/user.json" > "$w/list.log" 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then short < "$w/list.log"; else grep -m 2 'Error' "$w/list.log" | short; fi
echo "   exit $rc"
if cmp -s "$w/user.json.before" "$w/user.json"; then echo "   file: unchanged"; else echo "   file: CHANGED"; bad="$bad list-mode-wrote"; fi
{ [ "$rc" -eq 0 ] && grep -q ' rows; first 4:' "$w/list.log"; } || bad="$bad list-mode-exit-$rc"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
