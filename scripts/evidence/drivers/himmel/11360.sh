#!/usr/bin/env bash
# evidence: On fixture notes the open-resume-notes lister prints the same rows and trailer lines through all five phases and both early stops.
# verify: refactor
# mutate: scripts/handover/chief-kit/open-resume-notes.sh::    originals_phase(open_, bucket, notes)
# not-shown: the real lock sweep and merge-row filter (stubbed through the test seams), the deadline stops and SIGTERM (https://docs.python.org/3/library/subprocess.html)
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
sut="$root/scripts/handover/chief-kit/open-resume-notes.sh"
[ -f "$sut" ] || fail "no lister"
w="$(mktemp -d "${TMPDIR:?}/ev-11360.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

b="$w/b"
m="$w/mirror"
mkdir -p "$b" "$m" || fail "no fixture directories"
note() { echo '# note' > "$b/$1" && touch -d 2026-11-20T10:00:00Z "$b/$1"; }
ticket() { printf '%s\n' '---' "status: \"$2\"" "statusCategory: \"$2\"" '---' > "$m/$1.md"; }
for n in 1 2 3 4; do
    note "DEMO-$n-x-RESUME.md" || fail "cannot plant a note"
done
echo '# original' > "$b/DEMO-1-x.md"
ticket DEMO-1 "In Progress"
ticket DEMO-2 Done
ticket DEMO-3 "In Progress"
ticket DEMO-4 "In Progress"
: > "$m/.cursor.json" && touch -d 2026-11-26T11:00:00Z "$m/.cursor.json"
echo '{"ts":"2026-11-21T10:00:00Z","event":"merge","key":"DEMO-3","contract":"no"}' > "$w/events"
printf '#!/usr/bin/env bash\necho "slug=u__himmel__DEMO-4-x status=OK"\n' > "$w/sweep"
chmod +x "$w/sweep"

lister() {
    local label="$1" out rc
    echo "== $label"
    out="$(HIMMEL_TEST_FIXTURE=1 OPEN_NOTES_NOW=1795694400 \
        OPEN_NOTES_SWEEP_CMD="$w/sweep" OPEN_NOTES_MERGE_ROWS_CMD=cat \
        bash "$sut" --bucket "$2" --mirror "$3" --events "$w/events" --root "$w" 2>&1)"
    rc=$?
    out="${out//$w/W}"
    printf '%s\n' "$out"
    echo "== end"
    [ "$rc" = 0 ] || fail "$label: exit $rc"
    [ "$out" = "$4" ] || fail "$label: unexpected output"
}

t=$'\t'
key="DEMO-1"
note_path="W/b/$key-x-RESUME.md"
at="2026-11-20T10:00:00Z"
row="NOTE$t$key$t$note_path$t$at"
row+="${t}status=In Progress"
row+="${t}orig=W/b/$key-x.md"
trailer="# open-notes: complete n=1 unverified=0 merge_hidden=1"
trailer+=" mirror_cursor_age_min=60"
lister "all phases" "$b" "$m" "$row
$trailer"
lister "no bucket" "$w/absent" "$m" "# open-notes: incomplete bucket-unreadable n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=-"
lister "no mirror" "$b" "$w/absent" "# open-notes: incomplete mirror-unreadable n=0 unverified=0 merge_hidden=0 mirror_cursor_age_min=-"
echo "EVIDENCE-CLAIM holds"
