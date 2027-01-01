#!/usr/bin/env bash
# scripts/guardrails/test-live-settings-lines.sh - the deny lines hit the two live settings files and no copy in a worktree
#
# Promise: an agent edits its own copy of the Claude settings in a worktree, and never the live ones
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$ROOT/scripts/lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
git init -q "$TMP/fs" || exit 1
fails=0
main="Documents/github/himmel"

# Claude Code reads Edit rules as gitignore patterns: ~/x from the home folder, /x from the work folder, **/x anywhere.
denied() { # <settings> <work folder> <file>; both below the home folder
    node -e '
const rules = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).permissions.deny;
for (const r of rules.filter((x) => x.startsWith("Edit(")).map((x) => x.slice(5, -1)))
  console.log(/^(~|\/)\//.test(r) ? r.slice(1) : "/" + process.argv[2] + "/" + r.replace(/^\.?\//, ""));' \
        "$1" "$2" > "$TMP/fs/.gitignore" || return 2
    git -C "$TMP/fs" check-ignore -q --no-index "$3"
}
want() { # <yes|no> <settings> <work folder> <file> <label>
    local got=no rc=0
    denied "$2" "$3" "$4" || rc=$?
    case "$rc" in 0) got=yes ;; 1) ;; *) got="error $rc" ;; esac
    if [ "$got" = "$1" ]; then echo "ok   $5"; else fails=$((fails + 1)); echo "FAIL $5: refused=$got"; fi
}

real="$ROOT/.claude/settings.json"
for work in "$main" "$main/.claude/worktrees/a" .t3/worktrees/himmel/b; do
    want yes "$real" "$work" .claude/settings.json "from $work: the settings of the user are closed"
    want yes "$real" "$work" "$main/.claude/settings.json" "from $work: the settings of the main checkout are closed"
done
want no "$real" "$main/.claude/worktrees/a" "$main/.claude/worktrees/a/.claude/settings.json" "the copy in a worktree of the checkout is open"
want no "$real" "$main" "$main/.claude/worktrees/a/.claude/settings.json" "that copy is open from the main checkout too"
want no "$real" .t3/worktrees/himmel/b .t3/worktrees/himmel/b/.claude/settings.json "the copy in a worktree elsewhere is open"

printf '{"permissions":{"deny":["Edit(**/.claude/settings.json)"]}}\n' > "$TMP/wide.json"
want yes "$TMP/wide.json" .t3/worktrees/himmel/b .t3/worktrees/himmel/b/.claude/settings.json "control: the old wide line closes the copy, and this test sees it"
printf '{"permissions":{"deny":["Edit(/.claude/settings.json)"]}}\n' > "$TMP/work.json"
want no "$TMP/work.json" .t3/worktrees/himmel/b "$main/.claude/settings.json" "control: without the two lines the main checkout is open, and this test sees it"

[ "$fails" -eq 0 ] || { echo "test-live-settings-lines: $fails failed"; exit 1; }
echo 'test-live-settings-lines: all passed'
