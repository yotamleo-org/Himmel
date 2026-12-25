#!/usr/bin/env bash
# evidence: the undo the memory runbook names brings a note back from the pre-pass commit and keeps what was added since
# verify: fix
# mutate: scripts/memory/memory-snapshot.sh::the live entry is a link
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
tool="$src/scripts/memory/memory-snapshot.sh"
page="$src/marketplace/plugins/himmel-ops/skills/memory-compound/references/lost-line-gate.md"
[ -f "$tool" ] && [ -f "$page" ] || fail "no snapshot script or runbook page at this ref"
: "${TMPDIR:?}"
. "$src/scripts/lib/prim.sh" || fail "no prim.sh at this ref"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/store" || fail "no scratch folder"
export HOME="$w/home" MEMDIR="$w/store"
git -C "$MEMDIR" init -q . || fail "no store repository"
git -C "$MEMDIR" config user.email t@example.invalid || fail "no store repository"
git -C "$MEMDIR" config user.name t || fail "no store repository"

printf 'before the pass\n' > "$MEMDIR/a.md" || fail "no fixture"
bash "$tool" take "$w/before" --pre-pass demo >/dev/null || fail "no pre-pass commit"
commit="$(git -C "$MEMDIR" rev-parse HEAD)" || fail "no pre-pass commit"

echo "1. one note from the pre-pass commit, as the page says"
read -ra cmd <<< "$(grep -m1 '^git -C <memdir> restore ' "$page")"
[ "${#cmd[@]}" -gt 0 ] || fail "the page names no restore command"
for i in "${!cmd[@]}"; do
    case "${cmd[i]}" in
        '<memdir>') cmd[i]="$MEMDIR" ;;
        '--source=<commit>') cmd[i]="--source=$commit" ;;
        '<file>') cmd[i]=a.md ;;
    esac
done
printf 'after the pass\n' > "$MEMDIR/a.md" || fail "no fixture"
printf 'written since\n' > "$MEMDIR/new.md" || fail "no fixture"
"${cmd[@]}" || fail "the page's command does not run"
[ "$(cat "$MEMDIR/a.md")" = 'before the pass' ] || fail "the note did not come back"
[ -f "$MEMDIR/new.md" ] || fail "a note written since is gone"
echo "   the note came back, the new note stays"

echo "2. the whole pass with memory-snapshot.sh restore"
printf 'after the pass\n' > "$MEMDIR/a.md" || fail "no fixture"
bash "$tool" take "$w/after" >/dev/null || fail "no snapshot after the pass"
printf 'after the pass\n' > "$w/outside.md" || fail "no fixture"
rm -f "$MEMDIR/a.md" || fail "no link"
ln -s "$w/outside.md" "$MEMDIR/a.md" || fail "no link"
said="$(bash "$tool" restore "$w/before" --expect "$w/after" 2>/dev/null)"
[ "$(cat "$w/outside.md")" = 'after the pass' ] || fail "a link put there since was written through"
case "$said" in *'conflict: a.md'*) ;; *) fail "the restore does not name what it left alone" ;; esac
echo "   a link put there since stays, named as a conflict"

echo "EVIDENCE-CLAIM holds"
