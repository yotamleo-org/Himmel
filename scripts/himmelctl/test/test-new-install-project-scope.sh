#!/usr/bin/env bash
# test-new-install-project-scope.sh: a new computer installs per project; a user-scope computer behaves as before.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
unset HIMMEL_USER_SCOPE_INSTALL
wizard="$repo_root/scripts/himmelctl/bin.js"
detect="$repo_root/scripts/lib/user-scope-install.sh"

fail() { echo "FAIL: $1" >&2; exit 1; }
node_bin=$(command -v node) || fail "node required"

work=$(mktemp -d "${TMPDIR:-/tmp}/new-install-scope.XXXXXX") || exit 1
trap 'command rm -rf -- "$work"' EXIT

run_detect() { HOME="$1" HIMMELCTL_CACHE_DIR="$1/.claude/himmel" CLAUDE_CONFIG_DIR="$1/.claude" bash "$detect"; }

mkdir -p "$work/new" "$work/record/.claude/himmel" "$work/wired/.claude" "$work/project/.claude/himmel" "$work/broken/.claude"
printf '{"scope":"user"}\n' >"$work/record/.claude/himmel/install-profile.json"
printf '{"env":{"HIMMEL_REPO":"/x/himmel"}}\n' >"$work/wired/.claude/settings.json"
printf '{"scope":"project"}\n' >"$work/project/.claude/himmel/install-profile.json"
printf '{"model":"x"}\n' >"$work/project/.claude/settings.json"
printf 'not json\n' >"$work/broken/.claude/settings.json"

for h in new project; do
  rc=0; run_detect "$work/$h" || rc=$?
  [ "$rc" -eq 1 ] || fail "detect $h: want 1 (new), got $rc"
done
for h in record wired broken; do
  rc=0; run_detect "$work/$h" || rc=$?
  [ "$rc" -eq 0 ] || fail "detect $h: want 0 (existing), got $rc"
done
echo "ok: detection"

mkdir -p "$work/adopter"
git -C "$work/adopter" init -q
install_in() {
  local home="$1"; shift
  ( cd "$work/adopter" && HOME="$home" USERPROFILE="$home" HIMMELCTL_CACHE_DIR="$home/.claude/himmel" \
      CLAUDE_CONFIG_DIR="$home/.claude" HIMMELCTL_INTERACTIVE=0 "$node_bin" "$wizard" install --dry-run "$@" </dev/null 2>&1 )
}

rc=0; out=$(install_in "$work/new" --scope user) || rc=$?
[ "$rc" -eq 2 ] || fail "new computer, --scope user: want 2, got $rc: $out"
grep -q 'a new install is per project' <<<"$(tr '[:upper:]' '[:lower:]' <<<"$out")" || fail "no clear refusal: $out"
echo "ok: --scope user refused on a new computer"

rc=0; out=$(install_in "$work/record" --scope user) || rc=$?
[ "$rc" -eq 0 ] || fail "existing computer, --scope user: want 0, got $rc: $out"
echo "ok: --scope user unchanged on a user-scope computer"

rc=0; out=$(install_in "$work/new" --default-scope user) || rc=$?
[ "$rc" -eq 0 ] || fail "new computer, --default-scope user: want 0, got $rc: $out"
grep -q 'scope=project' <<<"$out" || fail "new computer must plan a project install: $out"
echo "ok: a new computer plans a project install"
