#!/usr/bin/env bash
# evidence: The reviewer check, which now asks grep once for the whole list of tracked files, gives the same verdicts as before: a tracked file that holds work on the reviewer is refused and named, and a clean tree passes.
# verify: refactor
# mutate: scripts/hooks/check-cr-best-effort.sh::printf '%s\0' "$f"
# not-shown: processor time, macOS, and the drift check, which hashes all files with one git call (https://git-scm.com/docs/git-hash-object); its own suite scripts/statusline/test-check-hud-drift.sh covers it.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
reviewer="$root/scripts/hooks/check-cr-best-effort.sh"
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
git -C "$work/notes" add -A || fail "the red sentence was not staged"
rc=0
(cd "$work/notes" && bash "$reviewer") >"$work/out" 2>&1 || rc=$?
echo "a line that holds work on the reviewer: exit $rc"
grep -o 'docs/held.md:1 ' "$work/out" || fail "the refused file was not named"
[ "$rc" -eq 1 ] || fail "the line that holds work was not refused"

echo "EVIDENCE-CLAIM holds"
