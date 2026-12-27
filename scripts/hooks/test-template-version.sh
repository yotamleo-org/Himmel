#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-template-version.sh.
#
# Builds throwaway git repos, exercises each rc case, asserts exact rc.
# Usage: bash scripts/hooks/test-template-version.sh
#
# Exit 0 if all cases pass, 1 otherwise.
#
# shellcheck disable=SC2034  # SCRIPT/ORIGIN/R/MP used inside eval'd test bodies
# shellcheck disable=SC2016  # single-quoted test body strings intentionally contain $
# shellcheck disable=SC2317  # fixture fns called indirectly via eval inside run_test
# shellcheck disable=SC2329  # same as SC2317 (alias in newer shellcheck versions)
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HOOKS/check-template-version.sh"
MP="templates/luna-second-brain/marketplace/.claude-plugin/marketplace.json"
UPGRADE_SH="$HOOKS/../../templates/luna-second-brain/scripts/upgrade.sh"

# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/fixture-tempdir.sh"

mk_market() { mkdir -p "$(dirname "$1")"; printf '{"name":"luna-brain","metadata":{"version":"%s"},"plugins":[]}\n' "$2" > "$1"; }

extract_case_arms() {
  awk -v fn="$2" '
    $0 == fn"() {" { infn=1 }
    infn && /^}/ { exit }
    infn && /esac/ { exit }
    infn && index($0, "case \"$1\" in") { incase=1; next }
    infn && incase && $0 !~ /^[[:space:]]*#/ && $0 !~ /^[[:space:]]*$/ { print }
  ' "$1" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

setup_repo() {
  R=$(fixture_mktemp_dir) || return 1; git -C "$R" init -q
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  : > "$R/.himmel-dev"
}
setup_repo_no_marker() { setup_repo || return 1; rm -f "$R/.himmel-dev"; }

setup_repo_with_origin() {
  setup_repo || return 1
  mk_market "$R/$MP" 0.1.0
  git -C "$R" add "$MP"; git -C "$R" commit -qm "seed market"
  ORIGIN=$(fixture_mktemp_dir) || return 1; git -C "$ORIGIN" init -q --bare
  git -C "$R" remote add origin "$ORIGIN"
  git -C "$R" branch -M main
  git -C "$R" push -q origin main
}

expect_rc() { local want=$1; shift; local rc=0; "$@" || rc=$?; [ "$rc" -eq "$want" ]; }

_failures=0

run_test() {
  local name="$1" body="$2"
  local rc=0 errfile
  errfile=$(mktemp)
  ( eval "$body" ) 2>"$errfile" || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s (subshell rc=%s)\n' "$name" "$rc"
    sed 's/^/        /' "$errfile"
    _failures=$((_failures + 1))
  fi
  rm -f "$errfile"
}

run_test "blocks owned content (docs/) without bump (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add templates/luna-second-brain/docs/foo.md;
  expect_rc 1 bash "$SCRIPT"
'

run_test "passes owned content WITH version bump (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  mk_market "$MP" 0.2.0; git add templates/luna-second-brain/docs/foo.md "$MP";
  expect_rc 0 bash "$SCRIPT"
'

run_test "skipexists plugin asset alone passes (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/.obsidian/plugins/foo;
  : > templates/luna-second-brain/.obsidian/plugins/foo/main.js;
  git add templates/luna-second-brain/.obsidian/plugins/foo/main.js;
  expect_rc 0 bash "$SCRIPT"
'

run_test "the seed-only .obsidian/app.json marker alone passes (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/.obsidian; : > templates/luna-second-brain/.obsidian/app.json;
  git add templates/luna-second-brain/.obsidian/app.json;
  expect_rc 0 bash "$SCRIPT"
'

run_test "user-content (skip catch-all) alone passes (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  : > templates/luna-second-brain/Some-User-Note.md;
  git add templates/luna-second-brain/Some-User-Note.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "non-template change passes (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  : > README-ROOT.md; git add README-ROOT.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "blocks staged deletion of owned content without bump (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add templates/luna-second-brain/docs/foo.md; git commit -qm "add doc";
  git rm -q templates/luna-second-brain/docs/foo.md;
  expect_rc 1 bash "$SCRIPT"
'

run_test "blocks deletion of the ENTIRE template dir without bump (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add templates/luna-second-brain/docs/foo.md; git commit -qm "add doc";
  git rm -rq templates/luna-second-brain;
  expect_rc 1 bash "$SCRIPT"
'

run_test "no-op without .himmel-dev marker (rc=0)" '
  setup_repo_no_marker && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md; git add templates/luna-second-brain/docs/foo.md;
  expect_rc 0 bash "$SCRIPT"
'

run_test "TEMPLATE_VERSION_OK=1 bypasses (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md; git add templates/luna-second-brain/docs/foo.md;
  expect_rc 0 env TEMPLATE_VERSION_OK=1 bash "$SCRIPT"
'

run_test "TEMPLATE_VERSION_FORCE_ERR=1 exits 2" '
  setup_repo && cd "$R" || exit 1; expect_rc 2 env TEMPLATE_VERSION_FORCE_ERR=1 bash "$SCRIPT"
'

run_test "marketplace.json description change without bump fails (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  printf "%s\n" "{\"name\":\"luna-brain\",\"metadata\":{\"description\":\"x\",\"version\":\"0.1.0\"},\"plugins\":[]}" > "$MP";
  git add "$MP";
  expect_rc 1 bash "$SCRIPT"
'

run_test "pure version bump alone passes (rc=0)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mk_market "$MP" 0.2.0; git add "$MP";
  expect_rc 0 bash "$SCRIPT"
'

run_test "_CLAUDE.md (threeway) change without bump fails (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  : > templates/luna-second-brain/_CLAUDE.md; git add templates/luna-second-brain/_CLAUDE.md;
  expect_rc 1 bash "$SCRIPT"
'

run_test "community-plugins.json (jsonmerge) change without bump fails (rc=1)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/.obsidian; : > templates/luna-second-brain/.obsidian/community-plugins.json;
  git add templates/luna-second-brain/.obsidian/community-plugins.json;
  expect_rc 1 bash "$SCRIPT"
'

run_test "pre-push passes when version bumped in a later commit (rc=0)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/x;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add .; git commit -qm "content";
  mk_market "$MP" 0.2.0; git add "$MP"; git commit -qm "bump";
  expect_rc 0 env TEMPLATE_VERSION_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "pre-push blocks when range never bumps (rc=1)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/y;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add .; git commit -qm "content";
  expect_rc 1 env TEMPLATE_VERSION_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "pre-push blocks when main bumps after split but branch never bumps (rc=1)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/z;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add .; git commit -qm "content";
  git checkout -q main; mk_market "$MP" 0.2.0; git add "$MP"; git commit -qm "main bump";
  git push -q origin main; git checkout -q feat/z;
  expect_rc 1 env TEMPLATE_VERSION_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

run_test "blocks rename of owned file OUT of template dir without bump (rc=1)" '
  setup_repo && cd "$R" || exit 1; git config diff.renames true;
  mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs;
  printf "same content on both sides of the rename, long enough to be detected\n" > templates/luna-second-brain/docs/foo.md;
  git add templates/luna-second-brain/docs/foo.md; git commit -qm "add doc";
  git mv templates/luna-second-brain/docs/foo.md moved-foo.md;
  expect_rc 1 bash "$SCRIPT"
'

run_test "owned_class() case arms match upgrade.sh classify() (source parity)" '
  a=$(extract_case_arms "$SCRIPT" owned_class);
  b=$(extract_case_arms "$UPGRADE_SH" classify);
  [ -n "$a" ] && [ "$a" = "$b" ]
'

run_test "extract_case_arms filters comments/blanks inside the case block" '
  f1=$(mktemp -t tv-test-arms1.XXXXXX);
  f2=$(mktemp -t tv-test-arms2.XXXXXX);
  printf "foo() {\n    case \"\$1\" in\n        # a comment only one copy has\n        a) echo x ;;\n\n        b) echo y ;;\n    esac\n}\n" > "$f1";
  printf "bar() {\n    case \"\$1\" in\n        a) echo x ;;\n        b) echo y ;;\n    esac\n}\n" > "$f2";
  a=$(extract_case_arms "$f1" foo);
  b=$(extract_case_arms "$f2" bar);
  [ -n "$a" ] && [ "$a" = "$b" ]
'

run_test "pre-push fails closed when fetch fails without NO_FETCH (rc=2)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/fetchfail;
  git remote set-url origin "$R/does-not-exist";
  expect_rc 2 bash "$SCRIPT" --pre-push
'

run_test "pre-commit fails closed when the staged diff cannot be computed (rc=2)" '
  setup_repo && cd "$R" || exit 1; mk_market "$MP" 0.1.0; git add "$MP"; git commit -qm seed;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add templates/luna-second-brain/docs/foo.md;
  printf "garbage-not-an-index" > .git/index;
  expect_rc 2 bash "$SCRIPT"
'

run_test "pre-push fails closed when the range diff cannot be computed (rc=2)" '
  setup_repo_with_origin && cd "$R" || exit 1; git checkout -qb feat/corrupt;
  mkdir -p templates/luna-second-brain/docs; : > templates/luna-second-brain/docs/foo.md;
  git add .; git commit -qm "content";
  head_sha=$(git rev-parse HEAD);
  rm -f ".git/objects/${head_sha:0:2}/${head_sha:2}";
  expect_rc 2 env TEMPLATE_VERSION_NO_FETCH=1 bash "$SCRIPT" --pre-push
'

if [ "$_failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
else
  echo "FAIL: $_failures case(s) failed"
  exit 1
fi
