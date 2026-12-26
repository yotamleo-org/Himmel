#!/usr/bin/env bash
# evidence: A script that only mentions a changed file inside a prose message assignment no longer drags its suites into the impacted selection, while a script that sources or executes that file through a variable still does, and a repeated listing is read from a checked memo.
# not-shown: the CI base-sourced copy in impacted-selection.sh, --plan/--check/--record output and the 1,156-suite reverse closure of the real repository
# mutate: scripts/cr/impacted-suites.sh::n = substr($0, 1, RLENGTH - 1) + 0; hit[n] = 1
# shellcheck disable=SC2016  # fixture bodies are single-quoted on purpose: their $vars must stay literal
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

src="$PWD"
base="$(mktemp -d "${TMPDIR:-$HOME}/ev12916.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed scratch
trap 'rm -rf -- "$base"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
repo="$base/fixture"
mkdir -p "$repo/scripts/tools" "$repo/scripts/lib" || setup_error fixture
printf '# target\n' > "$repo/scripts/tools/targ.sh"
printf '%s\n' "ADVISORY='internal PR - no trigger (ruling; node scripts/tools/targ.sh reviews locally)'" '. "$other"' > "$repo/scripts/lib/msg.sh"
printf 'bash "$d/lib/msg.sh"\n' > "$repo/scripts/test-msg.sh"
printf '%s\n' 'local a=1 lib="$d/tools/targ.sh"' '. "$lib"' > "$repo/scripts/lib/real.sh"
printf 'bash "$d/lib/real.sh"\n' > "$repo/scripts/test-real.sh"
git -C "$repo" init -q -b main || setup_error init
git -C "$repo" add -A >/dev/null || setup_error add
git -C "$repo" -c user.name=test -c user.email=test -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm base || setup_error commit
printf '# changed\n' >> "$repo/scripts/tools/targ.sh"
git -C "$repo" -c user.name=test -c user.email=test -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qam change || setup_error commit2
cd "$repo" || setup_error cd
range="$(git rev-parse HEAD~1)..$(git rev-parse HEAD)"

echo "1. targ.sh changes"
out="$(HIMMEL_IMPACTED_MEMO=1 bash "$src/scripts/cr/impacted-suites.sh" "$range" --shell 2>/dev/null)" || fail "the selector did not run"
msg_hit=no; real_hit=no
grep -qx scripts/test-msg.sh <<< "$out" && msg_hit=yes
grep -qx scripts/test-real.sh <<< "$out" && real_hit=yes
echo "   message-only script suite selected: $msg_hit"
echo "   variable-sourcing script suite selected: $real_hit"
[ "$real_hit" = yes ] || fail "the real variable-source edge was dropped"
[ "$msg_hit" = no ] || fail "a prose message assignment still selects its suite"

echo "2. second listing"
second="$(HIMMEL_IMPACTED_MEMO=1 bash "$src/scripts/cr/impacted-suites.sh" "$range" --shell 2>/dev/null)" || fail "the second listing did not run"
[ "$second" = "$out" ] || fail "the memoised listing differs"
n="$(find "$(git rev-parse --git-common-dir)/impacted-memo" -maxdepth 1 -type f 2>/dev/null | wc -l | tr -d ' ')"
echo "   memo entries: $n"
[ "$n" = 1 ] || fail "the listing was not memoised once"

echo "EVIDENCE-CLAIM holds"
