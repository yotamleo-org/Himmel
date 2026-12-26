#!/usr/bin/env bash
# evidence: The two commit checks that now ask grep and git once for the whole list give the same verdicts as before: a tracked file that holds work on the reviewer is refused and named, a clean tree passes, and a changed vendored file is refused and named.
# verify: refactor
# mutate: scripts/hooks/check-cr-best-effort.sh::printf '%s\0' "$f"
# not-shown: how much processor time one git call for all files saves (https://git-scm.com/docs/git-hash-object), and the runs on macOS.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
reviewer="$root/scripts/hooks/check-cr-best-effort.sh"
drift="$root/scripts/statusline/check-hud-drift.sh"
work="$(mktemp -d "${TMPDIR:?}/ev-14124.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

git init -q "$work/notes" || fail "no fixture repository"
mkdir -p "$work/notes/docs"
echo 'the reviewer is one of several' >"$work/notes/docs/clean.md"
git -C "$work/notes" add -A
rc=0
(cd "$work/notes" && bash "$reviewer") >"$work/out" 2>&1 || rc=$?
echo "clean tree: exit $rc"
[ "$rc" -eq 0 ] || fail "a clean tree was refused"

grep -m1 '^4\. ' "$root/scripts/hooks/test-check-cr-best-effort.sh" >"$work/notes/docs/held.md" || fail "the suite's red sentence is gone"
git -C "$work/notes" add -A
rc=0
(cd "$work/notes" && bash "$reviewer") >"$work/out" 2>&1 || rc=$?
echo "a line that holds work on the reviewer: exit $rc"
grep -o 'docs/held.md:1 ' "$work/out"
[ "$rc" -eq 1 ] || fail "the line that holds work was not refused"

hud="$work/hud/marketplace/plugins/claude-hud"
git init -q "$work/hud" || fail "no fixture repository"
: >"$work/hud/.himmel-dev"
mkdir -p "$hud/dist"
echo 'console.log(1)' >"$hud/dist/index.js"
echo 'second' >"$hud/dist/my file.js"
echo 'vendored_tree_hash:   unset' >"$hud/VENDORED.md"
git -C "$work/hud" add -A
(cd "$work/hud" && bash "$drift" --write) >/dev/null 2>&1 || fail "the pin was not recorded"
rc=0
(cd "$work/hud" && bash "$drift") >"$work/out" 2>&1 || rc=$?
echo "vendored tree as pinned: exit $rc"
[ "$rc" -eq 0 ] || fail "the pinned tree was refused"

echo 'console.log(2)' >"$hud/dist/index.js"
rc=0
(cd "$work/hud" && bash "$drift") >"$work/out" 2>&1 || rc=$?
echo "one vendored file changed: exit $rc"
grep -o 'on-disk  dist/index.js' "$work/out"
[ "$rc" -eq 1 ] || fail "the changed file was not refused"

echo "EVIDENCE-CLAIM holds"
