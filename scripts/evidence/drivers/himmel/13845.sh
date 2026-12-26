#!/usr/bin/env bash
# evidence: A run of record-sides.sh with a commit that does not exist is refused and leaves the earlier receipt and the operator's note in place; a later good run keeps the note.
# verify: fix
# mutate: scripts/evidence/record-sides.sh::record-sides: not a commit::+1
set -u
# not-shown: the real recorder (https://git-scm.com/docs/git-cat-file is the commit check); a stub stands in for record.sh

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sides="$PWD/scripts/evidence/record-sides.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13845.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
git -C "$w" init -q || fail "no scratch repository"
tree="$(git -C "$w" mktree </dev/null)" || fail "no tree"
sha="$(git -C "$w" -c user.name=t -c user.email=t commit-tree "$tree" -m a)" || fail "no commit"
cat > "$w/record.sh" <<'STUB'
while [ $# -gt 0 ]; do [ "$1" = --out ] && out="$2"; shift; done
mkdir -p "$out"
echo new-receipt > "$out/side.json"
STUB
mkdir -p "$w/root/before/out" || fail "fixture folders"
echo old-receipt > "$w/root/before/out/side.json"
echo operator-note > "$w/root/before/notes.txt"

run() { bash "$sides" --record "$w/record.sh" --out-root "$w/root" --ticket TEST-1 --driver-ref "$sha" "before,fails,$1" >/dev/null 2>&1; }

run 1111111111111111111111111111111111111111
rc=$?
echo "unknown commit: exit $rc"
[ "$(cat "$w/root/before/out/side.json" 2>/dev/null)" = old-receipt ] || fail "a run with an unknown commit lost the earlier receipt"
[ "$(cat "$w/root/before/notes.txt" 2>/dev/null)" = operator-note ] || fail "a run with an unknown commit lost the note"
[ "$rc" -eq 2 ] || fail "a run with an unknown commit was not refused with exit 2"
echo "earlier receipt and note: still there"

run "$sha"
rc=$?
echo "good run: exit $rc"
[ "$rc" -eq 0 ] || fail "a good run failed"
[ "$(cat "$w/root/before/out/side.json" 2>/dev/null)" = new-receipt ] || fail "the good run wrote no new receipt"
[ "$(cat "$w/root/before/notes.txt" 2>/dev/null)" = operator-note ] || fail "the good run deleted the note"
echo "new receipt written, note still there"
echo "EVIDENCE-CLAIM holds"
