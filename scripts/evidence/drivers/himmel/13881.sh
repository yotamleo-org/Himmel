#!/usr/bin/env bash
# evidence: a long record of another branch no longer stops the import of this branch's NO-GO, and a record that cannot be opened still stops it.
# not-shown: the chance failure with a record near the pipe size on a busy machine; the long record here is larger than a pipe holds (https://man7.org/linux/man-pages/man7/pipe.7.html)
# verify: fix
# mutate: scripts/lib/go-gate.sh::p == 3 { if (!NF) { d = 1; next } print }
set -u

setup() { echo "setup: $1"; exit 2; }
[ -f scripts/lib/go-gate.sh ] || setup "go-gate.sh is absent"
# shellcheck source=scripts/lib/go-gate.sh
. scripts/lib/go-gate.sh || setup "cannot load go-gate.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13881.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME/.config/himmel" "$w/v/q" || setup "no fixture folders"
printf '%064d\n' 1 > "$(go_key_file)" || setup "no fixture key"

head="$(printf '%040d' 1)"
long="$(awk 'BEGIN { for (i = 0; i < 4000; i++) printf "Evidence line %04d, long enough to make the record far larger than any pipe holds.\n", i }')"
[ "${#long}" -gt 300000 ] || setup "the long text is too short"
record() {
    local text mac
    text="$(printf '## Verdict\n\n%s\n\nbranch: feat/%s\n\n%s' "**NO-GO** for head \`$head\`." "$2" "$3")"
    mac="$(printf '%s\n' "$text" | go_verdict_mac scope q "$1")" && [ -n "$mac" ] || setup "cannot sign $1"
    printf '%s\nmac: %s\n' "$text" "$mac" > "$w/v/q/$1.md" || setup "cannot write $1"
}
record other other "$long"
record mine mine "Evidence."

echo "== another branch's long record beside this branch's NO-GO"
rc=0
go_import_branch_nogos "$w/v" 7 feat/mine scope "" "$w/v/q/other.md
$w/v/q/mine.md" 2>/dev/null || rc=$?
imported=no
[ ! -e "$w/v/q/import-pr7-mine.md" ] || imported=yes
echo "   code $rc, this branch's NO-GO imported: $imported"
echo "== a record that cannot be opened"
absent=0
go_import_branch_nogos "$w/v" 8 feat/mine scope "" "$w/v/q/absent.md
$w/v/q/mine.md" 2>/dev/null || absent=$?
later=no
[ ! -e "$w/v/q/import-pr8-mine.md" ] || later=yes
echo "   code $absent, imported after it: $later"

if [ "$rc $imported" = "0 yes" ] && [ "$absent" -ne 0 ] && [ "$later" = no ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: code $rc, imported $imported, unopened code $absent, later $later"
exit 1
