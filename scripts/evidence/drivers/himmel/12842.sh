#!/usr/bin/env bash
# evidence: the librarian's dry run lists aged session notes in sessions/<year>/<month>/ folders, counts them apart from handover files, and leaves the sessions and handover trees (file names, types, times) as they were.
# not-shown: a run against the real vault (never done by a worker), the count of session notes the station would retire, and apply mode on a real vault
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12842.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
ses="$w/sessions"
root="$w/handovers"
bucket="$root/u/himmel"
mkdir -p "$ses/2026/10" "$root/.locks/queue" "$bucket" "$w/mirror" "$w/proc"
printf '# s\n' > "$ses/top-old.md"
printf '# s\n' > "$ses/2026/10/nested-old.md"
printf '# s\n' > "$ses/2026/10/nested-young.md"
python3 -I -c 'import os, sys, time; t = time.time() - 60 * 86400; [os.utime(p, (t, t)) for p in sys.argv[1:]]' "$ses/top-old.md" "$ses/2026/10/nested-old.md"
git -C "$ses" init -q . && git -C "$ses" add -A && git -C "$ses" -c user.email=t@t -c user.name=t commit -q -m seed
git -C "$root" init -q .
snap() {
    python3 -I -c '
import hashlib, os, sys
def fail(e):
    raise e
h = hashlib.sha256()
for top in sys.argv[1:]:
    for dp, dn, fn in os.walk(top, onerror=fail):
        dn[:] = sorted(d for d in dn if d != ".git")
        for n in sorted(dn + fn):
            p = os.path.join(dp, n)
            st = os.lstat(p)
            h.update(("%s %o %d\n" % (p, st.st_mode, st.st_mtime_ns)).encode())
print(h.hexdigest())' "$@"
}
before="$(snap "$ses" "$root")" || { echo "EVIDENCE-CLAIM fails: the tree snapshot failed"; exit 1; }

out="$(LIBRARIAN_TEST_MODE=1 LIBRARIAN_HIMMEL_DIR="$w" LIBRARIAN_PROC_DIR="$w/proc" bash "$repo/scripts/handover/librarian.sh" --root "$root" --bucket "$bucket" --sessions-dir "$ses" --mirror "$w/mirror" 2>&1)"
rc=$?
echo "1. dry run on a synthetic vault: one aged note at the top of sessions/, one aged and one young note in sessions/2026/10/"
shown="${out//"$w"\//}"
shown="${shown//\/\//\/}"
shown="${shown//\/ reason=/ reason=}"
printf '%s\n' "$shown" | sed 's/^/   /'

after="$(snap "$ses" "$root")" || { echo "EVIDENCE-CLAIM fails: the tree snapshot failed"; exit 1; }
if [ "$rc" -ne 0 ]; then
    echo "EVIDENCE-CLAIM fails: the dry run exited $rc"
    exit 1
fi
if ! grep -qF "MOVE $ses/2026/10/nested-old.md " <<< "$out"; then
    echo "EVIDENCE-CLAIM fails: the dry run does not list the aged note in the month folder"
    exit 1
fi
if grep -q "nested-young" <<< "$out"; then
    echo "EVIDENCE-CLAIM fails: the dry run lists a young note"
    exit 1
fi
if ! grep -q "^librarian: dry-run would-move=0 session-notes=2 " <<< "$out"; then
    echo "EVIDENCE-CLAIM fails: the summary line does not show session-notes=2 apart from would-move=0"
    exit 1
fi
if [ "$before" != "$after" ]; then
    echo "EVIDENCE-CLAIM fails: the dry run changed the sessions or handover tree"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
