#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-doc-guard.sh.
#
# Builds throwaway git repos, exercises each rc case, asserts exact rc.
# Usage: bash scripts/hooks/test-doc-guard.sh
#
# Exit 0 if all cases pass, 1 otherwise.
#
# shellcheck disable=SC2034  # SCRIPT/ORIGIN/R used inside eval'd test body strings
# shellcheck disable=SC2016  # single-quoted test body strings intentionally contain $
# shellcheck disable=SC2317  # fixture fns called indirectly via eval inside run_test
# shellcheck disable=SC2329  # same as SC2317 (alias in newer shellcheck versions)
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HOOKS/check-doc-guard.sh"

# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/fixture-tempdir.sh"

setup_repo() {
  R=$(fixture_mktemp_dir) || return 1; git -C "$R" init -q
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  : > "$R/.himmel-dev"
}

setup_repo_no_marker() { setup_repo || return 1; rm -f "$R/.himmel-dev"; }

setup_repo_with_origin() {
  setup_repo || return 1
  ORIGIN=$(fixture_mktemp_dir) || return 1; git -C "$ORIGIN" init -q --bare
  git -C "$R" remote add origin "$ORIGIN"
  git -C "$R" commit -q --allow-empty -m init; git -C "$R" branch -M main
  git -C "$R" push -q origin main
}

expect_rc() { local want=$1; shift; local rc=0; "$@" || rc=$?; [ "$rc" -eq "$want" ]; }

_failures=0

run_test() {
  local name="$1" body="$2"
  local rc=0
  ( eval "$body" ) 2>/dev/null || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (subshell rc=%s)\n' "$name" "$rc"
    _failures=$((_failures + 1))
  fi
}

run_test "blocks added command without catalog (rc=1)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands docs; : > .claude/commands/foo.md; : > docs/commands-catalog.md;
  git add .claude/commands/foo.md;
  expect_rc 1 bash "$SCRIPT"
'

run_test "passes added command WITH catalog staged (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands docs; : > .claude/commands/foo.md; : > docs/commands-catalog.md;
  git add .claude/commands/foo.md docs/commands-catalog.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "passes when modifying (not adding) a command (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands; : > .claude/commands/foo.md; git add . ; git commit -qm seed;
  echo x >> .claude/commands/foo.md; git add .claude/commands/foo.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "no-op without .himmel-dev marker (rc=0)" '
  setup_repo_no_marker && cd "$R" || exit 1;
  mkdir -p .claude/commands; : > .claude/commands/foo.md; git add .claude/commands/foo.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "path-keying: target doc absent from tree, pair inert (rc=0)" '
  setup_repo && cd "$R" || exit 1; rm -f docs/commands-catalog.md 2>/dev/null;
  mkdir -p .claude/commands; : > .claude/commands/foo.md; git add .claude/commands/foo.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "DOC_GUARD_OK=1 bypasses (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands; : > .claude/commands/foo.md; git add .claude/commands/foo.md;
  expect_rc 0 env DOC_GUARD_OK=1 bash "$SCRIPT"
'

run_test "DOC_GUARD_FORCE_ERR=1 exits 2" '
  setup_repo && cd "$R" || exit 1; expect_rc 2 env DOC_GUARD_FORCE_ERR=1 bash "$SCRIPT"
'

run_test "pre-push passes when catalog updated in a LATER commit of range (rc=0)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/x;
  mkdir -p .claude/commands docs;
  : > .claude/commands/foo.md; git add .; git commit -qm "add cmd";
  echo "- foo" >> docs/commands-catalog.md; git add .; git commit -qm "catalog";
  expect_rc 0 env DOC_GUARD_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "pre-push blocks when range never touches catalog (rc=1)" '
  setup_repo_with_origin && cd "$R" || exit 1;
  mkdir -p .claude/commands docs; : > docs/commands-catalog.md;
  git add .; git commit -qm "init catalog";
  git push -q origin main;
  git checkout -qb feat/y;
  : > .claude/commands/bar.md; git add .; git commit -qm "add cmd";
  expect_rc 1 env DOC_GUARD_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "blocks added plugin manifest without llms.txt (rc=1)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p marketplace/plugins/foo/.claude-plugin; : > llms.txt;
  : > marketplace/plugins/foo/.claude-plugin/plugin.json;
  git add marketplace/plugins/foo/.claude-plugin/plugin.json;
  expect_rc 1 bash "$SCRIPT"
'

run_test "passes added plugin manifest WITH llms.txt staged (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p marketplace/plugins/foo/.claude-plugin; : > llms.txt;
  : > marketplace/plugins/foo/.claude-plugin/plugin.json;
  git add marketplace/plugins/foo/.claude-plugin/plugin.json llms.txt;
  expect_rc 0 bash "$SCRIPT"
'

run_test "non-manifest file under a plugin does NOT require llms.txt (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p marketplace/plugins/foo/lib; : > llms.txt;
  : > marketplace/plugins/foo/lib/util.sh;
  git add marketplace/plugins/foo/lib/util.sh;
  expect_rc 0 bash "$SCRIPT"
'

change_install_page() {
  setup_repo_with_origin && cd "$R" || return 1
  mkdir -p docs/setup; : > llms.txt; : > docs/setup/install.md
  git add .; git commit -qm seed; git push -q origin main
  git checkout -qb feat/x; echo x >> docs/setup/install.md; git add .
}

run_test "pre-push blocks a changed install page without llms.txt (rc=1)" '
  change_install_page || exit 1; git commit -qm "docs: install";
  expect_rc 1 env DOC_GUARD_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "pre-push passes it when a commit says llms.txt is still true (rc=0)" '
  change_install_page || exit 1; git commit -qm "docs: install" -m "llms.txt: still true";
  expect_rc 0 env DOC_GUARD_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "pre-push passes a changed install page WITH llms.txt (rc=0)" '
  change_install_page || exit 1; echo y >> llms.txt; git add .; git commit -qm "docs: install";
  expect_rc 0 env DOC_GUARD_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "advise-row add does NOT block (rc=0): new file matching only advise row reaches block loop but exits clean" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p scripts/hooks;
  : > scripts/hooks/newhook.sh; git add scripts/hooks/newhook.sh;
  expect_rc 0 bash "$SCRIPT"
'

big_modified_list() {
  mkdir -p zz; for i in $(seq 1 2500); do : > "zz/padding-file-name-to-make-the-touched-list-long-$i.txt"; done
  git add . ; git commit -qm seed
  for i in $(seq 1 2500); do echo x >> "zz/padding-file-name-to-make-the-touched-list-long-$i.txt"; done
}

run_test "large touched list (>100 KB) containing the catalog passes (rc=0)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands docs; : > docs/commands-catalog.md; big_modified_list;
  echo x >> docs/commands-catalog.md; : > .claude/commands/foo.md; git add .;
  expect_rc 0 bash "$SCRIPT"
'

run_test "large touched list (>100 KB) WITHOUT the catalog still blocks (rc=1)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands docs; : > docs/commands-catalog.md; big_modified_list;
  : > .claude/commands/foo.md; git add .;
  expect_rc 1 bash "$SCRIPT"
'

run_test "large ADDED list (>100 KB) without the catalog blocks (rc=1)" '
  setup_repo && cd "$R" || exit 1;
  mkdir -p .claude/commands docs zz; : > docs/commands-catalog.md; : > .claude/commands/foo.md;
  for i in $(seq 1 2500); do : > "zz/padding-file-name-to-make-the-added-list-long-$i.txt"; done;
  git add .claude zz;
  expect_rc 1 bash "$SCRIPT"
'


if [ "$_failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $_failures case(s) failed"
  exit 1
fi
