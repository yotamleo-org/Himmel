#!/usr/bin/env bash
# evidence: a memory restore leaves a link that stands in place of a note alone, and the file it points to outside the store stays as it was
# verify: fix
# mutate: scripts/memory/memory-snapshot.sh::the live entry is a link
# not-shown: the ticket's other three follow-ups (the test's config folder, the snapshot order, the catalog limit), covered by the memory suites and the pages (https://github.com/yotamleo-org/Himmel/blob/main/docs/internals/pr-evidence.md)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
tool="$src/scripts/memory/memory-snapshot.sh"
[ -f "$tool" ] || fail "no snapshot script at this ref"
: "${TMPDIR:?}"
. "$src/scripts/lib/prim.sh" || fail "no prim.sh at this ref"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/store" || fail "no scratch folder"
snap() { HOME="$w/home" MEMDIR="$w/store" bash "$tool" "$@"; }

printf 'before the pass\n' > "$w/store/a.md" || fail "no fixture"
snap take "$w/before" >/dev/null || fail "no snapshot before the pass"
printf 'after the pass\n' > "$w/store/a.md" || fail "no fixture"
snap take "$w/after" >/dev/null || fail "no snapshot after the pass"
printf 'after the pass\n' > "$w/outside.md" || fail "no fixture"
rm -f "$w/store/a.md" || fail "no link"
ln -s "$w/outside.md" "$w/store/a.md" || fail "no link"

rc=0
said="$(snap restore "$w/before" --expect "$w/after" 2>/dev/null)" || rc=$?
echo "restore exit $rc"
echo "file outside the store: $(cat "$w/outside.md")"
[ "$(cat "$w/outside.md")" = 'after the pass' ] || fail "the restore wrote through the link to a file outside the store"
[ -L "$w/store/a.md" ] || fail "the link is gone"
[ "$rc" -eq 1 ] || fail "the restore reported no conflict"
case "$said" in *'conflict: a.md'*) ;; *) fail "the restore does not name the note it left alone" ;; esac
echo "named as a conflict: a.md"

echo "EVIDENCE-CLAIM holds"
